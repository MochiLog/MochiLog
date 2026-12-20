import UIKit
import UniformTypeIdentifiers

final class ShareViewController: UIViewController {
  private let status = UILabel()
  private let details = UILabel()
  private let done = UIButton(type: .system)
  private let cancel = UIButton(type: .system)
  private var task: Task<Void, Never>?
  private let cancellation = ImportCancellation()

  private lazy var stringsBundle: Bundle = {
    let selection = UserDefaults(suiteName: SharedLogInbox.groupIdentifier)?
      .string(forKey: L10n.preferenceKey)
    let language = L10n.resolve(selection: selection, preferredLanguages: Locale.preferredLanguages)
    guard let url = Bundle.main.url(forResource: language, withExtension: "lproj"),
      let bundle = Bundle(url: url)
    else { return .main }
    return bundle
  }()

  private func text(_ key: String) -> String {
    stringsBundle.localizedString(forKey: key, value: nil, table: "Share")
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .systemGroupedBackground
    isModalInPresentation = true
    status.font = .preferredFont(forTextStyle: .title2)
    status.adjustsFontForContentSizeCategory = true
    status.numberOfLines = 0
    details.font = .preferredFont(forTextStyle: .body)
    details.adjustsFontForContentSizeCategory = true
    details.numberOfLines = 0
    details.textColor = .secondaryLabel
    done.setTitle(text("done"), for: .normal)
    done.addTarget(self, action: #selector(finish), for: .touchUpInside)
    done.isEnabled = false
    cancel.setTitle(text("cancel"), for: .normal)
    cancel.addTarget(self, action: #selector(cancelImport), for: .touchUpInside)
    let stack = UIStackView(arrangedSubviews: [status, details, done, cancel])
    stack.axis = .vertical
    stack.spacing = 24
    stack.translatesAutoresizingMaskIntoConstraints = false
    let scroll = UIScrollView()
    scroll.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(scroll)
    scroll.addSubview(stack)
    NSLayoutConstraint.activate([
      scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
      scroll.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
      scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 32),
      stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -32),
      stack.leadingAnchor.constraint(
        equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 24),
      stack.trailingAnchor.constraint(
        equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -24),
      stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -48),
      done.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
    ])
    task = Task { await receiveFiles() }
  }

  private func receiveFiles() async {
    let providers = (extensionContext?.inputItems as? [NSExtensionItem] ?? []).flatMap {
      $0.attachments ?? []
    }
    guard let root = SharedLogInbox.root else {
      status.text = text("storage_unavailable")
      done.isEnabled = true
      return
    }
    var batch: URL?
    do {
      let pending = try SharedLogInbox.begin(at: root)
      batch = pending
      activePendingBatch = pending
      var received = 0
      var remainingBytes = SharedLogInbox.maximumBatchBytes
      var errors: [String] = []
      for (index, provider) in providers.enumerated() {
        try Task.checkCancellation()
        status.text = String(format: text("receiving"), index + 1, providers.count)
        do {
          let bytes = try await copyAttachment(
            provider, index: index, into: pending, remainingBytes: remainingBytes)
          remainingBytes -= bytes
          received += 1
        } catch {
          errors.append(
            "\(provider.suggestedName ?? String(index + 1)): \(error.localizedDescription)")
        }
      }
      try Task.checkCancellation()
      if received > 0 {
        try SharedLogInbox.publish(pending)
      } else {
        try? FileManager.default.removeItem(at: pending)
      }
      batch = nil
      activePendingBatch = nil
      status.text = String(format: text("received"), received, providers.count)
      details.text = text(received > 0 ? "next" : "none")
        + (errors.isEmpty ? "" : "\n\n" + errors.joined(separator: "\n"))
    } catch {
      if let batch { try? FileManager.default.removeItem(at: batch) }
      activePendingBatch = nil
      status.text = text("save_failed")
      details.text = error.localizedDescription
    }
    done.isEnabled = true
    cancel.isHidden = true
    isModalInPresentation = false
  }

  private func copyAttachment(
    _ provider: NSItemProvider, index: Int, into batch: URL, remainingBytes: Int
  ) async throws -> Int {
    let cancellation = cancellation
    // 一時 URL はコールバック終了時に無効になるため、その中でコピーする。
    if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
      return try await withCheckedThrowingContinuation {
        (continuation: CheckedContinuation<Int, Error>) in
        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) {
          item, error in
          do {
            try cancellation.check()
            if let error { throw error }
            let url =
              (item as? URL)
              ?? (item as? Data).flatMap { URL(dataRepresentation: $0, relativeTo: nil) }
            guard let url, url.isFileURL else { throw CocoaError(.fileReadUnsupportedScheme) }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let copied = try SharedLogInbox.copy(
              url, index: index, into: batch, remainingBytes: remainingBytes,
              checkCancellation: cancellation.check)
            continuation.resume(returning: copied)
          } catch { continuation.resume(throwing: error) }
        }
      }
    } else {
      guard
        let type = provider.registeredTypeIdentifiers.first(where: {
          UTType($0)?.conforms(to: .data) == true
        })
      else { throw CocoaError(.fileReadUnsupportedScheme) }
      return try await withCheckedThrowingContinuation {
        (continuation: CheckedContinuation<Int, Error>) in
        provider.loadFileRepresentation(forTypeIdentifier: type) { url, error in
          do {
            try cancellation.check()
            if let error { throw error }
            guard let url else { throw CocoaError(.fileReadUnknown) }
            let copied = try SharedLogInbox.copy(
              url, index: index, into: batch, remainingBytes: remainingBytes,
              checkCancellation: cancellation.check)
            continuation.resume(returning: copied)
          } catch { continuation.resume(throwing: error) }
        }
      }
    }
  }

  private var activePendingBatch: URL?

  @objc private func cancelImport() {
    cancellation.cancel()
    task?.cancel()
    if let pending = activePendingBatch {
      try? FileManager.default.removeItem(at: pending)
      activePendingBatch = nil
    }
    extensionContext?.cancelRequest(withError: CocoaError(.userCancelled))
  }

  @objc private func finish() { extensionContext?.completeRequest(returningItems: nil) }
}

private final class ImportCancellation: @unchecked Sendable {
  private let lock = NSLock()
  private var cancelled = false

  func cancel() {
    lock.withLock { cancelled = true }
  }

  func check() throws {
    try lock.withLock {
      if cancelled { throw CancellationError() }
    }
  }
}
