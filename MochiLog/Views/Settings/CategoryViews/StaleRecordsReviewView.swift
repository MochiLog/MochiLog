import SwiftUI

/// 過去分キャッシュの持ち越し（日付のみ新しく値が前日以前と同一の記録）を確認・整理するビュー
struct StaleRecordsReviewView: View {
  @EnvironmentObject private var dataStore: DataStore
  @ObservedObject private var settings = AppSettings.shared
  var onClose: (() -> Void)? = nil

  @State private var groups: [StaleCarryoverGroup] = []
  @State private var selected: Set<UUID> = []
  @State private var showingConfirmation = false
  @State private var showingResult = false
  @State private var resultMessage = ""
  @State private var backupURL: URL?

  private var selectedRemovableCount: Int {
    groups.reduce(0) { partial, group in
      selected.contains(group.id) ? partial + group.removableCount : partial
    }
  }

  var body: some View {
    let currentSelectedCount = selectedRemovableCount
    let dateStyle = Date.FormatStyle(date: .abbreviated, time: .omitted, locale: L10n.locale)
    List {
      Section {
        Text(L10n.string("stale_carryover_explanation", table: "ExactDuplicates"))
          .foregroundStyle(.secondary)
        if groups.isEmpty {
          Label(
            L10n.string("stale_carryover_none", table: "ExactDuplicates"),
            systemImage: "checkmark.circle"
          )
          .foregroundStyle(.green)
        } else {
          Text(
            String(
              format: L10n.string("stale_carryover_found", table: "ExactDuplicates"),
              groups.count, groups.reduce(0) { $0 + $1.removableCount })
          )
          .font(.headline)
        }
      }

      if !groups.isEmpty {
        Section {
          Button {
            if selected.count == groups.count {
              selected.removeAll()
            } else {
              selected = Set(groups.map(\.id))
            }
          } label: {
            Text(
              L10n.string(
                selected.count == groups.count
                  ? "exact_duplicates_deselect_all" : "exact_duplicates_select_all",
                table: "ExactDuplicates"))
          }

          ForEach(groups) { group in
            Button {
              if !selected.insert(group.id).inserted { selected.remove(group.id) }
            } label: {
              HStack(alignment: .top, spacing: 12) {
                Image(systemName: selected.contains(group.id) ? "checkmark.circle.fill" : "circle")
                  .foregroundStyle(
                    selected.contains(group.id) ? settings.accentColor.color : .secondary
                  )
                  .font(.title3)
                VStack(alignment: .leading, spacing: 4) {
                  Text(group.originRecord.localizedDeviceName)
                    .font(.headline)
                    .foregroundStyle(.primary)
                  if group.kind == .anomalousCycleRegression {
                    Text(
                      L10n.string(
                        "stale_carryover_anomalous_regression_label", table: "ExactDuplicates")
                    )
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                  } else {
                    Text(
                      String(
                        format: L10n.string(
                          "stale_carryover_origin_date", table: "ExactDuplicates"),
                        group.originRecord.logDate.formatted(dateStyle))
                    )
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                  }
                  Text(
                    String(
                      format: L10n.string(
                        "stale_carryover_affected_dates", table: "ExactDuplicates"),
                      group.carryoverRecords
                        .map { $0.logDate.formatted(dateStyle) }
                        .joined(separator: ", "))
                  )
                  .font(.subheadline)
                  .foregroundStyle(.orange)
                  Text(
                    String(
                      format: L10n.string("exact_duplicates_values", table: "ExactDuplicates"),
                      group.originRecord.cycleCount,
                      group.originRecord.rawCapacity,
                      group.originRecord.nominalCapacity)
                  )
                  .font(.caption)
                  .foregroundStyle(.secondary)
                }
                Spacer()
                Text(
                  String(
                    format: L10n.string("stale_carryover_remove_count", table: "ExactDuplicates"),
                    group.removableCount)
                )
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
              }
              .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("staleCarryover.group")
          }
        } header: {
          Text(L10n.string("stale_carryover_title", table: "ExactDuplicates"))
        }

        Section {
          Button(role: .destructive) {
            showingConfirmation = true
          } label: {
            Label(
              String(
                format: L10n.string("exact_duplicates_remove_selected", table: "ExactDuplicates"),
                currentSelectedCount), systemImage: "trash")
          }
          .accessibilityIdentifier("staleCarryover.removeSelected")
          .disabled(currentSelectedCount == 0)
        } footer: {
          Text(L10n.string("exact_duplicates_recheck", table: "ExactDuplicates"))
        }
      }

      if let backupURL {
        Section {
          ShareLink(item: backupURL) {
            Label(
              L10n.string("exact_duplicates_save_backup", table: "ExactDuplicates"),
              systemImage: "square.and.arrow.up")
          }
        } footer: {
          Text(L10n.string("exact_duplicates_backup_footer", table: "ExactDuplicates"))
        }
      }
    }
    .navigationTitle(L10n.string("stale_carryover_title", table: "ExactDuplicates"))
    .toolbar {
      if let onClose {
        ToolbarItem(placement: .cancellationAction) {
          Button(L10n.string("close", table: "Common"), action: onClose)
        }
      }
    }
    .alert(
      L10n.string("stale_carryover_confirm_title", table: "ExactDuplicates"),
      isPresented: $showingConfirmation
    ) {
      Button(L10n.string("cancel", table: "Common"), role: .cancel) {}
      Button(L10n.string("delete", table: "Common"), role: .destructive) {
        removeSelected()
      }
    } message: {
      Text(
        String(
          format: L10n.string("stale_carryover_confirm_message", table: "ExactDuplicates"),
          currentSelectedCount))
    }
    .onAppear {
      groups = StaleCarryoverRecords.groups(in: dataStore.recordsDescending)
    }
    .onReceive(dataStore.$recordsDescending) { updated in
      groups = StaleCarryoverRecords.groups(in: updated)
      selected.formIntersection(Set(groups.map(\.id)))
    }
    .alert(
      L10n.string("stale_carryover_title", table: "ExactDuplicates"),
      isPresented: $showingResult
    ) {
      Button(L10n.string("ok", table: "Common"), role: .cancel) {}
    } message: {
      Text(resultMessage)
    }
  }

  /// 削除前に全記録のYAMLバックアップを保存してから選択された持ち越し記録を削除する
  private func removeSelected() {
    do {
      dataStore.refreshRecords()
      let currentGroups = StaleCarryoverRecords.groups(in: dataStore.recordsDescending)
      guard currentGroups.contains(where: { selected.contains($0.id) }) else {
        selected.removeAll()
        return
      }
      let yaml = try DataExportService.exportToYAML(records: dataStore.recordsDescending)
      let fileManager = FileManager.default
      let directory = fileManager.urls(for: .documentDirectory, in: .userDomainMask)[0]
      let url = directory.appendingPathComponent(
        "MochiLog-before-stale-cleanup-\(UUID().uuidString).yaml")
      try yaml.write(to: url, atomically: true, encoding: .utf8)
      backupURL = url
      pruneCleanupBackups(in: directory, keeping: url)

      let removed = try StaleCarryoverRecords.removeSelected(selected, from: dataStore)
      selected.removeAll()
      resultMessage = String(
        format: L10n.string("exact_duplicates_removed", table: "ExactDuplicates"), removed)
      showingResult = true
    } catch {
      resultMessage = error.localizedDescription
      showingResult = true
    }
  }

  private func pruneCleanupBackups(in directory: URL, keeping current: URL) {
    let manager = FileManager.default
    let keys: Set<URLResourceKey> = [.isRegularFileKey, .contentModificationDateKey]
    guard let files = try? manager.contentsOfDirectory(
      at: directory, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles]
    ) else { return }
    let previous = files.compactMap { file -> (URL, Date)? in
      guard file != current, file.pathExtension == "yaml",
        file.lastPathComponent.hasPrefix("MochiLog-before-stale-cleanup-"),
        UUID(uuidString: String(file.deletingPathExtension().lastPathComponent.dropFirst(
          "MochiLog-before-stale-cleanup-".count))) != nil,
        let values = try? file.resourceValues(forKeys: keys), values.isRegularFile == true,
        let modified = values.contentModificationDate
      else { return nil }
      return (file, modified)
    }
    for (file, _) in previous.sorted(by: { $0.1 > $1.1 }).dropFirst(4) {
      try? manager.removeItem(at: file)
    }
  }
}
