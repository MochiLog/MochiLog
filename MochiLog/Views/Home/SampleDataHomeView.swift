import Combine
import SwiftUI

// MARK: - サンプルデータホームビュー
/// データがない時にサンプルデータを表示するビュー
/// 共通のRecordListViewを使用してコード重複を排除
struct SampleDataHomeView: View {
  @Binding var showingSampleData: Bool
  /// レコードタップ時のコールバック
  let onRecordTap: (BatteryRecord) -> Void
  let openFilePicker: () -> Void
  @State private var showingReorderSheet = false
  @State private var sampleRecords: [BatteryRecord] = SampleDataProvider.generateSampleRecords()
    .sorted(by: { $0.logDate > $1.logDate })

  var body: some View {
    // 共通のRecordListViewを使用
    RecordListView(
      records: sampleRecords,
      onRecordTap: { record in
        onRecordTap(record)
      },
      onRecordDelete: nil,  // サンプルデータは削除不可
      showContextMenu: false
    ) {
      // サンプルデータバナー（リストと一緒にスクロール）
      SampleDataBanner(
        onClose: {
          withAnimation {
            showingSampleData = false
          }
        },
        onAddData: openFilePicker
      )
    }
  }
}

// MARK: - サンプルデータバナー
struct SampleDataBanner: View {
  let onClose: () -> Void
  let onAddData: () -> Void
  @State private var accentColor = AppSettings.shared.accentColor
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  var body: some View {
    Group {
      if dynamicTypeSize.isAccessibilitySize {
        VStack(alignment: .leading, spacing: 12) {
          HStack(alignment: .top, spacing: 10) {
            MochiIconBadge(
              systemName: "eye.fill",
              tint: accentColor.color,
              size: 32,
              iconFont: .subheadline.weight(.semibold)
            )
            bannerText
          }
          HStack(spacing: 12) {
            addButton
            Spacer()
            closeButton
          }
        }
      } else {
        HStack(spacing: 12) {
          MochiIconBadge(
            systemName: "eye.fill",
            tint: accentColor.color,
            size: 34,
            iconFont: .subheadline.weight(.semibold)
          )
          bannerText
          Spacer(minLength: 4)
          addButton
          closeButton
        }
      }
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 12)
    .mochiLoadingSurface(cornerRadius: 18)
    .overlay {
      RoundedRectangle(cornerRadius: 18, style: .continuous)
        .strokeBorder(accentColor.color.opacity(0.22), lineWidth: 1)
    }
    .accessibilityIdentifier("home.sampleBanner")
    .onReceive(AppSettings.shared.$accentColor.removeDuplicates()) { newValue in
      if accentColor != newValue { accentColor = newValue }
    }
  }

  private var bannerText: some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(L10n.string("sample_data_viewing", table: "Home"))
        .font(.subheadline.weight(.semibold))
      Text(L10n.string("sample_data_hint", table: "Home"))
        .font(.caption)
        .foregroundStyle(.secondary)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .fixedSize(horizontal: false, vertical: true)
  }

  private var addButton: some View {
    Button(L10n.string("add_data", table: "Home"), action: onAddData)
      .font(.caption.weight(.semibold))
      .buttonStyle(.borderedProminent)
      .controlSize(.small)
      .fixedSize(horizontal: true, vertical: false)
  }

  private var closeButton: some View {
    Button(action: onClose) {
      Image(systemName: "xmark.circle.fill")
        .font(.title3)
        .symbolRenderingMode(.hierarchical)
        .foregroundStyle(.secondary)
    }
    .buttonStyle(.plain)
    .frame(minWidth: 32, minHeight: 32)
    .accessibilityLabel(L10n.string("close", table: "Common"))
  }
}

#Preview {
  SampleDataHomeView(
    showingSampleData: .constant(true), onRecordTap: { _ in }, openFilePicker: {})
}
