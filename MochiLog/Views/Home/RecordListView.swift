import Combine
import SwiftUI
import UIKit

/// ジェネリック型 `RecordListView` 内では `static` ストアドプロパティを定義できないため分離する
private enum RecordListViewAssets {
  static let redTrashImage: UIImage =
    UIImage(systemName: "trash")?.withTintColor(.red, renderingMode: .alwaysOriginal) ?? UIImage()
}

/// 共通のレコードリストビュー
/// サンプルデータと実データで同じレイアウトを使用するための共通コンポーネント
struct RecordListView<Header: View>: View {
  let records: [BatteryRecord]
  private let recordsByDevice: [String: [BatteryRecord]]
  let onRecordTap: ((BatteryRecord) -> Void)?
  let onRecordDelete: ((BatteryRecord) -> Void)?
  let showContextMenu: Bool
  let isSelecting: Bool
  @Binding private var selectedRecordIDs: Set<UUID>
  let header: Header

  private let appSettings = AppSettings.shared
  @State private var deviceSortOrder = AppSettings.shared.deviceSortOrder
  @State private var accentColor = AppSettings.shared.accentColor
  @State private var analysisDataSource = AppSettings.shared.analysisDataSource
  @Environment(\.horizontalSizeClass) private var horizontalSizeClass
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @State private var collapsedSections: Set<String> = []
  @State private var allowSectionAnimation = false

  // MARK: - ページネーション用の状態
  /// 各デバイスの表示件数（初期値: 50件）
  @State private var displayLimits: [String: Int] = [:]
  /// 1デバイスあたりの初期表示件数
  private let initialDisplayLimit = 50
  /// 「もっと読み込む」で追加する件数
  private let loadMoreCount = 50

  /// recordsから直接デバイスセクションを計算
  private var cachedSections: [DeviceSection] {
    // デバイス名を抽出（重複排除）
    let deviceNames = Array(recordsByDevice.keys)

    // AppSettings.deviceSortOrderでソート
    let sortedNames: [String]
    if deviceSortOrder.isEmpty {
      sortedNames = deviceNames.sorted()
    } else {
      var ordered: [String] = []
      var remaining = Set(deviceNames)

      for name in deviceSortOrder {
        if remaining.contains(name) {
          ordered.append(name)
          remaining.remove(name)
        }
      }
      ordered.append(contentsOf: remaining.sorted())
      sortedNames = ordered
    }

    return sortedNames.map {
      DeviceSection(id: $0, displayName: DeviceLibrary.localizedName(for: $0), recordIDs: [])
    }
  }

  init(
    records: [BatteryRecord],
    recordsByDevice: [String: [BatteryRecord]]? = nil,
    onRecordTap: ((BatteryRecord) -> Void)? = nil,
    onRecordDelete: ((BatteryRecord) -> Void)? = nil,
    showContextMenu: Bool = true,
    isSelecting: Bool = false,
    selectedRecordIDs: Binding<Set<UUID>> = .constant([]),
    @ViewBuilder header: () -> Header = { EmptyView() }
  ) {
    self.records = records
    self.recordsByDevice = recordsByDevice ?? Dictionary(grouping: records, by: \.deviceName)
    self.onRecordTap = onRecordTap
    self.onRecordDelete = onRecordDelete
    self.showContextMenu = showContextMenu
    self.isSelecting = isSelecting
    self._selectedRecordIDs = selectedRecordIDs
    self.header = header()
  }

  var body: some View {
    ZStack {
      // コンテンツ表示
      Group {
        if horizontalSizeClass == .regular && !dynamicTypeSize.isAccessibilitySize {
          iPadGridLayout
        } else if UIDevice.current.userInterfaceIdiom == .pad {
          iPhoneLayout
        } else {
          phoneLogList
        }
      }
      // スクロール中の不要なアニメーションを抑制
      .transaction { transaction in
        if !allowSectionAnimation {
          transaction.animation = nil
        }
      }
    }
    .onReceive(appSettings.$deviceSortOrder.removeDuplicates()) { newValue in
      if deviceSortOrder != newValue { deviceSortOrder = newValue }
    }
    .onReceive(appSettings.$accentColor.removeDuplicates()) { newValue in
      if accentColor != newValue { accentColor = newValue }
    }
    .onReceive(appSettings.$analysisDataSource.removeDuplicates()) { newValue in
      if analysisDataSource != newValue { analysisDataSource = newValue }
    }
  }

  /// セクションIDから表示するレコードを取得するヘルパー（ページネーション対応）
  private func recordsForSection(_ section: DeviceSection) -> [BatteryRecord] {
    // recordsから直接フィルタ
    let filtered = recordsByDevice[section.id] ?? []
    // 表示件数制限を適用
    let limit = displayLimits[section.id] ?? initialDisplayLimit
    return Array(filtered.prefix(limit))
  }

  /// セクションの全レコード数を取得
  private func totalRecordsForSection(_ section: DeviceSection) -> Int {
    return recordsByDevice[section.id]?.count ?? 0
  }

  /// 「もっと読み込む」ボタンを表示すべきか
  private func hasMoreRecords(_ section: DeviceSection) -> Bool {
    let limit = displayLimits[section.id] ?? initialDisplayLimit
    let total = totalRecordsForSection(section)
    return limit < total
  }

  /// 表示件数を増やす
  private func loadMoreRecords(for section: DeviceSection) {
    let currentLimit = displayLimits[section.id] ?? initialDisplayLimit
    displayLimits[section.id] = currentLimit + loadMoreCount
  }

  // MARK: - iPad レイアウト（複数列表示）
  private var iPadGridLayout: some View {
    GeometryReader { geometry in
      ScrollView {
        header
          .frame(maxWidth: 1200)
          .padding(.horizontal, 24)
          .padding(.top, 12)

        let availableWidth = min(geometry.size.width, 1248) - 48
        let minSectionWidth: CGFloat = 340
        let maxColumns = max(1, Int((availableWidth + 24) / (minSectionWidth + 24)))
        let sections = cachedSections
        let columnsCount = min(sections.count, maxColumns)

        // LazyVGridは「行内の最大高さに全セルを揃える」ため、
        // セルの高さが異なると空白が発生する。
        // HStack(alignment: .top) を使うことで各カラムが完全独立し、
        // 互いの高さに引っ張られなくなる。
        HStack(alignment: .top, spacing: 24) {
          ForEach(0..<columnsCount, id: \.self) { columnIndex in
            // カラムに属するセクションを振り分け（2列なら偶数/奇数インデックス）
            let columnSections = sections.indices
              .filter { $0 % columnsCount == columnIndex }
              .map { sections[$0] }
            VStack(alignment: .leading, spacing: 24) {
              ForEach(columnSections, id: \.id) { section in
                VStack(alignment: .leading, spacing: 16) {
                  // カスタムヘッダーでリッチなセクション表示
                  Button {
                    withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) {
                      allowSectionAnimation = true
                      if collapsedSections.contains(section.id) {
                        collapsedSections.remove(section.id)
                      } else {
                        collapsedSections.insert(section.id)
                      }
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                      allowSectionAnimation = false
                    }
                  } label: {
                    HStack(spacing: 12) {
                      let splitName = splitDeviceName(section.displayName)

                      // エレガントなアイコン表示
                      MochiIconBadge(
                        systemName: MochiDeviceSymbol.systemName(for: section.id),
                        tint: accentColor.color,
                        size: 40,
                        iconFont: .system(size: 18, weight: .semibold),
                        cornerRadius: 12
                      )

                      VStack(alignment: .leading, spacing: 2) {
                        Text(splitName.primary)
                          .font(.title3)
                          .fontWeight(.bold)
                          .foregroundColor(.primary)
                        if let secondary = splitName.secondary {
                          Text(secondary)
                            .font(.caption)
                            .foregroundColor(.secondary)
                        }
                      }

                      Spacer()

                      Text("\(totalRecordsForSection(section))")
                        .font(.caption.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(
                          Color(uiColor: .tertiarySystemGroupedBackground),
                          in: Capsule()
                        )
                        .accessibilityHidden(true)

                      ZStack {
                        Circle()
                          .fill(Color(uiColor: .tertiarySystemGroupedBackground))
                          .frame(width: 32, height: 32)
                        Image(systemName: "chevron.up")
                          .foregroundStyle(.secondary)
                          .font(.system(size: 13, weight: .semibold))
                          .rotationEffect(
                            .degrees(collapsedSections.contains(section.id) ? 180 : 0))
                      }
                      .accessibilityHidden(true)
                    }
                    .contentShape(Rectangle())
                  }
                  .buttonStyle(.plain)
                  .accessibilityLabel(section.displayName)

                  if !collapsedSections.contains(section.id) {
                    iPadDeviceSectionContent(
                      section: section,
                      sectionRecords: recordsForSection(section),
                      outerColumnCount: columnsCount,
                      availableWidth: availableWidth
                    )
                  }
                }
                .padding(20)
                .mochiCard()
              }
            }
            .frame(maxWidth: .infinity)
          }
        }
        .frame(maxWidth: 1200)
        .padding(24)
        .frame(maxWidth: .infinity)
      }
    }
    .background(Color(uiColor: .systemGroupedBackground))
  }

  private var phoneLogList: some View {
    List {
      header
        .listRowInsets(EdgeInsets())
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)

      ForEach(cachedSections, id: \.id) { section in
        Section {
          Button {
            withAnimation(.snappy) {
              allowSectionAnimation = true
              if collapsedSections.contains(section.id) {
                collapsedSections.remove(section.id)
              } else {
                collapsedSections.insert(section.id)
              }
            }
          } label: {
            HStack(spacing: 10) {
              MochiIconBadge(
                systemName: MochiDeviceSymbol.systemName(for: section.id),
                tint: accentColor.color,
                size: 28,
                iconFont: .caption.weight(.semibold)
              )
              Text(section.displayName)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
              Spacer(minLength: 8)
              Text("\(totalRecordsForSection(section))")
                .font(.caption2.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(
                  Color(uiColor: .tertiarySystemFill),
                  in: Capsule()
                )
                .accessibilityHidden(true)
              Image(
                systemName: collapsedSections.contains(section.id)
                  ? "chevron.right" : "chevron.down"
              )
              .font(.caption.weight(.semibold))
              .foregroundStyle(.tertiary)
              .accessibilityHidden(true)
            }
            .frame(minHeight: 34)
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .textCase(nil)
          .accessibilityLabel(section.displayName)
          .accessibilityAddTraits(.isHeader)
          if !collapsedSections.contains(section.id) {
            let sectionRecords = recordsForSection(section)
            ForEach(sectionRecords, id: \.id) { record in
              Button {
                activateRecord(record)
              } label: {
                selectableRecordRow(record)
                  .frame(maxWidth: .infinity, alignment: .leading)
                  .contentShape(Rectangle())
              }
              .buttonStyle(.plain)
              .accessibilityIdentifier("home.record.\(record.id)")
              .accessibilityValue(selectionValue(record))
              .deleteDisabled(isSelecting)
              .id(isSelecting)
              .listRowInsets(EdgeInsets(top: 4, leading: 20, bottom: 4, trailing: 20))
            }
            .onDelete { offsets in
              if !isSelecting, let onDelete = onRecordDelete {
                offsets.map { sectionRecords[$0] }.forEach(onDelete)
              }
            }
            if hasMoreRecords(section) {
              Button {
                loadMoreRecords(for: section)
              } label: {
                HStack {
                  Text(L10n.string("load_more", table: "Home"))
                  Spacer()
                  Text("\(sectionRecords.count) / \(totalRecordsForSection(section))")
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                }
                .font(.subheadline)
                .padding(.vertical, 6)
              }
            }
          }

        }
      }
    }
    .listStyle(.insetGrouped)
    .task(id: collapsedSections) {
      // Restart the delay on another tap so rapid toggles keep animating.
      do {
        try await Task.sleep(for: .milliseconds(500))
        allowSectionAnimation = false
      } catch {}
    }
  }

  // MARK: - iPad compact layout
  private var iPhoneLayout: some View {
    List {
      header
        .listRowInsets(EdgeInsets())
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)

      ForEach(cachedSections, id: \.id) { section in
        let isExpanded = !collapsedSections.contains(section.id)
        let sectionRecords = isExpanded ? recordsForSection(section) : []
        Section {
          DisclosureGroup(
            isExpanded: Binding(
              get: { isExpanded },
              set: { isExpanded in
                withAnimation(.snappy) {
                  allowSectionAnimation = true
                  if isExpanded {
                    collapsedSections.remove(section.id)
                  } else {
                    collapsedSections.insert(section.id)
                  }
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                  allowSectionAnimation = false
                }
              }
            )
          ) {
            ForEach(sectionRecords, id: \.id) { record in
              Button {
                activateRecord(record)
              } label: {
                selectableRecordRow(record)
                  .contentShape(Rectangle())
              }
              .buttonStyle(.plain)
              .accessibilityIdentifier("home.record.\(record.id)")
              .accessibilityValue(selectionValue(record))
              .deleteDisabled(isSelecting)
              .id(isSelecting)
              .transition(
                .asymmetric(
                  insertion: .move(edge: .top).combined(with: .opacity),
                  removal: .move(edge: .bottom).combined(with: .opacity)
                ))
            }
            .onDelete { offsets in
              if !isSelecting, let onDelete = onRecordDelete {
                let items = offsets.map { sectionRecords[$0] }
                items.forEach { onDelete($0) }
              }
            }

            // もっと読み込むボタン
            if hasMoreRecords(section) {
              Button {
                withAnimation(.snappy) {
                  loadMoreRecords(for: section)
                }
              } label: {
                HStack {
                  Spacer()
                  Text(L10n.string("load_more", table: "Home"))
                    .font(.subheadline)
                  Text("(\(sectionRecords.count)/\(totalRecordsForSection(section)))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                  Spacer()
                }
                .padding(.vertical, 8)
              }
              .buttonStyle(.borderless)
            }
          } label: {
            HStack(spacing: 10) {
              MochiIconBadge(
                systemName: MochiDeviceSymbol.systemName(for: section.id),
                tint: accentColor.color,
                size: 28,
                iconFont: .caption.weight(.semibold)
              )
              Text(section.displayName)
                .font(.headline)
                .foregroundStyle(.primary)
              Spacer(minLength: 8)
              Text("\(totalRecordsForSection(section))")
                .font(.caption2.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
                .accessibilityHidden(true)
            }
            .padding(.vertical, 4)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(section.displayName)
          }
          .animation(.snappy, value: collapsedSections)
        }
        .transition(
          .asymmetric(
            insertion: .move(edge: .top).combined(with: .opacity),
            removal: .move(edge: .top).combined(with: .opacity)
          ))
      }
    }
  }

  // MARK: - iPadレイアウト用ヘルパービュー
  @ViewBuilder
  private func iPadDeviceSectionContent(
    section: DeviceSection,
    sectionRecords: [BatteryRecord],
    outerColumnCount: Int,
    availableWidth: CGFloat
  ) -> some View {
    let cycleCountFormat = L10n.string("cycle_count_format", table: "Analytics")
    // 2列以上のセクション表示時は各カラム幅が単一カード幅になるため、
    // 負荷の高い adaptive LazyVGrid ではなく軽量な LazyVStack でスクロール性能を確保する
    if outerColumnCount > 1 {
      LazyVStack(spacing: 12) {
        ForEach(sectionRecords, id: \.id) { record in
          iPadRecordCard(
            record: record, section: section, cycleCountFormat: cycleCountFormat)
        }
      }
      .padding(.top, 8)
    } else {
      let innerWidth = max(280, availableWidth - 40)
      let innerColumnCount = max(1, Int((innerWidth + 16) / (280 + 16)))
      let gridColumns = Array(
        repeating: GridItem(.flexible(), spacing: 16), count: innerColumnCount)
      LazyVGrid(columns: gridColumns, spacing: 12) {
        ForEach(sectionRecords, id: \.id) { record in
          iPadRecordCard(
            record: record, section: section, cycleCountFormat: cycleCountFormat)
        }
      }
      .padding(.top, 8)
    }

    // もっと読み込むボタン
    if hasMoreRecords(section) {
      Button {
        withAnimation(.snappy) {
          loadMoreRecords(for: section)
        }
      } label: {
        HStack {
          Spacer()
          Text(L10n.string("load_more", table: "Home"))
            .font(.subheadline)
          Text("(\(sectionRecords.count)/\(totalRecordsForSection(section)))")
            .font(.caption)
            .foregroundStyle(.secondary)
          Spacer()
        }
        .padding(.vertical, 12)
        .background(Color(uiColor: .tertiarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 8))
      }
      .buttonStyle(.plain)
      .padding(.top, 8)
    }
  }

  /// iPad用個別レコードカード
  @ViewBuilder
  private func iPadRecordCard(
    record: BatteryRecord,
    section: DeviceSection,
    cycleCountFormat: String
  ) -> some View {
    let isCardSelected = isSelecting && selectedRecordIDs.contains(record.id)
    let cardShape = RoundedRectangle(cornerRadius: 16, style: .continuous)
    Button {
      activateRecord(record)
    } label: {
      HStack(spacing: 12) {
        if isSelecting { selectionIndicator(record) }
        ModerniPadRecordCard(
          logDate: record.logDate,
          cycleCount: record.cycleCount,
          nominalCapacity: record.nominalCapacity,
          health: analysisDataSource == .nominal
            ? record.nominalHealthPercent : record.healthPercent,
          diagnosticText: record.diagnosticResult(useNominal: analysisDataSource == .nominal),
          cycleCountFormat: cycleCountFormat,
          accentColor: accentColor.color
        )
        .equatable()
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .padding(16)
      .background(
        isCardSelected
          ? accentColor.color.opacity(0.08)
          : Color(uiColor: .tertiarySystemGroupedBackground),
        in: cardShape
      )
      .overlay(
        cardShape
          .strokeBorder(
            isCardSelected
              ? accentColor.color : Color.primary.opacity(0.06),
            lineWidth: isCardSelected ? 1.8 : 1)
      )
      .frame(maxWidth: .infinity)
    }
    .buttonStyle(.plain)
    .accessibilityIdentifier("home.record.\(record.id)")
    .accessibilityValue(selectionValue(record))
    .contextMenu {
      if showContextMenu, let onDelete = onRecordDelete {
        Button(role: .destructive) {
          onDelete(record)
        } label: {
          Label {
            Text(L10n.string("delete", table: "Common"))
          } icon: {
            Image(uiImage: RecordListViewAssets.redTrashImage)
          }
        }
      }
    }
  }

  private func selectableRecordRow(_ record: BatteryRecord) -> some View {
    HStack(spacing: 12) {
      if isSelecting { selectionIndicator(record) }
      RecordRowView(
        record: record,
        accentColor: accentColor.color,
        analysisDataSource: analysisDataSource
      )
    }
  }

  private func activateRecord(_ record: BatteryRecord) {
    guard isSelecting else { onRecordTap?(record); return }
    var updated = selectedRecordIDs
    if updated.contains(record.id) { updated.remove(record.id) } else { updated.insert(record.id) }
    selectedRecordIDs = updated
  }

  private func selectionIndicator(_ record: BatteryRecord) -> some View {
    Image(systemName: selectedRecordIDs.contains(record.id) ? "checkmark.circle.fill" : "circle")
      .font(.title3)
      .foregroundStyle(
        selectedRecordIDs.contains(record.id)
          ? accentColor.color : .secondary
      )
      .frame(width: 28)
      .accessibilityHidden(true)
  }

  private func selectionValue(_ record: BatteryRecord) -> String {
    guard isSelecting else { return "" }
    return L10n.string(
      selectedRecordIDs.contains(record.id)
        ? "records_selected" : "records_not_selected", table: "Home")
  }

  // MARK: - デバイス名表示ヘルパー（iPad用）
  /// デバイス名を種類と詳細に分割して表示を綺麗にする
  /// 例: "iPhone 16 Pro Max" → ("iPhone 16", "Pro Max")
  /// 例: "Apple Watch Ultra 2" → ("Apple Watch", "Ultra 2")
  private func splitDeviceName(_ name: String) -> (primary: String, secondary: String?) {
    // Apple Watch の場合：「Apple Watch」の後ろで分割
    if name.hasPrefix("Apple Watch") {
      let rest = String(name.dropFirst("Apple Watch".count)).trimmingCharacters(in: .whitespaces)
      return rest.isEmpty ? (name, nil) : ("Apple Watch", rest)
    }
    // iPhone / iPad の場合：ブランド名 + 最初の識別子 / 残りで分割
    for prefix in ["iPhone", "iPad"] {
      guard name.hasPrefix(prefix) else { continue }
      let rest = String(name.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
      let words = rest.split(separator: " ", maxSplits: .max, omittingEmptySubsequences: true)
      guard words.count >= 2 else { return (name, nil) }
      let primary = "\(prefix) \(words[0])"
      let secondary = words.dropFirst().joined(separator: " ")
      return (primary, secondary)
    }
    return (name, nil)
  }

  // MARK: - デバイスセクション構造体
  private struct DeviceSection: Identifiable, Equatable {
    let id: String
    let displayName: String
    let recordIDs: [String]

    static func == (lhs: DeviceSection, rhs: DeviceSection) -> Bool {
      lhs.id == rhs.id && lhs.recordIDs == rhs.recordIDs
    }
  }
}

// MARK: - Modern iPad Record Card
private struct ModerniPadRecordCard: View, Equatable {
  let logDate: Date
  let cycleCount: Int
  let nominalCapacity: Int
  let health: Double
  let diagnosticText: String
  let cycleCountFormat: String
  let accentColor: Color

  var body: some View {
    let statusColor = healthColor(health)

    HStack(alignment: .center, spacing: 14) {
      // 左側: 日付と基本情報
      VStack(alignment: .leading, spacing: 8) {
        HStack(spacing: 6) {
          Image(systemName: "calendar")
            .foregroundStyle(accentColor)
            .font(.caption.weight(.semibold))
            .accessibilityHidden(true)
          Text(logDate, style: .date)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.primary)
        }

        VStack(alignment: .leading, spacing: 4) {
          Label(
            String(format: cycleCountFormat, cycleCount),
            systemImage: "arrow.triangle.2.circlepath"
          )
          .font(.caption)
          .monospacedDigit()
          .foregroundStyle(.secondary)

          Label("\(nominalCapacity) mAh", systemImage: "battery.100")
            .font(.caption)
            .monospacedDigit()
            .foregroundStyle(.secondary)
        }

        Text(diagnosticText)
          .font(.caption2.weight(.medium))
          .foregroundStyle(statusColor)
          .lineLimit(1)
          .padding(.horizontal, 8)
          .padding(.vertical, 3)
          .background(statusColor.opacity(0.12), in: Capsule())
      }

      Spacer(minLength: 8)

      // 右側: 健康度リング
      ZStack {
        Circle()
          .stroke(Color(uiColor: .systemGray5), lineWidth: 5.5)
          .frame(width: 54, height: 54)

        Circle()
          .trim(from: 0, to: CGFloat(min(max(health, 0), 100)) / 100.0)
          .stroke(
            statusColor,
            style: StrokeStyle(lineWidth: 5.5, lineCap: .round)
          )
          .rotationEffect(.degrees(-90))
          .frame(width: 54, height: 54)

        Text("\(String(format: "%.0f", health))%")
          .font(.system(.caption2, design: .rounded, weight: .bold))
          .monospacedDigit()
          .foregroundStyle(statusColor)
      }
    }
  }

  private func healthColor(_ percent: Double) -> Color {
    if percent < 80 { return .red }
    if percent < 90 { return .orange }
    return .green
  }
}
