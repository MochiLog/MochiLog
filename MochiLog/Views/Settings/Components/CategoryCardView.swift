import SwiftUI

// MARK: - カテゴリカードビュー
struct CategoryCardView: View {
  let title: String
  let icon: String
  let isSelected: Bool

  @Environment(\.colorScheme) private var colorScheme

  init(category: SettingsCategory, isSelected: Bool) {
    self.init(title: category.title, icon: category.icon, isSelected: isSelected)
  }

  init(title: String, icon: String, isSelected: Bool) {
    self.title = title
    self.icon = icon
    self.isSelected = isSelected
  }

  var body: some View {
    let cardShape = RoundedRectangle(cornerRadius: 16, style: .continuous)
    HStack(spacing: 14) {
      Image(systemName: icon)
        .font(.system(size: 17, weight: .semibold))
        .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
        .frame(width: 36, height: 36)
        .background(
          Color.accentColor.opacity(isSelected ? 0.16 : 0.08),
          in: RoundedRectangle(cornerRadius: 11, style: .continuous)
        )
        .accessibilityHidden(true)

      Text(title)
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
        .multilineTextAlignment(.leading)

      Spacer(minLength: 0)
    }
    .accessibilityAddTraits(isSelected ? .isSelected : [])
    .padding(.horizontal, 14)
    .padding(.vertical, 12)
    .background(
      isSelected ? Color.accentColor.opacity(0.11) : Color(.secondarySystemGroupedBackground),
      in: cardShape
    )
    .overlay {
      cardShape
        .strokeBorder(
          isSelected
            ? Color.accentColor.opacity(0.28)
            : Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.045),
          lineWidth: 1
        )
    }
  }
}
