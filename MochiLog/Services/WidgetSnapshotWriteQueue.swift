import Foundation

/// 保存中の要求は中断せず、待機中の要求だけを最新のものに置き換える。
@MainActor
final class WidgetSnapshotWriteQueue {
  private var pendingWrite: (@MainActor () async -> Void)?
  private var pendingSync: Task<Void, Never>?
  private var currentWrite: Task<Void, Never>?

  func schedule(_ write: @escaping @MainActor () async -> Void) {
    pendingWrite = write
    pendingSync?.cancel()
    pendingSync = Task {
      do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
      await currentWrite?.value
      guard !Task.isCancelled else { return }
      pendingSync = nil
      startPendingWrite()
    }
  }

  private func startPendingWrite() {
    guard let write = pendingWrite else { return }
    pendingWrite = nil
    currentWrite = Task {
      await write()
      currentWrite = nil
    }
  }

  /// 待機中に別のウィンドウから保存やフラッシュが来ても、同じ保存の完了を待つ。
  func flush() async {
    while currentWrite != nil || pendingWrite != nil {
      pendingSync?.cancel()
      pendingSync = nil
      if currentWrite == nil { startPendingWrite() }
      await currentWrite?.value
    }
  }
}
