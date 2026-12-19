import UIKit
import XCTest

final class LanguageAndLayoutTests: XCTestCase {
  private var app: XCUIApplication!

  // 撮影と設定画面のテストで同じタブ名を使う。
  private let screenTitles:
    [String: (sample: String, details: String, analytics: String, settings: String)] = [
      "en": ("View Sample Data", "Details", "Analytics", "Settings"),
      "ja": ("サンプルデータを見る", "詳細", "分析", "設定"),
      "zh-Hans": ("查看示例数据", "详情", "分析", "设置"),
      "zh-Hant": ("檢視範例資料", "詳細資訊", "分析", "設定"),
      "ko": ("샘플 데이터 보기", "세부 정보", "분석", "설정"),
      "es": ("Ver datos de ejemplo", "Detalles", "Análisis", "Ajustes"),
      "fr": ("Voir les données d’exemple", "Détails", "Analyse", "Réglages"),
      "de": ("Beispieldaten ansehen", "Details", "Analyse", "Einstellungen"),
      "pt-BR": ("Ver dados de exemplo", "Detalhes", "Análise", "Ajustes"),
      "vi": ("Xem dữ liệu mẫu", "Chi tiết", "Phân tích", "Cài đặt"),
      "th": ("ดูข้อมูลตัวอย่าง", "รายละเอียด", "การวิเคราะห์", "การตั้งค่า"),
      "tr": ("Örnek verileri görüntüle", "Ayrıntılar", "Analiz", "Ayarlar"),
    ]

  private let cancelTitles = [
    "en": "Cancel", "ja": "キャンセル", "de": "Abbrechen", "es": "Cancelar",
    "fr": "Annuler", "ko": "취소", "zh-Hans": "取消", "zh-Hant": "取消",
    "pt-BR": "Cancelar", "vi": "Hủy", "th": "ยกเลิก", "tr": "Vazgeç",
  ]

  private var testLanguages: [String] { screenTitles.keys.sorted() }

  override func setUpWithError() throws {
    continueAfterFailure = false
    app = XCUIApplication()
    app.launchArguments = [
      "-hasCompletedTutorial", "YES", "-iCloudSyncEnabled", "NO",
      "-LastKnownAppVersion", "3.1.1", "-showPopupOnLoad", "NO",
      "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
    ]
  }

  override func tearDownWithError() throws {
    XCUIDevice.shared.orientation = .portrait
    app.terminate()
  }

  // 既存の実行スクリプトに合わせて InEightLanguages の名前を維持し、全12言語を検証する。
  func testHomeRecordMultipleDeletionInEightLanguages() {
    let deleteTitles = [
      "en": "Delete", "ja": "削除", "de": "Löschen", "es": "Eliminar",
      "fr": "Supprimer", "ko": "삭제", "zh-Hans": "删除", "zh-Hant": "刪除",
      "pt-BR": "Apagar", "vi": "Xóa", "th": "ลบ", "tr": "Sil",
    ]
    let ids = [
      "10000000-0000-0000-0000-000000000001",
      "20000000-0000-0000-0000-000000000002", "30000000-0000-0000-0000-000000000003",
    ]
    for language in testLanguages {
      // The existing fixture creates a fresh in-memory store. User records and
      // iCloud data are never deleted by this UI test.
      app.launchEnvironment["MOCHI_DUPLICATE_REVIEW_TEST"] = "1"
      app.launchArguments = [
        "-hasCompletedTutorial", "YES", "-showPopupOnLoad", "NO",
        "-showingSampleData", "NO", "-allowDuplicateRecords", "YES", "-iCloudSyncEnabled", "NO",
        "-appLanguage", language, "-AppleLanguages", "(\(language))", "-selectedTabIndex", "0",
        "-LastKnownAppVersion", "4.0.0", "-pcAutomaticCollectionEnabled", "NO",
        "-localAutomaticCollectionEnabled", "NO",
      ]
      app.launch()
      let begin = app.buttons["home.selection.begin"]
      XCTAssertTrue(begin.waitForExistence(timeout: 15), app.debugDescription)
      begin.tap()
      let rows = ids.map { app.buttons["home.record.\($0)"] }
      for row in rows { XCTAssertTrue(row.waitForExistence(timeout: 5), app.debugDescription) }
      let deleteSelection = app.buttons["home.selection.delete"]
      XCTAssertTrue(deleteSelection.exists && !deleteSelection.isEnabled)
      rows[0].tap()
      rows[2].tap()
      XCTAssertTrue(deleteSelection.isEnabled)
      XCTAssertTrue(app.staticTexts["home.selection.count"].label.contains("2"))
      screenshot("Home selected records \(language)")
      deleteSelection.tap()
      let confirmation = app.alerts.firstMatch
      XCTAssertTrue(confirmation.waitForExistence(timeout: 5), app.debugDescription)
      XCTAssertTrue(
        confirmation.staticTexts.containing(NSPredicate(format: "label CONTAINS '2'")).firstMatch
          .exists)
      confirmation.buttons[cancelTitles[language]!].tap()
      for row in rows { XCTAssertTrue(row.exists, "Cancelling must retain every record") }
      app.buttons["home.selection.cancel"].tap()
      XCTAssertTrue(begin.exists, app.debugDescription)
      begin.tap()
      XCTAssertTrue(app.staticTexts["home.selection.count"].label.contains("0"))
      rows[0].tap()
      rows[2].tap()
      XCTAssertTrue(
        app.staticTexts["home.selection.count"].label.contains("2"), app.debugDescription)
      XCTAssertTrue(deleteSelection.isEnabled, app.debugDescription)
      screenshot("Home selection after cancel \(language)")
      deleteSelection.tap()
      XCTAssertTrue(confirmation.waitForExistence(timeout: 5), app.debugDescription)
      confirmation.buttons[deleteTitles[language]!].tap()
      XCTAssertTrue(begin.waitForExistence(timeout: 10), app.debugDescription)
      XCTAssertFalse(rows[0].exists)
      XCTAssertFalse(rows[2].exists)
      XCTAssertTrue(rows[1].exists, "Unselected records with identical values are preserved")
      begin.tap()
      app.buttons["home.selection.selectAll"].tap()
      XCTAssertTrue(deleteSelection.isEnabled)
      XCTAssertTrue(app.staticTexts["home.selection.count"].label.contains("1"))
      app.buttons["home.selection.selectAll"].tap()
      XCTAssertFalse(deleteSelection.isEnabled)
      app.buttons["home.selection.cancel"].tap()
      app.terminate()
    }
  }

  func testCollectionProgressAndResumeInEightLanguages() {
    for language in testLanguages {
      app.launchEnvironment["MOCHI_COLLECTION_PROGRESS_UI"] = "1"
      app.launchArguments = [
        "-hasCompletedTutorial", "YES", "-iCloudSyncEnabled", "NO",
        "-showPopupOnLoad", "NO", "-appLanguage", language, "-AppleLanguages", "(\(language))",
        "-selectedTabIndex", "0", "-localAutomaticCollectionEnabled", "YES",
        "-LastKnownAppVersion", "4.0.0",
      ]
      app.launch()
      let details = app.buttons["localCollection.showDetails"].firstMatch
      XCTAssertTrue(details.waitForExistence(timeout: 15), app.debugDescription)
      XCTAssertTrue(details.isHittable)
      let navigation = app.navigationBars.firstMatch
      XCTAssertTrue(navigation.exists)
      XCTAssertLessThanOrEqual(
        details.frame.maxY, navigation.frame.minY + 1,
        "The compact status must reserve space above navigation controls")
      screenshot("Collection status collapsed \(language)")
      details.tap()
      let progress = app.descendants(matching: .any)["localCollection.progress"].firstMatch
      let pause = app.buttons["localCollection.pause"].firstMatch
      XCTAssertTrue(progress.waitForExistence(timeout: 15), app.debugDescription)
      screenshot("Collection status expanded \(language)")
      XCTAssertTrue(pause.isHittable, app.debugDescription)
      XCTAssertLessThanOrEqual(
        progress.frame.maxY, navigation.frame.minY + 1,
        "Expanded progress must push navigation down instead of covering it")
      XCTAssertFalse(
        pause.frame.intersects(navigation.frame), "Pause must not cover navigation controls")
      let bytes = app.staticTexts["localCollection.bytes"].firstMatch
      XCTAssertTrue(
        bytes.exists && bytes.label.contains("/"),
        "Received and total bytes are visible in the selected language")
      XCUIDevice.shared.press(.home)
      app.activate()
      XCTAssertTrue(
        pause.waitForExistence(timeout: 10), "Returning from background keeps the progress banner")
      pause.tap()
      let resume = app.buttons["localCollection.resume"].firstMatch
      XCTAssertTrue(resume.waitForExistence(timeout: 5), app.debugDescription)
      XCTAssertTrue(resume.isEnabled)
      resume.tap()
      XCTAssertTrue(pause.waitForExistence(timeout: 5))
      screenshot("Collection progress and resume \(language)")
      app.terminate()
    }
  }

  func testDiagnosticLogsInDebugSettingsInEightLanguages() {
    let activityLogTitles = [
      "en": "Activity logs", "ja": "動作ログ", "de": "Aktivitätsprotokolle",
      "es": "Registros de actividad", "fr": "Journaux d’activité", "ko": "활동 로그",
      "zh-Hans": "运行日志", "zh-Hant": "運作日誌",
      "pt-BR": "Logs de atividade", "vi": "Nhật ký hoạt động", "th": "บันทึกกิจกรรม",
      "tr": "Etkinlik günlükleri",
    ]
    for language in testLanguages {
      app.launchArguments = [
        "-hasCompletedTutorial", "YES", "-showPopupOnLoad", "NO",
        "-iCloudSyncEnabled", "NO", "-appLanguage", language, "-AppleLanguages", "(\(language))",
        "-selectedTabIndex", "2", "-LastKnownAppVersion", "4.0.0",
        "-pcAutomaticCollectionEnabled", "NO", "-localAutomaticCollectionEnabled", "NO",
      ]
      app.launch()
      let settings = app.buttons[screenTitles[language]!.settings].firstMatch
      XCTAssertTrue(settings.waitForExistence(timeout: 15))
      settings.tap()
      if UIDevice.current.userInterfaceIdiom == .pad {
        let debug = app.buttons["settings.category.debug"]
        for _ in 0..<8 {
          if debug.isHittable { break }
          app.swipeUp()
        }
        XCTAssertTrue(debug.waitForExistence(timeout: 5))
        debug.tap()
      }
      let logs = app.buttons["settings.diagnosticLogs"]
      for _ in 0..<8 {
        if logs.isHittable { break }
        app.swipeUp()
      }
      XCTAssertTrue(logs.exists && logs.isHittable, app.debugDescription)
      XCTAssertEqual(logs.label.contains(activityLogTitles[language]!), true)
      logs.tap()
      XCTAssertTrue(
        app.navigationBars[activityLogTitles[language]!].waitForExistence(timeout: 10),
        app.debugDescription)
      XCTAssertEqual(app.navigationBars.count, 1, "Logs must stay within the settings navigation")
      if UIDevice.current.userInterfaceIdiom == .pad {
        XCTAssertTrue(
          app.buttons["settings.category.general"].exists,
          "The settings sidebar must remain visible beside the log list")
      }
      let storage = app.buttons["diagnosticLogs.storage"]
      XCTAssertTrue(storage.waitForExistence(timeout: 5), app.debugDescription)
      screenshot("Debug daily logs \(language)")
      storage.tap()
      XCTAssertEqual(app.navigationBars.count, 1)
      app.navigationBars.buttons.firstMatch.tap()
      XCTAssertTrue(storage.waitForExistence(timeout: 5))
      app.terminate()
    }
  }

  func testLargeErrorLogsInEightLanguages() {
    let lastPageTitles = [
      "en": "Last page", "ja": "最後のページ", "de": "Letzte Seite",
      "es": "Última página", "fr": "Dernière page", "ko": "마지막 페이지",
      "zh-Hans": "最后一页", "zh-Hant": "最後一頁",
      "pt-BR": "Última página", "vi": "Trang cuối", "th": "หน้าสุดท้าย",
      "tr": "Son sayfa",
    ]
    for language in testLanguages {
      app.launchEnvironment["MOCHI_ERROR_LOG_UI"] = "1"
      app.launchArguments = [
        "-hasCompletedTutorial", "YES", "-showPopupOnLoad", "NO",
        "-iCloudSyncEnabled", "NO", "-appLanguage", language, "-AppleLanguages", "(\(language))",
        "-selectedTabIndex", "2", "-LastKnownAppVersion", "4.0.0",
        "-pcAutomaticCollectionEnabled", "NO", "-localAutomaticCollectionEnabled", "NO",
      ]
      app.launch()
      let settings = app.buttons[screenTitles[language]!.settings].firstMatch
      XCTAssertTrue(settings.waitForExistence(timeout: 15))
      settings.tap()
      if UIDevice.current.userInterfaceIdiom == .pad {
        let debug = app.buttons["settings.category.debug"]
        for _ in 0..<8 {
          if debug.isHittable { break }
          app.swipeUp()
        }
        XCTAssertTrue(debug.waitForExistence(timeout: 5))
        debug.tap()
      }
      let link = app.buttons["settings.errorLogs"]
      for _ in 0..<8 {
        if link.isHittable { break }
        app.swipeUp()
      }
      XCTAssertTrue(link.exists && link.isHittable, app.debugDescription)
      link.tap()
      let fixture = app.staticTexts["Large log UI fixture"].firstMatch
      XCTAssertTrue(fixture.waitForExistence(timeout: 15), app.debugDescription)
      fixture.tap()
      let text = app.staticTexts["errorLogs.detail.text"].firstMatch
      XCTAssertTrue(text.waitForExistence(timeout: 15), app.debugDescription)
      XCTAssertLessThan(text.label.utf8.count, 49_152, "Only one bounded page may be rendered")
      XCTAssertTrue(text.label.contains("日本語🧪"))
      let firstPageBytes = text.label.utf8.count
      // SwiftUI propagates the row identifier to its child buttons on these OS
      // versions. Query the spoken, localized button label instead.
      let last = app.buttons[lastPageTitles[language]!].firstMatch
      XCTAssertTrue(last.exists && last.isHittable, app.debugDescription)
      last.tap()
      XCTAssertTrue(text.waitForExistence(timeout: 5))
      XCTAssertTrue(text.label.contains("日本語🧪"))
      XCTAssertLessThan(
        text.label.utf8.count, firstPageBytes,
        "The fixture's shorter last page must replace the first page after tapping")
      XCTAssertEqual(app.navigationBars.count, 1)
      screenshot("Large error log \(language)")
      app.terminate()
    }
    app.launchEnvironment.removeValue(forKey: "MOCHI_ERROR_LOG_UI")
  }

  func testAutomaticCollectionInEightLanguages() {
    verifyAutomaticCollectionLanguages(testLanguages)
  }

  func testAutomaticCollectionSetupGuidanceInEightLanguages() {
    let setupTitles: [String: (required: String, open: String)] = [
      "en": ("Setup Required", "Open Setup"),
      "ja": ("設定が必要です", "設定へ進む"),
      "de": ("Einrichtung erforderlich", "Einrichtung öffnen"),
      "es": ("Configuración necesaria", "Abrir configuración"),
      "fr": ("Configuration requise", "Configurer"),
      "ko": ("설정 필요", "설정으로 이동"),
      "zh-Hans": ("需要设置", "前往设置"),
      "zh-Hant": ("需要設定", "前往設定"),
      "pt-BR": ("Configuração necessária", "Abrir configuração"),
      "vi": ("Cần thiết lập", "Mở phần thiết lập"),
      "th": ("ต้องตั้งค่า", "เปิดหน้าตั้งค่า"),
      "tr": ("Kurulum gerekiyor", "Kurulumu aç"),
    ]
    for language in testLanguages {
      let labels = setupTitles[language]!
      app.launchArguments = [
        "-hasCompletedTutorial", "YES", "-showPopupOnLoad", "NO", "-iCloudSyncEnabled", "NO",
        "-appLanguage", language, "-AppleLanguages", "(\(language))", "-selectedTabIndex", "2",
        "-LastKnownAppVersion", "4.1.1", "-pcAutomaticCollectionEnabled", "NO",
        "-localAutomaticCollectionEnabled", "NO",
      ]
      app.launch()
      let settings = app.buttons[screenTitles[language]!.settings].firstMatch
      XCTAssertTrue(settings.waitForExistence(timeout: 15), app.debugDescription)
      settings.tap()
      let collection =
        UIDevice.current.userInterfaceIdiom == .pad
        ? app.buttons["settings.category.automaticCollection"]
        : app.buttons["settings.automaticCollection"]
      for _ in 0..<10 {
        if collection.isHittable { break }
        app.swipeUp()
      }
      XCTAssertTrue(collection.isHittable, app.debugDescription)
      collection.tap()
      let pc = app.switches["autoCollection.pcToggle"]
      XCTAssertTrue(pc.waitForExistence(timeout: 10), app.debugDescription)
      tapSwitch(pc)
      let alert = app.alerts[labels.required]
      if !alert.waitForExistence(timeout: 2), pc.value as? String == "0", pc.isHittable {
        // A switch can become accessible before the initial navigation transition ends.
        tapSwitch(pc)
      }
      XCTAssertTrue(alert.waitForExistence(timeout: 5), app.debugDescription)
      alert.buttons[cancelTitles[language]!].tap()
      XCTAssertEqual(pc.value as? String, "0", "Cancel must undo enabling an unconfigured method")
      let local = app.switches["autoCollection.localToggle"]
      tapSwitch(local)
      XCTAssertTrue(alert.waitForExistence(timeout: 5), app.debugDescription)
      alert.buttons[cancelTitles[language]!].tap()
      XCTAssertEqual(local.value as? String, "0")
      tapSwitch(local)
      XCTAssertTrue(alert.waitForExistence(timeout: 5))
      screenshot("Setup warning \(language)")
      alert.buttons[labels.open].tap()
      let fileOptions = app.descendants(matching: .any)["localPairing.fileOptions"].firstMatch
      revealLocalControl(fileOptions)
      fileOptions.tap()
      let field = app.textFields["localPairing.udid"]
      revealLocalControl(field)
      let importButton = app.buttons["localPairing.import"]
      XCTAssertTrue(importButton.exists && !importButton.isEnabled, app.debugDescription)
      let reason = app.descendants(matching: .any)["localPairing.importDisabledReason"].firstMatch
      revealLocalControl(reason)
      XCTAssertTrue(reason.waitForExistence(timeout: 5), app.debugDescription)
      field.tap()
      field.typeText("0000000000000000")
      XCTAssertTrue(importButton.isEnabled, "Entering the expected UDID must enable file selection")
      screenshot("Pairing file guidance \(language)")
      app.terminate()
    }
  }

  func testPairingPermissionWarningsInEightLanguages() {
    var cases = testLanguages.map {
      ($0, "local-denied")
    }
    cases += [
      ("en", "camera-denied"), ("ja", "camera-denied"),
      ("en", "camera-restricted"), ("ja", "camera-restricted"),
    ]
    for (language, mode) in cases {
      // Simulator does not implement Local Network privacy. This injected
      // observation tests UI/classification, not an actual system permission.
      app.launchEnvironment["MOCHI_PC_PERMISSION_UI_TEST"] = mode
      app.launchArguments = [
        "-hasCompletedTutorial", "YES", "-showPopupOnLoad", "NO",
        "-iCloudSyncEnabled", "NO", "-appLanguage", language, "-AppleLanguages", "(\(language))",
        "-selectedTabIndex", "2", "-LastKnownAppVersion", "4.1.1",
        "-pcAutomaticCollectionEnabled", "NO", "-localAutomaticCollectionEnabled", "NO",
      ]
      app.launch()
      let settings = app.buttons[screenTitles[language]!.settings].firstMatch
      XCTAssertTrue(settings.waitForExistence(timeout: 15), app.debugDescription)
      settings.tap()
      let collection =
        UIDevice.current.userInterfaceIdiom == .pad
        ? app.buttons["settings.category.automaticCollection"]
        : app.buttons["settings.automaticCollection"]
      for _ in 0..<10 {
        if collection.isHittable { break }
        app.swipeUp()
      }
      XCTAssertTrue(collection.isHittable, app.debugDescription)
      collection.tap()
      let pc = app.buttons["settings.macTransfer"]
      XCTAssertTrue(pc.waitForExistence(timeout: 10), app.debugDescription)
      pc.tap()
      let identifier =
        mode == "local-denied"
        ? "macTransfer.localNetworkWarning" : "macTransfer.cameraWarning"
      let warning = app.descendants(matching: .any).matching(identifier: identifier).firstMatch
      XCTAssertTrue(warning.waitForExistence(timeout: 10), app.debugDescription)
      XCTAssertFalse(warning.label.contains("mt_"), "Permission guidance must be translated")
      XCTAssertTrue(app.buttons["macTransfer.checkPermissions"].exists)
      XCTAssertEqual(
        app.buttons["macTransfer.openPermissionSettings"].exists,
        mode != "camera-restricted",
        "A managed restriction must not be presented as a normal app toggle")
      screenshot("Pairing permissions \(language) \(mode)")
      app.terminate()
    }
    app.launchEnvironment.removeValue(forKey: "MOCHI_PC_PERMISSION_UI_TEST")
  }

  func testTraditionalChineseAutomaticCollectionControls() {
    verifyAutomaticCollectionLanguages(["zh-Hant"])
  }

  private func verifyAutomaticCollectionLanguages(_ languages: [String]) {
    let collectionTitles = [
      "en": "Automatic Log Collection", "ja": "自動ログ収集",
      "de": "Automatische Protokollerfassung",
      "es": "Recopilación automática de registros",
      "fr": "Collecte automatique des journaux", "ko": "자동 로그 수집", "zh-Hans": "自动日志收集",
      "zh-Hant": "自動日誌收集", "pt-BR": "Coleta automática de registros",
      "vi": "Thu thập nhật ký tự động", "th": "การรวบรวมบันทึกอัตโนมัติ",
      "tr": "Otomatik günlük toplama",
    ]
    let batteryTitles = [
      "en": "Live Battery", "ja": "現在のバッテリー", "de": "Aktueller Akku", "es": "Batería actual",
      "fr": "Batterie actuelle", "ko": "현재 배터리", "zh-Hans": "当前电池", "zh-Hant": "目前電池",
      "pt-BR": "Bateria em tempo real", "vi": "Pin theo thời gian thực",
      "th": "สถานะแบตเตอรี่แบบเรียลไทม์", "tr": "Anlık pil durumu",
    ]
    for language in languages {
      let title = collectionTitles[language]!
      app.launchArguments = [
        "-hasCompletedTutorial", "YES", "-showPopupOnLoad", "NO",
        "-appLanguage", language, "-AppleLanguages", "(\(language))", "-selectedTabIndex", "2",
        "-LastKnownAppVersion", "4.0.0", "-liveBatteryEnabled", "NO",
        "-pcAutomaticCollectionEnabled", "NO",
        "-localAutomaticCollectionEnabled", "NO",
      ]
      app.launch()
      let settings = app.buttons[screenTitles[language]!.settings].firstMatch
      XCTAssertTrue(settings.waitForExistence(timeout: 15))
      settings.tap()
      let collection =
        UIDevice.current.userInterfaceIdiom == .pad
        ? app.buttons["settings.category.automaticCollection"]
        : app.buttons["settings.automaticCollection"]
      for _ in 0..<10 {
        if collection.isHittable { break }
        app.swipeUp()
      }
      XCTAssertTrue(collection.waitForExistence(timeout: 10), app.debugDescription)
      collection.tap()
      XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 10), app.debugDescription)
      XCTAssertTrue(app.switches["autoCollection.pcToggle"].exists)
      XCTAssertTrue(app.switches["autoCollection.localToggle"].exists)
      XCTAssertEqual(app.switches["autoCollection.localToggle"].value as? String, "0")
      if UIDevice.current.userInterfaceIdiom == .pad {
        XCTAssertTrue(app.buttons["settings.category.general"].exists)
      }
      screenshot("Automatic collection \(language)")
      let local = app.buttons["autoCollection.localSettings"]
      XCTAssertTrue(local.waitForExistence(timeout: 5))
      local.tap()
      let start = app.buttons["localPairing.start"]
      for _ in 0..<4 {
        if start.isHittable { break }
        app.swipeUp()
      }
      XCTAssertTrue(start.exists, "On-device setup must be available without a PC pairing")
      let requirement = app.descendants(matching: .any)["localPairing.developerRequired"].firstMatch
      XCTAssertTrue(requirement.exists, "Developer Mode must be explained before starting")
      screenshot("On-device pairing instructions \(language)")
      start.tap()
      XCTAssertTrue(
        app.alerts.firstMatch.waitForExistence(timeout: 5),
        "First-time setup must confirm Developer Mode too")
      XCTAssertFalse(
        app.buttons["localPairing.cancel"].exists,
        "Opening the prerequisite alert must not start OS pairing")
      app.alerts.buttons[cancelTitles[language]!].tap()
      XCTAssertFalse(
        app.descendants(matching: .any)["localPairing.hostName"].firstMatch.exists,
        "Cancelling prerequisites must not generate an OS pairing host")
      XCTAssertFalse(app.buttons["localPairing.cancel"].exists)
      let battery = app.switches["localBattery.enable"]
      revealLocalControl(battery)
      XCTAssertTrue(battery.exists)
      revealLocalControl(app.buttons["localBattery.receive"])
      XCTAssertTrue(app.buttons["localBattery.receive"].exists)
      XCTAssertFalse(
        app.buttons["localBattery.receive"].isEnabled,
        "Unconfigured devices must not query diagnostics")
      tapSwitch(battery)
      let values = app.buttons["localBattery.values"]
      revealLocalControl(values)
      XCTAssertTrue(values.isEnabled)
      values.tap()
      XCTAssertTrue(app.navigationBars[batteryTitles[language]!].waitForExistence(timeout: 5))
      XCTAssertEqual(
        app.navigationBars.count, 1,
        "Embedded current values must use the existing settings navigation")
      screenshot("On-device current battery setup \(language)")
      app.terminate()
    }
  }

  private func tapSwitch(_ element: XCUIElement) {
    let control = element.switches.firstMatch
    if control.exists {
      control.tap()
    } else {
      element.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
    }
  }

  private func revealLocalControl(_ element: XCUIElement) {
    let form = app.descendants(matching: .any)["localDiagnostics.form"].firstMatch
    for _ in 0..<8 {
      if element.exists && element.isHittable { return }
      if form.exists { form.swipeUp() } else { app.swipeUp() }
    }
    XCTAssertTrue(element.exists && element.isHittable, app.debugDescription)
  }

  func testDeviceAcquisitionOnOlderOS() throws {
    guard #available(iOS 17, *) else { throw XCTSkip("On-device acquisition starts at iOS 17") }
    if #available(iOS 27, *) {
      throw XCTSkip("Use an iOS 17–26 simulator for the older-OS boundary")
    }
    app.launchArguments += [
      "-appLanguage", "en", "-LastKnownAppVersion", "4.0.0",
      "-selectedTabIndex", "2", "-liveBatteryEnabled", "NO", "-localAutomaticCollectionEnabled",
      "NO",
    ]
    if UIDevice.current.userInterfaceIdiom == .pad {
      XCUIDevice.shared.orientation = .landscapeLeft
    }
    app.launch()
    if app.buttons["ToggleSidebar"].exists && app.buttons["ToggleSidebar"].label == "Show Sidebar" {
      app.buttons["ToggleSidebar"].tap()
    }
    let settings =
      UIDevice.current.userInterfaceIdiom == .pad
      ? app.staticTexts["Settings"].firstMatch : app.buttons["Settings"].firstMatch
    XCTAssertTrue(settings.waitForExistence(timeout: 15), app.debugDescription)
    settings.tap()
    let collection =
      UIDevice.current.userInterfaceIdiom == .pad
      ? app.buttons["settings.category.automaticCollection"]
      : app.buttons["settings.automaticCollection"]
    for _ in 0..<10 {
      if collection.isHittable { break }
      app.swipeUp()
    }
    XCTAssertTrue(collection.waitForExistence(timeout: 10))
    collection.tap()
    XCTAssertTrue(app.switches["autoCollection.localToggle"].waitForExistence(timeout: 5))
    XCTAssertFalse(app.switches["autoCollection.pcToggle"].exists)
    let local = app.buttons["autoCollection.localSettings"]
    XCTAssertTrue(local.exists)
    local.tap()
    for _ in 0..<4 {
      if app.otherElements["localPairing.importRequired"].isHittable
        || app.staticTexts["localPairing.importRequired"].isHittable
      {
        break
      }
      app.swipeUp()
    }
    XCTAssertTrue(app.descendants(matching: .any)["localPairing.importRequired"].firstMatch.exists)
    XCTAssertFalse(app.buttons["localPairing.start"].exists)
    XCTAssertTrue(app.descendants(matching: .any)["localPairing.refreshNote"].firstMatch.exists)
    let battery = app.switches["localBattery.enable"]
    for _ in 0..<6 {
      if battery.isHittable && app.buttons["localBattery.receive"].exists { break }
      app.swipeUp()
    }
    XCTAssertTrue(battery.exists)
    XCTAssertFalse(app.buttons["localBattery.receive"].isEnabled)
    tapSwitch(battery)
    XCTAssertEqual(battery.value as? String, "1")
    revealLocalControl(app.buttons["localBattery.values"])
    XCTAssertTrue(app.buttons["localBattery.values"].isEnabled)
    app.buttons["localBattery.values"].tap()
    XCTAssertTrue(app.navigationBars["Live Battery"].waitForExistence(timeout: 5))
    screenshot("Older OS on-device acquisition boundary")
  }

  func testLiveBatteryTabChangesWithoutRelaunch() {
    app.launchEnvironment["MOCHI_LIVE_BATTERY_TEST"] = "1"
    app.launchArguments += [
      "-appLanguage", "en", "-liveBatteryEnabled", "NO", "-selectedTabIndex", "2",
    ]
    app.launch()
    let settings = app.buttons["Settings"].firstMatch
    XCTAssertTrue(settings.waitForExistence(timeout: 15))
    settings.tap()
    let advanced =
      UIDevice.current.userInterfaceIdiom == .pad
      ? app.buttons["settings.category.advanced"] : app.buttons["settings.advanced"]
    for _ in 0..<10 {
      if advanced.isHittable { break }
      app.swipeUp()
    }
    XCTAssertTrue(advanced.waitForExistence(timeout: 10))
    advanced.tap()
    let toggle = app.switches["settings.liveBattery"]
    XCTAssertTrue(toggle.waitForExistence(timeout: 10))
    let tab = app.buttons["Live Battery"].firstMatch
    XCTAssertFalse(tab.exists)
    tapSwitch(toggle)
    XCTAssertTrue(tab.waitForExistence(timeout: 5))
    XCTAssertEqual(toggle.value as? String, "1")
    XCTAssertTrue(toggle.exists, "Adding a tab must retain the current settings screen")
    screenshot("Native tab insertion")
    tapSwitch(toggle)
    XCTAssertEqual(toggle.value as? String, "0")
    let gone = XCTNSPredicateExpectation(
      predicate: NSPredicate(format: "exists == false"), object: tab)
    XCTAssertEqual(XCTWaiter.wait(for: [gone], timeout: 5), .completed)
    XCTAssertTrue(toggle.exists)
    screenshot("Native tab removal")
  }

  func testLiveBatteryOptInAndLayout() {
    app.launchEnvironment["MOCHI_LIVE_BATTERY_TEST"] = "1"
    app.launchArguments += ["-appLanguage", "en", "-liveBatteryEnabled", "YES"]
    app.launch()
    let tab = app.buttons["Live Battery"].firstMatch
    XCTAssertTrue(tab.waitForExistence(timeout: 15))
    tab.tap()
    XCTAssertTrue(app.staticTexts["live.CycleCount"].waitForExistence(timeout: 10))
    XCTAssertEqual(app.staticTexts["live.CycleCount"].label, "245")
    XCTAssertTrue(app.buttons["live.receive"].isHittable)
    XCTAssertTrue(app.buttons["live.send"].isHittable)
    XCTAssertEqual(app.staticTexts["live.Voltage"].label, "4010 mV")
    XCTAssertFalse(app.staticTexts["18446744073709551615"].exists)
    let details = app.buttons["live.details"]
    for _ in 0..<6 {
      if details.isHittable { break }
      app.swipeUp()
    }
    XCTAssertTrue(details.isHittable)
    details.tap()
    let batteryGroup = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "BatteryData"))
      .firstMatch
    XCTAssertTrue(batteryGroup.waitForExistence(timeout: 5))
    batteryGroup.tap()
    XCTAssertTrue(app.staticTexts["18446744073709551615"].waitForExistence(timeout: 5))
    screenshot("Live Battery current values")
    XCUIDevice.shared.orientation = .landscapeLeft
    XCTAssertTrue(app.staticTexts["live.DesignCapacity"].waitForExistence(timeout: 10))
    screenshot("Live Battery landscape")
    app.terminate()
    app.launchArguments += ["-liveBatteryEnabled", "NO"]
    app.launch()
    XCTAssertFalse(app.buttons["Live Battery"].exists)
  }

  func testLiveBatteryMultipleComputersCompareValues() {
    app.launchEnvironment["MOCHI_LIVE_BATTERY_TEST"] = "1"
    app.launchEnvironment["MOCHI_LIVE_BATTERY_MULTI_TEST"] = "1"
    app.launchArguments += ["-appLanguage", "en", "-liveBatteryEnabled", "YES"]
    app.launch()
    let tab = app.buttons["Live Battery"].firstMatch
    XCTAssertTrue(tab.waitForExistence(timeout: 15))
    tab.tap()
    XCTAssertTrue(app.staticTexts["live.deviceName"].waitForExistence(timeout: 10))
    XCTAssertEqual(app.staticTexts["live.deviceName"].label, "iPad Pro 13 (M4)")
    XCTAssertEqual(app.staticTexts.matching(identifier: "live.deviceName").count, 1)
    XCTAssertEqual(app.staticTexts.matching(identifier: "live.CycleCount").count, 1)
    XCTAssertEqual(app.staticTexts["live.diff.Voltage.Mac"].label, "4010 mV")
    XCTAssertEqual(app.staticTexts["live.diff.Voltage.Windows"].label, "3990 mV")
    XCTAssertFalse(app.staticTexts["18446744073709551615"].exists)
    let details = app.buttons["live.details"]
    for _ in 0..<8 {
      if details.isHittable { break }
      app.swipeUp()
    }
    XCTAssertTrue(details.isHittable)
    details.tap()
    let group = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "BatteryData"))
      .firstMatch
    for _ in 0..<4 {
      if group.isHittable { break }
      app.swipeUp()
    }
    XCTAssertTrue(group.isHittable)
    group.tap()
    XCTAssertEqual(
      app.staticTexts.matching(NSPredicate(format: "label == %@", "18446744073709551615")).count, 1)
    screenshot("Live Battery computer differences")
    XCUIDevice.shared.orientation = .landscapeLeft
    XCTAssertTrue(app.staticTexts["live.CycleCount"].exists)
    screenshot("Live Battery computer differences landscape")
  }

  func testLiveBatteryEncryptedComputerExchange() throws {
    guard let port = ProcessInfo.processInfo.environment["MOCHI_LIVE_BATTERY_PORT"] else {
      throw XCTSkip("Set MOCHI_LIVE_BATTERY_PORT for the isolated encrypted server")
    }
    app.launchEnvironment["MOCHI_LIVE_BATTERY_PORT"] = port
    app.launchEnvironment["MOCHI_LIVE_BATTERY_HOST"] =
      ProcessInfo.processInfo.environment["MOCHI_LIVE_BATTERY_HOST"] ?? "127.0.0.1"
    app.launchArguments += ["-appLanguage", "en", "-liveBatteryEnabled", "YES"]
    app.launch()
    let tab = app.buttons["Live Battery"].firstMatch
    XCTAssertTrue(tab.waitForExistence(timeout: 15))
    tab.tap()
    let cycle = app.staticTexts["live.CycleCount"]
    XCTAssertTrue(cycle.waitForExistence(timeout: 20))
    let expected = NSPredicate(format: "label == %@", "245")
    expectation(for: expected, evaluatedWith: cycle)
    waitForExpectations(timeout: 25)
    app.buttons["live.receive"].tap()
    XCTAssertEqual(cycle.label, "245")
    XCTAssertFalse(app.alerts.firstMatch.exists)
    XCTAssertFalse(app.staticTexts["18446744073709551615"].exists)
    let details = app.buttons["live.details"]
    for _ in 0..<6 {
      if details.isHittable { break }
      app.swipeUp()
    }
    XCTAssertTrue(details.isHittable)
    details.tap()
    let group = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "BatteryData"))
      .firstMatch
    XCTAssertTrue(group.waitForExistence(timeout: 5))
    group.tap()
    XCTAssertTrue(app.staticTexts["18446744073709551615"].waitForExistence(timeout: 5))
    screenshot("Live Battery encrypted PC response")
  }

  func testDuoAspectRatioAndResize() throws {
    // This old synthetic canvas is larger than a phone's outer display. It is
    // not a fold/unfold operation; native Duo tests cover the actual hardware UI.
    guard UIDevice.current.userInterfaceIdiom == .pad else {
      throw XCTSkip("Run the synthetic 800x1120 canvas on iPad; use native Duo tests on Duo.")
    }
    app.launchEnvironment["MOCHI_LAYOUT_TEST"] = "1"
    app.launchArguments += ["-selectedTabIndex", "0"]
    app.launch()
    let sample = app.buttons["View Sample Data"]
    if sample.waitForExistence(timeout: 5) { sample.tap() }
    let firstRecord = app.buttons.matching(
      NSPredicate(format: "identifier BEGINSWITH %@", "home.record.")
    ).firstMatch
    XCTAssertTrue(firstRecord.waitForExistence(timeout: 15), app.debugDescription)
    screenshot("Duo approximation 800x1120 Home")
    for title in ["Analytics", "Settings"] {
      let tab = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", title))
        .firstMatch
      XCTAssertTrue(tab.waitForExistence(timeout: 10))
      tab.tap()
      if title == "Analytics" {
        XCTAssertTrue(app.buttons["chart.range"].firstMatch.waitForExistence(timeout: 10))
      } else {
        XCTAssertTrue(app.buttons["settings.category.general"].waitForExistence(timeout: 10))
      }
      screenshot("Duo approximation 800x1120 " + title)
      app.buttons["layout.mode.1"].tap()
      screenshot("Compact 390x844 " + title)
      app.buttons["layout.mode.2"].tap()
      screenshot("Wide landscape 980x700 " + title)
      app.buttons["layout.mode.0"].tap()
    }
    let home = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Home"))
      .firstMatch
    home.tap()
    let record = app.buttons.matching(
      NSPredicate(format: "identifier BEGINSWITH %@", "home.record.")
    ).firstMatch
    XCTAssertTrue(record.waitForExistence(timeout: 10))
    record.tap()
    let detail = app.navigationBars["Details"]
    XCTAssertTrue(detail.waitForExistence(timeout: 10))
    screenshot("Duo approximation Detail")
    app.buttons["layout.mode.1"].tap()
    XCTAssertTrue(detail.waitForExistence(timeout: 5), "Resizing must preserve the selected record")
    screenshot("Compact Detail after resize")
    app.buttons["layout.mode.0"].tap()
    XCTAssertTrue(detail.waitForExistence(timeout: 5))
  }

  func testHomeDoesNotDuplicateDeviceCards() {
    for size in ["UICTContentSizeCategoryL", "UICTContentSizeCategoryAccessibilityXXXL"] {
      app.launchArguments += [
        "-appLanguage", "en", "-selectedTabIndex", "0",
        "-UIPreferredContentSizeCategoryName", size,
      ]
      app.launch()
      let sample = app.buttons["View Sample Data"]
      if sample.waitForExistence(timeout: 5) { sample.tap() }
      let record = app.buttons.matching(
        NSPredicate(format: "identifier BEGINSWITH %@", "home.record.")
      ).firstMatch
      XCTAssertTrue(record.waitForExistence(timeout: 15))
      XCTAssertFalse(
        app.descendants(matching: .any).matching(
          NSPredicate(format: "identifier BEGINSWITH %@", "home.deviceSummary.")
        ).firstMatch.exists)
      XCTAssertFalse(app.otherElements["home.librarySummary"].exists)
      record.tap()
      XCTAssertTrue(app.navigationBars["Details"].waitForExistence(timeout: 10))
      app.terminate()
    }
  }

  func testExactDuplicateReviewKeepsOneCopyAndOtherDevice() {
    app.launchEnvironment["MOCHI_DUPLICATE_REVIEW_TEST"] = "1"
    app.launchArguments += [
      "-appLanguage", "en", "-selectedTabIndex", "0",
      "-allowDuplicateRecords", "NO", "-showingSampleData", "NO",
    ]
    app.launch()

    let banner = app.buttons["home.exactDuplicatesBanner"]
    XCTAssertTrue(banner.waitForExistence(timeout: 15))
    banner.tap()
    XCTAssertTrue(app.navigationBars["Review Duplicate Records"].waitForExistence(timeout: 10))
    XCTAssertEqual(
      app.buttons.matching(identifier: "duplicates.group").count, 1,
      "Identical measurements from a different physical device must be excluded")
    app.buttons["duplicates.group"].tap()
    let remove = app.buttons["duplicates.removeSelected"]
    XCTAssertTrue(remove.isEnabled)
    remove.tap()
    app.alerts.firstMatch.buttons["Delete"].tap()
    let result = app.alerts.firstMatch
    XCTAssertTrue(result.waitForExistence(timeout: 10))
    XCTAssertTrue(result.staticTexts["Removed 1 extra records."].exists)
    result.buttons["OK"].tap()
    XCTAssertTrue(app.staticTexts["No exact duplicates found"].waitForExistence(timeout: 10))
    XCTAssertFalse(banner.exists)
    app.buttons["Close"].tap()
    XCTAssertEqual(
      app.buttons.matching(
        NSPredicate(
          format: "identifier BEGINSWITH %@", "home.record.")
      ).count, 2,
      "The retained copy and the other physical device must remain visible")
  }

  func testMarketplaceDisablesDonations() {
    for source in ["appStore", "marketplace", "testFlight"] {
      app.launchEnvironment["MOCHI_TEST_DISTRIBUTOR"] = source
      app.launchArguments += ["-appLanguage", "en", "-selectedTabIndex", "2"]
      app.launch()
      let settings = app.descendants(matching: .any).matching(
        NSPredicate(format: "label == %@", "Settings")
      ).firstMatch
      XCTAssertTrue(settings.waitForExistence(timeout: 10), app.debugDescription)
      settings.tap()
      let support = app.buttons["settings.category.support"]
      if support.waitForExistence(timeout: 5) { support.tap() }
      let donation = app.descendants(matching: .any)["settings.donation"].firstMatch
      for _ in 0..<6 {
        if donation.exists && donation.isHittable { break }
        app.swipeUp()
      }
      XCTAssertEqual(donation.exists, source != "marketplace", source + app.debugDescription)
      app.terminate()
    }
  }

  func testReducedEffectsOverview() {
    app.launchArguments += ["-renderingMode", "reduced"]
    verifyOverview(size: "UICTContentSizeCategoryL")
  }

  // Store capture uses the real sample-data UI, without changing user records.
  func testNativeDuoDarkOverview() {
    let previousAppearance = XCUIDevice.shared.appearance
    XCUIDevice.shared.appearance = .dark
    defer { XCUIDevice.shared.appearance = previousAppearance }
    verifyOverview(size: "UICTContentSizeCategoryL")
  }

  func testNativeDuoDetailRotationAndSharing() {
    app.launch()
    let sample = app.buttons["View Sample Data"]
    if sample.waitForExistence(timeout: 5) { sample.tap() }
    let record = app.buttons.matching(
      NSPredicate(format: "identifier BEGINSWITH %@", "home.record.")
    ).firstMatch
    XCTAssertTrue(record.waitForExistence(timeout: 15))
    record.tap()
    let detail = app.navigationBars["Details"]
    XCTAssertTrue(detail.waitForExistence(timeout: 10))
    screenshot("Native Duo detail portrait")
    for orientation in [UIDeviceOrientation.landscapeLeft, .landscapeRight, .portrait] {
      XCUIDevice.shared.orientation = orientation
      XCTAssertTrue(detail.waitForExistence(timeout: 10), "Rotation must preserve the selected log")
      let share = app.buttons["record.share"].firstMatch
      XCTAssertTrue(share.isHittable, "Share must remain reachable beside the system bars")
      screenshot("Native Duo detail orientation \(orientation.rawValue)")
    }
    app.buttons["record.share"].firstMatch.tap()
    XCTAssertTrue(app.otherElements["ActivityListView"].waitForExistence(timeout: 15))
    screenshot("Native Duo share sheet")
  }

  func testStoreScreenshotsEnglish() { captureStoreScreens(language: "en", locale: "en_US") }
  func testStoreScreenshotsJapanese() { captureStoreScreens(language: "ja", locale: "ja_JP") }

  func testStoreScreenshotsSimplifiedChinese() {
    captureStoreScreens(language: "zh-Hans", locale: "zh_Hans")
  }

  func testStoreScreenshotsTraditionalChinese() {
    captureStoreScreens(language: "zh-Hant", locale: "zh_Hant")
  }

  func testStoreScreenshotsKorean() {
    captureStoreScreens(language: "ko", locale: "ko_KR")
  }

  func testStoreScreenshotsSpanish() {
    captureStoreScreens(language: "es", locale: "es_MX")
  }

  func testStoreScreenshotsFrench() {
    captureStoreScreens(language: "fr", locale: "fr_FR")
  }

  func testStoreScreenshotsGerman() {
    captureStoreScreens(language: "de", locale: "de_DE")
  }

  func testStoreScreenshotsPortugueseBrazil() {
    captureStoreScreens(language: "pt-BR", locale: "pt_BR")
  }

  func testStoreScreenshotsVietnamese() {
    captureStoreScreens(language: "vi", locale: "vi_VN")
  }

  func testStoreScreenshotsThai() {
    captureStoreScreens(language: "th", locale: "th_TH")
  }

  func testStoreScreenshotsTurkish() {
    captureStoreScreens(language: "tr", locale: "tr_TR")
  }

  private func captureStoreScreens(language: String, locale: String) {
    XCUIDevice.shared.appearance = .dark
    app.launchEnvironment["MOCHI_STORE_SCREENSHOTS"] = "1"
    XCUIDevice.shared.orientation = .portrait
    app.launchArguments = [
      "-hasCompletedTutorial", "YES", "-iCloudSyncEnabled", "NO",
      "-LastKnownAppVersion", "3.2.0", "-showPopupOnLoad", "NO",
      "-appLanguage", language, "-AppleLanguages", "(\(language))", "-AppleLocale", locale,
      "-selectedTabIndex", "0", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL",
    ]
    app.launch()
    let titles = screenTitles[language]!
    let sample = app.buttons[titles.sample]
    if sample.waitForExistence(timeout: 5) { sample.tap() }
    let record = app.buttons.matching(
      NSPredicate(format: "identifier BEGINSWITH %@", "home.record.")
    ).firstMatch
    XCTAssertTrue(record.waitForExistence(timeout: 15), app.debugDescription)
    if UIDevice.current.userInterfaceIdiom == .phone {
      let watchHeader = app.buttons.matching(
        NSPredicate(format: "label == %@", "Apple Watch Series 9")
      ).firstMatch
      if watchHeader.isHittable { watchHeader.tap() }
    }
    let phoneRecord: XCUIElement
    let namedPhoneRecord = app.buttons.matching(
      NSPredicate(
        format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "home.record.", "iPhone 14")
    ).firstMatch
    if UIDevice.current.userInterfaceIdiom == .pad || !namedPhoneRecord.exists {
      // Wide cards, including an open Duo, omit the repeated device name.
      // Choose the actual visible card under the device's column header.
      let header = app.buttons.matching(NSPredicate(format: "label == %@", "iPhone 14")).firstMatch
      XCTAssertTrue(header.waitForExistence(timeout: 10), app.debugDescription)
      let cards = app.buttons.matching(
        NSPredicate(format: "identifier BEGINSWITH %@", "home.record.")
      ).allElementsBoundByIndex
      guard
        let card = cards.first(where: {
          $0.isHittable && abs($0.frame.midX - header.frame.midX) < 10
            && $0.frame.minY >= header.frame.maxY
        })
      else {
        XCTFail("No visible iPhone 14 card: \(app.debugDescription)")
        return
      }
      phoneRecord = card
    } else {
      phoneRecord = namedPhoneRecord
    }
    XCTAssertTrue(phoneRecord.waitForExistence(timeout: 10), app.debugDescription)
    Thread.sleep(forTimeInterval: 2)
    screenshot("store_\(locale)_01_home")
    phoneRecord.tap()
    XCTAssertTrue(
      app.navigationBars[titles.details].waitForExistence(timeout: 10),
      app.debugDescription)
    Thread.sleep(forTimeInterval: 1)
    let detailScroll = app!
    if UIDevice.current.userInterfaceIdiom == .phone {
      detailScroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7))
        .press(
          forDuration: 0.1,
          thenDragTo: detailScroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45)),
          withVelocity: .slow, thenHoldForDuration: 0.3)
    }
    Thread.sleep(forTimeInterval: 1)
    screenshot("store_\(locale)_02_details")
    // Relaunch to dismiss both iPhone's sheet and iPad's pushed detail consistently.
    app.terminate()
    app.launch()
    if sample.waitForExistence(timeout: 3) { sample.tap() }
    for (index, title) in [
      ("03_analytics", titles.analytics),
      ("04_settings", titles.settings),
    ] {
      let tab = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", title))
        .firstMatch
      XCTAssertTrue(tab.waitForExistence(timeout: 10), app.debugDescription)
      tab.tap()
      Thread.sleep(forTimeInterval: 2)
      if index == "03_analytics" && UIDevice.current.userInterfaceIdiom == .phone {
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75))
          .press(
            forDuration: 0.1,
            thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.60)),
            withVelocity: .slow, thenHoldForDuration: 0.3)
        Thread.sleep(forTimeInterval: 2)
      }
      screenshot("store_\(locale)_\(index)")
    }
  }

  func testRefreshedOverviewScreens() {
    verifyOverview(size: "UICTContentSizeCategoryL")
  }

  func testRefreshedOverviewAtAccessibilitySize() {
    verifyOverview(size: "UICTContentSizeCategoryAccessibilityXXXL")
  }

  func testRefreshedLandscapeOverview() {
    XCUIDevice.shared.orientation = .landscapeLeft
    verifyOverview(size: "UICTContentSizeCategoryL")
  }

  func testRecordInfoSettingPersists() {
    app.launchArguments += ["-recordInfoDefaultsRelease", "older-release"]
    app.launch()
    app.launchArguments.removeLast(2)
    func openSettings() {
      let tab = app.descendants(matching: .any).matching(
        NSPredicate(format: "label == %@", "Settings")
      ).firstMatch
      XCTAssertTrue(tab.waitForExistence(timeout: 10))
      tab.tap()
    }
    openSettings()
    let toggle = app.switches["settings.recordInfo"].firstMatch
    XCTAssertTrue(toggle.waitForExistence(timeout: 10))
    let original = toggle.value as? String
    XCTAssertEqual(original, "0", "An updated release starts with info buttons OFF")
    toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
    let changed = toggle.value as? String
    XCTAssertNotEqual(original, changed)
    screenshot("Settings Info Toggle")
    app.terminate()
    app.launch()
    openSettings()
    XCTAssertTrue(toggle.waitForExistence(timeout: 10))
    XCTAssertEqual(toggle.value as? String, changed)
    toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
    XCTAssertEqual(toggle.value as? String, original)
  }

  func testAutomaticTemperatureUnitUsesRegion() {
    setTemperatureUnit("Automatic")
    let defaultArguments = app.launchArguments
    for (locale, unit) in [
      ("en_BS", "°F"), ("en_BZ", "°F"), ("en_KY", "°F"), ("en_PW", "°F"),
      ("es_PR", "°F"), ("en_US", "°F"), ("ja_JP", "°C"),
    ] {
      app.terminate()
      app.launchArguments = defaultArguments + ["-AppleLocale", locale, "-appLanguage", "en"]
      app.launch()
      verifySampleTemperatureUnit(unit, context: locale)
    }
  }

  func testTemperatureUnitOverridePersists() {
    app.launchArguments += ["-AppleLocale", "ja_JP", "-appLanguage", "en"]
    setTemperatureUnit("°F")
    app.terminate()
    app.launch()
    verifySampleTemperatureUnit("°F", context: "manual Fahrenheit in Japan")

    app.terminate()
    app.launchArguments += ["-AppleLocale", "en_US"]
    setTemperatureUnit("°C")
    verifySampleTemperatureUnit("°C", context: "manual Celsius in the US")
  }

  private func setTemperatureUnit(_ unit: String) {
    app.launch()
    let settings = app.descendants(matching: .any).matching(
      NSPredicate(format: "label == %@", "Settings")
    ).firstMatch
    XCTAssertTrue(settings.waitForExistence(timeout: 10))
    settings.tap()
    let general = app.buttons["settings.category.general"]
    if general.exists { general.tap() }
    let picker = app.descendants(matching: .any).matching(
      identifier: "settings.temperatureUnit"
    ).firstMatch
    for _ in 0..<5 where !picker.isHittable { app.swipeUp() }
    XCTAssertTrue(picker.isHittable, app.debugDescription)
    picker.tap()
    let option = app.buttons[unit].firstMatch
    XCTAssertTrue(option.waitForExistence(timeout: 5), app.debugDescription)
    option.tap()
  }

  private func verifySampleTemperatureUnit(_ unit: String, context: String) {
    let home = app.descendants(matching: .any).matching(
      NSPredicate(format: "label == %@", "Home")
    ).firstMatch
    if home.isHittable && !home.isSelected { home.tap() }
    let sample = app.buttons["View Sample Data"]
    XCTAssertTrue(sample.waitForExistence(timeout: 10), app.debugDescription)
    sample.tap()
    let record = app.buttons.matching(
      NSPredicate(format: "identifier BEGINSWITH %@", "home.record.")
    ).firstMatch
    XCTAssertTrue(record.waitForExistence(timeout: 10), app.debugDescription)
    record.tap()
    XCTAssertTrue(app.navigationBars["Details"].waitForExistence(timeout: 10))
    let temperature = app.staticTexts.matching(
      NSPredicate(format: "label CONTAINS %@", unit)
    ).firstMatch
    for _ in 0..<9 where !temperature.isHittable { app.swipeUp() }
    XCTAssertTrue(temperature.isHittable, "\(context): \(app.debugDescription)")
  }

  func testStatisticsCards() {
    app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
    app.launch()
    let tab = app.descendants(matching: .any).matching(
      NSPredicate(format: "label == %@", "Analytics")
    ).firstMatch
    XCTAssertTrue(tab.waitForExistence(timeout: 10))
    tab.tap()
    let statistics = app.otherElements["analytics.statistics"].firstMatch
    for _ in 0..<6 {
      if statistics.exists && statistics.isHittable { break }
      app.swipeUp()
    }
    app.swipeUp()
    XCTAssertTrue(app.staticTexts["Statistics"].firstMatch.exists)
    screenshot("Device Statistics")
  }

  func testLanguageAtBottom() {
    app.launch()
    openLanguage()
    XCTAssertTrue(app.buttons["language.en"].exists)
    screenshot("Language Settings at Bottom")
  }

  func testSettingsSidebarRemainsVisible() {
    app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
    app.launch()
    openLanguage()
    let watch = app.buttons["settings.category.appleWatch"]
    screenshot("Language Sidebar")
    XCTAssertTrue(watch.exists, app.debugDescription)
    let sidebar = app.scrollViews.containing(.button, identifier: "settings.language").firstMatch
    if !watch.isHittable { sidebar.swipeDown() }
    watch.tap()
    screenshot("Watch Settings Sidebar")
    XCTAssertTrue(app.buttons["settings.language"].exists)
    app.buttons["settings.category.advanced"].tap()
    screenshot("Advanced Light Settings")
  }

  func testMacTransferRemainsInIPadSettingsPane() {
    app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
    app.launch()
    let settings = app.descendants(matching: .any).matching(
      NSPredicate(format: "label == %@", "Settings")
    ).firstMatch
    XCTAssertTrue(settings.waitForExistence(timeout: 10))
    settings.tap()
    let advanced = app.buttons["settings.category.advanced"]
    XCTAssertTrue(advanced.waitForExistence(timeout: 10))
    let collection = app.buttons["settings.category.automaticCollection"]
    XCTAssertTrue(collection.waitForExistence(timeout: 10))
    collection.tap()
    let macTransfer = app.buttons["settings.macTransfer"]
    XCTAssertTrue(macTransfer.waitForExistence(timeout: 10))
    macTransfer.tap()
    XCTAssertTrue(
      app.buttons["settings.category.general"].exists,
      "The iPad settings sidebar should remain visible")
    XCTAssertTrue(app.buttons["settings.category.advanced"].exists)
    XCTAssertTrue(app.staticTexts["macTransfer.connectionPhase"].waitForExistence(timeout: 10))
    let receiveNow = app.buttons["macTransfer.receiveNow"]
    XCTAssertTrue(receiveNow.exists)
    XCTAssertFalse(receiveNow.isEnabled, "Receiving requires a Mac pairing")
    let cellular = app.switches["macTransfer.allowCellularData"]
    XCTAssertTrue(cellular.waitForExistence(timeout: 10))
    func waitForValue(_ value: String) {
      let condition = XCTNSPredicateExpectation(
        predicate: NSPredicate(format: "value == %@", value), object: cellular)
      XCTAssertEqual(XCTWaiter.wait(for: [condition], timeout: 5), .completed)
    }
    if cellular.value as? String == "1" {
      cellular.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
      waitForValue("0")
    }
    XCTAssertEqual(cellular.value as? String, "0")
    cellular.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
    waitForValue("1")
    cellular.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
    waitForValue("0")
    screenshot("Mac Transfer iPad Settings Pane")
  }

  func testMacTransferReceiveControlOnIPhone() {
    app.launchArguments += ["-selectedTabIndex", "2"]
    app.launch()
    let settings = app.descendants(matching: .any).matching(
      NSPredicate(format: "label == %@", "Settings")
    ).firstMatch
    XCTAssertTrue(settings.waitForExistence(timeout: 10))
    settings.tap()
    let advanced = app.buttons["settings.automaticCollection"]
    for _ in 0..<8 {
      if advanced.exists && advanced.isHittable { break }
      app.swipeUp()
    }
    XCTAssertTrue(advanced.waitForExistence(timeout: 10))
    advanced.tap()
    let macTransfer = app.buttons["settings.macTransfer"]
    XCTAssertTrue(macTransfer.waitForExistence(timeout: 10))
    macTransfer.tap()
    XCTAssertTrue(app.staticTexts["macTransfer.connectionPhase"].waitForExistence(timeout: 10))
    XCTAssertFalse(app.buttons["macTransfer.receiveNow"].isEnabled)
    screenshot("Mac Transfer iPhone Connection Status")
    let windows = app.segmentedControls.buttons["Windows"]
    for _ in 0..<12 {
      if windows.isHittable { break }
      app.swipeUp()
    }
    XCTAssertTrue(windows.isHittable, app.debugDescription)
    windows.tap()
    XCTAssertTrue(app.staticTexts["Windows 11 only (build 22000 or newer)."].exists)
    XCTAssertTrue(app.staticTexts["Install the Windows 11 app"].exists)
    app.segmentedControls.buttons["Mac"].tap()
    XCTAssertTrue(app.staticTexts["Install Mac app"].exists)
  }

  func testDeviceProfileEditAndRestore() {
    app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
    app.launch()
    let settings = app.descendants(matching: .any).matching(
      NSPredicate(format: "label == %@", "Settings")
    ).firstMatch
    XCTAssertTrue(settings.waitForExistence(timeout: 10))
    settings.tap()
    let advanced =
      app.buttons["settings.category.advanced"].exists
      ? app.buttons["settings.category.advanced"] : app.buttons["settings.advanced"]
    for _ in 0..<8 {
      if advanced.isHittable { break }
      app.swipeUp()
    }
    advanced.tap()
    let library = app.buttons["settings.deviceProfiles"]
    XCTAssertTrue(library.waitForExistence(timeout: 10))
    library.tap()
    let search = app.textFields["profiles.search"]
    XCTAssertTrue(search.waitForExistence(timeout: 10))
    search.tap()
    search.typeText("iPhone 15 Pro")
    let model = app.buttons["profiles.model.bundled:iPhone 15 Pro"]
    XCTAssertTrue(model.waitForExistence(timeout: 5))
    model.tap()
    let capacity = app.textFields["profiles.capacity"]
    XCTAssertTrue(capacity.waitForExistence(timeout: 5))
    let original = capacity.value as! String
    capacity.tap()
    capacity.typeText(
      String(repeating: XCUIKeyboardKey.delete.rawValue, count: original.count) + "4000")
    if app.buttons["Close"].exists { app.buttons["Close"].tap() }
    app.swipeUp()
    func tap(_ identifier: String) {
      let button = app.buttons[identifier]
      for _ in 0..<8 {
        if button.isHittable { break }
        app.swipeUp()
      }
      XCTAssertTrue(button.exists)
      button.tap()
    }
    tap("profiles.save")
    XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout: 5))
    app.alerts.buttons["OK"].tap()
    tap("profiles.apply")
    app.alerts.buttons["Apply Saved Values to Logs"].tap()
    XCTAssertTrue(app.alerts.buttons["OK"].waitForExistence(timeout: 10))
    screenshot("Profile Applied")
    app.alerts.buttons["OK"].tap()
    tap("profiles.restore")
    app.alerts.buttons["Restore Initial Values"].tap()
    app.alerts.buttons["OK"].tap()
    tap("profiles.apply")
    app.alerts.buttons["Apply Saved Values to Logs"].tap()
    XCTAssertTrue(app.alerts.buttons["OK"].waitForExistence(timeout: 10))
    app.alerts.buttons["OK"].tap()
    for _ in 0..<8 {
      if capacity.isHittable { break }
      app.swipeDown()
    }
    XCTAssertEqual(capacity.value as? String, original)
    screenshot("Profile Restored")
  }

  func testChartRangeIndependence() {
    app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
    app.launch()
    if app.buttons["View Sample Data"].exists { app.buttons["View Sample Data"].tap() }
    let analytics = app.descendants(matching: .any).matching(
      NSPredicate(format: "label == %@", "Analytics")
    ).firstMatch
    XCTAssertTrue(analytics.waitForExistence(timeout: 10))
    analytics.tap()
    let health = app.buttons["chart.range"].firstMatch
    XCTAssertTrue(health.waitForExistence(timeout: 10))
    health.tap()
    app.buttons["1m"].firstMatch.tap()
    let healthWindow = app.staticTexts["chart.window"].firstMatch.label
    let cycle = app.buttons["chart.cycle.range"].firstMatch
    if UIDevice.current.userInterfaceIdiom == .pad {
      for _ in 0..<5 {
        if cycle.isHittable { break }
        app.swipeUp()
      }
      XCTAssertTrue(cycle.exists)
      cycle.tap()
      app.buttons["1w"].firstMatch.tap()
      XCTAssertTrue(cycle.label.contains("1w"))
      for _ in 0..<5 {
        if health.isHittable { break }
        app.swipeDown()
      }
      XCTAssertTrue(health.label.contains("1m"))
      XCTAssertEqual(app.staticTexts["chart.window"].firstMatch.label, healthWindow)
      health.tap()
      app.buttons["Auto"].firstMatch.tap()
      XCUIDevice.shared.orientation = .landscapeLeft
      for _ in 0..<5 {
        if cycle.isHittable { break }
        app.swipeUp()
      }
      XCTAssertTrue(
        cycle.label.contains("1w"), "Cycle range must survive health changes and rotation")
    } else {
      app.swipeUp()
      XCTAssertFalse(cycle.exists, "iPhone keeps one shared range selector")
    }
    screenshot("Chart Range Independence")
  }

  func testLocalizedDeviceChartsDoNotCrash() {
    app.launchEnvironment["MOCHI_CHART_LOCALIZATION_TEST"] = "1"
    app.launchArguments += [
      "-appLanguage", "zh-Hans", "-AppleLanguages", "(zh-Hans)",
      "-AppleLocale", "zh_CN",
    ]
    app.launch()
    let sample = app.buttons["查看示例数据"]
    XCTAssertTrue(sample.waitForExistence(timeout: 10))
    sample.tap()
    let analytics = app.descendants(matching: .any).matching(
      NSPredicate(format: "label == %@", "分析")
    ).firstMatch
    XCTAssertTrue(analytics.waitForExistence(timeout: 10))
    analytics.tap()
    let localizedName = app.staticTexts["iPad Pro 11 (第1代)"].firstMatch
    XCTAssertTrue(localizedName.waitForExistence(timeout: 15), app.debugDescription)
    XCTAssertTrue(app.buttons["chart.range"].firstMatch.exists)
    let cycleTrend = app.staticTexts["循环次数趋势"].firstMatch
    for _ in 0..<10 {
      if cycleTrend.isHittable { break }
      app.swipeUp()
    }
    XCTAssertTrue(
      cycleTrend.waitForExistence(timeout: 5) && cycleTrend.isHittable,
      "Both localized trend charts must render without a Charts scale crash")
  }

  func testRecordDetailShareOpensWithLocalizedRecords() {
    app.launchEnvironment["MOCHI_CHART_LOCALIZATION_TEST"] = "1"
    app.launchEnvironment["MOCHI_SHARE_SINGLE_RECORD_TEST"] = "1"
    app.launchArguments += [
      "-appLanguage", "zh-Hans", "-AppleLanguages", "(zh-Hans)",
      "-AppleLocale", "zh_CN",
    ]
    app.launch()
    let sample = app.buttons["查看示例数据"]
    XCTAssertTrue(sample.waitForExistence(timeout: 10))
    sample.tap()
    let record = app.buttons.matching(
      NSPredicate(format: "identifier BEGINSWITH %@", "home.record.")
    ).firstMatch
    XCTAssertTrue(record.waitForExistence(timeout: 15))
    record.tap()
    let share = app.buttons["record.share"]
    XCTAssertTrue(share.waitForExistence(timeout: 10))
    share.tap()
    XCTAssertTrue(
      app.otherElements["ActivityListView"].waitForExistence(timeout: 20),
      "The record share sheet must open after rendering its chart image")
  }

  func testAddDeviceFromLibrary() {
    app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
    app.launch()
    let settings = app.descendants(matching: .any).matching(
      NSPredicate(format: "label == %@", "Settings")
    ).firstMatch
    XCTAssertTrue(settings.waitForExistence(timeout: 10))
    settings.tap()
    let advanced =
      app.buttons["settings.category.advanced"].exists
      ? app.buttons["settings.category.advanced"] : app.buttons["settings.advanced"]
    for _ in 0..<8 {
      if advanced.isHittable { break }
      app.swipeUp()
    }
    advanced.tap()
    app.buttons["settings.deviceProfiles"].tap()
    XCTAssertTrue(app.buttons["profiles.addRow"].waitForExistence(timeout: 10))
    app.buttons["profiles.addRow"].tap()
    let name = "Manual Test " + UUID().uuidString.prefix(8)
    let identifier = "iPhone999," + String(Int(Date().timeIntervalSince1970))
    let field = app.textFields["profiles.name"]
    XCTAssertTrue(field.waitForExistence(timeout: 5))
    field.tap()
    field.typeText(name)
    app.textFields["profiles.capacity"].tap()
    app.textFields["profiles.capacity"].typeText("4000")
    let ids = app.textViews["profiles.identifiers"]
    for _ in 0..<4 {
      if ids.isHittable { break }
      app.swipeUp()
    }
    ids.tap()
    ids.typeText(identifier)
    app.buttons["profiles.addSave"].tap()
    XCTAssertTrue(app.textFields["profiles.search"].waitForExistence(timeout: 5))
    app.terminate()
    app.launch()
    settings.tap()
    for _ in 0..<8 {
      if advanced.isHittable { break }
      app.swipeUp()
    }
    advanced.tap()
    app.buttons["settings.deviceProfiles"].tap()
    let search = app.textFields["profiles.search"]
    XCTAssertTrue(search.waitForExistence(timeout: 5))
    search.tap()
    search.typeText(name)
    XCTAssertTrue(app.staticTexts[name].firstMatch.waitForExistence(timeout: 5))
    screenshot("Manually Added Device")
  }

  func testDeviceCategoriesAndGeneralSettings() {
    app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
    app.launch()
    let settings = app.descendants(matching: .any).matching(
      NSPredicate(format: "label == %@", "Settings")
    ).firstMatch
    XCTAssertTrue(settings.waitForExistence(timeout: 10))
    settings.tap()
    if app.buttons["settings.category.general"].exists {
      app.buttons["settings.category.general"].tap()
    }
    screenshot("General Settings Unified")
    let advanced =
      app.buttons["settings.category.advanced"].exists
      ? app.buttons["settings.category.advanced"] : app.buttons["settings.advanced"]
    for _ in 0..<8 {
      if advanced.isHittable { break }
      app.swipeUp()
    }
    advanced.tap()
    app.buttons["settings.deviceProfiles"].tap()
    XCTAssertTrue(app.textFields["profiles.search"].waitForExistence(timeout: 10))
    for category in ["iPhone", "iPad", "Apple Watch", "iPod", "other"] {
      XCTAssertTrue(
        app.descendants(matching: .any).matching(identifier: "profiles.category." + category)
          .firstMatch.exists)
    }
    screenshot("Device Categories")
    let search = app.textFields["profiles.search"]
    search.tap()
    search.typeText("iPhone 15 Pro")
    XCTAssertTrue(app.buttons["profiles.model.bundled:iPhone 15 Pro"].waitForExistence(timeout: 5))
  }

  func testDeviceCatalogSettingsInEightLanguages() {
    let checkNames = [
      "en": "Check for updates now", "ja": "今すぐ更新を確認",
      "de": "Jetzt nach Updates suchen", "es": "Buscar actualizaciones ahora",
      "fr": "Rechercher une mise à jour", "ko": "지금 업데이트 확인",
      "zh-Hans": "立即检查更新", "zh-Hant": "立即檢查更新",
      "pt-BR": "Buscar atualizações agora", "vi": "Kiểm tra bản cập nhật ngay",
      "th": "ตรวจหารายการอัปเดตตอนนี้", "tr": "Güncellemeleri şimdi denetle",
    ]
    for language in testLanguages {
      app.launchArguments = [
        "-hasCompletedTutorial", "YES", "-showPopupOnLoad", "NO", "-iCloudSyncEnabled", "NO",
        "-appLanguage", language, "-AppleLanguages", "(\(language))",
        "-deviceCatalog.automaticUpdates", "NO", "-LastKnownAppVersion", "4.1.0",
        "-pcAutomaticCollectionEnabled", "NO", "-localAutomaticCollectionEnabled", "NO",
      ]
      app.launch()
      let settings = app.descendants(matching: .any)
        .matching(NSPredicate(format: "label == %@", screenTitles[language]!.settings)).firstMatch
      XCTAssertTrue(settings.waitForExistence(timeout: 15), app.debugDescription)
      settings.tap()
      let advanced =
        app.buttons["settings.category.advanced"].exists
        ? app.buttons["settings.category.advanced"] : app.buttons["settings.advanced"]
      for _ in 0..<10 {
        if advanced.isHittable { break }
        app.swipeUp()
      }
      XCTAssertTrue(advanced.isHittable, app.debugDescription)
      advanced.tap()
      app.buttons["settings.deviceProfiles"].tap()
      let updateSettings = app.buttons["catalog.settings"]
      XCTAssertTrue(updateSettings.waitForExistence(timeout: 10), app.debugDescription)
      updateSettings.tap()
      let check = app.buttons["catalog.checkNow"]
      XCTAssertTrue(check.waitForExistence(timeout: 10), app.debugDescription)
      XCTAssertTrue(check.label.contains(checkNames[language]!), app.debugDescription)
      XCTAssertTrue(check.isHittable && check.isEnabled)
      XCTAssertEqual(app.switches["catalog.automatic"].value as? String, "0")
      XCTAssertTrue(
        app.staticTexts.matching(identifier: "catalog.version").allElementsBoundByIndex.contains {
          Int($0.label) != nil
        }, "A valid data revision is shown even after a data-only update")
      screenshot("Device catalog settings \(language)")
      check.tap()
      let result = app.staticTexts["catalog.result"]
      XCTAssertTrue(result.waitForExistence(timeout: 45), app.debugDescription)
      XCTAssertFalse(result.label.hasPrefix("catalog_"), "Results must be localized")
      XCTAssertTrue(check.isEnabled, "Manual checks remain available when automatic checks are off")
      app.terminate()
    }
  }

  func testIPadAdvancedPagesStayInSettingsPane() {
    app.launch()
    let settings = app.descendants(matching: .any)
      .matching(NSPredicate(format: "label == %@", "Settings")).firstMatch
    XCTAssertTrue(settings.waitForExistence(timeout: 10))
    settings.tap()
    let advanced = app.buttons["settings.category.advanced"]
    XCTAssertTrue(advanced.waitForExistence(timeout: 10))
    advanced.tap()

    let profiles = app.buttons["settings.deviceProfiles"]
    XCTAssertTrue(profiles.waitForExistence(timeout: 10))
    profiles.tap()
    let search = app.textFields["profiles.search"]
    XCTAssertTrue(search.waitForExistence(timeout: 10))
    XCTAssertGreaterThan(
      search.frame.minX, advanced.frame.maxX,
      "Device management should remain in the right settings pane")
    let back = app.buttons["BackButton"].firstMatch
    XCTAssertTrue(app.staticTexts["Device Library"].isHittable)
    XCTAssertLessThan(
      app.buttons["profiles.addRow"].frame.minY - back.frame.maxY, 65,
      "Device management should not leave a large empty title area")
    screenshot("iPad Device Management Pane")
    search.tap()
    search.typeText("iPhone 15 Pro")
    let model = app.buttons["profiles.model.bundled:iPhone 15 Pro"]
    XCTAssertTrue(model.waitForExistence(timeout: 5))
    model.tap()
    let capacity = app.textFields["profiles.capacity"]
    XCTAssertTrue(capacity.waitForExistence(timeout: 5))
    XCTAssertGreaterThan(
      capacity.frame.minX, advanced.frame.maxX,
      "Device editing should remain in the right settings pane")
    app.buttons["BackButton"].firstMatch.tap()
    XCTAssertTrue(search.waitForExistence(timeout: 5))
    app.buttons["BackButton"].firstMatch.tap()

    // PC transfer moved to Automatic Log Collection; device profiles remain in Advanced.
    let collection = app.buttons["settings.category.automaticCollection"]
    XCTAssertTrue(collection.waitForExistence(timeout: 10))
    collection.tap()
    let transfer = app.buttons["settings.macTransfer"]
    XCTAssertTrue(transfer.waitForExistence(timeout: 10))
    transfer.tap()
    let connection = app.staticTexts["macTransfer.connectionPhase"]
    XCTAssertTrue(connection.waitForExistence(timeout: 10))
    XCTAssertGreaterThan(
      connection.frame.minX, advanced.frame.maxX,
      "PC transfer should remain in the right settings pane")
    screenshot("iPad PC Transfer Pane")
    app.buttons["BackButton"].firstMatch.tap()
    XCTAssertTrue(transfer.waitForExistence(timeout: 10))
    advanced.tap()
    XCTAssertTrue(profiles.waitForExistence(timeout: 10))
  }

  private func verifyOverview(size: String) {
    app.launchArguments += ["-UIPreferredContentSizeCategoryName", size]
    app.launch()
    let sample = app.buttons["View Sample Data"]
    if sample.waitForExistence(timeout: 5) { sample.tap() }
    // A phone list lazily creates rows; the first device can be a Watch.
    let record = app.buttons.matching(
      NSPredicate(format: "identifier BEGINSWITH %@", "home.record.")
    ).firstMatch
    // At accessibility sizes the lazy list's first row can begin below the banner.
    for _ in 0..<4 {
      if record.exists && record.isHittable { break }
      app.swipeUp()
    }
    XCTAssertTrue(record.waitForExistence(timeout: 15), app.debugDescription)
    screenshot("Refreshed Home")
    for title in ["Analytics", "Settings"] {
      let tab = app.descendants(matching: .any).matching(
        NSPredicate(format: "label == %@", title)
      ).firstMatch
      XCTAssertTrue(tab.waitForExistence(timeout: 5), app.debugDescription)
      tab.tap()
      if title == "Analytics" {
        XCTAssertTrue(
          app.buttons["chart.range"].firstMatch.waitForExistence(timeout: 10), app.debugDescription)
      } else {
        XCTAssertTrue(
          app.switches["settings.recordInfo"].firstMatch.waitForExistence(timeout: 10),
          app.debugDescription)
      }
      screenshot("Refreshed " + title)
    }
  }

  private func openLanguage() {
    if app.buttons["language.en"].exists { return }
    if app.tabBars.buttons.count >= 3 {
      app.tabBars.buttons.element(boundBy: 2).tap()
    } else {
      // iPad's floating tab bar exposes cells in iOS 27.
      let settings = app.descendants(matching: .any).matching(
        NSPredicate(format: "label == %@ OR label == %@", "Settings", "Einstellungen")
      ).firstMatch
      XCTAssertTrue(settings.waitForExistence(timeout: 5), app.debugDescription)
      settings.tap()
    }
    let link = app.buttons["settings.language"]
    for _ in 0..<8 {
      if link.exists && link.isHittable { break }
      let sidebar = app.scrollViews.containing(.button, identifier: "settings.language").firstMatch
      if sidebar.exists { sidebar.swipeUp() } else { app.swipeUp() }
    }
    XCTAssertTrue(link.waitForExistence(timeout: 5))
    link.tap()
    XCTAssertTrue(app.buttons["language.en"].waitForExistence(timeout: 5))
  }

  private func screenshot(_ name: String) {
    if name.hasPrefix("store_"), UIDevice.current.userInterfaceIdiom == .phone,
      app.frame.width > 600
    {
      // The open Duo can keep the outer screen as XCTest's primary display.
      // Capture its actual active inner screen instead of an empty app crop.
      let captures = XCUIScreen.screens.map { $0.screenshot() }
      guard
        let capture = captures.first(where: { snapshot in
          guard let image = snapshot.image.cgImage,
            min(image.width, image.height) >= 2000,
            max(image.width, image.height) >= 2800
          else { return false }
          var pixels = [UInt8](repeating: 0, count: 16 * 16 * 4)
          guard
            let context = CGContext(
              data: &pixels, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 64,
              space: CGColorSpaceCreateDeviceRGB(),
              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
          else { return false }
          context.draw(image, in: CGRect(x: 0, y: 0, width: 16, height: 16))
          return stride(from: 0, to: pixels.count, by: 4).contains {
            max(pixels[$0], pixels[$0 + 1], pixels[$0 + 2]) > 20
          }
        })
      else {
        XCTFail("No readable inner Duo screenshot among \(captures.count) active displays")
        return
      }
      let attachment = XCTAttachment(screenshot: capture)
      attachment.name = name
      attachment.lifetime = .keepAlways
      add(attachment)
      return
    }
    let attachment = XCTAttachment(
      screenshot: name.hasPrefix("store_") ? app.screenshot() : XCUIScreen.main.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  private func systemLanguageButton() -> XCUIElement {
    let button = app.buttons["language.system"]
    for _ in 0..<8 {
      if button.exists && button.isHittable { break }
      app.swipeDown()
    }
    XCTAssertTrue(button.exists)
    return button
  }

  func testLanguageSelectionPersistsAndUsesDeviceDefault() {
    app.launch()
    openLanguage()
    systemLanguageButton().tap()
    openLanguage()
    XCTAssertTrue(systemLanguageButton().label.contains("Follow device settings"))
    let german = app.buttons["language.de"]
    for _ in 0..<8 {
      if german.isHittable { break }
      app.swipeUp()
    }
    german.tap()
    openLanguage()
    screenshot("German language settings")
    XCTAssertTrue(systemLanguageButton().label.contains("Gerätesprache verwenden"))
    app.terminate()
    app.launch()
    openLanguage()
    XCTAssertTrue(systemLanguageButton().label.contains("Gerätesprache verwenden"))
    systemLanguageButton().tap()
  }

  func testSettingsAtLargeTextAndLandscape() {
    app.launchArguments += [
      "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL",
    ]
    app.launch()
    openLanguage()
    screenshot("Language settings at largest text size")
    XCUIDevice.shared.orientation = .landscapeLeft
    let rotated = XCTNSPredicateExpectation(
      predicate: NSPredicate { _, _ in
        self.app.frame.width > self.app.frame.height
      }, object: nil)
    XCTAssertEqual(
      XCTWaiter.wait(for: [rotated], timeout: 5), .completed,
      "The app must actually rotate")
    // Wait for the system rotation animation before capturing the whole display.
    Thread.sleep(forTimeInterval: 1)
    XCTAssertTrue(app.buttons["language.en"].waitForExistence(timeout: 5))
    screenshot("Language settings in landscape")
    XCUIDevice.shared.orientation = .portrait
  }
}
