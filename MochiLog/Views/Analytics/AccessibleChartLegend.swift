import SwiftUI

/// グラフの色キーを安定させたまま、ローカライズ済みデバイス名を分かりやすく表示する凡例
struct AccessibleChartLegend: View {
  let names: [String]
  let colors: [Color]

  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  var body: some View {
    Group {
      if dynamicTypeSize.isAccessibilitySize {
        VStack(alignment: .leading, spacing: 8) {
          legendItems
        }
      } else {
        MochiWrapLayout(horizontalSpacing: 8, verticalSpacing: 8) {
          legendItems
        }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  @ViewBuilder
  private var legendItems: some View {
    ForEach(Array(names.enumerated()), id: \.element) { index, name in
      let dotColor = index < colors.count ? colors[index] : .secondary
      HStack(alignment: .center, spacing: 6) {
        Circle()
          .fill(dotColor)
          .frame(width: 8, height: 8)
          .accessibilityHidden(true)
        Text(DeviceLibrary.localizedName(for: name))
          .font(.caption.weight(.medium))
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }
      .padding(.horizontal, 10)
      .padding(.vertical, 5)
      .background(Color(uiColor: .tertiarySystemGroupedBackground), in: Capsule())
    }
  }
}

/// 項目を横方向に並べ、幅を超えたら自然に折り返す軽量レイアウト
nonisolated private struct MochiWrapLayout: Layout {
  var horizontalSpacing: CGFloat = 8
  var verticalSpacing: CGFloat = 8

  func sizeThatFits(
    proposal: ProposedViewSize,
    subviews: Subviews,
    cache: inout ()
  ) -> CGSize {
    let maxWidth = proposal.width ?? .infinity
    var currentX: CGFloat = 0
    var currentY: CGFloat = 0
    var rowHeight: CGFloat = 0
    var totalWidth: CGFloat = 0

    for subview in subviews {
      let size = subview.sizeThatFits(
        ProposedViewSize(width: maxWidth.isFinite ? maxWidth : nil, height: nil))
      if currentX > 0 && currentX + size.width > maxWidth {
        currentX = 0
        currentY += rowHeight + verticalSpacing
        rowHeight = 0
      }
      totalWidth = max(totalWidth, currentX + size.width)
      rowHeight = max(rowHeight, size.height)
      currentX += size.width + horizontalSpacing
    }
    return CGSize(width: totalWidth, height: currentY + rowHeight)
  }

  func placeSubviews(
    in bounds: CGRect,
    proposal: ProposedViewSize,
    subviews: Subviews,
    cache: inout ()
  ) {
    let maxWidth = bounds.width
    var currentX = bounds.minX
    var currentY = bounds.minY
    var rowHeight: CGFloat = 0

    for subview in subviews {
      let size = subview.sizeThatFits(ProposedViewSize(width: maxWidth, height: nil))
      if currentX > bounds.minX && currentX + size.width > bounds.maxX {
        currentX = bounds.minX
        currentY += rowHeight + verticalSpacing
        rowHeight = 0
      }
      subview.place(
        at: CGPoint(x: currentX, y: currentY),
        anchor: .topLeading,
        proposal: ProposedViewSize(size)
      )
      rowHeight = max(rowHeight, size.height)
      currentX += size.width + horizontalSpacing
    }
  }
}
