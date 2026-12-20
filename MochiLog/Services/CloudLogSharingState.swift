import CloudKit
import Combine
import CryptoKit
import Foundation
import Network
import UIKit

/// Same-container CloudKit user IDs are app-scoped. Neither Apple ID nor email is sent.
@MainActor
final class CloudLogSharingState: ObservableObject {
  static let shared = CloudLogSharingState()
  @Published private(set) var scope: String?
  private var generation = 0
  private var lookup: Task<String?, Never>?
  private var lastAttempt: Date?
  private var retryTask: Task<Void, Never>?
  private var retryIndex = 0
  private var subscriptions: Set<AnyCancellable> = []
  private let monitor = NWPathMonitor()
  private var wasReachable = false

  private init() {
    guard AppDistribution.supportsICloudSync else { return }
    AppSettings.shared.$iCloudSyncEnabled.removeDuplicates().dropFirst().sink { [weak self] _ in
      Task { @MainActor in self?.invalidate() }
    }.store(in: &subscriptions)
    NotificationCenter.default.publisher(for: .CKAccountChanged).sink { [weak self] _ in
      Task { @MainActor in self?.invalidate() }
    }.store(in: &subscriptions)
    NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)
      .sink { [weak self] _ in
        Task { @MainActor in self?.retryIfUnresolved() }
      }.store(in: &subscriptions)
    monitor.pathUpdateHandler = { [weak self] path in
      let reachable = path.status == .satisfied
      Task { @MainActor [weak self] in
        guard let self else { return }
        let recovered = reachable && !wasReachable
        wasReachable = reachable
        if recovered { retryIfUnresolved() }
      }
    }
    monitor.start(queue: .global(qos: .utility))
  }

  private func invalidate() {
    generation &+= 1
    lookup?.cancel()
    lookup = nil
    retryTask?.cancel()
    retryTask = nil
    retryIndex = 0
    lastAttempt = nil
    scope = nil
    refresh()
  }

  private func retryIfUnresolved() {
    guard scope == nil else { return }
    retryTask?.cancel()
    retryTask = nil
    retryIndex = 0
    lastAttempt = nil
    if lookup == nil { refresh() }
  }

  private func scheduleRetry() {
    let delays = [10, 30, 60]
    guard wasReachable, retryTask == nil, retryIndex < delays.count else { return }
    let delay = delays[retryIndex]
    retryIndex += 1
    retryTask = Task { [weak self] in
      do { try await Task.sleep(for: .seconds(delay)) } catch { return }
      guard let self else { return }
      retryTask = nil
      if wasReachable { refresh() }
    }
  }

  func refresh() {
    Task { _ = await ensureScope() }
  }

  @discardableResult
  func ensureScope() async -> String? {
    guard AppDistribution.supportsICloudSync, AppSettings.shared.iCloudSyncEnabled,
      !ProcessInfo.processInfo.isiOSAppOnMac
    else {
      return nil
    }
    if let scope { return scope }
    if let lookup {
      let expected = generation
      let result = await lookup.value
      guard expected == generation, AppSettings.shared.iCloudSyncEnabled else { return nil }
      return result
    }
    guard lastAttempt.map({ Date().timeIntervalSince($0) >= 10 }) ?? true else { return nil }
    lastAttempt = Date()
    let expected = generation
    let task = Task<String?, Never> {
      do {
        let container = CKContainer(identifier: "iCloud.net.ryuya-dev.MochiLog")
        guard try await container.accountStatus() == .available else { return nil }
        let user = try await container.userRecordID()
        guard !Task.isCancelled else { return nil }
        guard expected == generation, AppSettings.shared.iCloudSyncEnabled else { return nil }
        let resolved = SHA256.hash(
          data: Data(
            "mochilog.cloud-sharing.v1|iCloud.net.ryuya-dev.MochiLog|\(user.recordName)".utf8)
        ).map { String(format: "%02x", $0) }.joined()
        scope = resolved
        return resolved
      } catch {
        return nil
      }
    }
    lookup = task
    let result = await task.value
    guard expected == generation, AppSettings.shared.iCloudSyncEnabled else { return nil }
    lookup = nil
    if result == nil {
      scheduleRetry()
    } else {
      retryTask?.cancel()
      retryTask = nil
      retryIndex = 0
    }
    return result
  }
  static func sharedToken(in url: URL) -> CloudSharedLogToken? {
    let parts = url.pathComponents
    guard let inbox = parts.firstIndex(of: "MacTransferInbox"),
      let shared = parts.dropFirst(inbox + 1).firstIndex(of: "Shared")
    else { return nil }
    return CloudSharedLogToken.parse(parts[shared...].joined(separator: "::"))
  }
  static func allowsImport(_ url: URL) -> Bool {
    let parts = url.pathComponents
    guard let inbox = parts.firstIndex(of: "MacTransferInbox"),
      parts.dropFirst(inbox + 1).contains("Shared")
    else { return true }
    guard let token = sharedToken(in: url) else { return false }
    guard AppSettings.shared.iCloudSyncEnabled else { return false }
    if shared.scope == nil { shared.refresh() }
    return shared.scope == token.scope
  }
}
