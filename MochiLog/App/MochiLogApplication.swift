import SwiftUI
import UIKit

/// Keep an AppGraph available when iOS restores a scene saved by the original
/// SwiftUI app. A UIKit-only entry point can launch successfully, then trap in
/// AppSceneDelegate.stateRestorationActivity when that old scene backgrounds.
@main
struct MochiLogApplication: App {
  @UIApplicationDelegateAdaptor(MochiLogApp.self) private var appDelegate

  var body: some Scene {
    WindowGroup {
      // URL・ファイルオープンは MochiLogSceneDelegate 側で一括ルーティングするため、ここでの二重 onOpenURL は置かない
      MochiLogWindowContent()
    }
  }
}
