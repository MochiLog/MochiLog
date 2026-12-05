import Foundation
import Network

enum TransferError: Error { case invalidPairing, invalidPayload }
final class Events: @unchecked Sendable {
  private let lock = NSLock()
  private var values: [String] = []
  func append(_ value: String) {
    lock.lock()
    defer { lock.unlock() }
    values.append(value)
  }
  var text: String {
    lock.lock()
    defer { lock.unlock() }
    return values.joined(separator: "\n")
  }
}
final class Peer: @unchecked Sendable {
  let listener: NWListener
  let queue = DispatchQueue(label: "pairing-test-peer")
  var clients: [NWConnection] = []
  init(parts: [Data]?, close: Bool = false, serviceName: String? = nil) throws {
    listener = try NWListener(using: .tcp, on: .any)
    if let serviceName {
      listener.service = NWListener.Service(name: serviceName, type: "_mochilog._tcp")
    }
    let ready = DispatchSemaphore(value: 0)
    listener.stateUpdateHandler = { state in if case .ready = state { ready.signal() } }
    listener.newConnectionHandler = { [weak self] connection in
      guard let self else { return }
      self.clients.append(connection)
      connection.stateUpdateHandler = { state in
        if case .ready = state {
          connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { _, _, _, _ in
            guard let parts else { return }
            for (i, part) in parts.enumerated() {
              self.queue.asyncAfter(deadline: .now() + Double(i) * 0.025) {
                connection.send(
                  content: part,
                  completion: .contentProcessed { _ in
                    if close && i == parts.count - 1 { connection.cancel() }
                  })
              }
            }
          }
        }
      }
      connection.start(queue: self.queue)
    }
    listener.start(queue: queue)
    precondition(ready.wait(timeout: .now() + 3) == .success)
  }
  var endpoint: NWEndpoint { .hostPort(host: "127.0.0.1", port: listener.port!) }
  func stop() {
    queue.sync {
      listener.cancel()
      for client in clients { client.cancel() }
    }
  }
}
@main struct Tests {
  static func main() async throws {
    // Loopback still passes through Network.framework and runner scheduling.
    let routeTimeout: TimeInterval = 2
    let events = Events()
    let peer = try Peer(parts: [Data("{\"type\":".utf8), Data("\"pair-challenge\"}\n".utf8)])
    defer { peer.stop() }
    let response = try await PairingTransport.exchange(
      routes: [peer.endpoint],
      payload: Data("DO_NOT_LOG_PIN_123456_OR_PRIVATE_KEY".utf8), allowCellular: false,
      context: "prepare", timeout: routeTimeout, log: { events.append($0) })
    precondition(String(decoding: response, as: UTF8.self) == "{\"type\":\"pair-challenge\"}")
    precondition(events.text.contains("connected") && events.text.contains("request sent"))
    precondition(!events.text.contains("123456") && !events.text.contains("PRIVATE_KEY"))
    let silent = try Peer(parts: nil)
    defer { silent.stop() }
    do {
      _ = try await PairingTransport.exchange(
        routes: [silent.endpoint], payload: Data("{}".utf8),
        allowCellular: false, timeout: routeTimeout, log: { events.append($0) })
      preconditionFailure("Silent peer did not time out")
    } catch { precondition((error as NSError).code == -1001) }
    precondition(events.text.contains("phase=waiting-for-response"))
    let task = Task {
      try await PairingTransport.exchange(
        routes: [silent.endpoint],
        payload: Data("{}".utf8), allowCellular: false, timeout: 10, log: { events.append($0) })
    }
    try await Task.sleep(for: .milliseconds(50))
    task.cancel()
    do {
      _ = try await task.value
      preconditionFailure("Cancellation ignored")
    } catch { precondition(error is CancellationError) }
    let remembered = try await PairingTransport.exchangeResult(
      routes: [silent.endpoint, peer.endpoint], payload: Data("{}".utf8), allowCellular: false,
      timeout: routeTimeout)
    precondition(
      remembered.route == peer.endpoint, "Successful route was not retained for confirmation")
    let fallback = try await PairingTransport.exchange(
      routes: [silent.endpoint, peer.endpoint],
      payload: Data("{}".utf8), allowCellular: false, timeout: routeTimeout, log: { events.append($0) })
    precondition(fallback == response && events.text.contains("route=2/2"))
    let partialEvents = Events()
    let partial = try Peer(parts: [Data("partial-no-newline".utf8)])
    defer { partial.stop() }
    do {
      _ = try await PairingTransport.exchange(
        routes: [partial.endpoint], payload: Data("{}".utf8), allowCellular: false, timeout: routeTimeout,
        log: { partialEvents.append($0) })
      preconditionFailure("Partial non-terminated response did not time out")
    } catch { precondition((error as NSError).code == -1001) }
    precondition(
      partialEvents.text.contains("receivedBytes=18"), "Partial response size was not recorded")
    let unrelated = try Peer(parts: [Data("HTTP/1.1 200 OK\r\n".utf8)])
    defer { unrelated.stop() }
    let expected = Data("{\"type\":\"pair-challenge\"}".utf8)
    let originalBehavior = try await PairingTransport.exchange(
      routes: [unrelated.endpoint, peer.endpoint], payload: Data("{}".utf8), allowCellular: false,
      timeout: routeTimeout)
    precondition(originalBehavior != expected, "Unvalidated first response unexpectedly fell back")
    let validated = try await PairingTransport.exchange(
      routes: [unrelated.endpoint, peer.endpoint], payload: Data("{}".utf8), allowCellular: false,
      timeout: routeTimeout, validateResponse: { $0 == expected }, log: { events.append($0) })
    precondition(validated == expected && events.text.contains("rejected framed response"))
    let serviceName = UUID().uuidString
    let advertised = try Peer(parts: [expected + Data([10])], serviceName: serviceName)
    defer { advertised.stop() }
    let discovered = try await PairingTransport.exchange(
      routes: [
        .service(name: serviceName, type: "_mochilog._tcp", domain: "local.", interface: nil)
      ], payload: Data("{}".utf8), allowCellular: false, timeout: 3,
      validateResponse: { $0 == expected })
    precondition(discovered == expected, "Bonjour host route failed without an IPv4 hint")
    let emptyFrame = try Peer(parts: [Data("{}".utf8)], close: true)
    defer { emptyFrame.stop() }
    let recoveredEOF = try await PairingTransport.exchange(
      routes: [emptyFrame.endpoint, peer.endpoint], payload: Data("{}".utf8), allowCellular: false,
      continueOnInvalidResponse: true, timeout: routeTimeout)
    precondition(recoveredEOF == response, "Challenge EOF from a wrong route prevented fallback")
    let truncated = try Peer(parts: [Data("{\"incomplete\":".utf8)], close: true)
    defer { truncated.stop() }
    do {
      _ = try await PairingTransport.exchange(
        routes: [truncated.endpoint], payload: Data("{}".utf8), allowCellular: false, timeout: routeTimeout)
      preconditionFailure("Truncated frame accepted")
    } catch { guard case TransferError.invalidPairing = error else { throw error } }
    let oversized = try Peer(parts: [Data(repeating: 65, count: 17_000)])
    defer { oversized.stop() }
    do {
      _ = try await PairingTransport.exchange(
        routes: [oversized.endpoint], payload: Data("{}".utf8), allowCellular: false, timeout: routeTimeout)
      preconditionFailure("Oversized response accepted")
    } catch { guard case TransferError.invalidPayload = error else { throw error } }
    print(
      "PASS: fragmented newline response without EOF, timeout phase/partial reply, validated fallback, Bonjour without IP hints, cancellation, output bounds and secret-free logs"
    )
  }
}
