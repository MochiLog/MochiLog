import SwiftUI
import UniformTypeIdentifiers

private struct ArchiveZIPDocument: FileDocument {
  static var readableContentTypes: [UTType] { [.zip] }
  let url: URL

  init(url: URL) { self.url = url }
  init(configuration: ReadConfiguration) throws { throw CocoaError(.fileReadUnsupportedScheme) }

  func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
    try FileWrapper(url: url, options: .immediate)
  }
}

struct RawLogArchiveView: View {
  @EnvironmentObject private var dataStore: DataStore
  @ObservedObject private var settings = AppSettings.shared
  private let store = RawLogArchiveStore.shared
  @State private var summary = RawLogArchiveSummary()
  @State private var entries: [RawLogArchiveEntry] = []
  @State private var selection = Set<String>()
  @State private var selecting = false
  @State private var query = ""
  @State private var device = ""
  @State private var deletion: Set<String>?
  @State private var loadFailed = false
  @State private var confirming = false
  @State private var message = ""
  @State private var showingMessage = false
  @State private var job: Task<Void, Never>?
  @State private var completed = 0
  @State private var total = 0
  @State private var document: ArchiveZIPDocument?
  @State private var exporting = false

  private var devices: [String] { Set(entries.map(\.deviceName)).sorted() }
  private var filtered: [RawLogArchiveEntry] {
    entries.filter { entry in
      (device.isEmpty || entry.deviceName == device)
        && (query.isEmpty
          || [entry.deviceName, DeviceNameLocalizer.localizedName(for: entry.deviceName),
            entry.logDay, entry.filename].contains {
            $0.localizedCaseInsensitiveContains(query)
          })
    }
  }

  var body: some View {
    List {
      summarySection
      policySection
      actions
      archiveList
    }
    .navigationTitle(L10n.string("raw_archive_title", table: "Settings"))
    .navigationBarTitleDisplayMode(.inline)
    .searchable(text: $query, prompt: L10n.string("raw_archive_search", table: "Settings"))
    .task { await reload() }
    .onReceive(NotificationCenter.default.publisher(for: RawLogArchiveStore.changed)) { _ in
      Task { await reload() }
    }
    .onDisappear {
      job?.cancel()
      if !exporting, let url = document?.url {
        try? FileManager.default.removeItem(at: url)
        document = nil
      }
    }
    .alert(L10n.string("raw_archive_title", table: "Settings"), isPresented: $showingMessage) {
      Button(L10n.string("ok", table: "Common"), role: .cancel) {}
    } message: {
      Text(message)
    }
    .alert(L10n.string("raw_archive_confirm", table: "Settings"), isPresented: $confirming) {
      Button(L10n.string("cancel", table: "Common"), role: .cancel) {}
      Button(L10n.string("delete", table: "Common"), role: .destructive) {
        let ids = deletion
        start {
          if let ids {
            try await store.deleteEntries(ids: ids)
            selection.subtract(ids)
          } else {
            try await store.deleteAll()
            selection.removeAll()
          }
          if selection.isEmpty { selecting = false }
        }
      }
    } message: {
      if let count = deletion?.count ?? (loadFailed ? nil : entries.count) {
        Text(String(format: L10n.string("raw_archive_confirm_body", table: "Settings"), count))
      } else {
        Text(L10n.string("raw_archive_delete_all", table: "Settings"))
      }
    }
    .dismissSheetsOnExternalNavigation($exporting)
    .fileExporter(
      isPresented: $exporting, document: document, contentType: .zip,
      defaultFilename: "MochiLog-Analytics.zip"
    ) { result in
      if let url = document?.url { try? FileManager.default.removeItem(at: url) }
      document = nil
      if case .failure(let error) = result, (error as NSError).code != NSUserCancelledError {
        show(L10n.string("raw_archive_error", table: "Settings"))
      }
    }
  }

  private var summarySection: some View {
    Section {
      LabeledContent(
        L10n.string("raw_archive_count", table: "Settings"), value: String(summary.count))
      LabeledContent(
        L10n.string("raw_archive_disk", table: "Settings"), value: size(summary.compressedBytes))
      LabeledContent(
        L10n.string("raw_archive_original", table: "Settings"), value: size(summary.rawBytes))
      LabeledContent(
        L10n.string("raw_archive_saved", table: "Settings"),
        value: (summary.reductionPercent / 100).formatted(.percent.precision(.fractionLength(1))))
      if summary.stagedCount > 0 {
        LabeledContent(
          L10n.string("raw_archive_staged", table: "Settings"), value: String(summary.stagedCount))
        Button(L10n.string("raw_archive_optimize", table: "Settings")) {
          start { try await store.optimize(force: true) }
        }
        .disabled(
          job != nil
            || !Dictionary(grouping: entries, by: \.bucketKey).values.contains {
              $0.count > 1 && $0.contains { $0.storage == .staging }
            })
      }
    }
  }

  private var policySection: some View {
    Section {
      Toggle(
        L10n.string("raw_archive_enable", table: "Settings"), isOn: $settings.rawLogArchiveEnabled)
      Picker(
        L10n.string("raw_archive_retention", table: "Settings"),
        selection: $settings.rawLogArchiveRetentionMonths
      ) {
        Text(L10n.string("raw_archive_unlimited", table: "Settings")).tag(0)
        Text(L10n.string("raw_archive_months_3", table: "Settings")).tag(3)
        Text(L10n.string("raw_archive_months_6", table: "Settings")).tag(6)
        Text(L10n.string("raw_archive_year_1", table: "Settings")).tag(12)
        Text(L10n.string("raw_archive_years_2", table: "Settings")).tag(24)
      }
      Picker(
        L10n.string("raw_archive_limit", table: "Settings"),
        selection: $settings.rawLogArchiveLimitMB
      ) {
        Text(L10n.string("raw_archive_unlimited", table: "Settings")).tag(0)
        ForEach([25, 50, 100, 250], id: \.self) { value in Text(verbatim: "\(value) MB").tag(value)
        }
      }
    } footer: {
      Text(L10n.string("raw_archive_note", table: "Settings"))
    }
    .disabled(job != nil)
  }

  private var actions: some View {
    Section {
      if let job {
        HStack {
          if total > 0 {
            ProgressView(value: Double(completed), total: Double(total))
            Text(verbatim: "\(completed)/\(total)").monospacedDigit()
          } else {
            ProgressView()
          }
          Spacer()
          Button(L10n.string("cancel", table: "Common")) { job.cancel() }
        }
      } else {
        Button {
          start {
            let report = try await RawLogArchiveReanalyzer.run(in: dataStore) {
              completed = $0
              total = $1
            }
            show(
              String(
                format: L10n.string("raw_archive_result", table: "Settings"),
                report.repaired, report.completed, report.failed))
          }
        } label: {
          Label(
            L10n.string("raw_archive_repair", table: "Settings"),
            systemImage: "wrench.and.screwdriver")
        }
        .disabled(entries.isEmpty)
        Button {
          export(ids: nil)
        } label: {
          Label(
            L10n.string("raw_archive_export", table: "Settings"), systemImage: "square.and.arrow.up"
          )
        }
        .disabled(entries.isEmpty)
        Button(L10n.string("raw_archive_delete_all", table: "Settings"), role: .destructive) {
          confirm(nil)
        }
        .disabled(entries.isEmpty && !loadFailed)
      }
    }
  }

  private var archiveList: some View {
    Section {
      Picker(L10n.string("device_name", table: "Common"), selection: $device) {
        Text(L10n.string("all_devices", table: "Common")).tag("")
        ForEach(devices, id: \.self) { name in
          Text(DeviceNameLocalizer.localizedName(for: name)).tag(name)
        }
      }
      Button(
        selecting
          ? L10n.string("cancel", table: "Common")
          : L10n.string("raw_archive_select", table: "Settings")
      ) {
        selection.removeAll()
        selecting.toggle()
      }
      if selecting {
        Button(
          String(
            format: L10n.string("raw_archive_export_selected", table: "Settings"), selection.count)
        ) {
          export(ids: selection)
        }.disabled(selection.isEmpty)
        Button(
          String(
            format: L10n.string("raw_archive_delete_selected", table: "Settings"), selection.count),
          role: .destructive
        ) { confirm(selection) }.disabled(selection.isEmpty)
      }
      ForEach(filtered) { entry in
        HStack {
          if selecting {
            Image(systemName: selection.contains(entry.id) ? "checkmark.circle.fill" : "circle")
              .foregroundColor(.accentColor)
          }
          VStack(alignment: .leading, spacing: 4) {
            Text(entry.logDay).font(.headline).monospacedDigit()
            Text(DeviceNameLocalizer.localizedName(for: entry.deviceName))
            Text(entry.filename).lineLimit(1).truncationMode(.middle)
              .font(.caption).foregroundStyle(.secondary)
            Text(verbatim: "\(size(entry.compressedBytes)) (\(size(entry.rawBytes)))")
              .font(.caption).foregroundStyle(.secondary)
          }
          Spacer()
          Text(
            entry.storage == .pack
              ? L10n.string("raw_archive_packed", table: "Settings")
              : L10n.string("raw_archive_single", table: "Settings")
          )
          .font(.caption).foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
        .onTapGesture {
          guard selecting else { return }
          if !selection.insert(entry.id).inserted { selection.remove(entry.id) }
        }
        .swipeActions(allowsFullSwipe: false) {
          Button(L10n.string("delete", table: "Common"), role: .destructive) { confirm([entry.id]) }
        }
      }
    } header: {
      Text(L10n.string("raw_archive_list", table: "Settings"))
    } footer: {
      Text(L10n.string("raw_archive_share_note", table: "Settings"))
    }
    .disabled(job != nil)
  }

  private func size(_ bytes: Int) -> String {
    ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .binary)
  }

  private func confirm(_ ids: Set<String>?) {
    deletion = ids
    confirming = true
  }

  private func show(_ text: String) {
    message = text
    showingMessage = true
  }

  private func reload() async {
    do {
      let snapshot = try await store.perform { engine in
        (engine.storageSummary(), engine.entries.sorted { $0.logDate > $1.logDate })
      }
      loadFailed = false
      summary = snapshot.0
      entries = snapshot.1
      selection.formIntersection(entries.map(\.id))
      if !devices.contains(device) { device = "" }
    } catch is CancellationError { return } catch {
      loadFailed = true
      show(L10n.string("raw_archive_error", table: "Settings"))
    }
  }

  private func start(_ action: @escaping @MainActor () async throws -> Void) {
    guard job == nil else { return }
    total = 0
    job = Task {
      do { try await action() } catch is CancellationError {} catch {
        show(L10n.string("raw_archive_error", table: "Settings"))
      }
      job = nil
      await reload()
    }
  }

  private func export(ids: Set<String>?) {
    start {
      let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("MochiLog-Analytics-\(UUID().uuidString).zip")
      do {
        _ = try await store.perform {
          try $0.exportToZIP(entryIDs: ids, to: url, shouldCancel: { Task.isCancelled })
        }
        try Task.checkCancellation()
        document = ArchiveZIPDocument(url: url)
        exporting = true
      } catch {
        try? FileManager.default.removeItem(at: url)
        throw error
      }
    }
  }
}
