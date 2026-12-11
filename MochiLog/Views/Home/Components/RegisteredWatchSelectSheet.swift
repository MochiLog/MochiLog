import SwiftUI

/// ログ記録時に登録済みWatchから選択するシート
struct RegisteredWatchSelectSheet: View {
  @Environment(\.dismiss) private var dismiss
  @ObservedObject var appSettings = AppSettings.shared

  let onSelect: (String) -> Void
  var onSelectOtherModel: (() -> Void)? = nil

  var body: some View {
    NavigationStack {
      List {
        Section {
          ForEach(appSettings.registeredWatches, id: \.self) { watchModel in
            // Buttonではなく行全体をタップ可能にする
            HStack {
              Label {
                Text(DeviceLibrary.localizedName(for: watchModel))
              } icon: {
                Image(systemName: "applewatch")
                  .foregroundStyle(appSettings.accentColor.color)
              }
              Spacer()
              Image(systemName: "chevron.right")
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
            .onTapGesture {
              // onDismiss との競合で pendingParseResult が先にクリアされないよう同期実行してから閉じる
              onSelect(watchModel)
              dismiss()
            }
          }
        } header: {
          Text(L10n.string("select_registered_watch", table: "Settings"))
        }

        if let onSelectOtherModel {
          Section {
            Button {
              onSelectOtherModel()
            } label: {
              HStack {
                Label(
                  L10n.string("select_watch", table: "Settings"),
                  systemImage: "list.bullet"
                )
                Spacer()
                Image(systemName: "chevron.right")
                  .font(.caption)
                  .foregroundStyle(.secondary)
              }
            }
          }
        }
      }
      .navigationTitle(L10n.string("select_watch", table: "Settings"))
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button(L10n.string("cancel", table: "Common")) {
            dismiss()
          }
        }
      }
    }
    .tint(appSettings.accentColor.color)
  }
}
