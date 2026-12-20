// HomeView+LogProcessing.swift
// ログ処理関連のメソッドをHomeViewから分離
import CryptoKit
import SwiftUI

// MARK: - 共通処理メソッド
extension HomeView {
  /// デバイス名とモデルコードを解決する
  private func resolveDeviceName(
    from result: LogParser.ParseResult, sourceID: UUID? = nil,
    foreignSource: Bool = false
  ) -> (
    deviceName: String, modelCode: String?
  ) {
    let id = LogSourceIdentity.resolve(
      detected: result.detectedIdentifier ?? result.deviceModelCode,
      source: sourceID ?? pendingSourcePhysicalDeviceID, known: LogSourceIdentityStore.models(),
      local: DeviceLibrary.localModelIdentifier(),
      foreign: foreignSource
        || pendingBatchReview.map { CloudLogSharingState.sharedToken(in: $0.sourceURL) != nil }
          == true
    )
    return (id.flatMap { DeviceLibrary.getDeviceName(for: $0) } ?? "Unknown", id)
  }

  /// MagSafeバッテリーの条件に合致するか判定し、必要に応じてデバイス名とモデルコードを更新する
  private func checkAndApplyMagSafeBattery(
    from result: LogParser.ParseResult,
    deviceName: String,
    modelCode: String?,
    silent: Bool = false
  ) -> (deviceName: String, modelCode: String?, needsManualSelection: Bool) {
    var updatedDeviceName = deviceName
    var updatedModelCode = modelCode
    var needsManualSelection = false

    if deviceName == "iPhone Air" {
      let isMagSafe =
        result.firstUseDate == nil
        && result.deflator == nil
        && result.lowRateCapacity == 0
        && result.rawCapacity == 0

      if isMagSafe {
        if AppSettings.shared.autoSelectMagSafeBattery {
          updatedDeviceName = "iPhone Air MagSafeバッテリー"
          updatedModelCode = "A3385"
        } else {
          if !silent {
            needsManualSelection = true
          }
        }
      }
    }

    return (updatedDeviceName, updatedModelCode, needsManualSelection)
  }

  /// レコードを保存する（キャッシュ追加 + データベース挿入）
  func canContinueBatchReview() -> Bool {
    guard let pending = pendingBatchReview, !CloudLogSharingState.allowsImport(pending.sourceURL)
    else { return true }
    NotificationCenter.default.post(
      name: NSNotification.Name("ShowImportError"), object: nil,
      userInfo: ["errorMessage": L10n.string("cloud_sharing_unavailable", table: "Settings")])
    return false
  }

  private func archiveSource(_ url: URL) -> String {
    if url.pathComponents.contains("LocalDevice") { return "on-device" }
    if url.pathComponents.contains("MacTransferInbox") { return "computer" }
    if url.pathComponents.contains(where: { $0.hasSuffix(".ready") || $0 == "Inbox" }) { return "share" }
    return "manual"
  }

  private func archivePending(_ record: BatteryRecord) {
    if pendingBatchReview != nil {
      finishBatchReviewIfSaved(in: dataStore.recordsDescending, confirmed: record)
      return
    }
    guard let bytes = pendingRawLogData else { return }
    let write = RawLogArchiveStore.shared.enqueueArchive(
      rawData: bytes, filename: pendingRawLogFilename, record: record,
      source: pendingRawLogSource, physicalDeviceID: pendingSourcePhysicalDeviceID)
    if pendingRawLogSource == "silent" {
      silentArchive = write
    } else if let write {
      Task {
        do { try await write.value } catch { RawLogArchiveStore.shared.reportFailure() }
      }
    }
  }

  private func saveRecord(_ record: BatteryRecord) -> Bool {
    guard canContinueBatchReview() else { return false }
    do {
      withAnimation(.snappy) { dataStore.insert(record) }
      try dataStore.saveChanges()
      archivePending(record)
      return true
    } catch {
      rawLogSaveFailed = true
      NotificationCenter.default.post(name: Notification.Name("ShowImportError"), object: nil,
        userInfo: ["errorMessage": error.localizedDescription])
      return false
    }
  }

  /// WatchOSデバイスかどうかを判定する
  private func isWatchDevice(parseResult: LogParser.ParseResult, deviceName: String) -> Bool {
    let isWatchOS = parseResult.osVersion?.lowercased().contains("watch") ?? false
    let looksLikeWatch = deviceName.contains("Apple Watch")
    return isWatchOS || looksLikeWatch
  }

  /// Both direct imports and Mac batches use the same registered-Watch rule.
  /// A single registered Watch can be used automatically; otherwise the
  /// existing Watch picker resolves the model during interactive import.
  private func automaticRegisteredWatch() -> String? {
    let watches = AppSettings.shared.registeredWatches
    return watches.count == 1 ? watches[0] : nil
  }

  /// Watch処理を行う
  /// - Returns: (作成されたレコード, 処理を終了すべきか)
  private func handleWatchRecord(
    from result: LogParser.ParseResult,
    deviceName: String,
    modelCode: String?,
    logDate: Date,
    silent: Bool
  ) -> (record: BatteryRecord?, shouldReturn: Bool) {
    if let pending = pendingBatchReview,
      CloudLogSharingState.sharedToken(in: pending.sourceURL) != nil
    {
      guard canContinueBatchReview() else {
        clearPendingImportState()
        return (nil, true)
      }
      // This log belongs to another iPhone. Its Watch cannot be inferred from
      // this receiver's sole registered Watch; require an explicit choice.
      pendingParseResult = result
      showingWatchSelection = true
      return (nil, true)
    }
    let registeredWatches = AppSettings.shared.registeredWatches

    // 複数のWatchが登録されている場合 → ユーザーに選択させる
    if automaticRegisteredWatch() == nil && !registeredWatches.isEmpty {
      if silent {
        // サイレントモードでは処理できない（どのWatchか選べないため）
        return (nil, true)
      } else {
        // 対話モードではWatch選択画面を表示
        pendingParseResult = result
        showingWatchSelection = true
        return (nil, true)
      }
    }

    // 1つのWatchが登録されている場合 → そのWatchを使用
    if let registeredWatch = automaticRegisteredWatch() {
      // 原本再取り込みによる既存レコードの自動修復（DOFU補完・誤日付キャッシュ整理）を試みる
      if let repaired = tryReimportRepair(
        parseResult: result,
        transportRecordID: nil,
        deviceName: registeredWatch,
        physicalDeviceID: pendingSourcePhysicalDeviceID)
      {
        clearPendingImportState()
        return (repaired, silent)
      }

      // 補助測定値が欠落した異常なサイクル巻き戻りログ（初期値の誤再送など）は新規保存しない
      if StaleCarryoverRecords.isAnomalousRegressionImport(
        parseResult: result,
        deviceName: registeredWatch,
        physicalDeviceID: pendingSourcePhysicalDeviceID,
        existingRecords: records)
      {
        clearPendingImportState()
        if !silent {
          DispatchQueue.main.async {
            NotificationCenter.default.post(
              name: NSNotification.Name("ShowImportError"),
              object: nil,
              userInfo: [
                "errorMessage": L10n.string("import_stale_battery_measurement", table: "Home")
              ]
            )
          }
        }
        return (nil, true)
      }

      // 重複チェック（設定に応じて。過去分キャッシュ再送ログは重複許可設定でも二重登録しない）
      if (!AppSettings.shared.allowDuplicateRecords || result.isStaleCachedMeasurement),
        let duplicate = duplicateRecord(
          on: logDate, deviceName: registeredWatch,
          physicalDeviceID: pendingSourcePhysicalDeviceID)
      {
        archivePending(duplicate)
        clearPendingImportState()
        if silent {
          return (nil, true)
        } else {
          let errorText =
            result.isStaleCachedMeasurement
            ? L10n.string("import_stale_battery_measurement", table: "Home")
            : L10n.string("duplicate_record", table: "Home")
          // すべてのHomeViewインスタンスにエラーを通知
          DispatchQueue.main.async {
            NotificationCenter.default.post(
              name: NSNotification.Name("ShowImportError"),
              object: nil,
              userInfo: ["errorMessage": errorText]
            )
          }
          return (nil, true)
        }
      }

      // レコード作成
      let isForeign =
        pendingBatchReview.map { CloudLogSharingState.sharedToken(in: $0.sourceURL) != nil }
        == true
      let registeredModelCode =
        DeviceLibrary.getIdentifierForDeviceName(registeredWatch) ?? modelCode
      let registeredDesignCap = DeviceLibrary.getCapacity(for: registeredWatch)
      let newRecord = createRecord(
        from: result,
        deviceName: registeredWatch,
        deviceModelCodeOverride: registeredModelCode,
        designCapacityOverride: registeredDesignCap,
        physicalDeviceIDOverride: pendingSourcePhysicalDeviceID,
        allowLocalIdentityTagging: !isForeign
      )

      // レコード保存
      let saved = saveRecord(newRecord)
      clearPendingImportState(clearBatchReview: false)

      return (saved ? newRecord : nil, silent)
    }

    // 登録済みWatchモデルがない場合
    if silent {
      return (nil, true)
    } else {
      // 対話モードではWatch選択画面を表示
      pendingParseResult = result
      showingWatchSelection = true
      return (nil, true)
    }
  }

  /// 通常デバイス（iPhone/iPad）の処理を行う
  private func handleNormalDeviceRecord(
    from result: LogParser.ParseResult,
    deviceName: String,
    modelCode: String?,
    logDate: Date,
    silent: Bool
  ) -> BatteryRecord? {
    let selectionMode = AppSettings.shared.deviceSelectionMode

    // iPhone Air関連は専用の判定（自動/手動）を優先するため、一般的な端末の手動選択をバイパスする
    let isAirOrMagSafe = deviceName == "iPhone Air" || deviceName == "iPhone Air MagSafeバッテリー"

    // 手動モードの場合: ユーザーにデバイス選択を促す
    if selectionMode != .automatic && !silent && !isAirOrMagSafe {
      pendingParseResult = result
      if selectionMode == .preRegistered {
        // 登録済みデバイスがある場合はそこから選択、なければフルリストから選択
        if AppSettings.shared.registeredDevices.isEmpty {
          showingDeviceSelectionFullList = true
        } else {
          showingDeviceSelectionFromRegistered = true
        }
      } else {
        // fullManual: 全端末リストから選択
        showingDeviceSelectionFullList = true
      }
      return nil
    }

    // 自動モード or サイレントモード: 従来の処理
    // 原本再取り込みによる既存レコードの自動修復（DOFU補完・誤日付キャッシュ整理）を試みる
    if let repaired = tryReimportRepair(
      parseResult: result,
      transportRecordID: nil,
      deviceName: deviceName,
      physicalDeviceID: pendingSourcePhysicalDeviceID)
    {
      clearPendingImportState()
      return repaired
    }

    // 補助測定値が欠落した異常なサイクル巻き戻りログは新規保存しない
    if StaleCarryoverRecords.isAnomalousRegressionImport(
      parseResult: result,
      deviceName: deviceName,
      physicalDeviceID: pendingSourcePhysicalDeviceID,
      existingRecords: records)
    {
      clearPendingImportState()
      if !silent {
        DispatchQueue.main.async {
          NotificationCenter.default.post(
            name: NSNotification.Name("ShowImportError"),
            object: nil,
            userInfo: [
              "errorMessage": L10n.string("import_stale_battery_measurement", table: "Home")
            ]
          )
        }
      }
      return nil
    }

    // 重複チェック（設定に応じて。過去分キャッシュ再送ログは重複許可設定でも二重登録しない）
    if (!AppSettings.shared.allowDuplicateRecords || result.isStaleCachedMeasurement),
      let duplicate = duplicateRecord(
        on: logDate, deviceName: deviceName,
        physicalDeviceID: pendingSourcePhysicalDeviceID)
    {
      archivePending(duplicate)
      clearPendingImportState()
      if silent {
        return nil
      } else {
        let errorText =
          result.isStaleCachedMeasurement
          ? L10n.string("import_stale_battery_measurement", table: "Home")
          : L10n.string("duplicate_record", table: "Home")
        // すべてのHomeViewインスタンスにエラーを通知
        DispatchQueue.main.async {
          NotificationCenter.default.post(
            name: NSNotification.Name("ShowImportError"),
            object: nil,
            userInfo: ["errorMessage": errorText]
          )
        }
        return nil
      }
    }

    // レコード作成
    let isForeign =
      pendingBatchReview.map { CloudLogSharingState.sharedToken(in: $0.sourceURL) != nil } == true
    let designCap = DeviceLibrary.getCapacity(for: deviceName)
    let newRecord = createRecord(
      from: result,
      deviceName: deviceName,
      deviceModelCodeOverride: modelCode,
      designCapacityOverride: designCap,
      physicalDeviceIDOverride: pendingSourcePhysicalDeviceID,
      allowLocalIdentityTagging: !isForeign
    )

    // レコード保存
    let saved = saveRecord(newRecord)
    clearPendingImportState(clearBatchReview: false)

    return saved ? newRecord : nil
  }

  /// デバイス選択後にレコードを作成・保存する共通処理（全手動選択経路で修復・異常検知・重複チェックを一貫適用）
  func completeRecordWithSelectedDevice(
    name: String,
    identifier: String?,
    showDetail: Bool = true,
    onSaved: ((BatteryRecord) -> Void)? = nil
  ) {
    guard let result = pendingParseResult else { return }
    guard canContinueBatchReview() else {
      clearPendingImportState()
      return
    }
    let logDate = result.logDate ?? Date()

    // 1. 原本再取り込みによる既存レコードの自動修復を試みる
    if let repaired = tryReimportRepair(
      parseResult: result,
      transportRecordID: nil,
      deviceName: name,
      physicalDeviceID: pendingSourcePhysicalDeviceID)
    {
      if showDetail {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
          NotificationCenter.default.post(
            name: NSNotification.Name("ShowRecordDetail"),
            object: nil,
            userInfo: [
              "logDate": repaired.logDate,
              "deviceName": repaired.deviceName,
            ]
          )
        }
      }
      clearPendingImportState()
      return
    }

    // 2. 補助測定値が欠落した異常なサイクル巻き戻りログは新規保存しない
    if StaleCarryoverRecords.isAnomalousRegressionImport(
      parseResult: result,
      deviceName: name,
      physicalDeviceID: pendingSourcePhysicalDeviceID,
      existingRecords: records)
    {
      DispatchQueue.main.async {
        NotificationCenter.default.post(
          name: NSNotification.Name("ShowImportError"),
          object: nil,
          userInfo: [
            "errorMessage": L10n.string("import_stale_battery_measurement", table: "Home")
          ]
        )
      }
      clearPendingImportState()
      return
    }

    // 3. 重複チェック（過去分キャッシュ再送ログは重複許可設定でも二重登録しない）
    if (!AppSettings.shared.allowDuplicateRecords || result.isStaleCachedMeasurement),
      let duplicate = duplicateRecord(
        on: logDate, deviceName: name,
        physicalDeviceID: pendingSourcePhysicalDeviceID)
    {
      archivePending(duplicate)
      let errorText =
        result.isStaleCachedMeasurement
        ? L10n.string("import_stale_battery_measurement", table: "Home")
        : L10n.string("duplicate_record", table: "Home")
      DispatchQueue.main.async {
        NotificationCenter.default.post(
          name: NSNotification.Name("ShowImportError"),
          object: nil,
          userInfo: ["errorMessage": errorText]
        )
      }
      clearPendingImportState()
      return
    }

    let isForeign =
      pendingBatchReview.map { CloudLogSharingState.sharedToken(in: $0.sourceURL) != nil } == true
    let modelCode = identifier ?? DeviceLibrary.getIdentifierForDeviceName(name)
    let record = createRecord(
      from: result,
      deviceName: name,
      deviceModelCodeOverride: modelCode,
      designCapacityOverride: DeviceLibrary.getCapacity(for: name),
      physicalDeviceIDOverride: pendingSourcePhysicalDeviceID,
      allowLocalIdentityTagging: !isForeign
    )

    guard saveRecord(record) else { clearPendingImportState(); return }

    onSaved?(record)

    // 詳細画面を表示
    if showDetail {
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
        NotificationCenter.default.post(
          name: NSNotification.Name("ShowRecordDetail"),
          object: nil,
          userInfo: [
            "logDate": record.logDate,
            "deviceName": record.deviceName,
          ]
        )
      }
    }

    clearPendingImportState(clearBatchReview: false)
  }
}

// MARK: - ログ処理
extension HomeView {
  /// ログテキストを非同期で解析・処理する
  func processLogTextAsync(
    _ text: String, silent: Bool = false, contentHash: Int? = nil,
    physicalDeviceID: UUID? = nil, original: Data? = nil, filename: String? = nil,
    review: PendingBatchReview? = nil
  ) {
    let protection = RawArchiveBackgroundTask()
    isProcessing = true

    let enableValidation = AppSettings.shared.enableCapacityValidation
    let threshold = AppSettings.shared.capacityValidationThreshold

    Task {
      let initial = await DeviceCatalogImportResolver.parse(
        text: text, validation: enableValidation, threshold: threshold)
      let parseResult = await DeviceCatalogImportResolver.resolve(
        initial, text: text, validation: enableValidation, threshold: threshold)

      DispatchQueue.main.async {
        isProcessing = false

        // 処理完了を通知（MochiLogAppのフラグをリセットするため）
        if let hash = contentHash {
          NotificationCenter.default.post(
            name: NSNotification.Name("SharedLogProcessingCompleted"),
            object: nil,
            userInfo: ["contentHash": hash]
          )

          // HomeViewのprocessingContentHashesからも削除
          HomeView.processingLock.lock()
          HomeView.processingContentHashes.remove(hash)
          HomeView.processingLock.unlock()
        }

        // UI更新（アラート表示や画面遷移）のために少し遅延させる
        // iPadではOverlayが消えるのと遷移が競合すると詳細画面が開かないことがあるため
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
          defer { protection.end() }
          self.rawLogSaveFailed = false
          self.pendingBatchReview = review
          self.pendingRawLogData = original ?? Data(text.utf8)
          self.pendingRawLogFilename = filename ?? "Analytics-\(UUID().uuidString).ips"
          self.pendingRawLogSource = review.map { archiveSource($0.sourceURL) } ?? (silent ? "silent" : "manual")
          self.pendingSourcePhysicalDeviceID = physicalDeviceID
          if !silent {
            // Normal interactive flow: existing behavior
            if let newRecord = self.addRecordFromParseResult(parseResult) {
              // 0.5秒遅延してから通知を送信（SwiftDataの更新を待つ）
              DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                NotificationCenter.default.post(
                  name: NSNotification.Name("ShowRecordDetail"),
                  object: nil,
                  userInfo: [
                    "logDate": newRecord.logDate,
                    "deviceName": newRecord.deviceName,
                  ]
                )
              }
            }
            return
          }

          // Silent mode flow（前回の未完了バッチ確認状態が混入しないよう明示クリア）
          self.pendingBatchReview = nil
          self.handleSilentImport(parseResult)
          if !self.rawLogSaveFailed { self.clearPendingImportState() }
        }
      }
    }
  }

  /// サイレントインポート処理（共有シートからのバックグラウンド処理）
  func handleSilentImport(_ parseResult: LogParser.ParseResult) {
    // 基本的なバリデーション
    let canCreate =
      (parseResult.failureDescription == nil)
      && (parseResult.logDate != nil) && (parseResult.cycleCount != nil)
      && (parseResult.nominalCapacity != nil) && (parseResult.rawCapacity != nil)

    if !canCreate {
      SettingsRedirectHelper.redirectToPrivacyAnalytics()
      return
    }

    // 容量不一致チェック
    if parseResult.isCapacityMismatch && AppSettings.shared.mismatchBehavior == .error {
      SettingsRedirectHelper.redirectToPrivacyAnalytics()
      return
    }

    // デバイス名解決
    let (baseDeviceName, baseModelCode) = resolveDeviceName(from: parseResult)
    let (deviceName, modelCode, _) = checkAndApplyMagSafeBattery(
      from: parseResult,
      deviceName: baseDeviceName,
      modelCode: baseModelCode,
      silent: true
    )
    guard let logDate = parseResult.logDate else { return }

    // Watch判定と処理
    if isWatchDevice(parseResult: parseResult, deviceName: deviceName) {
      let (_, shouldReturn) = handleWatchRecord(
        from: parseResult,
        deviceName: deviceName,
        modelCode: modelCode,
        logDate: logDate,
        silent: true
      )
      if shouldReturn { finishSilentImport() }
      return
    }

    // 通常デバイス処理
    _ = handleNormalDeviceRecord(
      from: parseResult,
      deviceName: deviceName,
      modelCode: modelCode,
      logDate: logDate,
      silent: true
    )
    finishSilentImport()
  }

  private func finishSilentImport() {
    let write = silentArchive
    silentArchive = nil
    guard !rawLogSaveFailed else { return }
    Task {
      do {
        try await write?.value
        SettingsRedirectHelper.redirectToPrivacyAnalytics()
      } catch {
        RawLogArchiveStore.shared.reportFailure()
      }
    }
  }

  /// 解析結果からレコードを追加する（対話的なフロー用）
  func addRecordFromParseResult(_ result: LogParser.ParseResult) -> BatteryRecord? {
    // エラーログが保存され、かつデバッグポップアップ設定がONの場合は、
    // 既に「ログを保存しました」アラートが出ているため、解析エラーのアラートは出さない
    if result.hasErrorSaved && AppSettings.shared.showPopupOnLoad {
      return nil
    }

    // バリデーション
    guard result.failureDescription == nil,
      let logDate = result.logDate,
      result.cycleCount != nil,
      result.nominalCapacity != nil,
      result.rawCapacity != nil
    else {
      DispatchQueue.main.async {
        NotificationCenter.default.post(
          name: NSNotification.Name("ShowImportError"),
          object: nil,
          userInfo: [
            "errorMessage": result.failureDescription ?? L10n.string("parse_error", table: "Home")
          ]
        )
      }
      return nil
    }

    // 容量不一致チェック
    if result.isCapacityMismatch {
      if AppSettings.shared.mismatchBehavior == .error {
        DispatchQueue.main.async {
          NotificationCenter.default.post(
            name: NSNotification.Name("ShowImportError"),
            object: nil,
            userInfo: ["errorMessage": L10n.string("capacity_mismatch_error", table: "Home")]
          )
        }
        return nil
      } else {
        pendingParseResult = result
        showingMismatchAlert = true
        return nil
      }
    }

    // デバイス名解決
    let (baseDeviceName, baseModelCode) = resolveDeviceName(from: result)
    let (deviceName, modelCode, needsMagSafeSelection) = checkAndApplyMagSafeBattery(
      from: result,
      deviceName: baseDeviceName,
      modelCode: baseModelCode,
      silent: false
    )

    if baseDeviceName == "Unknown"
      && !isWatchDevice(parseResult: result, deviceName: baseDeviceName)
    {
      pendingParseResult = result
      showingDeviceSelectionFullList = true
      return nil
    }

    if needsMagSafeSelection {
      pendingParseResult = result
      showingMagSafeSelection = true
      return nil
    }

    // Watch判定と処理
    if isWatchDevice(parseResult: result, deviceName: deviceName) {
      let (record, _) = handleWatchRecord(
        from: result,
        deviceName: deviceName,
        modelCode: modelCode,
        logDate: logDate,
        silent: false
      )
      return record
    }

    // 通常デバイス処理
    return handleNormalDeviceRecord(
      from: result,
      deviceName: deviceName,
      modelCode: modelCode,
      logDate: logDate,
      silent: false
    )
  }
}

// MARK: - 共有メニューバッチ処理（並列）
extension HomeView {

  /// One consumer owns all batches, including files arriving while parsing is in flight.
  @MainActor
  func consumeSharedImports() async {
    let queue = SharedImportQueue.shared
    guard queue.begin() else {
      if queue.isConsuming && queue.shouldPresentResults { showingBatchResults = true }
      return
    }
    let protection = RawArchiveBackgroundTask()
    defer {
      protection.end()
      queue.finish()
      if AppSettings.shared.rawLogArchiveEnabled && !protection.expired {
        RawLogArchiveStore.shared.scheduleMaintenance()
      }
    }
    isProcessing = true
    defer { isProcessing = false }
    batchImportResults = []
    showingBatchResults = queue.shouldPresentResults
    let validation = AppSettings.shared.enableCapacityValidation
    let threshold = AppSettings.shared.capacityValidationThreshold
    var processedCount = 0
    while true {
      let urls = queue.takeNext()
      if urls.isEmpty { break }
      if queue.shouldPresentResults { showingBatchResults = true }
      let offset = batchImportResults.count
      batchImportResults += urls.enumerated().map { index, url in
        FileImportResult(
          id: offset + index, filename: url.lastPathComponent,
          parsedDate: nil, deviceName: nil, rawText: nil, status: .processing, errorMessage: nil)
      }
      queue.updateProgress(completed: processedCount, total: batchImportResults.count)
      // A bounded window avoids holding dozens of large analytics logs in memory.
      for start in stride(from: 0, to: urls.count, by: 2) {
        let end = min(start + 2, urls.count)
        let chunkInputs = (start..<end).map { index in
          (index: index, url: urls[index], physicalDeviceID: queue.physicalDeviceID(for: urls[index]))
        }
        let parsed = await withTaskGroup(of: (Int, String?, LogParser.ParseResult?, UUID?, Data?).self) {
          group in
          for input in chunkInputs {
            group.addTask {
              await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                  let started = ProcessInfo.processInfo.systemUptime
                  let original = try? LogTextReader.readOriginal(input.url)
                  let text = original?.text
                  let result = text.map {
                    LogParser.parse(
                      text: $0, enableValidation: validation, validationThreshold: threshold)
                  }
                  // バックグラウンドで SHA-256 ダイジェストを算出し、メインスレッドでの再読込を回避する
                  let transportID: UUID? = input.physicalDeviceID.flatMap { origin in
                    guard let bytes = original?.bytes
                    else { return nil }
                    let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }
                      .joined()
                    return CloudSharedLogToken.recordID(origin: origin, digest: digest)
                  }
                  if #available(iOS 17, *), input.url.pathComponents.contains("MacTransferInbox") {
                    let message =
                      "Import trace: parsed \(input.url.lastPathComponent), elapsedMs=\(Int((ProcessInfo.processInfo.systemUptime - started) * 1000)), readable=\(text != nil), parsed=\(result != nil), staleCached=\(result?.isStaleCachedMeasurement ?? false)"
                    Task { @MainActor in MacTransferManager.appendDebugEvent(message) }
                  }
                  continuation.resume(returning: (input.index, text, result, transportID, original?.bytes))
                }
              }
            }
          }
          var values: [(Int, String?, LogParser.ParseResult?, UUID?, Data?)] = []
          for await value in group { values.append(value) }
          return values.sorted { $0.0 < $1.0 }
        }
        // Deterministic insertion makes duplicate handling independent of parse completion order.
        for (index, text, parsedResult, transportRecordID, original) in parsed {
          if protection.expired && UIApplication.shared.applicationState != .active {
            queue.pause(remaining: urls[index...])
            return
          }
          let id = offset + index
          let url = urls[index]
          var archiveFailed = false
          if let text, let parsedResult, let original {
            let parsedResult = await DeviceCatalogImportResolver.resolve(
              parsedResult, text: text, validation: validation, threshold: threshold)
            let foreignSource = CloudLogSharingState.sharedToken(in: url) != nil
            if foreignSource { await CloudLogSharingState.shared.ensureScope() }
            var item = processBatchItem(
              id: id, parseResult: parsedResult,
              filename: url.lastPathComponent, rawText: text,
              physicalDeviceID: queue.physicalDeviceID(for: url),
              transportRecordID: transportRecordID,
              foreignSource: foreignSource,
              importAllowed: CloudLogSharingState.allowsImport(url))
            if let record = item.archiveRecord {
              do {
                try await RawLogArchiveStore.shared.enqueueArchive(
                  rawData: original, filename: item.filename, record: record,
                  source: archiveSource(url), physicalDeviceID: queue.physicalDeviceID(for: url)
                )?.value
              } catch {
                archiveFailed = true
                item = FileImportResult(id: id, filename: item.filename, parsedDate: record.logDate,
                  deviceName: record.deviceName, rawText: nil, status: .error,
                  errorMessage: L10n.string("raw_archive_error", table: "Settings"))
              }
              item.archiveRecord = nil
            }
            if item.status == .needsReview {
              item.reviewBytes = original
              item.rawText = nil
            }
            item.sourceURL = url
            item.transportRecordID = transportRecordID
            if let date = parsedResult.logDate, let cycles = parsedResult.cycleCount,
              let nominal = parsedResult.nominalCapacity, let raw = parsedResult.rawCapacity
            {
              item.reviewSignature = BatchReviewSignature(
                logDate: date,
                cycleCount: cycles, nominalCapacity: nominal, rawCapacity: raw,
                physicalDeviceID: item.physicalDeviceID)
            }
            batchImportResults[id] = item
          } else {
            batchImportResults[id] = FileImportResult(
              id: id, filename: url.lastPathComponent,
              parsedDate: nil, deviceName: nil, rawText: nil, status: .error,
              errorMessage: L10n.string("file_read_error", table: "Home"), sourceURL: url)
          }
          let status = batchImportResults[id].status
          if #available(iOS 17, *), url.pathComponents.contains("MacTransferInbox") {
            let result = batchImportResults[id]
            MacTransferManager.shared.recordImportOutcome(
              filename: result.filename,
              status: String(describing: status), logDate: result.parsedDate,
              detail: result.errorMessage, sourceURL: url)
          }
          let isMacTransferFile = url.pathComponents.contains("MacTransferInbox")
          // Share Extension 由来の .error は手動確認で復元不可のため Review/ へ残さずクリーンアップする
          let shouldConsume =
            status == .success || status == .duplicate || (!isMacTransferFile && status == .error)
          if archiveFailed || status == .needsReview {
            queue.releaseForRetry(url)
          } else {
            queue.acknowledge(url, saved: shouldConsume)
          }
          processedCount += 1
          queue.updateProgress(completed: processedCount, total: batchImportResults.count)
        }
      }
    }
    if !queue.shouldPresentResults {
      if batchImportResults.contains(where: { $0.status == .needsReview || $0.status == .error }) {
        showingBatchResults = true
      } else if queue.shouldOpenDetail {
        if batchImportResults.count == 1,
          let result = batchImportResults.first,
          let date = result.parsedDate, let name = result.deviceName,
          let record = records.first(where: {
            $0.deviceName == name && abs($0.logDate.timeIntervalSince(date)) < 1.0
          })
        {
          isProcessing = false
          showRecordDetail(record)
        } else {
          showingBatchResults = true
        }
      } else {
        SettingsRedirectHelper.redirectToPrivacyAnalytics()
      }
    }
  }

  /// 手動確認したファイルは、記録の永続化と原本保管の両方が完了してから消費する。
  @MainActor
  func finishBatchReviewIfSaved(in updatedRecords: [BatteryRecord], confirmed: BatteryRecord? = nil) {
    guard let pending = pendingBatchReview, canContinueBatchReview() else { return }
    let expectedID: UUID? =
      pending.expectedRecordID
      ?? pending.signature.physicalDeviceID.flatMap { origin in
        guard let bytes = try? Data(contentsOf: pending.sourceURL, options: .mappedIfSafe) else {
          return nil
        }
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        return CloudSharedLogToken.recordID(origin: origin, digest: digest)
      }
    guard let record = updatedRecords.first(where: { candidate in
      if let confirmed { return candidate.id == confirmed.id }
      return (!pending.existingRecordIDs.contains(candidate.id) || candidate.id == expectedID)
        && pending.signature.matches(candidate)
    }) else { return }
    // 保存中のレコード通知による二重受付を防ぎ、原本の受領確定は保存後に行う。
    let write: Task<Void, Error>?
    do {
      if AppSettings.shared.rawLogArchiveEnabled {
        let bytes = try pending.original ?? Data(contentsOf: pending.sourceURL)
        write = RawLogArchiveStore.shared.enqueueArchive(
          rawData: bytes, filename: pending.sourceURL.lastPathComponent, record: record,
          source: archiveSource(pending.sourceURL), physicalDeviceID: pending.signature.physicalDeviceID)
      } else {
        write = nil
      }
    } catch {
      rawLogSaveFailed = true
      RawLogArchiveStore.shared.reportFailure()
      return
    }
    pendingBatchReview = nil
    let sourceURL = pending.sourceURL
    let logDate = pending.signature.logDate
    Task {
      do {
        try await write?.value
        acknowledgeReview(sourceURL, logDate: logDate)
      } catch {
        SharedImportQueue.shared.releaseForRetry(sourceURL)
        RawLogArchiveStore.shared.reportFailure()
      }
    }
  }

  private func acknowledgeReview(_ sourceURL: URL, logDate: Date) {
    if #available(iOS 17, *), sourceURL.pathComponents.contains("MacTransferInbox") {
      MacTransferManager.shared.recordImportOutcome(
        filename: sourceURL.lastPathComponent,
        status: "success", logDate: logDate, detail: "manual review saved",
        sourceURL: sourceURL)
    }
    SharedImportQueue.shared.acknowledge(sourceURL, saved: true)
    if let index = batchImportResults.firstIndex(where: { $0.sourceURL == sourceURL }) {
      let item = batchImportResults[index]
      batchImportResults[index] = FileImportResult(
        id: item.id, filename: item.filename,
        parsedDate: item.parsedDate, deviceName: item.deviceName, rawText: nil,
        status: .success, errorMessage: nil, physicalDeviceID: item.physicalDeviceID)
    }
  }

  /// 原本ログ再取り込み時に既存レコードの修復（DOFU補完・過去キャッシュ誤日付整理）を試み、
  /// 修復が実行された場合は対応するレコードを返す
  private func tryReimportRepair(
    parseResult: LogParser.ParseResult,
    transportRecordID: UUID?,
    deviceName: String?,
    physicalDeviceID: UUID?
  ) -> BatteryRecord? {
    // 手動確認を経た転送ログも、同じ原本の片セル記録を差し替えられるようにする。
    let reviewID: UUID? = pendingBatchReview.flatMap { review in
      guard parseResult.batteryCells.count >= 2,
        review.signature.physicalDeviceID == physicalDeviceID,
        review.signature.logDate == parseResult.logDate,
        review.signature.cycleCount == parseResult.cycleCount,
        review.signature.nominalCapacity == parseResult.nominalCapacity,
        review.signature.rawCapacity == parseResult.rawCapacity
      else { return nil }
      return review.expectedRecordID
    }
    guard
      let outcome = try? LogReimportRepair.attemptRepair(
        parseResult: parseResult,
        transportRecordID: transportRecordID ?? reviewID,
        deviceName: deviceName,
        physicalDeviceID: physicalDeviceID,
        in: dataStore)
    else { return nil }
    switch outcome {
    case .repairedFirstUseDate(let record), .relocatedStaleRecord(let record):
      archivePending(record)
      return record
    case .removedStaleDuplicate(_, let keptOriginal):
      archivePending(keptOriginal)
      return keptOriginal
    case .removedBrokenRecordForReimport, .alreadyUpToDate, .noMatch:
      return nil
    }
  }

  /// バッチ処理の1件を判定・保存して FileImportResult を返す
  /// UIモーダル（アラート・シート）は一切出さない
  @MainActor
  private func processBatchItem(
    id: Int,
    parseResult: LogParser.ParseResult,
    filename: String,
    rawText: String,
    physicalDeviceID: UUID? = nil,
    transportRecordID: UUID? = nil, foreignSource: Bool = false, importAllowed: Bool = true
  ) -> FileImportResult {
    guard importAllowed else {
      return FileImportResult(
        id: id, filename: filename, parsedDate: parseResult.logDate,
        deviceName: nil, rawText: nil, status: .error,
        errorMessage: L10n.string("cloud_sharing_unavailable", table: "Settings"))
    }
    // 片セル記録の削除は、容量検証と機種選択が完了した後の修復処理まで待つ。
    if let transportRecordID,
      let existing = dataStore.recordsDescending.first(where: { $0.id == transportRecordID }),
      parseResult.batteryCells.count < 2 || !existing.batteryCells.isEmpty
    {
      do {
        let outcome = try LogReimportRepair.attemptRepair(
          parseResult: parseResult,
          transportRecordID: transportRecordID,
          deviceName: nil,
          physicalDeviceID: physicalDeviceID,
          in: dataStore)
        switch outcome {
        case .repairedFirstUseDate(let record):
          if #available(iOS 17, *) {
            MacTransferManager.appendDebugEvent(
              "Reimport repair: restored firstUseDate for \(filename), record=\(record.id.uuidString)"
            )
          }
          return FileImportResult(
            id: id, filename: filename, parsedDate: record.logDate,
            deviceName: record.deviceName, rawText: nil, status: .success, errorMessage: nil, archiveRecord: record)
        case .removedStaleDuplicate(let deletedID, let keptOriginal):
          if #available(iOS 17, *) {
            MacTransferManager.appendDebugEvent(
              "Reimport repair: removed stale cached record \(deletedID.uuidString) for \(filename), kept=\(keptOriginal.id.uuidString)"
            )
          }
          return FileImportResult(
            id: id, filename: filename, parsedDate: keptOriginal.logDate,
            deviceName: keptOriginal.deviceName, rawText: nil, status: .success, errorMessage: nil, archiveRecord: keptOriginal)
        case .relocatedStaleRecord(let record):
          if #available(iOS 17, *) {
            MacTransferManager.appendDebugEvent(
              "Reimport repair: corrected stale cached logDate for \(filename), record=\(record.id.uuidString)"
            )
          }
          return FileImportResult(
            id: id, filename: filename, parsedDate: record.logDate,
            deviceName: record.deviceName, rawText: nil, status: .success, errorMessage: nil, archiveRecord: record)
        case .removedBrokenRecordForReimport(let deletedIDs):
          // 破損していた旧レコードを削除済みのため、そのまま通常保存パスへ進み正常値で差し替える
          if #available(iOS 17, *) {
            MacTransferManager.appendDebugEvent(
              "Reimport repair: removed broken record(s) \(deletedIDs.map(\.uuidString).joined(separator: ",")) for \(filename); proceeding to save valid replacement"
            )
          }
          break
        case .alreadyUpToDate(let record):
          return FileImportResult(
            id: id, filename: filename, parsedDate: record.logDate,
            deviceName: record.deviceName, rawText: nil, status: .duplicate, errorMessage: nil, archiveRecord: record)
        case .noMatch:
          // 既存の transportRecordID が残っている場合のみ重複として扱い、削除済みなら通常保存へ進む
          if dataStore.recordsDescending.contains(where: { $0.id == transportRecordID }) {
            return FileImportResult(
              id: id, filename: filename, parsedDate: parseResult.logDate,
              deviceName: existing.deviceName, rawText: nil, status: .duplicate, errorMessage: nil, archiveRecord: existing)
          }
          break
        }
      } catch {
        return FileImportResult(
          id: id, filename: filename, parsedDate: parseResult.logDate,
          deviceName: nil, rawText: rawText, status: .error,
          errorMessage: error.localizedDescription)
      }
    }

    // 基本バリデーション（必須フィールドの確認）
    guard parseResult.failureDescription == nil,
      let logDate = parseResult.logDate,
      parseResult.cycleCount != nil,
      parseResult.nominalCapacity != nil,
      parseResult.rawCapacity != nil
    else {
      return FileImportResult(
        id: id,
        filename: filename,
        parsedDate: parseResult.logDate,
        deviceName: nil,
        rawText: rawText,
        status: .error,
        errorMessage: parseResult.failureDescription ?? L10n.string("parse_error", table: "Home")
      )
    }

    // 容量不一致チェック（エラーモード時のみブロック）
    if parseResult.isCapacityMismatch && AppSettings.shared.mismatchBehavior == .error {
      return FileImportResult(
        id: id,
        filename: filename,
        parsedDate: logDate,
        deviceName: nil,
        rawText: rawText,
        status: .error,
        errorMessage: L10n.string("capacity_mismatch_error", table: "Home")
      )
    }

    if parseResult.isCapacityMismatch {
      return FileImportResult(
        id: id, filename: filename, parsedDate: logDate,
        deviceName: nil, rawText: rawText, status: .needsReview,
        errorMessage: L10n.string("capacity_mismatch_error", table: "Home"),
        physicalDeviceID: physicalDeviceID)
    }

    // デバイス名解決
    let (baseDeviceName, baseModelCode) = resolveDeviceName(
      from: parseResult,
      sourceID: physicalDeviceID, foreignSource: foreignSource)
    let (resolvedName, resolvedModelCode, needsMagSafeSelection) = checkAndApplyMagSafeBattery(
      from: parseResult,
      deviceName: baseDeviceName,
      modelCode: baseModelCode,
      silent: false  // バッチ処理でもユーザーへの確認（needsReview）を行うためにfalseを指定
    )

    if needsMagSafeSelection {
      return FileImportResult(
        id: id,
        filename: filename,
        parsedDate: logDate,
        deviceName: baseDeviceName,
        rawText: rawText,
        status: .needsReview,
        errorMessage: nil,
        physicalDeviceID: physicalDeviceID
      )
    }

    var actualDeviceName = resolvedName
    var actualModelCode = resolvedModelCode

    // Apple Watch の処理
    if isWatchDevice(parseResult: parseResult, deviceName: actualDeviceName) {
      let sourceWatch =
        foreignSource
        ? physicalDeviceID.flatMap { pid in
          records.first(where: { $0.physicalDeviceID == pid })?.deviceName
        }
        : automaticRegisteredWatch()
      if sourceWatch == nil {
        // The interactive import below owns registration and model selection.
        return FileImportResult(
          id: id,
          filename: filename,
          parsedDate: logDate,
          deviceName: actualDeviceName,
          rawText: rawText,
          status: .needsReview,
          errorMessage: nil,
          physicalDeviceID: physicalDeviceID
        )
      } else if let watch = sourceWatch {
        actualDeviceName = watch
        actualModelCode = DeviceLibrary.getIdentifierForDeviceName(watch) ?? actualModelCode
      }
    } else {
      if actualDeviceName == "Unknown" {
        return FileImportResult(
          id: id, filename: filename, parsedDate: logDate,
          deviceName: nil, rawText: rawText, status: .needsReview,
          errorMessage: L10n.string("log_source_model_unknown", table: "Home"),
          physicalDeviceID: physicalDeviceID)
      }
      // iPhone/iPad など通常デバイスの処理
      let selectionMode = AppSettings.shared.deviceSelectionMode
      if selectionMode != .automatic {
        // 手動選択モードの場合はユーザーに選ばせるため手動インポートへ
        return FileImportResult(
          id: id,
          filename: filename,
          parsedDate: logDate,
          deviceName: actualDeviceName,
          rawText: rawText,
          status: .needsReview,
          errorMessage: nil,
          physicalDeviceID: physicalDeviceID
        )
      }
    }

    // Mac transfer assigns the host iPhone and each proxied Watch distinct IDs.
    let sourcePhysicalID = physicalDeviceID

    // 既存レコード（手動インポート等のランダムUUID含む）に対する再取り込み修復を試みる
    do {
      let repairOutcome = try LogReimportRepair.attemptRepair(
        parseResult: parseResult,
        transportRecordID: transportRecordID,
        deviceName: actualDeviceName,
        physicalDeviceID: sourcePhysicalID,
        in: dataStore)
      switch repairOutcome {
      case .repairedFirstUseDate(let record), .relocatedStaleRecord(let record):
        return FileImportResult(
          id: id, filename: filename, parsedDate: record.logDate,
          deviceName: record.deviceName, rawText: nil, status: .success, errorMessage: nil, archiveRecord: record)
      case .removedStaleDuplicate(_, let keptOriginal):
        return FileImportResult(
          id: id, filename: filename, parsedDate: keptOriginal.logDate,
          deviceName: keptOriginal.deviceName, rawText: nil, status: .success, errorMessage: nil, archiveRecord: keptOriginal)
      case .removedBrokenRecordForReimport(let deletedIDs):
        if #available(iOS 17, *) {
          MacTransferManager.appendDebugEvent(
            "Reimport repair: removed broken record(s) \(deletedIDs.map(\.uuidString).joined(separator: ",")) for \(filename); proceeding to save valid replacement"
          )
        }
        break
      case .alreadyUpToDate(let record):
        return FileImportResult(
          id: id, filename: filename, parsedDate: record.logDate,
          deviceName: record.deviceName, rawText: nil, status: .duplicate, errorMessage: nil, archiveRecord: record)
      case .noMatch:
        break
      }
    } catch {
      return FileImportResult(
        id: id, filename: filename, parsedDate: logDate,
        deviceName: actualDeviceName, rawText: rawText, status: .error,
        errorMessage: error.localizedDescription)
    }

    // 補助測定値が欠落した異常なサイクル巻き戻りログは保存せずスキップする
    // （PC自動転送・一括取り込みで無限再送やエラー割り込みを起こさないよう duplicate 扱いとする）
    if StaleCarryoverRecords.isAnomalousRegressionImport(
      parseResult: parseResult,
      deviceName: actualDeviceName,
      physicalDeviceID: sourcePhysicalID,
      existingRecords: records)
    {
      if #available(iOS 17, *) {
        MacTransferManager.appendDebugEvent(
          "Skipped anomalous cycle regression log for \(actualDeviceName): \(filename)"
        )
      }
      return FileImportResult(
        id: id, filename: filename, parsedDate: logDate,
        deviceName: actualDeviceName, rawText: nil, status: .duplicate,
        errorMessage: nil)
    }

    // 同一端末のタグ付き記録を優先して重複判定する。
    // 過去分キャッシュ再送ログは重複許可設定がオンでも本来の日付の既存記録と重複させない。
    if (!AppSettings.shared.allowDuplicateRecords || parseResult.isStaleCachedMeasurement),
      let duplicate = duplicateRecord(
        on: logDate, deviceName: actualDeviceName,
        physicalDeviceID: sourcePhysicalID)
    {
      return FileImportResult(
        id: id, filename: filename, parsedDate: logDate,
        deviceName: actualDeviceName, rawText: nil, status: .duplicate,
        errorMessage: nil, archiveRecord: duplicate)
    }

    // A same-model legacy entry cannot be assigned to this physical device
    // automatically. Leave the incoming log for user review.
    if sourcePhysicalID != nil,
      let legacy = matchingLegacyRecord(parseResult, deviceName: actualDeviceName)
    {
      return FileImportResult(
        id: id, filename: filename, parsedDate: logDate,
        deviceName: actualDeviceName, rawText: nil, status: .duplicate,
        errorMessage: nil, archiveRecord: legacy)
    }
    if sourcePhysicalID != nil,
      hasAmbiguousLegacyRecord(on: logDate, deviceName: actualDeviceName)
    {
      return FileImportResult(
        id: id, filename: filename, parsedDate: logDate,
        deviceName: actualDeviceName, rawText: rawText, status: .needsReview,
        errorMessage: L10n.language == "ja"
          ? "同じ日付の旧記録があり、別のログか確認が必要です"
          : "An older record exists for this date; confirm this is a different log",
        physicalDeviceID: physicalDeviceID)
    }

    // レコード作成・保存
    let designCap = DeviceLibrary.getCapacity(for: actualDeviceName)
    let record = createRecord(
      from: parseResult,
      deviceName: actualDeviceName,
      deviceModelCodeOverride: actualModelCode,
      designCapacityOverride: designCap,
      idOverride: transportRecordID,
      physicalDeviceIDOverride: sourcePhysicalID,
      allowLocalIdentityTagging: !foreignSource
    )
    dataStore.insert(record)
    do {
      try dataStore.saveChanges()
    } catch {
      return FileImportResult(
        id: id, filename: filename, parsedDate: logDate,
        deviceName: actualDeviceName, rawText: rawText, status: .error,
        errorMessage: error.localizedDescription)
    }

    return FileImportResult(
      id: id,
      filename: filename,
      parsedDate: logDate,
      deviceName: actualDeviceName,
      rawText: nil,
      status: .success,
      errorMessage: nil, archiveRecord: record
    )
  }
}
