import SwiftUI

/// 期間ラベルと十分なタップ領域を備えた共通のグラフ期間セレクター
struct ChartRangeSelector: View {
  @Binding var selectedRange: RangePreset
  let canMoveNext: Bool
  let canMovePrevious: Bool
  let shiftWindow: (Bool) -> Void
  let startDay: Date
  let endDay: Date
  var identifierPrefix = "chart"
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 6) {
        Image(systemName: "calendar")
          .font(.caption2)
          .foregroundStyle(.tertiary)
          .accessibilityHidden(true)
        Text(
          "\(startDay.formatted(date: .abbreviated, time: .omitted)) – \(endDay.formatted(date: .abbreviated, time: .omitted))"
        )
        .accessibilityIdentifier(identifierPrefix + ".window")
        .font(.caption.weight(.medium))
        .monospacedDigit()
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
      }
      let layout =
        dynamicTypeSize.isAccessibilitySize
        ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
        : AnyLayout(HStackLayout(spacing: 8))
      let barShape = RoundedRectangle(cornerRadius: 14, style: .continuous)
      layout {
        Picker(L10n.string("chart_range", table: "Analytics"), selection: $selectedRange) {
          ForEach(RangePreset.manualCases) { preset in
            Text(preset.localizedName).tag(preset)
          }
        }
        .pickerStyle(.menu)
        .accessibilityIdentifier(identifierPrefix + ".range")
        .frame(minHeight: 44)
        if !dynamicTypeSize.isAccessibilitySize { Spacer(minLength: 0) }
        HStack(spacing: 4) {
          Button {
            shiftWindow(true)
          } label: {
            Image(systemName: "chevron.left")
              .font(.subheadline.weight(.semibold))
              .frame(minWidth: 44, minHeight: 44)
              .contentShape(Rectangle())
          }
          .accessibilityLabel(L10n.string("back", table: "Common"))
          .accessibilityIdentifier(identifierPrefix + ".previous")
          .disabled(!canMovePrevious)

          Divider()
            .frame(height: 18)

          Button {
            shiftWindow(false)
          } label: {
            Image(systemName: "chevron.right")
              .font(.subheadline.weight(.semibold))
              .frame(minWidth: 44, minHeight: 44)
              .contentShape(Rectangle())
          }
          .accessibilityLabel(L10n.string("next", table: "Common"))
          .accessibilityIdentifier(identifierPrefix + ".next")
          .disabled(!canMoveNext)
        }
      }
      .font(.subheadline.weight(.medium))
      .buttonStyle(.borderless)
      .padding(.horizontal, 10)
      .background(Color(uiColor: .tertiarySystemGroupedBackground), in: barShape)
      .overlay {
        barShape
          .strokeBorder(Color.primary.opacity(0.06), lineWidth: 1)
      }
    }
  }
}
