import BackgroundTasks
import UIKit

@available(iOS 17, *)
@MainActor
enum LocalCollectionScheduler {
  nonisolated static let identifier = "net.ryuya-dev.MochiLog.local-scheduled-collection"
  nonisolated static let refreshIdentifier = "net.ryuya-dev.MochiLog.local-scheduled-refresh"
  private static let identifiers = [identifier, refreshIdentifier]
  private static var revision = 0

  /// Unlike continued-processing tasks, OS-wake handlers must be registered at launch.
  static func register() {
    guard !ProcessInfo.processInfo.isiOSAppOnMac else { return }
    for id in identifiers {
      let registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: id, using: .main) {
        task in
        guard task is BGProcessingTask || task is BGAppRefreshTask else {
          task.setTaskCompleted(success: false); return
        }
        Task { @MainActor in await run(task) }
      }
      MacTransferManager.appendDebugEvent(
        "Local scheduler: launch registration; identifier=\(id), accepted=\(registered)")
    }
  }

  static func reschedule() {
    Task { @MainActor in
      await rescheduleNow()
    }
  }

  /// 次回バックグラウンドタスクの予約完了まで待機できる async 版（setTaskCompleted 前に必ず呼び出す）
  static func rescheduleNow() async {
    revision += 1
    let currentRevision = revision
    guard !ProcessInfo.processInfo.isiOSAppOnMac,
      AppSettings.shared.localAutomaticCollectionEnabled,
      LocalDiagnosticsManager.shared.hasStoredCredential
    else {
      for id in identifiers { BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: id) }
      MacTransferManager.appendDebugEvent("Local scheduler: cancelled; disabled or no pairing")
      return
    }
    let decision = LocalDiagnosticsManager.shared.backgroundSchedule()
    let pending = await BGTaskScheduler.shared.pendingTaskRequests()
    guard revision == currentRevision else { return }
    for id in identifiers {
      if let existing = pending.first(where: { $0.identifier == id }),
        let date = existing.earliestBeginDate,
        (abs(date.timeIntervalSince(decision.earliest)) < 60
          || (decision.reason == .retry && date <= decision.earliest))
      {
        continue  // Opening settings must not keep postponing a pending wake.
      }
      BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: id)
      submitRequest(identifier: id, earliest: decision.earliest, reason: decision.reason.rawValue)
    }
  }

  /// expirationHandler など即時完了が求められる文脈で同期的にリトライ予約を投入する
  nonisolated private static func submitExpirationRetry(earliest: Date) {
    for id in [identifier, refreshIdentifier] {
      BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: id)
      let request: BGTaskRequest
      if id == identifier {
        let processing = BGProcessingTaskRequest(identifier: id)
        processing.requiresNetworkConnectivity = true
        processing.requiresExternalPower = false
        request = processing
      } else {
        request = BGAppRefreshTaskRequest(identifier: id)
      }
      request.earliestBeginDate = earliest
      try? BGTaskScheduler.shared.submit(request)
    }
  }

  private static func submitRequest(identifier id: String, earliest: Date, reason: String) {
    let request: BGTaskRequest
    if id == identifier {
      let processing = BGProcessingTaskRequest(identifier: id)
      processing.requiresNetworkConnectivity = true
      processing.requiresExternalPower = false
      request = processing
    } else {
      request = BGAppRefreshTaskRequest(identifier: id)
    }
    request.earliestBeginDate = earliest
    do {
      try BGTaskScheduler.shared.submit(request)
      MacTransferManager.appendDebugEvent(
        "Local scheduler: requested; identifier=\(id), reason=\(reason), earliest=\(DailyLogCollectionPolicy.timestamp(earliest)), unlocked+VPN required; OS selects execution time"
      )
    } catch {
      let error = error as NSError
      MacTransferManager.appendDebugEvent(
        "Local scheduler: request rejected; identifier=\(id), domain=\(error.domain), code=\(error.code), refreshStatus=\(UIApplication.shared.backgroundRefreshStatus.rawValue)"
      )
    }
  }

  private static func run(_ task: BGTask) async {
    let wakeID = UUID().uuidString
    let started = ProcessInfo.processInfo.systemUptime
    let completion = LocalCollectionTaskCompletion()
    let cancellation = LocalCollectionCancellation()
    let fallbackEarliest = Date().addingTimeInterval(15 * 60)
    task.expirationHandler = {
      // OS による即時サスペンド前に次回リトライを同期登録してから完了を通知する
      cancellation.cancel()
      submitExpirationRetry(earliest: fallbackEarliest)
      if completion.claim() { task.setTaskCompleted(success: false) }
      Task { @MainActor in
        LocalDiagnosticsManager.shared.cancelScheduledCollection(cancellation)
        MacTransferManager.appendDebugEvent(
          "Local scheduler: OS budget expired; wakeID=\(wakeID); complete checkpoints retained")
        await rescheduleNow()
      }
    }
    MacTransferManager.appendDebugEvent(
      "Local scheduler: OS wake; wakeID=\(wakeID), identifier=\(task.identifier), protectedDataAvailable=\(UIApplication.shared.isProtectedDataAvailable), appState=\(UIApplication.shared.applicationState.rawValue)"
    )
    let success = await LocalDiagnosticsManager.shared.collectNow(
      manual: false, scheduled: cancellation)
    MacTransferManager.appendDebugEvent(
      "Local scheduler: wake ended; wakeID=\(wakeID), elapsedMs=\(Int((ProcessInfo.processInfo.systemUptime - started) * 1000)), success=\(success), cancelled=\(cancellation.isCancelled)"
    )
    // 通常終了では次回の予約に加え、共有ファイルの保存とウィジェットの更新通知まで待つ。
    await rescheduleNow()
    await WidgetSnapshotWriter.flush()
    if completion.claim() { task.setTaskCompleted(success: success && !cancellation.isCancelled) }
  }
}
