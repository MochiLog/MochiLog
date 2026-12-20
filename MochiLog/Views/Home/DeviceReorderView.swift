import SwiftUI

struct DeviceReorderView: View {
  @Environment(\.dismiss) private var dismiss
  @State var items: [String]
  var onSave: ([String]) -> Void

  /// 一覧と編集画面で同じ順序を使い、新しく追加された機種は末尾に並べる。
  static func orderedItems(_ names: some Sequence<String>, order: [String]) -> [String] {
    var remaining = Set(names)
    let registered = order.filter { remaining.remove($0) != nil }
    return registered + remaining.sorted()
  }

  var body: some View {
    NavigationStack {
      List {
        ForEach(items, id: \.self) { item in
          Text(DeviceLibrary.localizedName(for: item))
        }
        .onMove(perform: move)
      }
      .navigationTitle(L10n.string("sort_devices", table: "Home"))
      .navigationBarTitleDisplayMode(.inline)
      .environment(\.editMode, .constant(.active))
      .toolbar {
        ToolbarItem(placement: .navigationBarLeading) {
          Button(L10n.string("cancel", table: "Common")) {
            dismiss()
          }
          .tint(.primary)
        }
        ToolbarItem(placement: .navigationBarTrailing) {
          Button(L10n.string("save", table: "Common")) {
            onSave(items)
            dismiss()
          }
        }
      }
    }
  }

  private func move(from source: IndexSet, to destination: Int) {
    items.move(fromOffsets: source, toOffset: destination)
  }
}
