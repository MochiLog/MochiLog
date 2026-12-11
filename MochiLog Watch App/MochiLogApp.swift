//
//  MochiLogApp.swift
//  MochiLog Watch App
//
//  Created by りゅうや on 2026/01/30.
//

import SwiftUI

@main
struct MochiLog_Watch_AppApp: App {
  @StateObject private var languageSettings = LanguageSettings.shared

  init() {
    // バックグラウンド起動や言語切替時に遅延・重複しないようアプリ初期化時に1回だけ開始する
    WatchConnectivityManager.shared.startSession()
  }

  var body: some Scene {
    WindowGroup {
      ContentView()
        .environment(\.locale, L10n.locale)
        .id(languageSettings.selection)
        .environmentObject(WatchConnectivityManager.shared)
    }
  }
}
