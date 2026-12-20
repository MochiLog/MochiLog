import Combine
import Foundation
import OSLog

/// 複数ファイルの読み込みを含め、すべての呼び出し元で更新処理と再試行間隔を共有する。
@MainActor
final class DeviceCatalogUpdater: ObservableObject {
  static let shared = DeviceCatalogUpdater()
  nonisolated static let endpoints: [URL] = [
    URL(string: "https://mochilog.ryuya-dev.net/device-catalog/catalog.signed.json")!,
    URL(
      string:
        "https://raw.githubusercontent.com/MochiLog/MochiLog/main/device-catalog/catalog.signed.json")!,
  ]
  nonisolated static var endpoint: URL { endpoints[0] }
  private static let logger = Logger(subsystem: "net.ryuya-dev.MochiLog", category: "DeviceCatalog")
  private static let modelIdentifierRegex = try! NSRegularExpression(
    pattern: "^(iPhone|iPad|Watch|iPod)[0-9]+,[0-9]+$")

  @Published private(set) var isChecking = false
  @Published private(set) var messageKey: String?
  @Published private(set) var lastChecked: Date?
  @Published private(set) var dataRevision: Int
  @Published var automaticUpdates: Bool {
    didSet { defaults.set(automaticUpdates, forKey: "deviceCatalog.automaticUpdates") }
  }

  private let defaults: UserDefaults
  private let store: DeviceProfileStore
  private let cache: DeviceCatalogCache
  private let publicKey: Data?
  private let sources: [URL]
  private let download: (URL, String?) async throws -> DeviceCatalogDownload.Result
  private var current: DeviceCatalog?
  private var request: Request?
  private var lastUnknownAttempt: Date?

  @MainActor
  private final class Request {
    var task: Task<Void, Never>?
    var waiters: [UUID: CheckedContinuation<Bool, Never>] = [:]
  }

  init(
    defaults: UserDefaults = .standard, store: DeviceProfileStore? = nil,
    cache: DeviceCatalogCache? = nil, publicKey: Data? = nil,
    sources: [URL] = DeviceCatalogUpdater.endpoints,
    download: @escaping (URL, String?) async throws -> DeviceCatalogDownload.Result =
      DeviceCatalogDownload.fetch(url:etag:)
  ) {
    self.defaults = defaults
    let isDefaultShared = (store == nil && cache == nil && publicKey == nil)
    self.store = store ?? .shared
    self.cache = cache ?? .standard
    self.publicKey = publicKey
    self.sources = sources
    self.download = download
    if isDefaultShared {
      // DeviceProfileStore.shared が既にロード・検証済みのカタログを再利用し、起動時の重複検証を回避する
      current = self.store.loadedCatalog
    } else {
      current = (try? self.cache.load(publicKey: publicKey)).flatMap { candidate in
        (try? candidate.standards(over: DeviceProfileStore.bundled)) == nil ? nil : candidate
      }
    }
    dataRevision = current?.revision ?? DeviceCatalog.bundledRevision
    lastChecked = defaults.object(forKey: "deviceCatalog.lastChecked") as? Date
    lastUnknownAttempt = defaults.object(forKey: "deviceCatalog.lastUnknownAttempt") as? Date
    automaticUpdates =
      defaults.object(forKey: "deviceCatalog.automaticUpdates") == nil
      ? true : defaults.bool(forKey: "deviceCatalog.automaticUpdates")
  }

  /// 従来のダウンロード処理を注入した場合は、単一の配信元として扱う。
  convenience init(
    defaults: UserDefaults = .standard, store: DeviceProfileStore? = nil,
    cache: DeviceCatalogCache? = nil, publicKey: Data? = nil,
    download: @escaping (String?) async throws -> DeviceCatalogDownload.Result
  ) {
    self.init(
      defaults: defaults, store: store, cache: cache, publicKey: publicKey,
      sources: [Self.endpoint], download: { _, etag in try await download(etag) })
  }

  func checkIfDue() async {
    guard automaticUpdates else { return }
    let lastAttempt = defaults.object(forKey: "deviceCatalog.lastAttempt") as? Date
    let succeeded = lastAttempt.flatMap { attempt in
      lastChecked.map { abs($0.timeIntervalSince(attempt)) < 1 }
    } ?? false
    let interval: TimeInterval = succeeded ? 86400 : 3600
    guard lastAttempt.map({ Date().timeIntervalSince($0) >= interval }) ?? true else { return }
    _ = await check()
  }

  func checkForUnknownModel(_ identifier: String) async -> Bool {
    guard !Task.isCancelled, automaticUpdates,
      Self.modelIdentifierRegex.firstMatch(
        in: identifier, range: NSRange(identifier.startIndex..., in: identifier)) != nil,
      store.name(for: identifier) == nil
    else { return false }
    if request == nil, let lastUnknownAttempt, Date().timeIntervalSince(lastUnknownAttempt) < 3600 {
      return false
    }
    markUnknownAttempt()
    return await check()
  }

  private func markUnknownAttempt() {
    let date = Date()
    lastUnknownAttempt = date
    defaults.set(date, forKey: "deviceCatalog.lastUnknownAttempt")
  }

  @discardableResult
  func check() async -> Bool {
    guard !Task.isCancelled else { return false }
    let id = UUID()
    let result = await withTaskCancellationHandler {
      await withCheckedContinuation { (waiter: CheckedContinuation<Bool, Never>) in
        guard !Task.isCancelled else {
          waiter.resume(returning: false)
          return
        }
        if let request {
          request.waiters[id] = waiter
          return
        }
        let pending = Request()
        pending.waiters[id] = waiter
        request = pending
        isChecking = true
        messageKey = nil
        pending.task = Task {
          let updated = await fetch()
          // 中断後に届いた古い応答で次のリクエストの状態を変えない。
          guard request === pending else { return }
          request = nil
          isChecking = false
          for continuation in pending.waiters.values {
            continuation.resume(returning: updated)
          }
        }
      }
    } onCancel: {
      Task { @MainActor in self.cancelWaiter(id) }
    }
    return !Task.isCancelled && result
  }

  /// 待機を個別に解除し、利用者がいなくなった場合だけ共有の通信を中断する。
  private func cancelWaiter(_ id: UUID) {
    guard let pending = request, let waiter = pending.waiters.removeValue(forKey: id) else { return }
    if pending.waiters.isEmpty {
      request = nil
      pending.task?.cancel()
      isChecking = false
    }
    waiter.resume(returning: false)
  }

  private func fetch() async -> Bool {
    let attempt = Date()
    Self.logger.info("Check started, revision=\(self.dataRevision)")
    let previous = current
    for url in sources {
      if Task.isCancelled { return false }
      do {
        try await update(from: url)
        defaults.set(attempt, forKey: "deviceCatalog.lastAttempt")
        lastChecked = attempt
        defaults.set(attempt, forKey: "deviceCatalog.lastChecked")
        let updated = current != previous && dataRevision > DeviceCatalog.bundledRevision
        messageKey = updated ? "catalog_updated" : "catalog_current"
        Self.logger.info("Check succeeded, revision=\(self.dataRevision), changed=\(updated)")
        return updated
      } catch {
        if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled {
          return false
        }
        Self.logger.error(
          "Catalog unavailable at \(url.host ?? "", privacy: .public): \(String(describing: error), privacy: .public)"
        )
      }
    }
    guard !Task.isCancelled else { return false }
    defaults.set(attempt, forKey: "deviceCatalog.lastAttempt")
    Self.logger.error("Catalog check failed, retained revision=\(self.dataRevision)")
    messageKey = "catalog_failed"
    return false
  }

  private func update(from url: URL) async throws {
    // 現在の検証済みキャッシュを返した配信元にだけ ETag を送る。配信元不明の旧値は使わない。
    let matchesCache =
      current != nil
      && defaults.string(forKey: "deviceCatalog.etagEndpoint") == url.absoluteString
    let etag = matchesCache ? defaults.string(forKey: "deviceCatalog.etag") : nil
    let result = try await download(url, etag)
    try Task.checkCancellation()
    guard let bytes = result.bytes else {
      guard etag != nil else { throw URLError(.badServerResponse) }
      return
    }

    let verified = try DeviceCatalog.verified(bytes, publicKey: publicKey)
    let resolvedStandards = try verified.standards(over: DeviceProfileStore.bundled)
    let accepted = try cache.save(bytes, verified: verified, current: current, publicKey: publicKey)
    try store.apply(catalog: accepted, precomputedStandards: resolvedStandards)
    current = accepted
    dataRevision = accepted.revision
    defaults.set(result.etag, forKey: "deviceCatalog.etag")
    defaults.set(url.absoluteString, forKey: "deviceCatalog.etagEndpoint")
  }
}

nonisolated enum DeviceCatalogDownload {
  struct Result: Sendable {
    let bytes: Data?
    let etag: String?
  }

  static func fetch(etag: String?) async throws -> Result {
    try await fetch(url: DeviceCatalogUpdater.endpoint, etag: etag)
  }

  /// 受信中もサイズ上限を適用し、巨大な応答によるメモリ消費を防ぐ。
  static func fetch(url: URL, etag: String?) async throws -> Result {
    guard url.scheme == "https", url.host != nil else { throw URLError(.badURL) }
    var request = URLRequest(url: url)
    request.timeoutInterval = 15
    request.cachePolicy = .reloadIgnoringLocalCacheData
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    if let etag { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }
    let configuration = URLSessionConfiguration.ephemeral
    configuration.timeoutIntervalForResource = 30
    let receiver = Receiver(targetURL: url, etag: etag)
    let session = URLSession(configuration: configuration, delegate: receiver, delegateQueue: nil)
    defer { session.finishTasksAndInvalidate() }
    let task = session.dataTask(with: request)
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        receiver.start(task, completion: continuation)
      }
    } onCancel: {
      receiver.cancel(task)
    }
  }

  // resume() 後の受信状態は URLSession の直列デリゲートキューで管理する。
  private final class Receiver: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let targetURL: URL
    private let etag: String?
    private let startLock = NSLock()
    private var cancelled = false
    private var completion: CheckedContinuation<Result, Error>?
    private var response: HTTPURLResponse?
    private var failure: Error?
    private var data = Data()

    init(targetURL: URL, etag: String?) {
      self.targetURL = targetURL
      self.etag = etag
    }

    func start(_ task: URLSessionDataTask, completion: CheckedContinuation<Result, Error>) {
      startLock.withLock {
        if cancelled {
          completion.resume(throwing: CancellationError())
        } else {
          self.completion = completion
          task.resume()
        }
      }
    }

    func cancel(_ task: URLSessionDataTask) {
      startLock.withLock {
        cancelled = true
        task.cancel()
      }
    }

    // 別ホストや平文 HTTP に条件付きリクエストを転送しない。
    func urlSession(
      _ session: URLSession, task: URLSessionTask,
      willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
      completionHandler: @escaping (URLRequest?) -> Void
    ) {
      guard request.url?.scheme == "https", request.url?.host == targetURL.host else {
        failure = URLError(.badServerResponse)
        completionHandler(nil)
        return
      }
      completionHandler(request)
    }

    func urlSession(
      _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
      completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
      guard let http = response as? HTTPURLResponse,
        http.url?.scheme == "https", http.url?.host == targetURL.host,
        http.statusCode == 200 || (http.statusCode == 304 && etag != nil)
      else {
        failure = URLError(.badServerResponse)
        completionHandler(.cancel)
        return
      }
      guard http.expectedContentLength <= DeviceCatalog.maximumBytes else {
        failure = URLError(.dataLengthExceedsMaximum)
        completionHandler(.cancel)
        return
      }
      self.response = http
      if http.expectedContentLength > 0 {
        data.reserveCapacity(Int(http.expectedContentLength))
      }
      completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
      guard chunk.count <= DeviceCatalog.maximumBytes - data.count else {
        failure = URLError(.dataLengthExceedsMaximum)
        dataTask.cancel()
        return
      }
      data.append(chunk)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
      defer { completion = nil }
      if let error = failure ?? error {
        completion?.resume(throwing: error)
      } else if let response {
        completion?.resume(returning: response.statusCode == 304
          ? Result(bytes: nil, etag: etag)
          : Result(bytes: data, etag: response.value(forHTTPHeaderField: "ETag")))
      } else {
        completion?.resume(throwing: URLError(.badServerResponse))
      }
    }
  }
}
