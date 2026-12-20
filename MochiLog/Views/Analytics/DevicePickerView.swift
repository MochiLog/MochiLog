import Combine
import SwiftUI

struct DevicePickerView: View {
  let deviceNames: [String]
  @Binding var selectedDevice: String?

  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @State private var isShowingDevicePicker: Bool = false
  @State private var deviceSearchQuery: String = ""
  @State private var accentColor = AppSettings.shared.accentColor

  private var selectedDeviceDisplayName: String {
    if let selectedDevice {
      return DeviceLibrary.localizedName(for: selectedDevice)
    }
    return L10n.string("all_devices", table: "Common")
  }

  private var selectedDeviceIcon: String {
    if let selectedDevice {
      return MochiDeviceSymbol.systemName(for: selectedDevice)
    }
    return "square.stack.3d.up"
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      let layout =
        dynamicTypeSize.isAccessibilitySize
        ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
        : AnyLayout(HStackLayout(alignment: .center, spacing: 12))
      layout {
        HStack(alignment: .top, spacing: 10) {
          MochiIconBadge(
            systemName: selectedDeviceIcon,
            tint: accentColor.color,
            size: 32,
            iconFont: .subheadline.weight(.semibold)
          )
          VStack(alignment: .leading, spacing: 2) {
            Text(L10n.string("select_a_device", table: "Analytics"))
              .font(.headline)
              .foregroundStyle(.primary)

            Text(L10n.string("select_a_device_description", table: "Analytics"))
              .font(.caption)
              .foregroundStyle(.secondary)
              .fixedSize(horizontal: false, vertical: true)
          }
        }

        if !dynamicTypeSize.isAccessibilitySize {
          Spacer(minLength: 8)
        }

        Button {
          deviceSearchQuery = ""
          isShowingDevicePicker = true
        } label: {
          HStack(spacing: 6) {
            Text(selectedDeviceDisplayName)
              .font(.subheadline.weight(.semibold))
              .foregroundStyle(.primary)
              .lineLimit(1)
            Image(systemName: "chevron.up.chevron.down")
              .font(.caption2.weight(.semibold))
              .foregroundStyle(accentColor.color)
              .accessibilityHidden(true)
          }
          .padding(.vertical, 9)
          .padding(.horizontal, 14)
          .background(accentColor.color.opacity(0.11), in: Capsule())
          .overlay {
            Capsule()
              .strokeBorder(accentColor.color.opacity(0.24), lineWidth: 1)
          }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(L10n.string("select_a_device", table: "Analytics")))
        .accessibilityValue(selectedDeviceDisplayName)
        .frame(minHeight: 44)
        .dismissSheetsOnExternalNavigation($isShowingDevicePicker)
        .sheet(isPresented: $isShowingDevicePicker) {
          NavigationStack {
            List {
              Button {
                selectedDevice = nil
                isShowingDevicePicker = false
              } label: {
                HStack(spacing: 10) {
                  MochiIconBadge(
                    systemName: "square.stack.3d.up",
                    tint: accentColor.color,
                    size: 28,
                    iconFont: .caption.weight(.semibold)
                  )
                  Text(L10n.string("all_devices", table: "Common"))
                    .foregroundStyle(accentColor.color)
                    .fontWeight(.medium)
                  Spacer()
                  if selectedDevice == nil {
                    Image(systemName: "checkmark")
                      .font(.subheadline.weight(.semibold))
                      .foregroundStyle(accentColor.color)
                  }
                }
              }

              ForEach(
                deviceNames.filter {
                  deviceSearchQuery.isEmpty
                    ? true
                    : $0.localizedCaseInsensitiveContains(deviceSearchQuery)
                      || DeviceLibrary.localizedName(for: $0)
                        .localizedCaseInsensitiveContains(deviceSearchQuery)
                }, id: \.self
              ) { device in
                Button {
                  selectedDevice = device
                  isShowingDevicePicker = false
                } label: {
                  HStack(spacing: 10) {
                    MochiIconBadge(
                      systemName: MochiDeviceSymbol.systemName(for: device),
                      tint: selectedDevice == device ? accentColor.color : .secondary,
                      size: 28,
                      iconFont: .caption.weight(.semibold)
                    )
                    Text(DeviceLibrary.localizedName(for: device))
                    Spacer()
                    if selectedDevice == device {
                      Image(systemName: "checkmark")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(accentColor.color)
                    }
                  }
                }
                .foregroundStyle(.primary)
              }
            }
            .searchable(text: $deviceSearchQuery)
            .navigationTitle(Text(L10n.string("select_a_device", table: "Analytics")))
            .toolbar {
              ToolbarItem(placement: .cancellationAction) {
                Button(L10n.string("cancel", table: "Common")) {
                  isShowingDevicePicker = false
                }
                .tint(.primary)
              }
            }
          }
        }
      }
    }
    .padding(20)
    .mochiCard()
    .onReceive(AppSettings.shared.$accentColor.removeDuplicates()) { newValue in
      if accentColor != newValue { accentColor = newValue }
    }
  }
}

// MARK: - デバイスチップ
struct DeviceChip: View {
  let name: String
  let isSelected: Bool
  let action: () -> Void
  @State private var accentColor = AppSettings.shared.accentColor

  var body: some View {
    Button(action: action) {
      Text(DeviceLibrary.localizedName(for: name))
        .font(.subheadline)
        .fontWeight(isSelected ? .semibold : .regular)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(
          isSelected
            ? accentColor.color.opacity(0.18)
            : Color(.systemGray5)
        )
        .foregroundStyle(isSelected ? accentColor.color : .primary)
        .clipShape(Capsule())
        .overlay(
          Capsule()
            .stroke(isSelected ? accentColor.color : Color.clear, lineWidth: 1.5)
        )
    }
    .buttonStyle(.plain)
    .onReceive(AppSettings.shared.$accentColor.removeDuplicates()) { newValue in
      if accentColor != newValue { accentColor = newValue }
    }
  }
}

#Preview {
  DevicePickerView(deviceNames: ["iPhone A", "iPad B"], selectedDevice: .constant(nil))
}
