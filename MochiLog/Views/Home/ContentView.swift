import SwiftUI

struct ContentView: View {
  var body: some View {
    MainTabView()
  }
}

/// グラフ・サマリー・設定で統一感のあるサーフェスを提供するモディファイア
struct MochiCardSurface: ViewModifier {
  @Environment(\.colorScheme) private var colorScheme
  let cornerRadius: CGFloat
  var showsShadow: Bool = true

  func body(content: Content) -> some View {
    let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
    content
      .background {
        // 影はカード本体ではなく背景の単純な角丸シェイプにのみ適用し、
        // 巨大な子階層（iPadの多数カード等）では showsShadow = false で毎フレームの再合成を防ぐ。
        // ダークモード時は影の透明度が0のためモディファイア自体を省略する。
        if colorScheme == .dark || !showsShadow {
          shape.fill(Color(uiColor: .secondarySystemGroupedBackground))
        } else {
          shape
            .fill(Color(uiColor: .secondarySystemGroupedBackground))
            .mochiShadow(color: .black.opacity(0.03), radius: 12, y: 4)
        }
      }
      .overlay {
        shape
          .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.055), lineWidth: 1)
      }
  }
}

/// デバイス名に対応する SF Symbol を返す共通ヘルパー
enum MochiDeviceSymbol {
  static func systemName(for deviceName: String) -> String {
    if deviceName.localizedCaseInsensitiveContains("Watch") {
      return "applewatch"
    }
    if deviceName.localizedCaseInsensitiveContains("iPad") {
      return "ipad"
    }
    if deviceName.localizedCaseInsensitiveContains("iPod") {
      return "ipodtouch"
    }
    if deviceName.localizedCaseInsensitiveContains("MagSafe") {
      return "battery.100.bolt"
    }
    return "iphone"
  }
}

/// セクション見出しやバナーで共通利用する柔らかいティント付きアイコンバッジ
struct MochiIconBadge: View {
  let systemName: String
  let tint: Color
  var size: CGFloat = 28
  var iconFont: Font = .caption.weight(.semibold)
  var cornerRadius: CGFloat? = nil

  var body: some View {
    let radius = cornerRadius ?? (size * 0.34)
    Image(systemName: systemName)
      .font(iconFont)
      .foregroundStyle(tint)
      .frame(width: size, height: size)
      .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: radius, style: .continuous))
      .accessibilityHidden(true)
  }
}

/// 空状態画面で一貫した柔らかい佇まいを提供する共通レイアウト
struct MochiEmptyStateView<Actions: View>: View {
  let systemImage: String
  let title: String
  let description: String
  var tint: Color = .secondary
  @ViewBuilder let actions: () -> Actions

  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    VStack(spacing: 18) {
      ZStack {
        Circle()
          .fill(tint.opacity(colorScheme == .dark ? 0.18 : 0.11))
          .frame(width: 88, height: 88)
        Circle()
          .strokeBorder(tint.opacity(colorScheme == .dark ? 0.28 : 0.18), lineWidth: 1)
          .frame(width: 88, height: 88)
        Image(systemName: systemImage)
          .font(.system(size: 36, weight: .medium))
          .foregroundStyle(tint)
      }
      .accessibilityHidden(true)

      VStack(spacing: 8) {
        Text(title)
          .font(.title3.weight(.semibold))
          .multilineTextAlignment(.center)
        Text(description)
          .font(.subheadline)
          .foregroundStyle(.secondary)
          .multilineTextAlignment(.center)
          .fixedSize(horizontal: false, vertical: true)
      }
      .frame(maxWidth: 360)

      actions()
    }
    .padding(.horizontal, 28)
    .padding(.vertical, 32)
  }
}

extension View {
  func mochiCard(cornerRadius: CGFloat = 24, showsShadow: Bool = true) -> some View {
    modifier(MochiCardSurface(cornerRadius: cornerRadius, showsShadow: showsShadow))
  }
}
