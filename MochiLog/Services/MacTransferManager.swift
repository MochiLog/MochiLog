import Combine
import CryptoKit
import Foundation
import Network
import Security
import UIKit

struct MacTransferPairing: Codable {
  let hostID: UUID
  let physicalDeviceID: UUID
  let model: String
  let secret: Data
  var tailnetAddress: String?
  var tailnetPort: UInt16?
  var platform: String? = nil
  var lanAddresses: [String]? = nil
  var lanPort: UInt16? = nil
  var manualHostAddress: String? = nil
  // Old pairings can temporarily use v2 with an older computer. Once v3
  // succeeds, the connection is pinned and never silently downgraded.
  var requiresSecureTransfer: Bool? = nil
  var cloudSharingVersion: String? = nil
}

private struct DailyTransferReceipt: Codable {
  var day: String
  var hostReceived = false
  var watchSources: Set<String> = []
  var terminalHosts: Set<String> = []
  var pausedHosts: Set<String> = []
}

private struct DailyImportFailures: Codable {
  var day: String
  var host = false
  var watchSources: Set<String> = []
}

@available(iOS 17, *)
struct SecureMacPairingCandidate: Identifiable {
  let pairing: MacTransferPairing
  let sessionID: UUID
  let clientPublicKey: Data
  let routes: [NWEndpoint]
  let relinkLocalRecords: Bool
  let protocolVersion: String
  var id: UUID { sessionID }
}

@available(iOS 17, *)
enum MacTransferConnectionPhase {
  case needsPairing, checkingNetwork, offline, waitingForWiFi
  case searching, connecting, receiving, available, retrying
}

/// PC からの自動修復・一括再受信の進行状況
@available(iOS 17, *)
struct AutoRepairTransferProgress: Equatable {
  /// 受信完了済みのファイル数
  var completed: Int
  /// 総ファイル数（PC が queueRemaining を返す場合は確定値、旧 PC の場合は nil）
  var total: Int?
  /// 自動修復セッションかどうか（false の場合は手動一括再送）
  var isAutomaticRepair: Bool
}

@available(iOS 17, *)
@MainActor
final class MacTransferManager: ObservableObject {
  static let shared = MacTransferManager()
  @Published private(set) var pairing: MacTransferPairing?
  @Published private(set) var pairings: [MacTransferPairing] = []
  @Published private(set) var pendingRevocations: [MacTransferPairing] = []
  @Published private(set) var status = MacTransferStatus.text("mt_s_00") {
    didSet { if status != oldValue { Self.appendDebugEvent(status) } }
  }
  @Published private(set) var isReceiving = false
  @Published private(set) var autoRepairProgress: AutoRepairTransferProgress?
  @Published private(set) var connectionPhase: MacTransferConnectionPhase = .needsPairing
  @Published private(set) var lastAuthenticatedContactAt: Date?
  @Published private(set) var allowsCellularTransfer = UserDefaults.standard.bool(
    forKey: "MacTransferAllowsCellularData")
  private let queue = DispatchQueue(label: "net.ryuya-dev.MochiLog.mac-transfer")
  private let deadlineQueue = DispatchQueue(label: "net.ryuya-dev.MochiLog.transfer-idle")
  private var browser: NWBrowser?
  private var pathMonitor: NWPathMonitor?
  private var pathSignature: String?
  private var hasNetworkPath = false
  private var networkIsAvailable = false
  private var networkUsesWiFiOrEthernet = false
  private var reconnectTask: Task<Void, Never>?
  private var revocationTimer: Timer?
  private var isSendingRevocations = false
  private var retryDelay: UInt64 = 5
  private var isRunning = false
  private var connection: NWConnection?
  private var responseDeadline: ProgressDeadline?
  private var transferNetworkDenied = false
  private var activeRequestNonce: UUID?
  @Published private(set) var usingLegacyTransfer = false
  @Published private(set) var legacyTransferConfirmed = false
  private var activePauseUntil: String?
  private var activeResume = false
  private var manualReceive = false
  #if DEBUG
    private var debugReceiveRequested = false

    /// A development-only, one-shot equivalent of Receive Now. Uses real saved
    /// pairings and the normal authenticated protocol without changing settings.
    func debugReceiveIfRequested() {
      #if targetEnvironment(simulator)
        if ProcessInfo.processInfo.environment["MOCHI_PC_STABILITY_PROBE"] == "1" {
          debugSimulatorStabilityProbeIfRequested()
          return
        }
      #endif
      guard !debugReceiveRequested,
        let platform = ProcessInfo.processInfo.environment["MOCHI_PC_RECEIVE_PROBE"],
        ["mac", "windows", "any"].contains(platform), !isRunning
      else { return }
      debugReceiveRequested = true
      if platform != "any" {
        guard let index = pairings.firstIndex(where: { $0.platform == platform }) else {
          Self.appendDebugEvent("DEBUG receive probe: requested platform is not paired")
          return
        }
        pairing = pairings[index]
      }
      Self.appendDebugEvent(
        "DEBUG receive probe: one-shot manual receive; platform=\(platform); pairedComputers=\(pairings.count)"
      )
      receiveNow()
    }
  #endif
  private var debugSyncBurst = 0
  private var debugManifestSnapshot: [String: Int]?
  private var debugManifestCapturedAt: Date?
  private var lastAutomaticHold: String?
  private var skippedHostKeys: Set<String> = []
  private var cloudSubscription: AnyCancellable?
  private var cloudPolicyTask: Task<Void, Never>?
  private var cloudPolicyBusy = false
  private var cloudPolicyDirty = false
  private var cloudCapableHosts: Set<UUID> = []
  private var cloudUnsupportedHosts: Set<UUID> = []
  private var savedRecordIDs: Set<UUID> = []
  private var watchRegistration: AnyCancellable?
  private var watchOSPairing: AnyCancellable?
  private var endpoint: NWEndpoint?
  private var directRoutes: [NWEndpoint] = []
  private var routeIndex = 0
  private var activeReceiveBuffer: ReceiveBuffer?
  private var currentReceivedBytes: Int { activeReceiveBuffer?.byteCount ?? 0 }
  private var cachedDailyReceipt: DailyTransferReceipt?
  private var cachedDailyImportFailures: DailyImportFailures?
  private var cachedReceivedDigestLedger: [String: [String: Double]]?
  private var cachedRepairV1CompletedHosts: Set<String>?
  private var repairV1ProbedDayByHost: [String: String] = [:]
  private var cachedDualCellRepairCompletedHosts: Set<String>?
  private var dualCellRepairProbedDayByHost: [String: String] = [:]
  private var activeRepairHostID: UUID?
  private var activeRepairReceivedCount = 0
  private var activeRepairTotalCount: Int?
  private var pendingAck: String?

  /// 自動修復・一括受信の進捗状態と画面スリープ防止をリセットする
  private func clearAutoRepairProgress() {
    activeRepairHostID = nil
    activeRepairReceivedCount = 0
    activeRepairTotalCount = nil
    if autoRepairProgress != nil {
      autoRepairProgress = nil
    }
    AutoRepairIdleTimerGuard.setTransferActive(false)
  }

  /// NWConnection のコールバックキュー上でチャンクを蓄積し、毎チャンクの MainActor ホップを回避するバッファ
  nonisolated private final class ReceiveBuffer: @unchecked Sendable {
    private let countLock = NSLock()
    private var _byteCount = 0
    var data = Data()
    var firstByteNotified = false
    var capacityReserved = false

    init() {}

    var byteCount: Int {
      countLock.lock()
      defer { countLock.unlock() }
      return _byteCount
    }

    func append(_ chunk: Data) {
      data.append(chunk)
      if !capacityReserved, data.count >= 4 {
        capacityReserved = true
        let bodyLength = data.prefix(4).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        if bodyLength > 0, bodyLength <= UInt32(PCTransferRecoveryPolicy.maximumFrameBytes - 4) {
          let target = min(Int(bodyLength) + 4, 4 * 1024 * 1024)
          if target > data.count { data.reserveCapacity(target) }
        }
      }
      countLock.lock()
      _byteCount = data.count
      countLock.unlock()
    }

    func takeData() -> Data {
      let result = data
      data = Data()
      countLock.lock()
      _byteCount = 0
      countLock.unlock()
      return result
    }
  }
  private var activeFileOffer:
    (
      hostID: UUID, token: String, digest: String,
      decision: String
    )?
  private static let receivedDigestKey = "MacTransferReceivedSHA256"
  private static let repairV1CompletedHostsKey = "MacTransferRepairV1CompletedHosts"
  private static let dualCellRepairCompletedHostsKey = "MacTransferDualCellRepairV1CompletedHosts"
  private var unconfirmedKey: String { scopedKey("MacTransferUnconfirmedFiles") }
  private var confirmedKey: String { scopedKey("MacTransferConfirmedFiles") }
  private var macDiagnosticsKey: String { scopedKey("MacTransferLastMacDiagnostics") }
  private var pendingAckKey: String { scopedKey("MacTransferPendingAck") }
  private var pendingAutoRepairKey: String { scopedKey("MacTransferPendingAutoRepair") }
  private static let debugEventsKey = "MacTransferDebugEvents"
  private static let debugRetentionKey = "MacTransferDebugRetentionDays"
  private static let debugMigratedKey = "MacTransferDebugArchiveMigrated"
  private static let dailyReceiptKey = "MacTransferDailyReceipt"
  private static let dailyImportFailuresKey = "MacTransferDailyImportFailures"

  private init() {
    pairings = Self.loadPairings()
    pendingRevocations = Self.loadStoredPairings(account: "revoked-hosts")
    pairing = pairings.first
    cloudCapableHosts = Set(pairings.filter { $0.cloudSharingVersion == "1" }.map(\.hostID))
    status = MacTransferStatus.text(pairing == nil ? "mt_s_00" : "mt_s_01")
    connectionPhase = pairing == nil ? .needsPairing : .checkingNetwork
    pendingAck = UserDefaults.standard.string(forKey: pendingAckKey)
    cloudSubscription = CloudLogSharingState.shared.$scope.dropFirst().sink { [weak self] _ in
      Task { @MainActor [weak self] in
        guard let self else { return }
        Self.appendDebugEvent(
          "Cloud sharing: account/sync permission changed; policy refresh requested")
        await self.refreshCloudPolicies()
        if self.isRunning { for host in self.pairings { self.requeueConfirmedFiles(for: host) } }
      }
    }
    watchRegistration = AppSettings.shared.$registeredWatches.dropFirst().sink {
      [weak self] watches in
      Task { @MainActor [weak self] in
        guard let self, self.isRunning else { return }
        Self.appendDebugEvent(
          "Watch registration changed: \(watches.count) model(s); daily collection reevaluated")
        self.beginDiscovery()
      }
    }
    watchOSPairing = WatchConnectivityManager.shared.$isWatchPaired.dropFirst().sink {
      [weak self] isPaired in
      Task { @MainActor [weak self] in
        guard let self, self.isRunning else { return }
        Self.appendDebugEvent(
          "OS Watch pairing changed: \(isPaired.map { String(describing: $0) } ?? "unknown"); daily collection reevaluated"
        )
        self.beginDiscovery()
      }
    }
  }

  private static let localISOFormatter: ISO8601DateFormatter = {
    let formatter = ISO8601DateFormatter()
    formatter.timeZone = .autoupdatingCurrent
    return formatter
  }()

  /// supportDiagnosticsData の generatedAt 用 UTC ISO8601 フォーマッタ（従来フォーマットを厳密維持）
  private static let utcISOFormatter = ISO8601DateFormatter()

  private static let archiveDayFormatter: DateFormatter = {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.calendar = Calendar(identifier: .gregorian)
    formatter.timeZone = .autoupdatingCurrent
    formatter.dateFormat = "yyyy-MM-dd"
    return formatter
  }()

  private static let appVersionString: String =
    Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown"
  private static let appBuildString: String =
    Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "unknown"

  private static var cachedDebugEvents: [String]?
  private static var debugEventsMigratedCache = false
  private static var lastDebugPruneKey: (day: String, retention: Int)?
  private static var lastComputerPruneKeys: [UUID: (day: String, retention: Int)] = [:]

  private static let proxiedDeviceRegex = try! NSRegularExpression(
    pattern: #"^ProxiedDevice-[a-fA-F0-9]+$"#)
  nonisolated private static let batteryLogMarkerCycleCount = Data("last_value_CycleCount".utf8)
  nonisolated private static let batteryLogMarkerNominal = Data(
    "last_value_NominalChargeCapacity".utf8)
  nonisolated private static let batteryLogMarkerRawMax = Data(
    "last_value_AppleRawMaxCapacity".utf8)

  private static func localTime(_ date: Date) -> String {
    localISOFormatter.string(from: date)
  }

  private var dailyReceipt: DailyTransferReceipt {
    get {
      let day = DailyLogCollectionPolicy.dayKey()
      if let cached = cachedDailyReceipt, cached.day == day {
        return cached
      }
      let loaded: DailyTransferReceipt
      if let data = UserDefaults.standard.data(forKey: Self.dailyReceiptKey),
        let receipt = try? JSONDecoder().decode(DailyTransferReceipt.self, from: data),
        receipt.day == day
      {
        loaded = receipt
      } else {
        loaded = DailyTransferReceipt(day: day)
      }
      cachedDailyReceipt = loaded
      return loaded
    }
    set {
      cachedDailyReceipt = newValue
      if let data = try? JSONEncoder().encode(newValue) {
        UserDefaults.standard.set(data, forKey: Self.dailyReceiptKey)
      }
    }
  }

  private var dailyImportFailures: DailyImportFailures {
    get {
      let day = DailyLogCollectionPolicy.dayKey()
      if let cached = cachedDailyImportFailures, cached.day == day {
        return cached
      }
      let loaded: DailyImportFailures
      if let data = UserDefaults.standard.data(forKey: Self.dailyImportFailuresKey),
        let failures = try? JSONDecoder().decode(DailyImportFailures.self, from: data),
        failures.day == day
      {
        loaded = failures
      } else {
        loaded = DailyImportFailures(day: day)
      }
      cachedDailyImportFailures = loaded
      return loaded
    }
    set {
      cachedDailyImportFailures = newValue
      if let data = try? JSONEncoder().encode(newValue) {
        UserDefaults.standard.set(data, forKey: Self.dailyImportFailuresKey)
      }
    }
  }

  func expectedWatchCount() -> Int? { DailyLogCollectionPolicy.currentExpectedWatchCount() }

  private func dailyComplete(_ receipt: DailyTransferReceipt) -> Bool {
    let failures = dailyImportFailures
    return DailyLogCollectionPolicy.isComplete(
      hostReceived: receipt.hostReceived && !failures.host,
      watchSources: receipt.watchSources.subtracting(failures.watchSources),
      expectedWatches: expectedWatchCount())
  }

  private var repairV1CompletedHosts: Set<String> {
    get {
      if let cached = cachedRepairV1CompletedHosts { return cached }
      let loaded = Set(UserDefaults.standard.stringArray(forKey: Self.repairV1CompletedHostsKey) ?? [])
      cachedRepairV1CompletedHosts = loaded
      return loaded
    }
    set {
      cachedRepairV1CompletedHosts = newValue
      UserDefaults.standard.set(Array(newValue).sorted(), forKey: Self.repairV1CompletedHostsKey)
    }
  }

  private var dualCellRepairCompletedHosts: Set<String> {
    get {
      if let cached = cachedDualCellRepairCompletedHosts { return cached }
      let loaded = Set(
        UserDefaults.standard.stringArray(forKey: Self.dualCellRepairCompletedHostsKey) ?? [])
      cachedDualCellRepairCompletedHosts = loaded
      return loaded
    }
    set {
      cachedDualCellRepairCompletedHosts = newValue
      UserDefaults.standard.set(Array(newValue).sorted(), forKey: Self.dualCellRepairCompletedHostsKey)
    }
  }

  /// 通常の修復が完了済みでも、iPhone Duo では2セル修復の対応状況をPCごとに確認する。
  private func shouldBypassDailyHoldForArchiveRepair(
    for pairing: MacTransferPairing,
    day: String? = nil
  ) -> Bool {
    let day = day ?? DailyLogCollectionPolicy.dayKey()
    let key = pairing.hostID.uuidString
    if !repairV1CompletedHosts.contains(key) && repairV1ProbedDayByHost[key] != day {
      return true
    }
    guard pairing.model == "iPhone19,4" || DeviceLibrary.localModelIdentifier() == "iPhone19,4"
    else { return false }
    return !dualCellRepairCompletedHosts.contains(key) && dualCellRepairProbedDayByHost[key] != day
  }

  private func markArchiveRepairCompleted(for hostID: UUID) {
    let key = hostID.uuidString
    repairV1ProbedDayByHost.removeValue(forKey: key)
    var completed = repairV1CompletedHosts
    if completed.insert(key).inserted {
      repairV1CompletedHosts = completed
      Self.appendDebugEvent("Automatic archive repair handshake completed for computer \(key)")
    }
  }

  private func markDualCellArchiveRepairCompleted(for hostID: UUID) {
    let key = hostID.uuidString
    dualCellRepairProbedDayByHost.removeValue(forKey: key)
    var completed = dualCellRepairCompletedHosts
    if completed.insert(key).inserted {
      dualCellRepairCompletedHosts = completed
      Self.appendDebugEvent("Dual-cell archive repair handshake completed for computer \(key)")
    }
  }

  private func automaticWait() -> UInt64? {
    let now = Date()
    let day = DailyLogCollectionPolicy.dayKey(now)
    if pairings.contains(where: { shouldBypassDailyHoldForArchiveRepair(for: $0, day: day) }) {
      return nil
    }
    let receipt = dailyReceipt
    let decision = DailyLogCollectionPolicy.decide(
      now: now, complete: dailyComplete(receipt),
      pauseAcknowledged: pairings.allSatisfy { receipt.pausedHosts.contains($0.hostID.uuidString) })
    return decision.shouldCollect
      ? nil : UInt64(max(1, decision.earliest.timeIntervalSince(now).rounded(.up)))
  }

  private func recordConfirmedFiles(for pairing: MacTransferPairing) {
    let day = DailyLogCollectionPolicy.dayKey()
    let identifiers = Self.storedFileIDs(for: unconfirmedKey, pairing: pairing)
    var receipt = dailyReceipt
    let previous = receipt
    for identifier in identifiers {
      let parts = identifier.split(separator: "/").map(String.init)
      guard let filename = parts.last, filename.hasPrefix("Analytics-\(day)-") else {
        continue
      }
      if parts.first == "Host" || parts.count == 1 {
        receipt.hostReceived = true
      } else if parts.first == "Watch" {
        receipt.watchSources.insert(parts.count == 3 ? parts[1] : "legacy-watch")
      }
    }
    receipt.terminalHosts.insert(pairing.hostID.uuidString)
    dailyReceipt = receipt
    if !previous.hostReceived && receipt.hostReceived {
      Self.appendDebugEvent("Daily receipt: own-device log confirmed for \(day)")
    }
    if receipt.watchSources.count > previous.watchSources.count {
      Self.appendDebugEvent("Daily receipt: Watch sources \(receipt.watchSources.count) for \(day)")
    }
    if !previous.terminalHosts.contains(pairing.hostID.uuidString) {
      Self.appendDebugEvent(
        "Transfer queue drained and confirmed by computer \(pairing.hostID.uuidString)")
    }
    if !dailyComplete(previous) && dailyComplete(receipt) {
      Self.appendDebugEvent(
        "Daily collection condition met for \(day): own-device log and \(receipt.watchSources.count) Watch source(s)"
      )
    } else if receipt.hostReceived,
      !previous.hostReceived || receipt.watchSources.count > previous.watchSources.count
    {
      let expected = expectedWatchCount().map(String.init) ?? "unknown"
      Self.appendDebugEvent(
        "Daily collection continues for \(day): Watch sources \(receipt.watchSources.count)/\(expected)"
      )
    }
  }

  func observeSavedRecords(_ records: [BatteryRecord]) {
    savedRecordIDs = Set(records.map(\.id))
    guard !dailyReceipt.hostReceived, let physicalID = pairing?.physicalDeviceID else {
      return
    }
    let now = Date()
    let day = DailyLogCollectionPolicy.dayKey(now)
    let jst = DailyLogCollectionPolicy.japanCalendar
    let dayStart = jst.startOfDay(for: now)
    let dayEnd = jst.date(byAdding: .day, value: 1, to: dayStart)
    guard
      records.contains(where: { record in
        guard record.physicalDeviceID == physicalID,
          !(record.osVersion?.localizedCaseInsensitiveContains("watch") ?? false)
        else { return false }
        if let dayEnd {
          return record.logDate >= dayStart && record.logDate < dayEnd
        }
        return DailyLogCollectionPolicy.dayKey(record.logDate) == day
      })
    else { return }
    var receipt = dailyReceipt
    receipt.hostReceived = true
    dailyReceipt = receipt
    Self.appendDebugEvent("Daily receipt: today's own-device log was already saved for \(day)")
    if isRunning, connection == nil, networkPermitsTransfer { beginDiscovery() }
  }

  private func scopedKey(_ base: String) -> String {
    guard let pairing else { return base }
    // Keep the original Mac beta's saved inbox and acknowledgements intact.
    if UserDefaults.standard.string(forKey: "MacTransferLegacyHostID") == pairing.hostID.uuidString
    {
      return base
    }
    return "\(base).\(pairing.hostID.uuidString)"
  }

  func selectPairing(_ hostID: UUID) {
    guard let selected = pairings.first(where: { $0.hostID == hostID }),
      pairing?.hostID != hostID
    else { return }
    manualReceive = false
    stop()
    activeFileOffer = nil
    pairing = selected
    pendingAck = UserDefaults.standard.string(forKey: pendingAckKey)
    lastAuthenticatedContactAt = nil
    status = MacTransferStatus.text("mt_s_01")
    start()
  }

  func unpair(_ hostID: UUID) throws {
    guard let removed = pairings.first(where: { $0.hostID == hostID }) else { return }
    let oldPending = pendingRevocations
    let pending = oldPending.filter { $0.hostID != hostID } + [removed]
    try Self.saveStoredPairings(pending, account: "revoked-hosts")
    let remaining = pairings.filter { $0.hostID != hostID }
    do { try Self.savePairings(remaining) } catch {
      try? Self.saveStoredPairings(oldPending, account: "revoked-hosts")
      throw error
    }
    let wasSelected = pairing?.hostID == hostID
    if wasSelected {
      manualReceive = false
      stop()
    }
    let key = hostID.uuidString
    UserDefaults.standard.removeObject(forKey: "MacTransferPendingAutoRepair.\(key)")
    repairV1CompletedHosts.remove(key)
    repairV1ProbedDayByHost.removeValue(forKey: key)
    dualCellRepairCompletedHosts.remove(key)
    dualCellRepairProbedDayByHost.removeValue(forKey: key)
    pairings = remaining
    pendingRevocations = pending
    if wasSelected {
      pairing = remaining.first
      pendingAck = UserDefaults.standard.string(forKey: pendingAckKey)
      lastAuthenticatedContactAt = nil
      status = MacTransferStatus.text(pairing == nil ? "mt_s_00" : "mt_s_01")
      if pairing != nil { start() } else { connectionPhase = .needsPairing }
    }
    Self.appendDebugEvent("MochiLog pairing removed locally; notifying computer when reachable")
    Task { await retryPendingRevocations() }
    startRevocationTimer()
  }

  private func startRevocationTimer() {
    guard revocationTimer == nil, !pendingRevocations.isEmpty else { return }
    revocationTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) {
      [weak self] _ in
      Task { @MainActor in await self?.retryPendingRevocations() }
    }
  }

  private func retryPendingRevocations() async {
    guard !isSendingRevocations, !pendingRevocations.isEmpty else { return }
    isSendingRevocations = true
    defer { isSendingRevocations = false }
    for removed in pendingRevocations {
      // A new QR pairing has a different key; an old tombstone may never
      // revoke it. Only notify the computer for the original secret.
      guard !pairings.contains(where: { $0.hostID == removed.hostID }) else { continue }
      let port = NWEndpoint.Port(
        rawValue: removed.lanPort ?? (removed.platform == "windows" ? 54556 : 54555))
      var routes: [NWEndpoint] = []
      if let address = removed.manualHostAddress,
        let ip = IPv4Address(address), let port
      {
        routes.append(.hostPort(host: .ipv4(ip), port: port))
      }
      if let port {
        for address in removed.lanAddresses ?? [] {
          if let ip = IPv4Address(address) {
            routes.append(.hostPort(host: .ipv4(ip), port: port))
          }
        }
      }
      if let route = Self.tailnetRoute(
        address: removed.tailnetAddress,
        port: removed.tailnetPort)
      {
        routes.append(route)
      }
      // Resolve the current LAN address even when the last pairing was
      // removed and there is no active transfer browser anymore.
      routes.append(
        .service(
          name: removed.hostID.uuidString,
          type: "_mochilog._tcp", domain: "local.", interface: nil))
      guard !routes.isEmpty else { continue }
      let nonce = UUID()
      let identity =
        "\(removed.hostID.uuidString)|\(removed.physicalDeviceID.uuidString)|\(nonce.uuidString)"
      let proof = Self.authenticationCode("unpair|v1|\(identity)", secret: removed.secret)
      let request: [String: String] = [
        "type": "unpair", "version": "1", "hostID": removed.hostID.uuidString,
        "physicalDeviceID": removed.physicalDeviceID.uuidString,
        "nonce": nonce.uuidString, "proof": proof,
      ]
      guard let payload = try? JSONSerialization.data(withJSONObject: request),
        let response = try? await PairingTransport.exchange(
          routes: routes,
          payload: payload, allowCellular: allowsCellularTransfer,
          continueOnInvalidResponse: true),
        let answer = try? JSONSerialization.jsonObject(with: response) as? [String: String],
        answer["type"] == "unpair-ack", answer["nonce"] == nonce.uuidString,
        answer["proof"]
          == Self.authenticationCode(
            "unpair-ack|v1|\(identity)",
            secret: removed.secret)
      else { continue }
      let updated = pendingRevocations.filter { $0.hostID != removed.hostID }
      guard (try? Self.saveStoredPairings(updated, account: "revoked-hosts")) != nil
      else { continue }
      pendingRevocations = updated
      Self.appendDebugEvent("Computer confirmed MochiLog pairing removal")
    }
    if pendingRevocations.isEmpty {
      revocationTimer?.invalidate()
      revocationTimer = nil
    }
  }

  private func advancePairing() {
    guard let current = pairing,
      let index = pairings.firstIndex(where: { $0.hostID == current.hostID }),
      pairings.count > 1
    else {
      scheduleReconnect(after: 60)
      return
    }
    let next = pairings[(index + 1) % pairings.count]
    activatePairing(next)
  }

  private func activatePairing(_ next: MacTransferPairing) {
    Self.appendDebugEvent("Connection: switching computer to \(next.hostID.uuidString)")
    // Automatic rotation keeps the path monitor and revocation timer alive.
    // Restarting the whole manager here used to recreate both every minute
    // when an iPad was paired with Mac and Windows.
    pairing = next
    debugSyncBurst = 0
    usingLegacyTransfer = false
    legacyTransferConfirmed = false
    activeFileOffer = nil
    clearAutoRepairProgress()
    pendingAck = UserDefaults.standard.string(forKey: pendingAckKey)
    lastAuthenticatedContactAt = nil
    status = MacTransferStatus.text("mt_s_01")
    beginDiscovery()
  }

  func setAllowsCellularTransfer(_ allowed: Bool) {
    guard allowsCellularTransfer != allowed else { return }
    allowsCellularTransfer = allowed
    UserDefaults.standard.set(allowed, forKey: "MacTransferAllowsCellularData")
    Self.appendDebugEvent("Cellular transfer: \(allowed ? "enabled" : "disabled")")
    guard isRunning, hasNetworkPath else { return }
    if networkPermitsTransfer {
      retryDelay = 5
      beginDiscovery()  // Recreate connections with the new interface policy.
    } else {
      pauseForNetwork()
    }
  }

  func setManualHostAddress(_ address: String?) throws {
    guard var current = pairing,
      let index = pairings.firstIndex(where: { $0.hostID == current.hostID })
    else { return }
    let value = address?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    if !value.isEmpty {
      guard IPv4Address(value) != nil, value != "0.0.0.0",
        !value.hasPrefix("127.")
      else { throw TransferError.invalidPairing }
    }
    current.manualHostAddress = value.isEmpty ? nil : value
    var updated = pairings
    updated[index] = current
    try Self.savePairings(updated)
    pairings = updated
    pairing = current
    Self.appendDebugEvent(
      current.manualHostAddress == nil
        ? "Manual computer address cleared" : "Manual computer address set")
    if isRunning, networkPermitsTransfer { beginDiscovery() }
  }

  private var networkPermitsTransfer: Bool {
    hasNetworkPath && networkIsAvailable && (allowsCellularTransfer || networkUsesWiFiOrEthernet)
  }

  private func pauseForNetwork() {
    reconnectTask?.cancel()
    reconnectTask = nil
    browser?.browseResultsChangedHandler = nil
    browser?.stateUpdateHandler = nil
    browser?.cancel()
    browser = nil
    connection?.stateUpdateHandler = nil
    connection?.pathUpdateHandler = nil
    connection?.cancel()
    connection = nil
    activeRequestNonce = nil
    activePauseUntil = nil
    activeResume = false
    endpoint = nil
    directRoutes = []
    activeReceiveBuffer = nil
    isReceiving = false
    clearAutoRepairProgress()
    connectionPhase = networkIsAvailable ? .waitingForWiFi : .offline
    status = MacTransferStatus.text(networkIsAvailable ? "mt_s_18" : "mt_s_19")
  }

  func prepareSecurePairing(
    from text: String, dataStore: DataStore,
    relinkLocalRecords: Bool = false
  ) async throws -> SecureMacPairingCandidate {
    Self.appendDebugEvent("PC pairing: prepare started")
    var stage = "qr-url"
    do {
      guard !ProcessInfo.processInfo.isiOSAppOnMac else { throw TransferError.invalidPairing }
      guard let components = URLComponents(string: text),
        components.scheme == "mochilog-mac", components.host == "pair"
      else {
        throw TransferError.invalidPairing
      }
      stage = "qr-fields"
      var values: [String: String] = [:]
      for item in components.queryItems ?? [] {
        guard let value = item.value, values[item.name] == nil else {
          throw TransferError.invalidPairing
        }
        values[item.name] = value
      }
      guard let version = values["v"], ["2", "3"].contains(version),
        let host = values["host"].flatMap(UUID.init(uuidString:)),
        let session = values["session"].flatMap(UUID.init(uuidString:)),
        let model = values["model"],
        let macPublicBytes = values["public"].flatMap({ Data(base64Encoded: $0) }),
        macPublicBytes.count == 32,
        let macPublic = try? Curve25519.KeyAgreement.PublicKey(
          rawRepresentation: macPublicBytes),
        let port = values["port"].flatMap(UInt16.init), port != 0,
        let endpointPort = NWEndpoint.Port(rawValue: port)
      else { throw TransferError.invalidPairing }
      Self.appendDebugEvent(
        "PC pairing: invitation validated; session=\(session.uuidString), protocol=\(version)")
      stage = "device-model"
      guard model == DeviceLibrary.localModelIdentifier() else {
        throw TransferError.wrongDevice
      }
      stage = "device-identity"
      let storedID = PhysicalDeviceIdentityStore.stored()
      let previousID = storedID ?? PhysicalDeviceIdentityStore.current()
      let device: UUID
      if version == "3" {
        let invited = values["device"].flatMap(UUID.init(uuidString:))
        if let invited, storedID != nil, invited != previousID && !relinkLocalRecords {
          throw TransferError.identityConflict
        }
        device =
          storedID == nil
          ? (invited ?? previousID) : (relinkLocalRecords ? (invited ?? previousID) : previousID)
      } else if let invited = values["device"].flatMap(UUID.init(uuidString:)) {
        device = invited
      } else {
        throw TransferError.invalidPairing
      }
      if version == "2",
        previousID != device && !relinkLocalRecords
          && dataStore.recordsDescending.contains(where: {
            $0.physicalDeviceID == previousID && $0.deviceModelCode == model
          })
      {
        throw TransferError.identityConflict
      }
      stage = "routes"
      var routes: [NWEndpoint] = (values["ipv4"] ?? "").split(separator: ",")
        .prefix(4).compactMap { text in
          guard let address = IPv4Address(String(text)),
            Self.isPrivateLANAddress(String(text))
          else { return nil }
          return .hostPort(host: .ipv4(address), port: endpointPort)
        }
      let tailnetPort = values["tailnetPort"].flatMap(UInt16.init)
      if let tailnet = Self.tailnetRoute(address: values["tailnet"], port: tailnetPort) {
        routes.append(tailnet)
      }
      // The host UUID and QR public key pin the peer. Bonjour can recover a
      // changed LAN address or IPv6-only LAN without trusting a different host.
      routes.append(
        .service(name: host.uuidString, type: "_mochilog._tcp", domain: "local.", interface: nil))
      stage = "key-agreement"
      let clientPrivate = Curve25519.KeyAgreement.PrivateKey()
      let clientPublic = clientPrivate.publicKey.rawRepresentation
      let shared = try clientPrivate.sharedSecretFromKeyAgreement(with: macPublic)
      let derived = shared.hkdfDerivedSymmetricKey(
        using: SHA256.self,
        salt: Data(session.uuidString.utf8),
        sharedInfo: Data("MochiLog pair v\(version)|\(host.uuidString)|\(device.uuidString)".utf8),
        outputByteCount: 32)
      let secret = derived.withUnsafeBytes { Data($0) }
      let initiation = try JSONSerialization.data(withJSONObject: [
        "type": "pair-init", "sessionID": session.uuidString,
        "version": version,
        "clientPublicKey": clientPublic.base64EncodedString(),
        "physicalDeviceID": device.uuidString,
      ])
      let challengeProof = Self.authenticationCode(
        "pair-challenge|\(session.uuidString)", secret: secret)
      stage = "challenge-exchange"
      let result = try await PairingTransport.exchangeResult(
        routes: routes,
        payload: initiation, allowCellular: allowsCellularTransfer,
        continueOnInvalidResponse: true, context: "prepare",
        validateResponse: {
          Self.validPairingReply(
            $0, type: "pair-challenge", session: session, proof: challengeProof)
        },
        log: { Self.recordPairingTransport($0) })
      let reply = result.data
      let confirmedRoutes = [result.route] + routes.filter { $0 != result.route }
      stage = "challenge-response"
      guard let object = try JSONSerialization.jsonObject(with: reply) as? [String: String],
        object["type"] == "pair-challenge", object["sessionID"] == session.uuidString,
        let supplied = object["proof"]
      else { throw TransferError.invalidPairing }
      stage = "challenge-proof"
      let expected = Self.authenticationCode(
        "pair-challenge|\(session.uuidString)",
        secret: secret)
      guard supplied == expected
      else { throw TransferError.invalidPairing }
      var pair = MacTransferPairing(
        hostID: host, physicalDeviceID: device,
        model: model, secret: secret,
        tailnetAddress: values["tailnet"], tailnetPort: tailnetPort)
      pair.requiresSecureTransfer = values["transfer"] == "3"
      pair.platform = values["platform"] == "windows" ? "windows" : "macOS"
      pair.lanAddresses = (values["ipv4"] ?? "").split(separator: ",")
        .map(String.init).filter(Self.isPrivateLANAddress)
      pair.lanPort = port
      Self.appendDebugEvent("PC pairing: challenge proof verified")
      return SecureMacPairingCandidate(
        pairing: pair, sessionID: session,
        clientPublicKey: clientPublic, routes: confirmedRoutes,
        relinkLocalRecords: relinkLocalRecords, protocolVersion: version)
    } catch {
      Self.appendDebugEvent(
        "PC pairing: prepare failed; stage=\(stage); \(PairingTransport.errorSummary(error))")
      throw error
    }
  }

  func confirmSecurePairing(
    _ candidate: SecureMacPairingCandidate,
    enteredCode: String, dataStore: DataStore
  ) async throws {
    Self.appendDebugEvent("PC pairing: confirm started; session=\(candidate.sessionID.uuidString)")
    var stage = "confirmation-code"
    do {
      let code = enteredCode.trimmingCharacters(in: .whitespacesAndNewlines)
      guard code.count == 6, code.allSatisfy({ $0 >= "0" && $0 <= "9" }) else {
        throw TransferError.invalidPairingCode
      }
      let key = SymmetricKey(data: candidate.pairing.secret)
      let confirmationMAC = HMAC<SHA256>.authenticationCode(
        for: Data("pair-confirm|\(candidate.sessionID.uuidString)|\(code)".utf8),
        using: key
      ).map { String(format: "%02x", $0) }.joined()
      let request = try JSONSerialization.data(withJSONObject: [
        "type": "pair-confirm", "sessionID": candidate.sessionID.uuidString,
        "version": candidate.protocolVersion,
        "clientPublicKey": candidate.clientPublicKey.base64EncodedString(),
        "physicalDeviceID": candidate.pairing.physicalDeviceID.uuidString,
        "confirmationMAC": confirmationMAC,
      ])
      let completionProof = Self.authenticationCode(
        "pair-complete|\(candidate.sessionID.uuidString)", secret: candidate.pairing.secret)
      let session = candidate.sessionID
      stage = "confirmation-exchange"
      let reply = try await PairingTransport.exchange(
        routes: candidate.routes,
        payload: request, allowCellular: allowsCellularTransfer,
        context: "confirm",
        validateResponse: {
          Self.validPairingReply(
            $0, type: "pair-complete", session: session, proof: completionProof)
        },
        log: { Self.recordPairingTransport($0) })
      stage = "confirmation-response"
      guard let object = try JSONSerialization.jsonObject(with: reply) as? [String: String],
        object["type"] == "pair-complete",
        object["sessionID"] == candidate.sessionID.uuidString,
        let supplied = object["proof"]
      else { throw TransferError.invalidPairing }
      stage = "confirmation-proof"
      let expected = HMAC<SHA256>.authenticationCode(
        for: Data("pair-complete|\(candidate.sessionID.uuidString)".utf8),
        using: key
      ).map { String(format: "%02x", $0) }.joined()
      guard supplied == expected else { throw TransferError.invalidPairing }
      let pair = candidate.pairing
      stage = "relink-records"
      let previousID = PhysicalDeviceIdentityStore.current()
      if previousID != pair.physicalDeviceID && candidate.relinkLocalRecords {
        _ = try dataStore.reassignPhysicalDeviceID(
          from: previousID,
          to: pair.physicalDeviceID, matchingModelCode: pair.model)
      }
      if pairings.isEmpty {
        UserDefaults.standard.set(pair.hostID.uuidString, forKey: "MacTransferLegacyHostID")
      }
      var updated = pairings.filter { $0.hostID != pair.hostID }
      updated.append(pair)
      let revoked = pendingRevocations.filter { $0.hostID != pair.hostID }
      try Self.saveStoredPairings(revoked, account: "revoked-hosts")
      stage = "save-credentials"
      try Self.savePairings(updated)
      pendingRevocations = revoked
      pairings = updated
      pairing = pair
      pendingAck = UserDefaults.standard.string(forKey: pendingAckKey)
      Self.appendDebugEvent("PC pairing: confirmed; credentials saved")
      PhysicalDeviceIdentityStore.replace(with: pair.physicalDeviceID)
      status = MacTransferStatus.text("mt_s_01")
      stop()
      start()
    } catch {
      Self.appendDebugEvent(
        "PC pairing: confirm failed; stage=\(stage); \(PairingTransport.errorSummary(error))")
      throw error
    }
  }

  func settingsErrorMessage(_ error: Error, phase: String) -> String {
    let kind: PCConnectionFailure.Kind
    if phase == "manual-address", case TransferError.invalidPairing = error {
      kind = .invalidAddress
    } else {
      kind = .settingsStorage
    }
    let failure = PCConnectionFailure(kind, phase: phase, error: error)
    Self.appendDebugEvent("PC settings failure: " + failure.diagnosticDescription)
    return L10n.text(failure.messageKey, table: "MacTransfer")
  }

  func pairingErrorMessage(_ error: Error) -> String {
    let failure: PCConnectionFailure
    if let typed = error as? PCConnectionFailure {
      failure = typed
    } else if let transfer = error as? TransferError {
      let kind: PCConnectionFailure.Kind
      switch transfer {
      case .invalidPairing: kind = .pairingRejected
      case .invalidPairingCode: kind = .pinFormat
      case .wrongDevice: kind = .wrongDevice
      case .invalidPayload: kind = .unverifiedPeer
      case .keychain: kind = .storage
      case .identityConflict: kind = .wrongDevice
      }
      failure = .init(kind, phase: "pairing-validation", error: error)
    } else {
      failure = .classify(error, phase: "pairing")
    }
    Self.appendDebugEvent("PC pairing failure: " + failure.diagnosticDescription)
    return L10n.text(failure.messageKey, table: "MacTransfer")
  }

  nonisolated private static func validPairingReply(
    _ data: Data, type: String, session: UUID, proof: String
  ) -> Bool {
    guard let value = try? JSONSerialization.jsonObject(with: data) as? [String: String] else {
      return false
    }
    return value["type"] == type && value["sessionID"] == session.uuidString
      && value["proof"] == proof
  }

  nonisolated private static func recordPairingTransport(_ event: String) {
    Task { @MainActor in Self.appendDebugEvent(event) }
  }

  private static func isPrivateLANAddress(_ address: String) -> Bool {
    let parts = address.split(separator: ".").compactMap { Int($0) }
    guard parts.count == 4 else { return false }
    return parts[0] == 10 || (parts[0] == 172 && (16...31).contains(parts[1]))
      || (parts[0] == 192 && parts[1] == 168)
  }

  func start() {
    guard #available(iOS 27, *) else { return }
    guard AppSettings.shared.pcAutomaticCollectionEnabled || manualReceive else { return }
    guard !ProcessInfo.processInfo.isiOSAppOnMac else { return }
    startRevocationTimer()
    Task { await retryPendingRevocations() }
    guard pairing != nil else { return }
    guard !isRunning else { return }
    isRunning = true
    cloudUnsupportedHosts.removeAll()
    CloudLogSharingState.shared.refresh()
    cloudPolicyTask = Task { [weak self] in
      while !Task.isCancelled {
        await self?.refreshCloudPolicies()
        do { try await Task.sleep(for: .seconds(300)) } catch { return }
      }
    }
    // Importing an already confirmed file is local work. The daily network
    // pause must not prevent a failed import from being retried after an update.
    for savedPairing in pairings { requeueConfirmedFiles(for: savedPairing) }
    Self.appendDebugEvent("Automatic receive started: app active; waiting for network path")
    retryDelay = 5
    hasNetworkPath = false
    connectionPhase = .checkingNetwork
    let monitor = NWPathMonitor()
    pathMonitor = monitor
    monitor.pathUpdateHandler = { [weak self, weak monitor] path in
      guard let monitor else { return }
      let signature =
        "\(path.status)|\(path.usesInterfaceType(.wifi))|\(path.usesInterfaceType(.cellular))|\(path.usesInterfaceType(.wiredEthernet))|\(path.availableInterfaces.map(\.name).sorted())"
      Task { @MainActor [weak self] in
        guard let self, self.pathMonitor === monitor, self.isRunning else { return }
        let previous = self.pathSignature
        self.pathSignature = signature
        self.hasNetworkPath = true
        self.networkIsAvailable = path.status == .satisfied
        self.networkUsesWiFiOrEthernet =
          path.usesInterfaceType(.wifi) || path.usesInterfaceType(.wiredEthernet)
        guard self.networkPermitsTransfer else {
          self.pauseForNetwork()
          return
        }
        guard previous != signature else { return }
        Self.appendDebugEvent(
          "Network path changed: Wi-Fi \(self.networkUsesWiFiOrEthernet), cellular \(path.usesInterfaceType(.cellular)); automatic reconnect triggered"
        )
        self.retryDelay = 5
        self.beginDiscovery()
        Task { await self.refreshCloudPolicies() }
      }
    }
    monitor.start(queue: queue)
  }

  func receiveNow() {
    guard #available(iOS 27, *) else { return }
    guard !ProcessInfo.processInfo.isiOSAppOnMac else { return }
    guard pairing != nil, !isReceiving else { return }
    manualReceive = true
    debugSyncBurst = 0
    debugManifestSnapshot = nil
    debugManifestCapturedAt = nil
    Self.appendDebugEvent("Manual receive triggered; automatic daily hold bypassed")
    status = MacTransferStatus.text("mt_s_20")
    retryDelay = 5
    if isRunning, hasNetworkPath {
      beginDiscovery()
    } else if !isRunning {
      start()
    }
  }

  private func beginDiscovery() {
    guard isRunning, let pairing else { return }
    guard networkPermitsTransfer else {
      pauseForNetwork()
      return
    }
    if !manualReceive {
      if let wait = automaticWait() {
        let reason =
          Date() < DailyLogCollectionPolicy.generationTime(on: Date())
          ? "waiting for the daily collection window"
          : "all required logs received and computers acknowledged"
        let key = "\(DailyLogCollectionPolicy.dayKey())|\(reason)"
        if lastAutomaticHold != key {
          Self.appendDebugEvent(
            "Automatic receive stopped: \(reason); resumes \(Self.localTime(DailyLogCollectionPolicy.nextCollectionWindow()))"
          )
          lastAutomaticHold = key
        }
        browser?.cancel()
        browser = nil
        connection?.cancel()
        connection = nil
        isReceiving = false
        clearAutoRepairProgress()
        scheduleReconnect(after: wait, interruptActive: true)
        return
      }
      if dailyComplete(dailyReceipt),
        dailyReceipt.pausedHosts.contains(pairing.hostID.uuidString),
        !shouldBypassDailyHoldForArchiveRepair(for: pairing)
      {
        let key = "\(DailyLogCollectionPolicy.dayKey())|\(pairing.hostID.uuidString)"
        if skippedHostKeys.insert(key).inserted {
          Self.appendDebugEvent(
            "Automatic receive skipped for computer \(pairing.hostID.uuidString): daily pause acknowledged"
          )
        }
        advancePairing()
        return
      }
    }
    if !manualReceive, lastAutomaticHold != nil {
      Self.appendDebugEvent("Automatic receive resumed: daily hold ended or requirements changed")
      lastAutomaticHold = nil
    }
    reconnectTask?.cancel()
    reconnectTask = nil
    browser?.browseResultsChangedHandler = nil
    browser?.stateUpdateHandler = nil
    browser?.cancel()
    browser = nil
    connection?.stateUpdateHandler = nil
    connection?.pathUpdateHandler = nil
    connection?.cancel()
    connection = nil
    activeRequestNonce = nil
    activePauseUntil = nil
    activeResume = false
    activeReceiveBuffer = nil
    endpoint = nil
    directRoutes = []
    routeIndex = 0
    isReceiving = false
    clearAutoRepairProgress()
    connectionPhase = .searching
    requeueConfirmedFiles(for: pairing)
    if let address = pairing.manualHostAddress,
      let ipv4 = IPv4Address(address),
      let port = NWEndpoint.Port(
        rawValue: pairing.lanPort ?? (pairing.platform == "windows" ? 54556 : 54555))
    {
      directRoutes.append(.hostPort(host: .ipv4(ipv4), port: port))
    }
    if let lanPort = pairing.lanPort,
      let endpointPort = NWEndpoint.Port(rawValue: lanPort)
    {
      directRoutes += (pairing.lanAddresses ?? []).compactMap { address in
        guard let ipv4 = IPv4Address(address), Self.isPrivateLANAddress(address) else {
          return nil
        }
        return .hostPort(host: .ipv4(ipv4), port: endpointPort)
      }
    }
    if let route = Self.tailnetRoute(
      address: pairing.tailnetAddress,
      port: pairing.tailnetPort)
    {
      directRoutes.append(route)
    }
    routeIndex = 0
    let browser = NWBrowser(
      for: .bonjourWithTXTRecord(type: "_mochilog._tcp", domain: nil), using: .tcp)
    self.browser = browser
    browser.browseResultsChangedHandler = { [weak self, weak browser] results, _ in
      guard let self, let browser else { return }
      let result = results.first(where: { result in
        if case .service(let name, _, _, _) = result.endpoint {
          return name == pairing.hostID.uuidString
        }
        return false
      })
      Task { @MainActor in
        guard self.isRunning, self.browser === browser else { return }
        Self.appendDebugEvent(
          "Bonjour: \(results.count) service(s), paired Mac \(result == nil ? "not found" : "found")"
        )
        guard let result else { return }
        Self.appendDebugEvent(
          "Bonjour interfaces: \(result.interfaces.map(\.name).joined(separator: ", "))")
        self.endpoint = result.endpoint
        self.connectionPhase = .connecting
        if case .bonjour(let record) = result.metadata,
          var updated = self.pairing
        {
          var changed = false
          if let port = record["port"].flatMap(UInt16.init), port > 0,
            updated.lanPort != port
          {
            updated.lanPort = port
            changed = true
          }
          if let tailnet = record["tailnet"],
            let port = (record["tailnetPort"] ?? record["port"]).flatMap(UInt16.init),
            Self.tailnetRoute(address: tailnet, port: port) != nil,
            updated.tailnetAddress != tailnet || updated.tailnetPort != port
          {
            updated.tailnetAddress = tailnet
            updated.tailnetPort = port
            changed = true
          }
          if changed {
            var all = self.pairings
            if let index = all.firstIndex(where: { $0.hostID == updated.hostID }) {
              all[index] = updated
              if (try? Self.savePairings(all)) != nil {
                self.pairings = all
                self.pairing = updated
                Self.appendDebugEvent("Bonjour: saved updated computer transfer port")
              }
            }
          }
        }
        var newRoutes = Self.routes(from: result.metadata)
        if let address = self.pairing?.manualHostAddress,
          let ipv4 = IPv4Address(address),
          let port = NWEndpoint.Port(
            rawValue: self.pairing?.lanPort ?? (self.pairing?.platform == "windows" ? 54556 : 54555)
          )
        {
          newRoutes.insert(.hostPort(host: .ipv4(ipv4), port: port), at: 0)
        }
        let attemptActive = self.connection != nil
        let reconciled = PCTransferRecoveryPolicy.routes(
          current: self.directRoutes, discovered: newRoutes, attemptActive: attemptActive)
        if reconciled != self.directRoutes {
          self.directRoutes = reconciled
          if !attemptActive { self.routeIndex = 0 }
          Self.appendDebugEvent(
            "Bonjour: \(reconciled.count) direct route(s); activeAttemptPreserved=\(attemptActive)")
        }
        if !attemptActive { self.pull() }
      }
    }
    browser.stateUpdateHandler = { [weak self, weak browser] state in
      guard let browser else { return }
      Task { @MainActor [weak self] in
        guard let self, self.isRunning, self.browser === browser else { return }
        switch state {
        case .ready:
          Self.appendDebugEvent("Bonjour: ready")
        case .waiting(let error):
          NetworkAccessDiagnostics.shared.record(
            component: "pc-discovery", state: "waiting",
            denied: NetworkAccessDiagnostics.isLocalNetworkPolicyDenial(error), error: error)
          Self.appendDebugEvent("Bonjour: waiting (\(error.localizedDescription))")
        case .failed(let error):
          NetworkAccessDiagnostics.shared.record(
            component: "pc-discovery", state: "failed",
            denied: NetworkAccessDiagnostics.isLocalNetworkPolicyDenial(error), error: error)
          if self.connection != nil {
            Self.appendDebugEvent(
              "Bonjour: discovery failed while a direct transfer is active; connection retained")
            return
          }
          self.connectionPhase = .retrying
          self.clearAutoRepairProgress()
          let failure = PCConnectionFailure.classify(error, phase: "discovery")
          Self.appendDebugEvent("Bonjour failure: " + failure.diagnosticDescription)
          self.status = L10n.text(failure.messageKey, table: "MacTransfer")
          self.scheduleRetry()
        default: break
        }
      }
    }
    browser.start(queue: queue)
    DispatchQueue.main.asyncAfter(deadline: .now() + PCTransferRecoveryPolicy.discoveryTimeout) {
      [weak self, weak browser] in
      guard let self, let browser, self.isRunning, self.browser === browser,
        self.connection == nil, self.endpoint == nil, self.directRoutes.isEmpty
      else { return }
      let failure = PCConnectionFailure.timeout(phase: "discovery", bytes: 0, denied: false)
      Self.appendDebugEvent(
        "Discovery ended without a route; computer=\(pairing.hostID.uuidString), pairedComputers=\(self.pairings.count); "
          + failure.diagnosticDescription)
      self.connectionPhase = .retrying
      self.clearAutoRepairProgress()
      self.status = L10n.text(failure.messageKey, table: "MacTransfer")
      self.scheduleRetry()
    }
    if !directRoutes.isEmpty {
      DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
        guard let self, self.isRunning, self.browser === browser,
          self.endpoint == nil
        else { return }
        self.pull()
      }
    }
  }

  private func scheduleReconnect(after seconds: UInt64, interruptActive: Bool = false) {
    guard isRunning else { return }
    guard AppSettings.shared.pcAutomaticCollectionEnabled || manualReceive else {
      stop()
      return
    }
    reconnectTask?.cancel()
    if seconds > 300 {
      Self.appendDebugEvent(
        "Automatic reconnect scheduled for \(Self.localTime(Date().addingTimeInterval(TimeInterval(seconds))))"
      )
    }
    reconnectTask = Task { [weak self] in
      do { try await Task.sleep(nanoseconds: seconds * 1_000_000_000) } catch { return }
      guard let self, self.isRunning else { return }
      // A discovery failure must not interrupt a transfer already using a
      // saved direct route. Only an actual path change invalidates that route.
      guard interruptActive || self.connection == nil else { return }
      Self.appendDebugEvent("Connection: automatic reconnect")
      self.beginDiscovery()
    }
  }

  private func scheduleRetry() {
    if pairings.count > 1 {
      reconnectTask?.cancel()
      let delay = retryDelay
      reconnectTask = Task { [weak self] in
        do { try await Task.sleep(nanoseconds: delay * 1_000_000_000) } catch { return }
        guard let self, self.isRunning, self.connection == nil else { return }
        self.advancePairing()
      }
    } else {
      scheduleReconnect(after: retryDelay)
    }
    retryDelay = min(retryDelay * 2, 60)
  }

  func stop() {
    manualReceive = false
    responseDeadline?.cancel()
    responseDeadline = nil
    isRunning = false
    cloudPolicyTask?.cancel()
    cloudPolicyTask = nil
    revocationTimer?.invalidate()
    revocationTimer = nil
    reconnectTask?.cancel()
    reconnectTask = nil
    pathMonitor?.pathUpdateHandler = nil
    pathMonitor?.cancel()
    pathMonitor = nil
    pathSignature = nil
    hasNetworkPath = false
    Self.appendDebugEvent("Connection: stopped")
    browser?.browseResultsChangedHandler = nil
    browser?.stateUpdateHandler = nil
    browser?.cancel()
    browser = nil
    connection?.stateUpdateHandler = nil
    connection?.pathUpdateHandler = nil
    connection?.cancel()
    connection = nil
    activeRequestNonce = nil
    usingLegacyTransfer = false
    activeReceiveBuffer = nil
    endpoint = nil
    directRoutes = []
    routeIndex = 0
    isReceiving = false
    clearAutoRepairProgress()
    connectionPhase = pairing == nil ? .needsPairing : .checkingNetwork
  }

  func stopForBackground() {
    Self.appendDebugEvent(
      "Automatic receive stopped: app entered background; collection state rechecked when active")
    let shouldSendPresence = automaticWait() == nil
    let pairing = pairing
    let route =
      routeIndex < directRoutes.count
      ? directRoutes[routeIndex]
      : (endpoint
        ?? Self.tailnetRoute(
          address: pairing?.tailnetAddress, port: pairing?.tailnetPort))
    let mayUseCellular = allowsCellularTransfer
    let legacyTransfer = usingLegacyTransfer
    let wasRunning = isRunning
    stop()
    guard shouldSendPresence, wasRunning, let pairing, let route else { return }
    let nonce = UUID()
    let presence = "background"
    let message =
      "v2|background|\(pairing.hostID.uuidString)|\(pairing.physicalDeviceID.uuidString)|\(nonce.uuidString)"
    let request: [String: String] = [
      "hostID": pairing.hostID.uuidString,
      "physicalDeviceID": pairing.physicalDeviceID.uuidString,
      "nonce": nonce.uuidString,
      "ack": "",
      "mac": Self.authenticationCode(message, secret: pairing.secret),
      "version": "2",
      "presence": presence,
    ]
    let payload =
      legacyTransfer
      ? try? JSONSerialization.data(withJSONObject: request)
      : Self.sealedRequest(request, pairing: pairing, nonce: nonce)
    guard let payload else { return }
    let parameters = NWParameters.tcp
    if !mayUseCellular { parameters.prohibitedInterfaceTypes = [.cellular] }
    let connection = NWConnection(to: route, using: parameters)
    let transferQueue = queue
    var finished = false
    var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    let finish = {
      guard !finished else { return }
      finished = true
      connection.stateUpdateHandler = nil
      connection.cancel()
      let task = backgroundTask
      DispatchQueue.main.async {
        if task != .invalid { UIApplication.shared.endBackgroundTask(task) }
      }
    }
    backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "MochiLog Mac presence") {
      transferQueue.async { finish() }
    }
    var framedPayload = payload
    framedPayload.append(10)
    connection.stateUpdateHandler = { [framedPayload] state in
      switch state {
      case .ready:
        connection.send(
          content: framedPayload,
          completion: .contentProcessed { error in
            if error != nil {
              finish()
              return
            }
            connection.receive(minimumIncompleteLength: 1, maximumLength: 1) { _, _, _, _ in
              finish()
            }
          })
      case .failed, .cancelled: finish()
      default: break
      }
    }
    connection.start(queue: transferQueue)
    transferQueue.asyncAfter(deadline: .now() + 5) { finish() }
  }

  private static func authenticationCode(_ message: String, secret: Data) -> String {
    HMAC<SHA256>.authenticationCode(
      for: Data(message.utf8),
      using: SymmetricKey(data: secret)
    )
    .map { String(format: "%02x", $0) }.joined()
  }

  private static func sealedRequest(
    _ request: [String: String],
    pairing: MacTransferPairing, nonce: UUID
  ) -> Data? {
    let issuedAt = Int64(Date().timeIntervalSince1970)
    let context = Data(
      "v3|request|\(pairing.hostID.uuidString)|\(pairing.physicalDeviceID.uuidString)|\(nonce.uuidString)|\(issuedAt)"
        .utf8)
    let requestWithHints = LocalPairingAddressPolicy.addingDiagnosticRouteHints(to: request)
    guard let plain = try? JSONSerialization.data(withJSONObject: requestWithHints),
      let combined = try? AES.GCM.seal(
        plain,
        using: SymmetricKey(data: pairing.secret), authenticating: context
      ).combined
    else { return nil }
    return try? JSONSerialization.data(
      withJSONObject: [
        "version": "3", "hostID": pairing.hostID.uuidString,
        "physicalDeviceID": pairing.physicalDeviceID.uuidString,
        "nonce": nonce.uuidString, "issuedAt": issuedAt,
        "box": combined.base64EncodedString(),
      ] as [String: Any])
  }

  private static func routes(from metadata: NWBrowser.Result.Metadata) -> [NWEndpoint] {
    guard case .bonjour(let record) = metadata,
      let portText = record["port"], let portValue = UInt16(portText),
      let port = NWEndpoint.Port(rawValue: portValue), portValue != 0
    else { return [] }
    var routes: [NWEndpoint] = Array(
      (record["ipv4"] ?? "")
        .split(separator: ",").prefix(4)
    ).compactMap { text in
      guard let address = IPv4Address(String(text)) else { return nil }
      return .hostPort(host: .ipv4(address), port: port)
    }
    let tailnetPort = (record["tailnetPort"] ?? record["port"]).flatMap(UInt16.init)
    if let tailnet = tailnetRoute(address: record["tailnet"], port: tailnetPort) {
      #if DEBUG
        if ProcessInfo.processInfo.environment["MOCHILOG_FORCE_TAILNET"] == "1" {
          return [tailnet]
        }
      #endif
      routes.append(tailnet)
    }
    return routes
  }

  private static func tailnetRoute(address: String?, port: UInt16?) -> NWEndpoint? {
    guard let address, let port, port != 0,
      let ipv4 = IPv4Address(address)
    else { return nil }
    let parts = address.split(separator: ".").compactMap { Int($0) }
    guard
      parts.count == 4, parts[0] == 100,
      (64...127).contains(parts[1]),
      let endpointPort = NWEndpoint.Port(rawValue: port)
    else { return nil }
    return .hostPort(host: .ipv4(ipv4), port: endpointPort)
  }

  private func routeFailed(_ failed: NWConnection, error: PCConnectionFailure) {
    guard connection === failed else { return }
    Self.appendDebugEvent("PC transfer failure: " + error.diagnosticDescription)
    responseDeadline?.cancel()
    responseDeadline = nil
    failed.stateUpdateHandler = nil
    failed.pathUpdateHandler = nil
    failed.cancel()
    connection = nil
    activeRequestNonce = nil
    activeReceiveBuffer = nil
    isReceiving = false
    if routeIndex < directRoutes.count && (routeIndex + 1 < directRoutes.count || endpoint != nil) {
      routeIndex += 1
      Self.appendDebugEvent("Connection: trying next route (\(routeIndex + 1))")
      pull()
    } else if tryLegacyFallback() {
      return
    } else {
      clearAutoRepairProgress()
      connectionPhase = .retrying
      status = L10n.text(error.messageKey, table: "MacTransfer")
      scheduleRetry()
    }
  }

  private func tryLegacyFallback() -> Bool {
    guard !usingLegacyTransfer, pairing?.requiresSecureTransfer != true else { return false }
    usingLegacyTransfer = true
    routeIndex = 0
    Self.appendDebugEvent("Connection: trying previous transfer protocol for an existing pairing")
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
      self?.pull()
    }
    return true
  }

  /// Small authenticated consent checks keep foreign sharing separate from daily log polling.
  /// A bounded v3 probe also bootstraps existing pairings whose daily cycle is paused.
  /// A valid old-PC response disables further probes for this foreground session.
  private func refreshCloudPolicies() async {
    guard isRunning, networkPermitsTransfer else { return }
    if cloudPolicyBusy {
      cloudPolicyDirty = true
      return
    }
    cloudPolicyBusy = true
    defer {
      cloudPolicyBusy = false
      if cloudPolicyDirty {
        cloudPolicyDirty = false
        Task { await self.refreshCloudPolicies() }
      }
    }
    let scope = AppSettings.shared.iCloudSyncEnabled ? CloudLogSharingState.shared.scope ?? "" : ""
    for host in pairings
    where CloudSharingCapability.shouldProbe(
      advertised: cloudCapableHosts.contains(host.hostID),
      secureRequired: host.requiresSecureTransfer,
      unsupported: cloudUnsupportedHosts.contains(host.hostID))
    {
      guard isRunning, !Task.isCancelled else { return }
      var routes: [NWEndpoint] = []
      func add(_ address: String?, _ port: UInt16?) {
        guard let address, let ip = IPv4Address(address), let port,
          let p = NWEndpoint.Port(rawValue: port), port != 0
        else { return }
        if !networkUsesWiFiOrEthernet && !LiveBatteryManager.isTailnet(address) { return }
        let route: NWEndpoint = .hostPort(host: .ipv4(ip), port: p)
        if !routes.contains(route) { routes.append(route) }
      }
      add(host.manualHostAddress, host.lanPort ?? (host.platform == "windows" ? 54556 : 54555))
      for ip in host.lanAddresses ?? [] { add(ip, host.lanPort) }
      add(host.tailnetAddress, host.tailnetPort)
      for route in routes.prefix(4) {
        do {
          let nonce = UUID()
          let request: [String: String] = [
            "version": "2", "hostID": host.hostID.uuidString,
            "physicalDeviceID": host.physicalDeviceID.uuidString, "nonce": nonce.uuidString,
            "ack": "",
            "mac": Self.authenticationCode(
              "v2|\(host.hostID.uuidString)|\(host.physicalDeviceID.uuidString)|\(nonce.uuidString)|",
              secret: host.secret),
            "cloudSharingVersion": "1", "cloudSharingScope": scope, "cloudSharingOnly": "1",
            "logSourceIdentityVersion": "1",
          ]
          guard let payload = Self.sealedRequest(request, pairing: host, nonce: nonce) else {
            break
          }
          let encrypted = try await LiveBatteryTransport.exchange(
            route, payload: payload + Data([10]), timeoutSeconds: 5)
          let context = Data(
            "v2|response|\(host.hostID.uuidString)|\(host.physicalDeviceID.uuidString)|\(nonce.uuidString)"
              .utf8)
          let plain = try AES.GCM.open(
            AES.GCM.SealedBox(combined: encrypted), using: SymmetricKey(data: host.secret),
            authenticating: context)
          guard plain.count >= 2, plain[0] == 0, plain[1] == 0,
            let report = (try? JSONSerialization.jsonObject(with: plain.dropFirst(2)))
              as? [String: String],
            report["type"] == "cloud-sharing-policy", report["cloudSharingVersion"] == "1"
          else {
            cloudUnsupportedHosts.insert(host.hostID)
            Self.appendDebugEvent(
              "Cloud sharing: computer does not advertise support; bootstrap deferred until next foreground session"
            )
            break
          }
          guard isRunning,
            scope
              == (AppSettings.shared.iCloudSyncEnabled
                ? CloudLogSharingState.shared.scope ?? "" : ""),
            pairings.contains(where: {
              $0.hostID == host.hostID && $0.physicalDeviceID == host.physicalDeviceID
            })
          else { return }
          if !scope.isEmpty, let json = report["sourceModels"], let data = json.data(using: .utf8),
            let models = try? JSONDecoder().decode([String: String].self, from: data)
          {
            guard LogSourceIdentityStore.remember(models: models, scope: scope) else {
              throw TransferError.invalidPayload
            }
            Self.appendDebugEvent(
              "Import identity policy: authenticatedModels=\(models.count), computer=\(host.hostID.uuidString); no log body requested"
            )
          }
          rememberCloudCapability(host.hostID)
          Self.appendDebugEvent(
            "Cloud sharing: permission=\(scope.isEmpty ? "off/unavailable" : "confirmed"), computer=\(host.hostID.uuidString), pending=\(report["pending"] ?? "false")"
          )
          if report["pending"] == "true", !isReceiving, connection == nil {
            // Foreign pending work may bypass this device's completed-day pause.
            manualReceive = true
            Self.appendDebugEvent(
              "Cloud sharing: pending work found; automatically selecting computer=\(host.hostID.uuidString)"
            )
            if pairing?.hostID != host.hostID { activatePairing(host) } else { beginDiscovery() }
          }
          break
        } catch {
          if let failure = error as? LiveBatteryTransport.Failure, case .unsupported = failure {
            cloudUnsupportedHosts.insert(host.hostID)
            Self.appendDebugEvent(
              "Cloud sharing: bounded bootstrap response unsupported; no log ACK sent")
            break
          }
          Self.appendDebugEvent("Cloud sharing: consent check deferred; computer unavailable")
        }
      }
    }
  }

  private func rememberCloudCapability(_ hostID: UUID) {
    guard cloudCapableHosts.insert(hostID).inserted,
      let index = pairings.firstIndex(where: { $0.hostID == hostID })
    else { return }
    var updated = pairings
    updated[index].cloudSharingVersion = "1"
    updated[index].requiresSecureTransfer = true
    if (try? Self.savePairings(updated)) != nil {
      pairings = updated
      if pairing?.hostID == hostID { pairing = updated[index] }
    }
    Self.appendDebugEvent(
      "Cloud sharing: computer capability confirmed independently of daily receive; computer=\(hostID.uuidString)"
    )
  }

  private var requestStartedUptime: TimeInterval = 0
  private var requestSentUptime: TimeInterval = 0
  private var firstByteUptime: TimeInterval = 0

  private func pull() {
    guard isRunning, let pairing, networkPermitsTransfer,
      endpoint != nil || routeIndex < directRoutes.count
    else {
      Self.appendDebugEvent("Connection: waiting for pairing or Mac endpoint")
      return
    }
    guard connection == nil else {
      Self.appendDebugEvent("Connection: previous attempt still active")
      return
    }
    Self.appendDebugEvent("Connection: starting")
    isReceiving = true
    connectionPhase = .connecting
    let nonce = UUID()
    requestStartedUptime = ProcessInfo.processInfo.systemUptime
    requestSentUptime = 0
    firstByteUptime = 0
    Self.appendDebugEvent(
      "Transfer trace: start request=\(nonce.uuidString), computer=\(pairing.hostID.uuidString), recipient=\(pairing.physicalDeviceID.uuidString), pairedComputers=\(pairings.count), permission=\(CloudLogSharingState.shared.scope == nil ? "off/unavailable" : "confirmed")"
    )
    let ack = pendingAck ?? ""
    let message =
      "v2|\(pairing.hostID.uuidString)|\(pairing.physicalDeviceID.uuidString)|\(nonce.uuidString)|\(ack)"
    let mac = Self.authenticationCode(message, secret: pairing.secret)
    let presence = "foreground"
    let presenceMAC = Self.authenticationCode(
      "presence|\(nonce.uuidString)|\(presence)",
      secret: pairing.secret)
    let diagnostics = supportDiagnosticsData()
    let diagnosticsContext = Data(
      "v2|diagnostics|\(pairing.hostID.uuidString)|\(pairing.physicalDeviceID.uuidString)|\(nonce.uuidString)"
        .utf8)
    guard
      let diagnosticsBox = try? AES.GCM.seal(
        diagnostics,
        using: SymmetricKey(data: pairing.secret), authenticating: diagnosticsContext
      ).combined
    else { return }
    var request: [String: String] = [
      "hostID": pairing.hostID.uuidString,
      "physicalDeviceID": pairing.physicalDeviceID.uuidString,
      "nonce": nonce.uuidString,
      "ack": ack,
      "mac": mac,
      "version": "2",
      "presence": presence,
      "presenceMAC": presenceMAC,
      "clientDiagnosticsBox": diagnosticsBox.base64EncodedString(),
    ]
    if !usingLegacyTransfer {
      request["cloudSharingVersion"] = "1"
      request["logSourceIdentityVersion"] = "1"
      // 旧版のPCが認識する値を維持し、2セル修復への対応は別のキーで通知する。
      request["reimportRepairVersion"] = "1"
      request["dualCellRepairVersion"] = "1"
      request["cloudSharingScope"] =
        AppSettings.shared.iCloudSyncEnabled ? CloudLogSharingState.shared.scope ?? "" : ""
    }
    request["offerVersion"] = "1"
    request["offerMAC"] = Self.authenticationCode(
      "file-offer|v1|\(pairing.hostID.uuidString)|\(pairing.physicalDeviceID.uuidString)|\(nonce.uuidString)",
      secret: pairing.secret)
    if let offer = activeFileOffer, offer.hostID == pairing.hostID {
      Self.appendDebugEvent(
        "Preflight: sending signed decision=\(offer.decision) for \(CloudSharedLogToken.debugLabel(offer.token)); SHA-256 \(offer.digest.prefix(12)); computer=\(pairing.hostID.uuidString)"
      )
      request["offerToken"] = offer.token
      request["offerDigest"] = offer.digest
      request["offerDecision"] = offer.decision
      request["offerDecisionMAC"] = Self.authenticationCode(
        "file-decision|v1|\(pairing.hostID.uuidString)|\(pairing.physicalDeviceID.uuidString)|\(nonce.uuidString)|\(offer.token)|\(offer.digest)|\(offer.decision)",
        secret: pairing.secret)
    }
    let receipt = dailyReceipt
    let pauseUntil: String? =
      !manualReceive && pendingAck == nil && !debugArchiveNeedsSync()
        && !shouldBypassDailyHoldForArchiveRepair(for: pairing)
        && dailyComplete(receipt)
        && receipt.terminalHosts.contains(pairing.hostID.uuidString)
        && !receipt.pausedHosts.contains(pairing.hostID.uuidString)
      ? String(Int(DailyLogCollectionPolicy.nextCollectionWindow().timeIntervalSince1970)) : nil
    if let pauseUntil {
      Self.appendDebugEvent(
        "Requesting daily pause from computer \(pairing.hostID.uuidString) until \(Self.localTime(Date(timeIntervalSince1970: TimeInterval(pauseUntil) ?? 0)))"
      )
      request["dailyPauseUntil"] = pauseUntil
      request["dailyPauseMAC"] = Self.authenticationCode(
        "daily-pause|v1|\(pairing.hostID.uuidString)|\(pairing.physicalDeviceID.uuidString)|\(nonce.uuidString)|\(pauseUntil)",
        secret: pairing.secret)
    }
    let resume = !dailyComplete(receipt) && receipt.pausedHosts.contains(pairing.hostID.uuidString)
    if resume {
      Self.appendDebugEvent(
        "Requesting daily collection resume from computer \(pairing.hostID.uuidString): required logs changed"
      )
      request["dailyResumeMAC"] = Self.authenticationCode(
        "daily-resume|v1|\(pairing.hostID.uuidString)|\(pairing.physicalDeviceID.uuidString)|\(nonce.uuidString)",
        secret: pairing.secret)
    }
    let payload =
      usingLegacyTransfer
      ? try? JSONSerialization.data(withJSONObject: request)
      : Self.sealedRequest(request, pairing: pairing, nonce: nonce)
    guard let payload else { return }
    guard
      let route = routeIndex < directRoutes.count
        ? directRoutes[routeIndex] : endpoint
    else { return }
    let parameters = NWParameters.tcp
    if !allowsCellularTransfer {
      parameters.prohibitedInterfaceTypes = [.cellular]
    }
    let connection = NWConnection(to: route, using: parameters)
    self.connection = connection
    transferNetworkDenied = false
    startResponseDeadline(on: connection)
    activeRequestNonce = nonce
    activePauseUntil = pauseUntil
    activeResume = resume
    activeReceiveBuffer = nil
    connection.pathUpdateHandler = { [weak self, weak connection] path in
      NetworkAccessDiagnostics.shared.recordPath(path, component: "pc-transfer")
      Task { @MainActor [weak self, weak connection] in
        if let self, let connection, self.connection === connection {
          self.transferNetworkDenied = path.unsatisfiedReason == .localNetworkDenied
        }
        Self.appendDebugEvent(
          "Path: \(path.status), Wi-Fi \(path.usesInterfaceType(.wifi)), reason \(String(describing: path.unsatisfiedReason))"
        )
        guard let self, let connection, self.connection === connection,
          !self.allowsCellularTransfer,
          !path.usesInterfaceType(.wifi), !path.usesInterfaceType(.wiredEthernet)
        else { return }
        self.pauseForNetwork()
      }
    }
    connection.stateUpdateHandler = { [weak self, weak connection] state in
      guard let self, let connection else { return }
      switch state {
      case .preparing:
        Task { @MainActor in Self.appendDebugEvent("Connection: preparing") }
      case .ready:
        Task { @MainActor [self, connection] in
          guard self.isRunning, self.connection === connection else { return }
          self.responseDeadline?.progress()
          Self.appendDebugEvent("Connection: ready")
          var framedPayload = payload
          framedPayload.append(10)
          connection.send(
            content: framedPayload,
            completion: .contentProcessed { [weak self, weak connection] error in
              Task { @MainActor [weak self, weak connection] in
                guard let self, let connection, self.isRunning, self.connection === connection
                else { return }
                if let error {
                  self.routeFailed(
                    connection,
                    error: PCConnectionFailure.classify(
                      error, phase: "sending", denied: self.transferNetworkDenied))
                } else {
                  self.responseDeadline?.progress()
                  self.requestSentUptime = ProcessInfo.processInfo.systemUptime
                  Self.appendDebugEvent(
                    "Connection: request sent; request=\(nonce.uuidString), connectMs=\(Int((self.requestSentUptime - self.requestStartedUptime) * 1000))"
                  )
                  self.receive(on: connection)
                }
              }
            })
        }
      case .waiting(let error):
        Task { @MainActor in
          Self.appendDebugEvent("Connection: waiting (\(error.localizedDescription))")
        }
      case .failed(let error):
        Task { @MainActor in
          Self.appendDebugEvent("Connection: failed (\(error.localizedDescription))")
          self.routeFailed(
            connection,
            error: PCConnectionFailure.classify(
              error,
              phase: self.requestSentUptime == 0
                ? "connecting" : (self.firstByteUptime == 0 ? "waiting-first-byte" : "receiving"),
              denied: self.transferNetworkDenied, receivedBytes: self.currentReceivedBytes))
        }
      case .cancelled:
        Task { @MainActor in Self.appendDebugEvent("Connection: cancelled") }
      default: break
      }
    }
    connection.start(queue: queue)
    let timeout: TimeInterval = routeIndex < directRoutes.count ? 6 : 20
    DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self, weak connection] in
      guard let self, let connection, self.connection === connection else { return }
      switch connection.state {
      case .ready, .failed, .cancelled: return
      default: break
      }
      Self.appendDebugEvent(
        "Transfer timeout: phase=connecting, deadlineSeconds=\(timeout), route=\(self.routeIndex + 1), code=-1001"
      )
      self.routeFailed(
        connection,
        error: PCConnectionFailure.timeout(
          phase: "connecting", bytes: 0, denied: self.transferNetworkDenied))
    }
  }

  private func startResponseDeadline(on connection: NWConnection) {
    responseDeadline?.cancel()
    responseDeadline = ProgressDeadline(
      interval: 25, queue: deadlineQueue
    ) { [weak self, weak connection] in
      Task { @MainActor [weak self, weak connection] in
        guard let self, let connection, self.isRunning, self.connection === connection else {
          return
        }
        let receivedBytes = self.currentReceivedBytes
        let phase =
          self.requestSentUptime == 0
          ? "sending" : (self.firstByteUptime == 0 ? "waiting-first-byte" : "receiving")
        Self.appendDebugEvent(
          "Transfer timeout: phase=\(phase), idleSeconds=25, receivedBytes=\(receivedBytes), request=\(self.activeRequestNonce?.uuidString ?? "none")"
        )
        self.routeFailed(
          connection,
          error: PCConnectionFailure.timeout(
            phase: phase == "receiving" ? "receiving" : "waiting-first-byte",
            bytes: receivedBytes, denied: self.transferNetworkDenied))
      }
    }
  }

  private func receive(on connection: NWConnection) {
    let buffer = ReceiveBuffer()
    activeReceiveBuffer = buffer
    receiveLoop(on: connection, buffer: buffer, deadline: responseDeadline)
  }

  /// コールバックキュー上でチャンクを蓄積し、初回バイトと完了・エラー時のみ MainActor へ通知する
  private nonisolated func receiveLoop(
    on connection: NWConnection, buffer: ReceiveBuffer, deadline: ProgressDeadline?
  ) {
    connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) {
      [weak self] data, _, complete, error in
      guard let self else { return }
      if let data, !data.isEmpty {
        deadline?.progress()
        if !buffer.firstByteNotified {
          buffer.firstByteNotified = true
          let firstByteTime = ProcessInfo.processInfo.systemUptime
          Task { @MainActor in
            guard self.isRunning, self.connection === connection else { return }
            if self.firstByteUptime == 0 {
              self.firstByteUptime = firstByteTime
              Self.appendDebugEvent(
                "Transfer trace: first byte request=\(self.activeRequestNonce?.uuidString ?? "none"), waitMs=\(Int((firstByteTime - self.requestSentUptime) * 1000))"
              )
            }
            if self.connectionPhase != .receiving {
              self.connectionPhase = .receiving
            }
          }
        }
        buffer.append(data)
      }
      let frameComplete: Bool
      do {
        frameComplete = try PCTransferRecoveryPolicy.frameIsComplete(buffer.data)
      } catch {
        let receivedBytes = buffer.byteCount
        Task { @MainActor in
          guard self.isRunning, self.connection === connection else { return }
          self.routeFailed(
            connection,
            error: .init(
              .invalidData, phase: "response-framing", error: error,
              receivedBytes: receivedBytes))
        }
        return
      }
      if frameComplete {
        let bytes = buffer.takeData()
        Task { @MainActor in
          guard self.isRunning, self.connection === connection else { return }
          // TCP EOF が遅延・欠落しても、認証可能な完全フレームが揃っていれば処理を進める
          Self.appendDebugEvent(
            "Transfer: complete frame received; bytes=\(bytes.count), peerClosed=\(complete); authenticating"
          )
          self.finish(bytes, connection: connection)
        }
      } else if let error {
        let receivedBytes = buffer.byteCount
        Task { @MainActor in
          guard self.isRunning, self.connection === connection else { return }
          self.routeFailed(
            connection,
            error: PCConnectionFailure.classify(
              error, phase: "receiving", denied: self.transferNetworkDenied,
              receivedBytes: receivedBytes))
        }
      } else if complete {
        let bytes = buffer.takeData()
        Task { @MainActor in
          guard self.isRunning, self.connection === connection else { return }
          self.finish(bytes, connection: connection)
        }
      } else {
        self.receiveLoop(on: connection, buffer: buffer, deadline: deadline)
      }
    }
  }

  private func finish(_ bytes: Data, connection: NWConnection) {
    responseDeadline?.cancel()
    responseDeadline = nil
    activeReceiveBuffer = nil
    defer {
      connection.stateUpdateHandler = nil
      connection.pathUpdateHandler = nil
      connection.cancel()
      self.connection = nil
      activeRequestNonce = nil
      activePauseUntil = nil
      activeResume = false
    }
    guard let pairing, let requestNonce = activeRequestNonce, bytes.count >= 4 else {
      if tryLegacyFallback() { return }
      status = MacTransferStatus.text("mt_s_06")
      isReceiving = false
      clearAutoRepairProgress()
      connectionPhase = .retrying
      scheduleRetry()
      return
    }
    let length = bytes.prefix(4).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
    guard length == bytes.count - 4 else {
      if tryLegacyFallback() { return }
      Self.appendDebugEvent("Transfer: frame length \(length), received \(bytes.count - 4)")
      status = MacTransferStatus.text("mt_s_07")
      isReceiving = false
      clearAutoRepairProgress()
      connectionPhase = .retrying
      scheduleRetry()
      return
    }
    do {
      let box = try AES.GCM.SealedBox(combined: bytes.dropFirst(4))
      let responseContext = Data(
        "v2|response|\(pairing.hostID.uuidString)|\(pairing.physicalDeviceID.uuidString)|\(requestNonce.uuidString)"
          .utf8)
      let plain = try AES.GCM.open(
        box, using: SymmetricKey(data: pairing.secret),
        authenticating: responseContext)
      if usingLegacyTransfer {
        legacyTransferConfirmed = true
      } else {
        legacyTransferConfirmed = false
      }
      if !usingLegacyTransfer, pairing.requiresSecureTransfer != true,
        let index = pairings.firstIndex(where: { $0.hostID == pairing.hostID })
      {
        var updated = pairings
        updated[index].requiresSecureTransfer = true
        do {
          try Self.savePairings(updated)
          pairings = updated
          self.pairing = updated[index]
          Self.appendDebugEvent("Connection: secure transfer protocol pinned for computer")
        } catch {
          Self.appendDebugEvent("Connection: secure protocol pin could not be saved")
        }
      }
      guard plain.count >= 2 else { throw TransferError.invalidPayload }
      let nameLength = Int(plain[0]) * 256 + Int(plain[1])
      guard nameLength <= 1024, plain.count >= 2 + nameLength,
        let name = String(data: plain.subdata(in: 2..<(2 + nameLength)), encoding: .utf8)
      else { throw TransferError.invalidPayload }
      lastAuthenticatedContactAt = Date()
      if name.isEmpty {
        // The Mac has processed the final file acknowledgement and returned
        // an authenticated terminal reply. Only now may imports begin.
        let report = plain.dropFirst(2)
        // 同一レスポンスに対して JSON パースを1回だけ実行して使い回す
        let parsedReport = report.isEmpty ? nil : (try? JSONSerialization.jsonObject(with: report))
        let reportDictionary = parsedReport as? [String: Any]
        let reportStringMap = parsedReport as? [String: String]
        if !usingLegacyTransfer,
          let json = reportDictionary,
          json["cloudSharingVersion"] as? String == "1",
          !cloudCapableHosts.contains(pairing.hostID)
        {
          rememberCloudCapability(pairing.hostID)
          Task { await self.refreshCloudPolicies() }
        }
        if let offer = reportStringMap,
          offer["type"] == "file-offer", let token = offer["token"],
          let digest = offer["sha256"], digest.count == 64,
          digest.allSatisfy({ $0.isHexDigit }),
          token.count <= 1024,
          token.hasPrefix("Host::") || token.hasPrefix("Watch::") || token.hasPrefix("Analytics-")
            || CloudSharedLogToken.parse(token) != nil
        {
          if let previous = activeFileOffer, previous.hostID == pairing.hostID {
            Self.appendDebugEvent(
              "Preflight: computer replied with another offer after decision=\(previous.decision) for \(CloudSharedLogToken.debugLabel(previous.token))"
            )
          }
          let shared = CloudSharedLogToken.parse(token)
          if let shared {
            guard AppSettings.shared.iCloudSyncEnabled,
              CloudLogSharingState.shared.scope == shared.scope
            else { throw TransferError.invalidPayload }
          }
          if let shared, shared.base.hasPrefix("Host::"), !usingLegacyTransfer,
            let model = offer["sourceModel"]
          {
            guard
              LogSourceIdentityStore.remember(
                origin: shared.origin, model: model, scope: shared.scope)
            else { throw TransferError.invalidPayload }
            Self.appendDebugEvent(
              "Import identity: authenticated source=\(shared.origin.uuidString), model=\(model), computer=\(pairing.hostID.uuidString)"
            )
          }
          let forced = offer["force"] == "true"
          let queueRemaining = offer["queueRemaining"].flatMap(Int.init).flatMap { $0 > 0 ? $0 : nil }
          let repairModeFromServer = offer["repairMode"] == "true"
          // 旧 v1.0.6 PC とも互換動作するよう、修復未完了ホストからの forced オファーも自動修復として検知する
          let isRepairOffer =
            repairModeFromServer
            || (forced && !repairV1CompletedHosts.contains(pairing.hostID.uuidString))
          let shouldTrackProgress =
            isRepairOffer
            || activeRepairHostID == pairing.hostID
            || (forced && (queueRemaining ?? 0) >= 2)
          if shouldTrackProgress {
            if activeRepairHostID != pairing.hostID {
              activeRepairHostID = pairing.hostID
              activeRepairReceivedCount = Self.storedFileIDs(for: unconfirmedKey, pairing: pairing)
                .count
              activeRepairTotalCount = nil
            }
            if let queueRemaining {
              let inferredTotal = activeRepairReceivedCount + queueRemaining
              activeRepairTotalCount = max(activeRepairTotalCount ?? 0, inferredTotal)
            }
            let isAutomaticRepair =
              isRepairOffer || (autoRepairProgress?.isAutomaticRepair ?? false)
            if isAutomaticRepair {
              UserDefaults.standard.set(true, forKey: pendingAutoRepairKey)
            }
            autoRepairProgress = AutoRepairTransferProgress(
              completed: activeRepairReceivedCount,
              total: activeRepairTotalCount,
              isAutomaticRepair: isAutomaticRepair
            )
            AutoRepairIdleTimerGuard.setTransferActive(true)
          }
          let existingSource =
            forced
            ? nil
            : receivedDigestSource(
              digest,
              physicalDeviceID: shared?.origin ?? pairing.physicalDeviceID,
              recordOrigin: CloudSharedLogToken.measurementOrigin(
                base: shared?.base ?? token,
                origin: shared?.origin ?? pairing.physicalDeviceID))
          let alreadyReceived = !forced && existingSource != nil
          let decision = alreadyReceived ? "have" : "send"
          activeFileOffer = (pairing.hostID, token, digest, decision)
          Self.appendDebugEvent(
            "Preflight: offer \(CloudSharedLogToken.debugLabel(token)); SHA-256 \(digest.prefix(12)); local=\(forced ? "not checked (manual resend)" : existingSource ?? "absent"); forced=\(forced); decision=\(decision)"
          )
          DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            guard let self, self.isRunning,
              self.pairing?.hostID == pairing.hostID
            else { return }
            self.pull()
          }
          return
        }
        if let control = reportStringMap,
          control["type"] == "file-offer"
        {
          Self.appendDebugEvent(
            "Preflight: rejected malformed file offer from computer \(pairing.hostID.uuidString)")
          throw TransferError.invalidPayload
        }
        if let previous = activeFileOffer, previous.hostID == pairing.hostID {
          Self.appendDebugEvent(
            "Preflight: computer completed decision=\(previous.decision) for \(CloudSharedLogToken.debugLabel(previous.token)); no file body returned"
          )
        }
        activeFileOffer = nil
        if let control = reportStringMap,
          control["type"] == "unpair"
        {
          do { try unpair(pairing.hostID) } catch {
            Self.appendDebugEvent(
              "Pairing removal could not be saved: \(error.localizedDescription)")
          }
          isReceiving = false
          clearAutoRepairProgress()
          return
        }
        if let control = reportStringMap,
          control["type"] == "daily-pause-ack",
          control["until"] == activePauseUntil
        {
          var receipt = dailyReceipt
          receipt.pausedHosts.insert(pairing.hostID.uuidString)
          dailyReceipt = receipt
          manualReceive = false
          isReceiving = false
          clearAutoRepairProgress()
          connectionPhase = .available
          Self.appendDebugEvent(
            "Automatic collection paused by computer \(pairing.hostID.uuidString) until \(Self.localTime(Date(timeIntervalSince1970: TimeInterval(control["until"] ?? "") ?? 0))); receipt confirmed"
          )
          if !AppSettings.shared.pcAutomaticCollectionEnabled {
            stop()
            return
          }
          if let wait = automaticWait() { scheduleReconnect(after: wait) } else { advancePairing() }
          return
        }
        if let control = reportStringMap,
          control["type"] == "daily-resume-ack", activeResume
        {
          var receipt = dailyReceipt
          receipt.pausedHosts.remove(pairing.hostID.uuidString)
          dailyReceipt = receipt
          isReceiving = false
          Self.appendDebugEvent(
            "Automatic collection resumed by computer \(pairing.hostID.uuidString): required logs changed"
          )
          DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            guard let self, self.isRunning,
              self.pairing?.hostID == pairing.hostID
            else { return }
            self.pull()
          }
          return
        }
        if !report.isEmpty, report.count <= 16_384,
          let object = reportDictionary,
          object["schema"] as? Int == 1,
          ["macOS", "Windows"].contains(object["platform"] as? String ?? "")
        {
          if let chunk = object["archiveChunk"] as? [String: Any] {
            Self.receiveArchiveChunk(chunk, from: pairing.hostID)
          }
          var saved = object
          saved.removeValue(forKey: "archiveChunk")
          if let data = try? JSONSerialization.data(withJSONObject: saved) {
            UserDefaults.standard.set(data, forKey: macDiagnosticsKey)
          }
        }
        let key = pairing.hostID.uuidString
        let day = DailyLogCollectionPolicy.dayKey()
        // 旧方式では修復バージョンを交渉しないため、当日の確認だけを記録する。
        let repairReport = usingLegacyTransfer ? nil : reportDictionary
        let repairVersion = repairReport?["reimportRepairVersion"] as? String
        if repairVersion == "1" || repairVersion == "2" {
          markArchiveRepairCompleted(for: pairing.hostID)
        } else {
          repairV1ProbedDayByHost[key] = day
        }
        if repairReport?["dualCellRepairVersion"] as? String == "1" {
          markDualCellArchiveRepairCompleted(for: pairing.hostID)
        } else {
          dualCellRepairProbedDayByHost[key] = day
        }
        recordConfirmedFiles(for: pairing)
        let wasAutomaticRepair =
          (activeRepairHostID == pairing.hostID && (autoRepairProgress?.isAutomaticRepair ?? false))
          || UserDefaults.standard.bool(forKey: pendingAutoRepairKey)
        let confirmedCount = confirmReceivedFiles(
          for: pairing, isAutomaticRepair: wasAutomaticRepair)
        UserDefaults.standard.removeObject(forKey: pendingAutoRepairKey)
        clearAutoRepairProgress()
        let archiveSyncPending = debugArchiveNeedsSync()
        if confirmedCount > 0 {
          Self.appendDebugEvent(
            "Transfer: confirmed \(confirmedCount) received file(s); computer=\(pairing.hostID.uuidString), recipient=\(pairing.physicalDeviceID.uuidString), request=\(activeRequestNonce?.uuidString ?? "none")"
          )
        }
        if pendingAck != nil {
          pendingAck = nil
          UserDefaults.standard.removeObject(forKey: pendingAckKey)
        }
        if confirmedCount > 0 {
          status = MacTransferStatus.text("mt_s_09", confirmedCount)
        } else if manualReceive || (!dailyComplete(dailyReceipt) && !archiveSyncPending) {
          status = MacTransferStatus.text("mt_s_08")
        }
        isReceiving = false
        manualReceive = false
        connectionPhase = .available
        retryDelay = 5
        if archiveSyncPending {
          debugSyncBurst += 1
          if debugSyncBurst == 1 || debugSyncBurst % 25 == 0 {
            Self.appendDebugEvent(
              "Debug archive sync: continuing with computer \(pairing.hostID.uuidString), batch \(debugSyncBurst)"
            )
          }
          if DiagnosticArchiveSyncPolicy.shouldRotate(
            completedRounds: debugSyncBurst,
            pairedComputers: pairings.count)
          {
            Self.appendDebugEvent(
              "Debug archive sync: yielding after \(debugSyncBurst) rounds; computer=\(pairing.hostID.uuidString), pairedComputers=\(pairings.count); saved offsets retained"
            )
            advancePairing()
            return
          }
          let delay = DiagnosticArchiveSyncPolicy.continuationDelay(completedRounds: debugSyncBurst)
          DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.isRunning,
              self.pairing?.hostID == pairing.hostID
            else { return }
            self.pull()
          }
          return
        }
        debugSyncBurst = 0
        if !AppSettings.shared.pcAutomaticCollectionEnabled {
          stop()
          return
        }
        if activePauseUntil != nil {
          Self.appendDebugEvent("Computer did not acknowledge automatic pause")
        } else if dailyComplete(dailyReceipt),
          !dailyReceipt.pausedHosts.contains(pairing.hostID.uuidString)
        {
          DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            guard let self, self.isRunning,
              self.pairing?.hostID == pairing.hostID
            else { return }
            self.pull()
          }
          return
        }
        if let wait = automaticWait() {
          scheduleReconnect(after: wait)
          return
        }
        if pairings.count > 1 {
          // Poll the next computer after an idle interval. Without this delay,
          // two paired computers with empty queues cause a request loop.
          let idleDelay: TimeInterval = dailyComplete(dailyReceipt) ? 300 : 60
          DispatchQueue.main.asyncAfter(deadline: .now() + idleDelay) { [weak self] in
            guard let self, self.isRunning,
              self.pairing?.hostID == pairing.hostID
            else { return }
            self.advancePairing()
          }
        } else {
          scheduleReconnect(after: 60)
        }
        return
      }
      let shared = CloudSharedLogToken.parse(name)
      if let shared {
        guard !usingLegacyTransfer, AppSettings.shared.iCloudSyncEnabled,
          CloudLogSharingState.shared.scope == shared.scope
        else { throw TransferError.invalidPayload }
      }
      if shared != nil {
        guard let offer = activeFileOffer, offer.hostID == pairing.hostID,
          offer.token == name, offer.decision == "send",
          Self.hashDigest(plain.dropFirst(2 + nameLength)) == offer.digest
        else {
          throw TransferError.invalidPayload
        }
      }
      let token = (shared?.base ?? name).components(separatedBy: "::")
      if let offer = activeFileOffer, offer.hostID == pairing.hostID {
        Self.appendDebugEvent(
          "Preflight: received file body \(CloudSharedLogToken.debugLabel(name)), \(plain.count - 2 - nameLength) bytes after decision=\(offer.decision)"
        )
      }
      activeFileOffer = nil
      let kind: String
      let filename: String
      let source: String?
      if token.count == 1 {
        kind = "Host"  // flat queue from the first beta
        filename = token[0]
        source = nil
      } else if token.count == 2, ["Host", "Watch"].contains(token[0]) {
        kind = token[0]
        filename = token[1]
        source = nil
      } else if token.count == 3, ["Host", "Watch"].contains(token[0]),
        token[1].range(
          of: #"^ProxiedDevice-[a-fA-F0-9]+$"#,
          options: .regularExpression) != nil
      {
        kind = token[0]
        source = token[1]
        filename = token[2]
      } else {
        throw TransferError.invalidPayload
      }
      guard filename == URL(fileURLWithPath: filename).lastPathComponent,
        filename.hasPrefix("Analytics-"), filename.hasSuffix(".ips.ca.synced")
      else {
        throw TransferError.invalidPayload
      }
      if filename.localizedCaseInsensitiveContains("session")
        || !Self.looksLikeBatteryLog(plain.dropFirst(2 + nameLength))
      {
        Self.appendDebugEvent(
          "Transfer: ignored \(filename), \(plain.count - 2 - nameLength) bytes")
        pendingAck = name
        UserDefaults.standard.set(name, forKey: pendingAckKey)
        status = MacTransferStatus.text("mt_s_10")
        isReceiving = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
          guard let self, self.isRunning, self.pairing?.hostID == pairing.hostID else { return }
          self.pull()
        }
        return
      }
      let content = plain.dropFirst(2 + nameLength)
      var folder = try Self.inbox(for: pairing)
      if let shared {
        folder.appendPathComponent("Shared", isDirectory: true)
        folder.appendPathComponent(shared.scope, isDirectory: true)
        folder.appendPathComponent(shared.origin.uuidString, isDirectory: true)
      }
      folder.appendPathComponent(kind, isDirectory: true)
      if let source { folder.appendPathComponent(source, isDirectory: true) }
      try FileManager.default.createDirectory(
        at: folder,
        withIntermediateDirectories: true)
      let destination = folder.appendingPathComponent(filename)
      if !FileManager.default.fileExists(atPath: destination.path) {
        try content.write(to: destination, options: .atomic)
      }
      Self.appendDebugEvent("Transfer: saved \(filename), \(content.count) bytes")
      Self.appendDebugEvent(
        "Transfer trace: persisted request=\(activeRequestNonce?.uuidString ?? "none"), computer=\(pairing.hostID.uuidString), source=\((shared?.origin ?? pairing.physicalDeviceID).uuidString), recipient=\(pairing.physicalDeviceID.uuidString), file=\(CloudSharedLogToken.debugLabel(name)), bytes=\(content.count), totalMs=\(Int((ProcessInfo.processInfo.systemUptime - requestStartedUptime) * 1000)), bodyMs=\(Int((ProcessInfo.processInfo.systemUptime - firstByteUptime) * 1000)); awaiting authenticated ACK"
      )
      var unconfirmed = Self.storedFileIDs(for: unconfirmedKey, pairing: pairing)
      guard let identifier = Self.storedFileID(for: destination, pairing: pairing) else {
        throw TransferError.invalidPayload
      }
      unconfirmed.insert(identifier)
      UserDefaults.standard.set(unconfirmed.sorted(), forKey: unconfirmedKey)
      if activeRepairHostID == pairing.hostID {
        activeRepairReceivedCount = max(activeRepairReceivedCount + 1, unconfirmed.count)
        if let total = activeRepairTotalCount, activeRepairReceivedCount > total {
          activeRepairTotalCount = activeRepairReceivedCount
        }
        autoRepairProgress = AutoRepairTransferProgress(
          completed: activeRepairReceivedCount,
          total: activeRepairTotalCount,
          isAutomaticRepair: autoRepairProgress?.isAutomaticRepair ?? true
        )
      }
      pendingAck = name
      UserDefaults.standard.set(name, forKey: pendingAckKey)
      status = MacTransferStatus.text("mt_s_11", kind, filename)
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
        guard let self, self.isRunning, self.pairing?.hostID == pairing.hostID else { return }
        self.pull()
      }
    } catch {
      let failure: PCConnectionFailure
      if let crypto = error as? CryptoKitError {
        let kind: PCConnectionFailure.Kind
        if case .authenticationFailure = crypto {
          kind = .unverifiedPeer
        } else {
          kind = .invalidData
        }
        failure = .init(
          kind,
          phase: "response-authentication", error: error)
      } else if error is TransferError {
        failure = .init(.invalidData, phase: "persisting-received-data", error: error)
      } else {
        failure = .init(.settingsStorage, phase: "persisting-received-data", error: error)
      }
      Self.appendDebugEvent("Transfer failure: " + failure.diagnosticDescription)
      status = L10n.text(failure.messageKey, table: "MacTransfer")
      isReceiving = false
      clearAutoRepairProgress()
      connectionPhase = .retrying
      scheduleRetry()
    }
  }

  private func requeueConfirmedFiles(for pairing: MacTransferPairing) {
    var confirmed = Self.storedFileIDs(for: confirmedKey, pairing: pairing)
    var unconfirmed = Self.storedFileIDs(for: unconfirmedKey, pairing: pairing)
    // Files received by the previous beta were already offered for import.
    if UserDefaults.standard.object(forKey: confirmedKey) == nil {
      confirmed.formUnion(
        allInboxFiles(for: pairing).compactMap {
          Self.storedFileID(for: $0, pairing: pairing)
        }.filter { !unconfirmed.contains($0) })
    }
    // A previous app run can save a file just before its acknowledgement state
    // is persisted. Keep it behind the authenticated terminal reply instead of
    // silently abandoning the file or importing it before the Mac confirms.
    let orphaned = allInboxFiles(for: pairing).filter {
      guard let identifier = Self.storedFileID(for: $0, pairing: pairing) else { return false }
      return !confirmed.contains(identifier) && !unconfirmed.contains(identifier)
    }
    if !orphaned.isEmpty {
      unconfirmed.formUnion(
        orphaned.compactMap {
          Self.storedFileID(for: $0, pairing: pairing)
        })
      Self.appendDebugEvent(
        "Transfer: recovered \(orphaned.count) saved file(s) awaiting confirmation")
    }
    UserDefaults.standard.set(confirmed.sorted(), forKey: confirmedKey)
    UserDefaults.standard.set(unconfirmed.sorted(), forKey: unconfirmedKey)
    if pendingAck == nil,
      let token = unconfirmed.sorted()
        .compactMap({ Self.fileURL(for: $0, pairing: pairing) })
        .compactMap({ Self.queueToken(for: $0, pairing: pairing) }).first
    {
      pendingAck = token
      UserDefaults.standard.set(token, forKey: pendingAckKey)
    }
    enqueueFiles(
      confirmed.compactMap { Self.fileURL(for: $0, pairing: pairing) },
      for: pairing)
  }

  private static func storedFileIDs(for key: String, pairing: MacTransferPairing) -> Set<String> {
    guard let values = UserDefaults.standard.stringArray(forKey: key), !values.isEmpty,
      let folder = try? inbox(for: pairing)
    else { return [] }
    let prefix = folder.standardizedFileURL.path + "/"
    let marker = "/MacTransferInbox/\(pairing.physicalDeviceID.uuidString)/"
    let fm = FileManager.default
    // ループ外で inbox パスを1回だけ解決し、毎要素での createDirectory / queueToken 重複を回避する
    return Set(
      values.compactMap { value in
        let relative: String
        if value.hasPrefix("/") {
          guard let range = value.range(of: marker, options: .caseInsensitive) else { return nil }
          relative = String(value[range.upperBound...])
        } else {
          relative = value
        }
        guard !relative.hasPrefix("/") else { return nil }
        let file = folder.appendingPathComponent(relative).standardizedFileURL
        guard queueToken(for: file, prefix: prefix) != nil, fm.fileExists(atPath: file.path)
        else { return nil }
        return String(file.path.dropFirst(prefix.count))
      })
  }

  private static func fileURL(for identifier: String, pairing: MacTransferPairing) -> URL? {
    guard let folder = try? inbox(for: pairing), !identifier.hasPrefix("/") else { return nil }
    let prefix = folder.standardizedFileURL.path + "/"
    let file = folder.appendingPathComponent(identifier).standardizedFileURL
    guard queueToken(for: file, prefix: prefix) != nil,
      FileManager.default.fileExists(atPath: file.path)
    else { return nil }
    return file
  }

  private static func storedFileID(for file: URL, pairing: MacTransferPairing) -> String? {
    guard let folder = try? inbox(for: pairing) else { return nil }
    let prefix = folder.standardizedFileURL.path + "/"
    let standardized = file.standardizedFileURL
    guard queueToken(for: standardized, prefix: prefix) != nil else { return nil }
    return String(standardized.path.dropFirst(prefix.count))
  }

  private static func queueToken(for file: URL, pairing: MacTransferPairing) -> String? {
    guard let folder = try? inbox(for: pairing) else { return nil }
    let prefix = folder.standardizedFileURL.path + "/"
    return queueToken(for: file.standardizedFileURL, prefix: prefix)
  }

  private static func queueToken(for standardizedFile: URL, prefix: String) -> String? {
    let path = standardizedFile.path
    guard path.hasPrefix(prefix) else { return nil }
    let parts = path.dropFirst(prefix.count).split(separator: "/")
    if parts.first == "Shared" {
      let token = parts.joined(separator: "::")
      return CloudSharedLogToken.parse(token)?.value
    }
    guard let filename = parts.last.map(String.init),
      filename.hasPrefix("Analytics-"), filename.hasSuffix(".ips.ca.synced")
    else { return nil }
    if parts.count == 1 { return filename }
    if parts.count == 2, parts[0] == "Host" || parts[0] == "Watch" {
      return "\(parts[0])::\(filename)"
    }
    if parts.count == 3, parts[0] == "Host" || parts[0] == "Watch" {
      let devicePart = String(parts[1])
      let range = NSRange(devicePart.startIndex..., in: devicePart)
      if proxiedDeviceRegex.firstMatch(in: devicePart, range: range) != nil {
        return "\(parts[0])::\(parts[1])::\(filename)"
      }
    }
    return nil
  }

  private func confirmReceivedFiles(
    for pairing: MacTransferPairing,
    isAutomaticRepair: Bool = false
  ) -> Int {
    let unconfirmed = Self.storedFileIDs(for: unconfirmedKey, pairing: pairing)
    let files = unconfirmed.compactMap { Self.fileURL(for: $0, pairing: pairing) }
      .sorted { $0.path < $1.path }
    var confirmed = Self.storedFileIDs(for: confirmedKey, pairing: pairing)
    confirmed.formUnion(unconfirmed)
    UserDefaults.standard.set(confirmed.sorted(), forKey: confirmedKey)
    UserDefaults.standard.removeObject(forKey: unconfirmedKey)
    enqueueFiles(files, for: pairing, isAutomaticRepair: isAutomaticRepair)
    return files.count
  }

  private func allInboxFiles(for pairing: MacTransferPairing) -> [URL] {
    guard let folder = try? Self.inbox(for: pairing),
      let enumerator = FileManager.default.enumerator(
        at: folder,
        includingPropertiesForKeys: [.isRegularFileKey])
    else { return [] }
    return enumerator.compactMap { $0 as? URL }.filter {
      $0.lastPathComponent.hasPrefix("Analytics-")
    }
  }

  private static func hashDigest<D: DataProtocol>(_ data: D) -> String {
    RawBatteryField.hexString(SHA256.hash(data: data))
  }

  private static func digest(of file: URL) -> String? {
    guard let bytes = try? Data(contentsOf: file, options: .mappedIfSafe) else {
      return nil
    }
    return RawBatteryField.hexString(SHA256.hash(data: bytes))
  }

  private func receivedDigestLedger() -> [String: [String: Double]] {
    if let cached = cachedReceivedDigestLedger { return cached }
    let loaded =
      UserDefaults.standard.dictionary(forKey: Self.receivedDigestKey)
      as? [String: [String: Double]] ?? [:]
    cachedReceivedDigestLedger = loaded
    return loaded
  }

  private func receivedDigestSource(
    _ digest: String, physicalDeviceID: UUID, recordOrigin: UUID?, includeInbox: Bool = true
  ) -> String? {
    let ledger = receivedDigestLedger()
    if ledger[physicalDeviceID.uuidString]?[digest] != nil { return "imported" }
    // O(1) の保存済みレコード照合をディスク走査より先に評価する（優先順位は従来と完全同一）
    if let recordOrigin,
      savedRecordIDs.contains(CloudSharedLogToken.recordID(origin: recordOrigin, digest: digest))
    {
      return "iCloud record"
    }
    guard includeInbox else { return nil }
    // 別コンピュータから同じファイルが先に届いていないか Inbox を確認し、見つかり次第短絡する
    let inInbox = pairings.contains { host in
      allInboxFiles(for: host).contains {
        (CloudLogSharingState.sharedToken(in: $0)?.origin ?? host.physicalDeviceID)
          == physicalDeviceID && Self.digest(of: $0) == digest
      }
    }
    if inInbox { return "inbox" }
    let localRoot = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("MacTransferInbox/LocalDevice/" + physicalDeviceID.uuidString)
    let localFiles =
      FileManager.default.enumerator(
        at: localRoot, includingPropertiesForKeys: [.isRegularFileKey])?.allObjects.compactMap {
        $0 as? URL
      } ?? []
    let inLocal = localFiles.contains {
      $0.lastPathComponent.hasPrefix("Analytics-") && Self.digest(of: $0) == digest
    }
    return inLocal ? "inbox" : nil
  }

  func receivedLocalDigestState(
    _ digest: String, parentID: UUID, recordOrigin: UUID?, includeInbox: Bool = true
  ) -> String? {
    receivedDigestSource(
      digest, physicalDeviceID: parentID, recordOrigin: recordOrigin, includeInbox: includeInbox)
  }
  func rememberLocalDigest(_ file: URL, parentID: UUID) {
    rememberReceivedDigest(of: file, physicalDeviceID: parentID)
  }

  private func rememberReceivedDigest(of file: URL, physicalDeviceID: UUID) {
    guard let digest = Self.digest(of: file) else { return }
    var ledger = receivedDigestLedger()
    var values = ledger[physicalDeviceID.uuidString] ?? [:]
    values[digest] = Date().timeIntervalSince1970
    if values.count > 10_000 {
      for key in values.sorted(by: { $0.value < $1.value })
        .prefix(values.count - 10_000).map(\.key)
      { values.removeValue(forKey: key) }
    }
    ledger[physicalDeviceID.uuidString] = values
    cachedReceivedDigestLedger = ledger
    UserDefaults.standard.set(ledger, forKey: Self.receivedDigestKey)
  }

  private func enqueueFiles(
    _ files: [URL], for pairing: MacTransferPairing,
    isAutomaticRepair: Bool = false
  ) {
    var batch: [(url: URL, physicalDeviceID: UUID?)] = []
    for file in files where file.lastPathComponent.hasPrefix("Analytics-") {
      guard CloudLogSharingState.allowsImport(file) else {
        Self.appendDebugEvent(
          "Cloud sharing: staged source log withheld because sync/account permission is unavailable"
        )
        continue
      }
      if file.lastPathComponent.localizedCaseInsensitiveContains("session")
        || (try? Data(contentsOf: file, options: .mappedIfSafe)).map({
          !Self.looksLikeBatteryLog($0)
        }) == true
      {
        try? FileManager.default.removeItem(at: file)
        continue
      }
      batch.append((file, Self.sourcePhysicalID(for: file, pairing: pairing)))
    }
    SharedImportQueue.shared.enqueueBatch(
      batch.sorted { $0.url.path < $1.url.path },
      isAutomaticRepair: isAutomaticRepair)
  }

  private static func sourcePhysicalID(for file: URL, pairing: MacTransferPairing) -> UUID? {
    let origin = CloudLogSharingState.sharedToken(in: file)?.origin ?? pairing.physicalDeviceID
    guard let token = queueToken(for: file, pairing: pairing) else { return nil }
    let base = CloudSharedLogToken.parse(token)?.base ?? token
    if !base.contains("::") { return origin }  // first beta's flat Host queue
    return CloudSharedLogToken.measurementOrigin(base: base, origin: origin)
  }

  nonisolated static func looksLikeBatteryLog(_ bytes: Data) -> Bool {
    // memchr を使って高速に改行100個をカウントする
    let hasEnoughLines: Bool = bytes.withUnsafeBytes { rawBuffer in
      guard let base = rawBuffer.baseAddress, rawBuffer.count >= 100 else { return false }
      var cursor = base
      var remaining = rawBuffer.count
      var lines = 0
      while remaining > 0 {
        guard let found = memchr(cursor, 10, remaining) else { break }
        lines += 1
        if lines >= 100 { return true }
        let advance = cursor.distance(to: found) + 1
        cursor = cursor.advanced(by: advance)
        remaining -= advance
      }
      return false
    }
    guard hasEnoughLines else { return false }
    return bytes.range(of: batteryLogMarkerCycleCount) != nil
      && bytes.range(of: batteryLogMarkerNominal) != nil
      && bytes.range(of: batteryLogMarkerRawMax) != nil
  }

  func supportDiagnosticsData() -> Data {
    let defaults = UserDefaults.standard
    let allEvents = Self.debugEvents()
    let originalRecentEvents = Array(allEvents.suffix(30))
    var object: [String: Any] = [
      "schema": 1,
      "generatedAt": Self.utcISOFormatter.string(from: Date()),
      "platform": "iOS",
      "diagnosticLogFormatVersion": DiagnosticLogArchive.formatVersion,
      "osVersion": ProcessInfo.processInfo.operatingSystemVersionString,
      "appVersion": Self.appVersionString,
      "build": Self.appBuildString,
      "deviceModel": DeviceLibrary.localModelIdentifier() ?? "unknown",
      "paired": pairing != nil,
      "pairedComputers": pairings.count,
      "pairingDiagnosticsVersion": 1,
      "pcAutomaticCollectionEnabled": AppSettings.shared.pcAutomaticCollectionEnabled,
      "allowsCellularTransfer": allowsCellularTransfer,
      "receiving": isReceiving,
      "unconfirmedFiles": defaults.stringArray(forKey: unconfirmedKey)?.count ?? 0,
      "confirmedFiles": defaults.stringArray(forKey: confirmedKey)?.count ?? 0,
      "pendingAcknowledgement": pendingAck != nil,
      "recentEvents": originalRecentEvents,
    ]
    object["settingsSnapshot"] = try? JSONSerialization.jsonObject(
      with: MobileSupportSettings.capture(manager: self))
    object["lastPairingEvent"] = allEvents.last { $0.contains("PC pairing:") }
    object["lastAppDiagnostic"] = CrashDiagnostics.shared.summary()
    if debugManifestSnapshot == nil
      || Date().timeIntervalSince(debugManifestCapturedAt ?? .distantPast) > 600
    {
      debugManifestSnapshot = Self.archiveManifest(in: Self.debugArchiveDirectory)
      debugManifestCapturedAt = Date()
    }
    object["archiveManifest"] = debugManifestSnapshot ?? [:]
    if manualReceive && debugSyncBurst == 0 { object["archiveRefresh"] = true }
    if let pairing,
      let report = latestMacDiagnosticsData(),
      let remote = try? JSONSerialization.jsonObject(with: report) as? [String: Any]
    {
      if let manifest = remote["archiveManifest"] as? [String: Int],
        let request = Self.archiveRequest(
          manifest: manifest,
          directory: Self.computerArchiveDirectory(for: pairing.hostID))
      {
        object["archiveRequest"] = request
      }
      if let request = remote["archiveRequest"] as? [String: Any],
        let chunk = Self.archiveChunk(
          request: request,
          directory: Self.debugArchiveDirectory, limit: 4_096)
      {
        object["archiveChunk"] = chunk
      }
    }
    func serialize(_ candidate: [String: Any]) -> Data {
      (try? JSONSerialization.data(withJSONObject: candidate, options: [.sortedKeys]))
        ?? Data("{}".utf8)
    }
    let initialData = serialize(object)
    if initialData.count <= 8_192 { return initialData }
    // recentEvents の先頭削除件数を二分探索し、1件ずつ削除した場合と完全に同一の出力を O(log N) で得る
    if !originalRecentEvents.isEmpty {
      var low = 1
      var high = originalRecentEvents.count
      var bestData: Data?
      while low <= high {
        let mid = (low + high) / 2
        object["recentEvents"] = Array(originalRecentEvents.dropFirst(mid))
        let candidate = serialize(object)
        if candidate.count <= 8_192 {
          bestData = candidate
          high = mid - 1
        } else {
          low = mid + 1
        }
      }
      if let bestData { return bestData }
      object["recentEvents"] = [] as [String]
    }
    while true {
      let data = serialize(object)
      if data.count <= 8_192 { return data }
      if var chunk = object["archiveChunk"] as? [String: Any],
        let encoded = chunk["data"] as? String,
        let bytes = Data(base64Encoded: encoded), bytes.count > 128
      {
        chunk["data"] = Data(bytes.prefix(bytes.count / 2)).base64EncodedString()
        object["archiveChunk"] = chunk
      } else {
        object.removeValue(forKey: "archiveChunk")
        object.removeValue(forKey: "lastAppDiagnostic")
        object.removeValue(forKey: "settingsSnapshot")
        // Keep the complete day manifest so older retained days can catch up.
        return serialize(object)
      }
    }
  }

  private func debugArchiveNeedsSync() -> Bool {
    guard let pairing,
      let report = latestMacDiagnosticsData(),
      let remote = try? JSONSerialization.jsonObject(with: report) as? [String: Any]
    else { return false }
    if let manifest = remote["archiveManifest"] as? [String: Int],
      Self.archiveRequest(
        manifest: manifest,
        directory: Self.computerArchiveDirectory(for: pairing.hostID)) != nil
    {
      return true
    }
    if let request = remote["archiveRequest"] as? [String: Any] {
      return Self.archiveChunk(
        request: request,
        directory: Self.debugArchiveDirectory, limit: 1) != nil
    }
    return false
  }

  func computerDiagnosticsData(for hostID: UUID) -> Data? {
    let base = "MacTransferLastMacDiagnostics"
    let legacy =
      UserDefaults.standard.string(forKey: "MacTransferLegacyHostID") == hostID.uuidString
    return UserDefaults.standard.data(forKey: legacy ? base : "\(base).\(hostID.uuidString)")
  }

  func latestMacDiagnosticsData() -> Data? {
    UserDefaults.standard.data(forKey: macDiagnosticsKey)
  }

  func debugLogText() -> String {
    ([CrashDiagnostics.shared.summary()].compactMap { $0 } + Self.debugEvents())
      .joined(separator: "\n")
  }

  var debugRetentionDays: Int {
    get {
      let saved = UserDefaults.standard.integer(forKey: Self.debugRetentionKey)
      return saved == 0 ? 30 : min(365, max(7, saved))
    }
    set {
      UserDefaults.standard.set(min(365, max(7, newValue)), forKey: Self.debugRetentionKey)
      Self.pruneDebugArchive()
      debugManifestSnapshot = nil
      debugManifestCapturedAt = nil
      for computer in pairings {
        Self.pruneComputerArchive(for: computer.hostID)
      }
    }
  }

  /// Resolve paths on the main actor, then read immutable viewer snapshots off it.
  /// Merely viewing logs does not start a network transfer or mutate an archive.
  func debugLogDirectory(for hostID: UUID? = nil) -> URL {
    hostID.map { Self.computerArchiveDirectory(for: $0) } ?? Self.debugArchiveDirectory
  }

  func debugLogDays() -> [String] {
    Self.migrateDebugEvents()
    return Self.archiveDays()
  }

  func debugLogText(for day: String) -> String {
    Self.migrateDebugEvents()
    guard Self.validArchiveDay(day) else { return "" }
    return (try? String(contentsOf: Self.debugArchiveURL(for: day), encoding: .utf8)) ?? ""
  }

  func computerDebugLogDays(for hostID: UUID) -> [String] {
    Self.archiveDays(in: Self.computerArchiveDirectory(for: hostID))
  }

  func computerDebugLogText(for hostID: UUID, day: String) -> String {
    guard Self.validArchiveDay(day) else { return "" }
    let url = Self.computerArchiveDirectory(for: hostID)
      .appendingPathComponent("\(day).log")
    return (try? String(contentsOf: url, encoding: .utf8)) ?? ""
  }

  func recordImportOutcome(
    filename: String, status: String, logDate: Date?,
    detail: String?, sourceURL: URL
  ) {
    let queuedOrigin = SharedImportQueue.shared.physicalDeviceID(for: sourceURL)
    LocalDiagnosticsManager.shared.imported(
      sourceURL, success: status == "success" || status == "duplicate")
    if status == "success" || status == "duplicate",
      let host = pairings.first(where: {
        Self.storedFileID(for: sourceURL, pairing: $0) != nil
      })
    {
      rememberReceivedDigest(
        of: sourceURL,
        physicalDeviceID: CloudLogSharingState.sharedToken(in: sourceURL)?.origin
          ?? host.physicalDeviceID)
    }
    let date = logDate.map(Self.localTime) ?? "unknown"
    let message =
      "Import: \(filename); result=\(status); logDate=\(date)"
      + (detail.map { "; detail=\($0)" } ?? "")
    Self.appendDebugEvent(message)
    let shared = CloudLogSharingState.sharedToken(in: sourceURL)
    let computer = pairings.first { Self.storedFileID(for: sourceURL, pairing: $0) != nil }
    let origin = shared?.origin ?? queuedOrigin ?? computer?.physicalDeviceID
    let transport = sourceURL.pathComponents.contains("LocalDevice") ? "on-device" : "computer"
    Self.appendDebugEvent(
      "Import trace: result=\(status), transport=\(transport), source=\(origin?.uuidString ?? "unknown"), computer=\(computer?.hostID.uuidString ?? "none"), crossDevice=\(shared != nil), file=\(filename)"
    )
    guard filename.hasPrefix("Analytics-\(DailyLogCollectionPolicy.dayKey())-"),
      status == "error" || status == "success" || status == "duplicate" || status == "needsReview",
      let identifier = pairings.compactMap({
        Self.storedFileID(for: sourceURL, pairing: $0)
      }).first
    else { return }
    let parts = identifier.split(separator: "/").map(String.init)
    guard let kind = parts.first else { return }
    let wasComplete = dailyComplete(dailyReceipt)
    var failures = dailyImportFailures
    if kind == "Watch" {
      let source = parts.count == 3 ? parts[1] : "legacy-watch"
      if status == "error" {
        failures.watchSources.insert(source)
      } else {
        failures.watchSources.remove(source)
      }
    } else if kind == "Host" || parts.count == 1 {
      failures.host = status == "error"
    } else {
      return
    }
    dailyImportFailures = failures
    let isComplete = dailyComplete(dailyReceipt)
    if wasComplete != isComplete {
      Self.appendDebugEvent(
        isComplete
          ? "Daily import recovered; all required transferred logs can be paused"
          : "Daily import failed; automatic computer collection will resume")
      if isRunning, connection == nil, networkPermitsTransfer { beginDiscovery() }
    }
  }

  func clearDebugLogs() {
    debugManifestSnapshot = nil
    debugManifestCapturedAt = nil
    if let files = try? FileManager.default.contentsOfDirectory(
      at: Self.debugArchiveDirectory,
      includingPropertiesForKeys: nil)
    {
      for file in files where Self.validArchiveDay(file.deletingPathExtension().lastPathComponent) {
        DiagnosticLogArchive.removeDay(
          file.deletingPathExtension().lastPathComponent,
          root: Self.debugArchiveDirectory)
      }
    }
    UserDefaults.standard.removeObject(forKey: Self.debugEventsKey)
    UserDefaults.standard.set(true, forKey: Self.debugMigratedKey)
    Self.cachedDebugEvents = []
    Self.debugEventsMigratedCache = true
    Self.lastDebugPruneKey = nil
  }

  func macDebugLogText() -> String {
    guard let report = latestMacDiagnosticsData(),
      let object = try? JSONSerialization.jsonObject(with: report) as? [String: Any],
      let events = object["recentEvents"] as? [String]
    else { return "" }
    return events.joined(separator: "\n")
  }

  private static func debugEvents() -> [String] {
    if let cached = cachedDebugEvents { return cached }
    let loaded = UserDefaults.standard.stringArray(forKey: debugEventsKey) ?? []
    cachedDebugEvents = loaded
    return loaded
  }

  private static var debugArchiveDirectory: URL {
    let root = FileManager.default.urls(
      for: .applicationSupportDirectory,
      in: .userDomainMask)[0]
    return root.appendingPathComponent("MochiLog/MacTransferDebugLogs", isDirectory: true)
  }

  private static func computerArchiveDirectory(for hostID: UUID) -> URL {
    let root = FileManager.default.urls(
      for: .applicationSupportDirectory,
      in: .userDomainMask)[0]
    return root.appendingPathComponent("MochiLog/ComputerDebugLogs", isDirectory: true)
      .appendingPathComponent(hostID.uuidString, isDirectory: true)
  }

  private static func validArchiveDay(_ day: String) -> Bool {
    day.range(
      of: #"^[0-9]{4}-[0-9]{2}-[0-9]{2}$"#,
      options: .regularExpression) != nil
  }

  private static func debugArchiveURL(for day: String) -> URL {
    debugArchiveDirectory.appendingPathComponent("\(day).log")
  }

  private static func archiveDays() -> [String] {
    archiveDays(in: debugArchiveDirectory)
  }

  private static func archiveDays(in directory: URL) -> [String] {
    let files =
      (try? FileManager.default.contentsOfDirectory(
        at: directory,
        includingPropertiesForKeys: nil)) ?? []
    return files.compactMap { file in
      guard file.pathExtension == "log" else { return nil }
      let day = file.deletingPathExtension().lastPathComponent
      return validArchiveDay(day) ? day : nil
    }.sorted(by: >)
  }

  private static func compactDay(_ day: String) -> String {
    day.replacingOccurrences(of: "-", with: "")
  }

  private static func expandedDay(_ compact: String) -> String? {
    guard
      compact.range(
        of: #"^[0-9]{8}$"#,
        options: .regularExpression) != nil
    else { return nil }
    let day =
      String(compact.prefix(4)) + "-" + String(compact.dropFirst(4).prefix(2)) + "-"
      + String(compact.suffix(2))
    return validArchiveDay(day) ? day : nil
  }

  private static func archiveManifest(in directory: URL) -> [String: Int] {
    Dictionary(
      uniqueKeysWithValues: archiveDays(in: directory).compactMap { day in
        let url = directory.appendingPathComponent("\(day).log")
        guard let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize,
          (0...64_000_000).contains(size)
        else { return nil }
        return (compactDay(day), size)
      })
  }

  private static func archiveRequest(manifest: [String: Int], directory: URL)
    -> [String: Any]?
  {
    let days = UserDefaults.standard.integer(forKey: debugRetentionKey)
    let retention = days == 0 ? 30 : min(365, max(7, days))
    let cutoff = archiveDayString(
      Calendar.current.date(
        byAdding: .day,
        value: 1 - retention, to: Date()) ?? Date())
    for compact in manifest.keys.sorted(by: >) {
      guard let day = expandedDay(compact), let size = manifest[compact],
        day >= cutoff, (0...64_000_000).contains(size)
      else { continue }
      let url = directory.appendingPathComponent("\(day).log")
      let current = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
      if current < size { return ["day": compact, "offset": current, "end": size] }
    }
    return nil
  }

  private static func archiveChunk(
    request: [String: Any], directory: URL,
    limit: Int
  ) -> [String: Any]? {
    guard let compact = request["day"] as? String,
      let day = expandedDay(compact), let offset = request["offset"] as? Int,
      offset >= 0, offset <= 64_000_000
    else { return nil }
    let url = directory.appendingPathComponent("\(day).log")
    let count: Int
    if let end = request["end"] as? Int {
      guard end > offset, end <= 64_000_000 else { return nil }
      count = min(limit, end - offset)
    } else {
      count = limit
    }  // Previous peers do not send a snapshot end.
    guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
    defer { try? handle.close() }
    guard (try? handle.seek(toOffset: UInt64(offset))) != nil,
      let bytes = try? handle.read(upToCount: count), !bytes.isEmpty
    else { return nil }
    return [
      "day": compact, "offset": offset,
      "data": bytes.base64EncodedString(),
    ]
  }

  private static func receiveArchiveChunk(_ chunk: [String: Any], from hostID: UUID) {
    guard let compact = chunk["day"] as? String,
      let day = expandedDay(compact), let offset = chunk["offset"] as? Int,
      let encoded = chunk["data"] as? String,
      let bytes = Data(base64Encoded: encoded), !bytes.isEmpty,
      bytes.count <= 8_192, offset >= 0,
      offset + bytes.count <= 64_000_000
    else { return }
    let directory = computerArchiveDirectory(for: hostID)
    do {
      try FileManager.default.createDirectory(
        at: directory,
        withIntermediateDirectories: true)
      let url = directory.appendingPathComponent("\(day).log")
      let result = try DiagnosticArchiveChunk.append(bytes, offset: offset, to: url)
      switch result {
      case .duplicate: return
      case .rejected:
        appendDebugEvent(
          "Debug archive sync: computer chunk rejected; computer=\(hostID.uuidString), day=\(day), offset=\(offset); conflicting bytes or missing earlier data"
        )
        return
      case .appended: break
      }
      try FileManager.default.setAttributes(
        [.posixPermissions: 0o600],
        ofItemAtPath: url.path)
      appendDebugEvent(
        "Debug archive sync: received \(day) from computer \(hostID.uuidString), offset \(offset), \(bytes.count) bytes"
      )
      pruneComputerArchive(for: hostID)
    } catch { return }
  }

  private static func pruneComputerArchive(for hostID: UUID) {
    let days = UserDefaults.standard.integer(forKey: debugRetentionKey)
    let retention = days == 0 ? 30 : min(365, max(7, days))
    let now = Date()
    let today = archiveDayString(now)
    if let last = lastComputerPruneKeys[hostID], last.day == today, last.retention == retention {
      return
    }
    lastComputerPruneKeys[hostID] = (today, retention)
    let directory = computerArchiveDirectory(for: hostID)
    let cutoff = archiveDayString(
      Calendar.current.date(byAdding: .day, value: 1 - retention, to: now) ?? now)
    for old in archiveDays(in: directory) where old < cutoff {
      try? FileManager.default.removeItem(
        at: directory.appendingPathComponent("\(old).log"))
    }
  }

  private static func archiveDayString(_ date: Date) -> String {
    archiveDayFormatter.string(from: date)
  }

  @discardableResult
  private static func appendToArchive(_ event: String, legacy: Bool = false) -> Bool {
    DiagnosticLogArchive.append(
      event, root: debugArchiveDirectory,
      appVersion: appVersionString,
      build: appBuildString, legacy: legacy)
  }

  private static func migrateDebugEvents() {
    guard !debugEventsMigratedCache else { return }
    if UserDefaults.standard.bool(forKey: debugMigratedKey) {
      debugEventsMigratedCache = true
      return
    }
    let events = debugEvents()
    guard events.allSatisfy({ appendToArchive($0, legacy: true) }) else { return }
    UserDefaults.standard.set(true, forKey: debugMigratedKey)
    debugEventsMigratedCache = true
    lastDebugPruneKey = nil
    pruneDebugArchive()
  }

  private static func pruneDebugArchive() {
    let days = UserDefaults.standard.integer(forKey: debugRetentionKey)
    let retention = days == 0 ? 30 : min(365, max(7, days))
    let now = Date()
    let today = archiveDayString(now)
    // 同日かつ保持日数未変更ならディレクトリ全走査をスキップする
    if let last = lastDebugPruneKey, last.day == today, last.retention == retention {
      return
    }
    lastDebugPruneKey = (today, retention)
    let cutoff = archiveDayString(
      Calendar.current.date(byAdding: .day, value: 1 - retention, to: now) ?? now)
    for day in archiveDays() where day < cutoff {
      DiagnosticLogArchive.removeDay(day, root: debugArchiveDirectory)
    }
  }

  static func appendDebugEvent(_ message: String) {
    migrateDebugEvents()
    let normalized = String(message.replacingOccurrences(of: "\n", with: " ").prefix(1024))
    var events = debugEvents()
    guard events.last?.hasSuffix(" | \(normalized)") != true else { return }
    let event = "\(localISOFormatter.string(from: Date())) | \(normalized)"
    events.append(event)
    if events.count > 300 { events.removeFirst(events.count - 300) }
    cachedDebugEvents = events
    UserDefaults.standard.set(events, forKey: debugEventsKey)
    if appendToArchive(event) { pruneDebugArchive() }
  }

  static func inbox(for pairing: MacTransferPairing) throws -> URL {
    var base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("MacTransferInbox", isDirectory: true)
      .appendingPathComponent(pairing.physicalDeviceID.uuidString, isDirectory: true)
    if UserDefaults.standard.string(forKey: "MacTransferLegacyHostID") != pairing.hostID.uuidString
    {
      base.appendPathComponent(pairing.hostID.uuidString, isDirectory: true)
    }
    try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    return base
  }

  private static func loadPairings() -> [MacTransferPairing] {
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: "net.ryuya-dev.MochiLog.mac-pairing",
      kSecAttrAccount as String: "hosts", kSecReturnData as String: true,
      kSecMatchLimit as String: kSecMatchLimitOne,
    ]
    var item: CFTypeRef?
    if SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
      let data = item as? Data,
      let saved = try? JSONDecoder().decode([MacTransferPairing].self, from: data)
    {
      return saved
    }
    var old = query
    old[kSecAttrAccount as String] = "active"
    item = nil
    guard SecItemCopyMatching(old as CFDictionary, &item) == errSecSuccess,
      let data = item as? Data,
      let legacy = try? JSONDecoder().decode(MacTransferPairing.self, from: data)
    else { return [] }
    UserDefaults.standard.set(legacy.hostID.uuidString, forKey: "MacTransferLegacyHostID")
    try? savePairings([legacy])
    return [legacy]
  }

  private static func loadStoredPairings(account: String) -> [MacTransferPairing] {
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: "net.ryuya-dev.MochiLog.mac-pairing",
      kSecAttrAccount as String: account, kSecReturnData as String: true,
      kSecMatchLimit as String: kSecMatchLimitOne,
    ]
    var item: CFTypeRef?
    guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
      let data = item as? Data
    else { return [] }
    return (try? JSONDecoder().decode([MacTransferPairing].self, from: data)) ?? []
  }

  private static func savePairings(_ pairings: [MacTransferPairing]) throws {
    try saveStoredPairings(pairings, account: "hosts")
  }

  private static func saveStoredPairings(
    _ pairings: [MacTransferPairing],
    account: String
  ) throws {
    let data = try JSONEncoder().encode(pairings)
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: "net.ryuya-dev.MochiLog.mac-pairing",
      kSecAttrAccount as String: account,
    ]
    let update: [String: Any] = [kSecValueData as String: data]
    let status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
    if status == errSecItemNotFound {
      var add = query
      add[kSecValueData as String] = data
      add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
      let addStatus = SecItemAdd(add as CFDictionary, nil)
      guard addStatus == errSecSuccess else {
        Self.appendDebugEvent("PC pairing: keychain add failed; status=\(addStatus)")
        throw TransferError.keychain
      }
    } else if status != errSecSuccess {
      Self.appendDebugEvent("PC pairing: keychain update failed; status=\(status)")
      throw TransferError.keychain
    }
  }
}

#if DEBUG && targetEnvironment(simulator)
  @available(iOS 17, *)
  extension MacTransferManager {
    /// Hermetic transport regression probe: synthetic in-memory credentials on
    /// disposable simulators only. Does not import records or save pairing keys.
    private func debugSimulatorStabilityProbeIfRequested() {
      guard !debugReceiveRequested, !isRunning, pairings.isEmpty,
        pendingRevocations.isEmpty
      else { return }
      debugReceiveRequested = true
      let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
      let input = documents.appendingPathComponent("PCStabilityFixture.json")
      guard let bytes = try? Data(contentsOf: input), bytes.count <= 4_096,
        let config = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any],
        let hosts = config["hosts"] as? [[String: Any]], (1...2).contains(hosts.count),
        let deviceText = config["deviceID"] as? String, let deviceID = UUID(uuidString: deviceText),
        let timeout = config["timeout"] as? Double, timeout > 0, timeout <= 30
      else { return }
      let fixtures: [MacTransferPairing] = hosts.compactMap { host in
        guard let id = host["id"] as? String, let hostID = UUID(uuidString: id),
          let port = host["port"] as? Int, (0...65_535).contains(port)
        else { return nil }
        return MacTransferPairing(
          hostID: hostID, physicalDeviceID: deviceID, model: "synthetic-simulator",
          secret: Data(repeating: 7, count: 32), platform: "mac",
          lanPort: port == 0 ? nil : UInt16(port),
          manualHostAddress: port == 0 ? nil : "127.0.0.1", requiresSecureTransfer: true)
      }
      guard fixtures.count == hosts.count else { return }
      pairings = fixtures
      pairing = fixtures[0]
      manualReceive = true
      isRunning = true
      hasNetworkPath = true
      networkIsAvailable = true
      networkUsesWiFiOrEthernet = true
      allowsCellularTransfer = true  // Loopback has no Wi-Fi/cellular interface.
      let started = ProcessInfo.processInfo.systemUptime
      beginDiscovery()
      Task {
        while ProcessInfo.processInfo.systemUptime - started < timeout {
          if lastAuthenticatedContactAt != nil { break }
          try? await Task.sleep(for: .milliseconds(50))
        }
        let result: [String: Any] = [
          "passed": lastAuthenticatedContactAt != nil,
          "elapsedSeconds": ProcessInfo.processInfo.systemUptime - started,
          "selectedComputer": pairing?.hostID.uuidString ?? "none",
          "receiving": isReceiving,
          "debugEvents": Array(Self.debugEvents().suffix(80)),
        ]
        stop()
        if let output = try? JSONSerialization.data(withJSONObject: result, options: [.sortedKeys])
        {
          try? output.write(
            to: documents.appendingPathComponent("PCStabilityResult.json"), options: .atomic)
        }
      }
    }
  }
#endif

@available(iOS 17, *)
enum TransferError: LocalizedError {
  case invalidPairing, invalidPairingCode, wrongDevice, invalidPayload, keychain, identityConflict
  var errorDescription: String? {
    switch self {
    case .invalidPairing: MacTransferStatus.text("mt_s_13")
    case .invalidPairingCode: MacTransferStatus.text("mt_secure_pair_wrong_code")
    case .wrongDevice: MacTransferStatus.text("mt_s_14")
    case .invalidPayload: MacTransferStatus.text("mt_s_15")
    case .keychain: MacTransferStatus.text("mt_s_16")
    case .identityConflict: MacTransferStatus.text("mt_s_17")
    }
  }
}

private enum MacTransferStatus {
  static func text(_ key: String, _ args: CVarArg...) -> String {
    String(format: L10n.text(key, table: "MacTransfer"), locale: L10n.locale, arguments: args)
  }
}
