import Combine
import CryptoKit
import Foundation
import Network
import UIKit

nonisolated struct RawBatteryField: Codable, Equatable {
  let path: [String]
  let kind: String
  let value: String
  var group: String { path.count > 1 ? path[0] : "" }
  var label: String { (path.count > 1 ? Array(path.dropFirst()) : path).joined(separator: " › ") }
  enum Failure: Error { case invalid }
  private static let allowedKinds: Set<String> = [
    "null", "boolean", "number", "string", "data", "date", "dictionary", "array",
  ]
  private static let hexDigits: [UInt8] = Array("0123456789abcdef".utf8)

  /// 64文字小文字16進 SHA-256 ダイジェストの高速 ASCII 検証
  static func isValidHex64(_ value: String) -> Bool {
    value.utf8.count == 64
      && value.utf8.allSatisfy { ($0 >= 48 && $0 <= 57) || ($0 >= 97 && $0 <= 102) }
  }

  /// SHA-256 バイト列をルックアップテーブルで高速に16進文字列化する
  static func hexString<S: Sequence>(_ bytes: S) -> String where S.Element == UInt8 {
    var output: [UInt8] = []
    output.reserveCapacity(64)
    for byte in bytes {
      output.append(hexDigits[Int(byte >> 4)])
      output.append(hexDigits[Int(byte & 0x0F)])
    }
    return String(decoding: output, as: UTF8.self)
  }

  static func decode(_ text: String, revision: String) throws -> [RawBatteryField] {
    let data = Data(text.utf8)
    guard data.count <= 262144,
      isValidHex64(revision),
      hexString(SHA256.hash(data: data)) == revision
    else { throw Failure.invalid }
    let fields = try JSONDecoder().decode([RawBatteryField].self, from: data)
    guard !fields.isEmpty, fields.count <= 10000,
      fields.allSatisfy({
        !$0.path.isEmpty && $0.path.count <= 32 && $0.path.allSatisfy({ $0.count <= 512 })
          && allowedKinds.contains($0.kind)
          && $0.value.utf8.count <= 524288
      })
    else { throw Failure.invalid }
    return fields
  }
}

/// Conservative display allowlist. Unknown paths and invalid representations stay in details.
struct BatterySummaryRow: Identifiable, Equatable {
  let key: String
  let value: String?
  var kind = "number"
  var unit = ""
  var id: String { key }
  func display(text: (String) -> String) -> String {
    guard let value else { return text("live_missing") }
    return kind == "boolean" ? text(value == "true" ? "live_true" : "live_false") : value + unit
  }
}

enum BatteryPresentation {
  // Wire compatibility preserves legacy core fields; display uses verified exact paths only.
  static let primaryKeys = ["CycleCount", "DesignCapacity"]
  static func primary(_ field: RawBatteryField) -> BatterySummaryRow? {
    guard field.path.count == 1, let key = field.path.first, primaryKeys.contains(key),
      field.kind == "number", let value = Int(field.value),
      (key == "CycleCount" ? 0...100000 : 1...200000).contains(value)
    else { return nil }
    return BatterySummaryRow(
      key: key, value: value.formatted(), unit: key == "CycleCount" ? "" : " mAh")
  }
  static let extraKeys = [
    "IsCharging", "FullyCharged", "ExternalConnected", "ExternalChargeCapable",
    "AppleRawExternalConnected", "BatteryInstalled", "AtCriticalLevel", "Voltage", "Amperage",
    "InstantAmperage", "Serial",
  ]
  static func extra(_ field: RawBatteryField) -> BatterySummaryRow? {
    guard field.path.count == 1, let key = field.path.first, extraKeys.contains(key) else {
      return nil
    }
    if ["Voltage", "Amperage", "InstantAmperage"].contains(key) {
      guard field.kind == "number", let value = Int64(field.value),
        (key == "Voltage" ? 0...100000 : -2000000...2000000).contains(value)
      else { return nil }
      return BatterySummaryRow(key: key, value: field.value, unit: key == "Voltage" ? " mV" : " mA")
    }
    if key == "Serial" {
      guard field.kind == "string", !field.value.isEmpty else { return nil }
      return BatterySummaryRow(key: key, value: field.value, kind: "string")
    }
    guard field.kind == "boolean", ["true", "false"].contains(field.value) else { return nil }
    return BatterySummaryRow(key: key, value: field.value, kind: "boolean")
  }
  static func summary(values: [String: Int], charging: Bool?, fields: [RawBatteryField])
    -> [BatterySummaryRow]
  {
    // ルート直下（path.count == 1）の初回出現のみを1パスで辞書化し、O(K×F) 走査を O(F) に削減
    var rootFields: [String: RawBatteryField] = [:]
    for field in fields where field.path.count == 1 {
      let key = field.path[0]
      if rootFields[key] == nil { rootFields[key] = field }
    }
    var rows = primaryKeys.map { key in
      if let field = rootFields[key], let row = primary(field) {
        return row
      }
      // Old helpers attest a root CycleCount, but their capacity fields have no provenance.
      return BatterySummaryRow(
        key: key,
        value: fields.isEmpty && key == "CycleCount" ? values[key].map { $0.formatted() } : nil,
        unit: key == "CycleCount" ? "" : " mAh")
    }
    for key in extraKeys {
      if key == "IsCharging", let charging {
        rows.append(
          BatterySummaryRow(key: key, value: charging ? "true" : "false", kind: "boolean"))
      } else if let field = rootFields[key], let row = extra(field) {
        rows.append(row)
      }
    }
    return rows
  }
  static func details(values: [String: Int], charging: Bool?, fields: [RawBatteryField])
    -> [RawBatteryField]
  {
    fields.filter { field in
      if let row = extra(field) {
        // A contradictory raw charging flag must remain inspectable.
        return row.key == "IsCharging" && charging != nil
          && row.value != (charging! ? "true" : "false")
      }
      return primary(field) == nil
    }
  }
}

nonisolated struct LiveBatteryReading: Equatable {
  let values: [String: Int]
  let charging: Bool?
  let revision: String
  let acquiredAt: Date
  var detailsJSON: String? {
    didSet { decodedFields = Self.decodeFields(detailsJSON, revision: detailsRevision) }
  }
  var detailsRevision: String? {
    didSet { decodedFields = Self.decodeFields(detailsJSON, revision: detailsRevision) }
  }
  private var decodedFields: [RawBatteryField]
  var fields: [RawBatteryField] { decodedFields }

  init(
    values: [String: Int],
    charging: Bool?,
    revision: String,
    acquiredAt: Date,
    detailsJSON: String? = nil,
    detailsRevision: String? = nil
  ) {
    self.values = values
    self.charging = charging
    self.revision = revision
    self.acquiredAt = acquiredAt
    self.detailsJSON = detailsJSON
    self.detailsRevision = detailsRevision
    self.decodedFields = Self.decodeFields(detailsJSON, revision: detailsRevision)
  }

  /// 既に検証・デコード済みのフィールドを引き継ぎ、二重デコードを回避する内部イニシャライザ
  init(
    values: [String: Int],
    charging: Bool?,
    revision: String,
    acquiredAt: Date,
    detailsJSON: String?,
    detailsRevision: String?,
    predecodedFields: [RawBatteryField]
  ) {
    self.values = values
    self.charging = charging
    self.revision = revision
    self.acquiredAt = acquiredAt
    self.detailsJSON = detailsJSON
    self.detailsRevision = detailsRevision
    self.decodedFields = predecodedFields
  }

  private static func decodeFields(_ json: String?, revision: String?) -> [RawBatteryField] {
    guard let json, let revision else { return [] }
    return (try? RawBatteryField.decode(json, revision: revision)) ?? []
  }

  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.values == rhs.values && lhs.charging == rhs.charging && lhs.revision == rhs.revision
      && lhs.acquiredAt == rhs.acquiredAt && lhs.detailsJSON == rhs.detailsJSON
      && lhs.detailsRevision == rhs.detailsRevision
  }
}

/// Foreground-only, session-only current values. No record or iCloud writes.
@available(iOS 17, *)
@MainActor
final class LiveBatteryManager: ObservableObject {
  static let shared = LiveBatteryManager()
  @Published private(set) var readings: [UUID: LiveBatteryReading] = [:]
  struct SharedSource: Equatable {
    let model: String
    let scope: String
    var reading: LiveBatteryReading?
    var state: String
  }
  @Published private(set) var sharedSources: [UUID: [UUID: SharedSource]] = [:]
  private var cloudObserver: AnyCancellable?
  @Published private(set) var states: [UUID: String] = [:]
  @Published private(set) var busy = false
  private var pendingRefreshRequest = false
  /// ペアリング一覧が変更された際に LiveBatteryView へ更新を伝えるためのリビジョン
  @Published private(set) var pairingRevision = 0
  private var browser: NWBrowser?
  private var monitor: NWPathMonitor?
  private var discovered: [UUID: [NWEndpoint]] = [:]
  private var path: NWPath?
  private var task: Task<Void, Never>?
  private var active = false
  private var pairingObserver: AnyCancellable?
  var activePairings: [MacTransferPairing] {
    #if DEBUG
      if ProcessInfo.processInfo.environment["MOCHI_LIVE_BATTERY_TEST"] == "1" {
        let count =
          ProcessInfo.processInfo.environment["MOCHI_LIVE_BATTERY_MULTI_TEST"] == "1" ? 2 : 1
        return (1...count).map { index in
          MacTransferPairing(
            hostID: UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", index))!,
            physicalDeviceID: UUID(uuidString: "00000000-0000-0000-0000-000000000002")!,
            model: "iPad16,6", secret: Data(repeating: 7, count: 32),
            platform: index == 1 ? "mac" : "windows")
        }
      }
      if let text = ProcessInfo.processInfo.environment["MOCHI_LIVE_BATTERY_PORT"],
        let port = UInt16(text), port != 0
      {
        return [
          MacTransferPairing(
            hostID: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!,
            physicalDeviceID: UUID(uuidString: "00000000-0000-0000-0000-000000000002")!,
            model: "iPhone Test", secret: Data(repeating: 7, count: 32),
            lanAddresses: [
              ProcessInfo.processInfo.environment["MOCHI_LIVE_BATTERY_HOST"] ?? "127.0.0.1"
            ], lanPort: port, requiresSecureTransfer: true)
        ]
      }
    #endif
    guard #available(iOS 27, *) else { return [] }
    return MacTransferManager.shared.pairings
  }

  private init() {
    cloudObserver = CloudLogSharingState.shared.$scope.sink { [weak self] scope in
      Task { @MainActor in
        guard let self else { return }
        let updated = self.sharedSources.mapValues { $0.filter { $0.value.scope == scope } }
        if self.sharedSources != updated { self.sharedSources = updated }
      }
    }
    pairingObserver = MacTransferManager.shared.$pairings.sink { [weak self] _ in
      Task { @MainActor in
        guard let self else { return }
        let hosts = Set(self.activePairings.map(\.hostID))
        let nextReadings = self.readings.filter { hosts.contains($0.key) }
        if self.readings != nextReadings { self.readings = nextReadings }
        let nextStates = self.states.filter { hosts.contains($0.key) }
        if self.states != nextStates { self.states = nextStates }
        let nextShared = self.sharedSources.filter { hosts.contains($0.key) }
        if self.sharedSources != nextShared { self.sharedSources = nextShared }
        self.pairingRevision &+= 1
      }
    }
  }

  func updateActivity() {
    guard #available(iOS 27, *) else { stop(); return }
    let shouldRun =
      AppSettings.shared.liveBatteryEnabled && !ProcessInfo.processInfo.isiOSAppOnMac
      && UIApplication.shared.connectedScenes.contains { $0.activationState == .foregroundActive }
    guard shouldRun != active else { return }
    if shouldRun { start() } else { stop() }
  }

  private func start() {
    active = true
    CloudLogSharingState.shared.refresh()
    #if DEBUG
      if ProcessInfo.processInfo.environment["MOCHI_LIVE_BATTERY_TEST"] == "1" {
        // Synthetic display fixture, never a persisted pairing or battery record.
        let id = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        readings[id] = LiveBatteryReading(
          values: [
            "CycleCount": 245, "DesignCapacity": 4000,
            "NominalChargeCapacity": 3820, "AppleRawMaxCapacity": 3850,
            "FullChargeCapacity": 3800, "CurrentCapacity": 67,
          ], charging: false,
          revision: String(repeating: "a", count: 64), acquiredAt: Date())
        let details =
          "[{\"path\":[\"BatteryData\",\"Huge\"],\"kind\":\"number\",\"value\":\"18446744073709551615\"},{\"path\":[\"Flag\"],\"kind\":\"boolean\",\"value\":\"false\"}]"
        let known =
          ",{\"path\":[\"CycleCount\"],\"kind\":\"number\",\"value\":\"245\"},{\"path\":[\"DesignCapacity\"],\"kind\":\"number\",\"value\":\"4000\"},{\"path\":[\"Voltage\"],\"kind\":\"number\",\"value\":\"4010\"},{\"path\":[\"ExternalConnected\"],\"kind\":\"boolean\",\"value\":\"true\"}]"
        let displayDetails = String(details.dropLast()) + known
        readings[id]?.detailsJSON = displayDetails
        readings[id]?.detailsRevision = SHA256.hash(data: Data(displayDetails.utf8)).map {
          String(format: "%02x", $0)
        }.joined()
        states[id] = "current"
        if ProcessInfo.processInfo.environment["MOCHI_LIVE_BATTERY_MULTI_TEST"] == "1" {
          let other = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
          let otherDetails = displayDetails.replacingOccurrences(of: "4010", with: "3990")
            .replacingOccurrences(
              of: "\"Flag\",\"kind\":\"boolean\",\"value\":\"false\"",
              with: "\"Flag\",\"kind\":\"boolean\",\"value\":\"true\"")
          readings[other] = LiveBatteryReading(
            values: readings[id]!.values, charging: false,
            revision: String(repeating: "b", count: 64),
            acquiredAt: Date().addingTimeInterval(-120),
            detailsJSON: otherDetails,
            detailsRevision: SHA256.hash(data: Data(otherDetails.utf8)).map {
              String(format: "%02x", $0)
            }.joined())
          states[other] = "stale"
        }
        return
      }
    #endif
    let parameters = NWParameters.tcp
    let browser = NWBrowser(for: .bonjour(type: "_mochilog._tcp", domain: nil), using: parameters)
    browser.browseResultsChangedHandler = { [weak self] results, _ in
      Task { @MainActor [weak self] in
        guard let self, self.active else { return }
        var routes: [UUID: [NWEndpoint]] = [:]
        for result in results {
          guard case .service(let name, _, _, _) = result.endpoint,
            let host = UUID(uuidString: name)
          else { continue }
          if case .bonjour(let txt) = result.metadata,
            let rawPort = txt["port"].flatMap(UInt16.init), rawPort != 0,
            let port = NWEndpoint.Port(rawValue: rawPort)
          {
            routes[host] = (txt["ipv4"] ?? "").split(separator: ",").prefix(4).compactMap {
              IPv4Address(String($0)).map { .hostPort(host: .ipv4($0), port: port) }
            }
            if let address = txt["tailnet"], let ip = IPv4Address(address),
              let value = (txt["tailnetPort"] ?? txt["port"]).flatMap(UInt16.init),
              let tailPort = NWEndpoint.Port(rawValue: value), Self.isTailnet(address)
            {
              routes[host, default: []].append(.hostPort(host: .ipv4(ip), port: tailPort))
            }
          }
          routes[host, default: []].append(result.endpoint)
        }
        self.discovered = routes
      }
    }
    self.browser = browser
    browser.start(queue: .global(qos: .utility))
    let monitor = NWPathMonitor()
    monitor.pathUpdateHandler = { [weak self] newPath in
      Task { @MainActor [weak self] in
        guard let self, self.active else { return }
        let previousPath = self.path
        self.path = newPath
        // 初回経路確定時またはオフライン→接続可能への復帰時は15秒待たずに即時取得する
        let wasReachable = previousPath?.status == .satisfied
        if previousPath == nil || (!wasReachable && newPath.status == .satisfied) {
          await self.receiveNow()
        }
      }
    }
    self.monitor = monitor
    monitor.start(queue: .global(qos: .utility))
    task = Task { [weak self] in
      while !Task.isCancelled {
        if let self {
          let hasDebugPort: Bool
          #if DEBUG
            hasDebugPort = ProcessInfo.processInfo.environment["MOCHI_LIVE_BATTERY_PORT"] != nil
          #else
            hasDebugPort = false
          #endif
          if self.path != nil || hasDebugPort {
            await self.receiveNow()
          }
        }
        try? await Task.sleep(for: .seconds(15))
      }
    }
  }

  func stop() {
    active = false
    pendingRefreshRequest = false
    task?.cancel(); task = nil
    browser?.browseResultsChangedHandler = nil
    browser?.cancel(); browser = nil
    monitor?.pathUpdateHandler = nil
    monitor?.cancel(); monitor = nil
    path = nil
    discovered = [:]
    if !AppSettings.shared.liveBatteryEnabled {
      if !readings.isEmpty { readings = [:] }
      if !states.isEmpty { states = [:] }
      if !sharedSources.isEmpty { sharedSources = [:] }
    }
  }

  static func isTailnet(_ address: String) -> Bool {
    let parts = address.split(separator: ".").compactMap { Int($0) }
    return parts.count == 4 && parts[0] == 100 && (64...127).contains(parts[1])
  }

  private func routes(for pairing: MacTransferPairing) -> [NWEndpoint] {
    var routes = discovered[pairing.hostID] ?? []
    func add(_ address: String?, _ port: UInt16?) {
      guard let address, let ip = IPv4Address(address), let port, port != 0,
        let endpointPort = NWEndpoint.Port(rawValue: port)
      else { return }
      let route: NWEndpoint = .hostPort(host: .ipv4(ip), port: endpointPort)
      if !routes.contains(route) { routes.append(route) }
    }
    let defaultPort = pairing.lanPort ?? (pairing.platform?.lowercased() == "windows" ? 54556 : 54555)
    add(pairing.manualHostAddress, defaultPort)
    for address in pairing.lanAddresses ?? [] { add(address, defaultPort) }
    add(pairing.tailnetAddress, pairing.tailnetPort ?? defaultPort)
    #if DEBUG
      if ProcessInfo.processInfo.environment["MOCHI_LIVE_BATTERY_PORT"] != nil { return routes }
    #endif
    let wifi =
      path?.usesInterfaceType(.wifi) == true || path?.usesInterfaceType(.wiredEthernet) == true
    if !wifi {
      guard MacTransferManager.shared.allowsCellularTransfer else { return [] }
      return routes.filter {
        guard case .hostPort(let host, _) = $0 else { return false }
        return Self.isTailnet(String(describing: host))
      }
    }
    return routes
  }

  func receiveNow(refresh: Bool = false) async {
    guard #available(iOS 27, *) else { return }
    guard active else { return }
    if busy {
      if refresh { pendingRefreshRequest = true }
      return
    }
    busy = true
    defer { busy = false }
    var refreshRound = refresh
    repeat {
      pendingRefreshRequest = false
      let requestedRefresh = refreshRound
      await withTaskGroup(of: Void.self) { group in
        for pairing in activePairings {
          group.addTask { await self.receive(from: pairing, refresh: requestedRefresh) }
        }
      }
      refreshRound = pendingRefreshRequest
    } while refreshRound && active && !Task.isCancelled
  }

  @available(iOS 27, *)
  private func receive(from pairing: MacTransferPairing, refresh: Bool) async {
    guard !Task.isCancelled, active else { return }
    let candidates = routes(for: pairing)
    if candidates.isEmpty {
      if states[pairing.hostID] != "network" { states[pairing.hostID] = "network" }
      return
    }
    let symmetricKey = SymmetricKey(data: pairing.secret)
    var sourceIDs = [pairing.physicalDeviceID]
    var sourceIndex = 0
    while sourceIndex < sourceIDs.count {
      let sourceID = sourceIDs[sourceIndex]
      sourceIndex += 1
      let own = sourceID == pairing.physicalDeviceID
      let consentScope = CloudLogSharingState.shared.scope
      if !own && consentScope == nil { continue }
      let previous =
        own ? readings[pairing.hostID] : sharedSources[pairing.hostID]?[sourceID]?.reading
      var received = false
      for route in candidates.prefix(6) {
        guard !Task.isCancelled, active else { return }
        do {
          let nonce = UUID()
          let message =
            "v2|\(pairing.hostID.uuidString)|\(pairing.physicalDeviceID.uuidString)|\(nonce.uuidString)|"
          let mac = RawBatteryField.hexString(
            HMAC<SHA256>.authenticationCode(for: Data(message.utf8), using: symmetricKey))
          let request: [String: String] = [
            "hostID": pairing.hostID.uuidString,
            "physicalDeviceID": pairing.physicalDeviceID.uuidString, "nonce": nonce.uuidString,
            "ack": "", "mac": mac, "version": "2", "liveBatteryVersion": "1",
            "liveBatteryRevision": previous?.revision ?? "",
            "liveBatterySharedVersion": "1", "liveBatterySourceID": sourceID.uuidString,
            "cloudSharingVersion": "1", "cloudSharingScope": consentScope ?? "",
            "liveBatteryRefresh": refresh ? "1" : "0", "liveBatteryDetailsVersion": "1",
            "liveBatteryDetailsRevision": previous?.detailsRevision ?? "",
          ]
          let issuedAt = Int64(Date().timeIntervalSince1970)
          let aad = Data(
            "v3|request|\(pairing.hostID.uuidString)|\(pairing.physicalDeviceID.uuidString)|\(nonce.uuidString)|\(issuedAt)"
              .utf8)
          let inner = try JSONSerialization.data(
            withJSONObject:
              LocalPairingAddressPolicy.addingDiagnosticRouteHints(to: request))
          let box = try AES.GCM.seal(inner, using: symmetricKey, authenticating: aad)
          var payload = try JSONSerialization.data(
            withJSONObject: [
              "version": "3",
              "hostID": pairing.hostID.uuidString,
              "physicalDeviceID": pairing.physicalDeviceID.uuidString,
              "nonce": nonce.uuidString, "issuedAt": issuedAt,
              "box": box.combined!.base64EncodedString(),
            ] as [String: Any])
          payload.append(10)
          let encrypted = try await LiveBatteryTransport.exchange(route, payload: payload)
          let responseAAD = Data(
            "v2|response|\(pairing.hostID.uuidString)|\(pairing.physicalDeviceID.uuidString)|\(nonce.uuidString)"
              .utf8)
          let plain = try AES.GCM.open(
            AES.GCM.SealedBox(combined: encrypted),
            using: symmetricKey, authenticating: responseAAD)
          guard plain.count >= 2, plain[0] == 0, plain[1] == 0 else {
            throw LiveBatteryTransport.Failure.unsupported
          }
          let json = try JSONSerialization.jsonObject(with: plain.dropFirst(2)) as? [String: Any]
          guard json?["type"] as? String == "live-battery", json?["version"] as? Int == 1,
            let state = json?["state"] as? String,
            ["waiting", "unavailable", "stale", "current"].contains(state)
          else { throw LiveBatteryTransport.Failure.unsupported }
          guard let json, active, !Task.isCancelled,
            activePairings.contains(where: {
              $0.hostID == pairing.hostID && $0.physicalDeviceID == pairing.physicalDeviceID
            })
          else { return }
          if json["sharedVersion"] as? Int == 1 {
            guard json["sourcePhysicalDeviceID"] as? String == sourceID.uuidString else {
              throw LiveBatteryTransport.Failure.invalid
            }
            if !own {
              guard let consentScope, consentScope == CloudLogSharingState.shared.scope,
                json["scope"] as? String == consentScope
              else { throw LiveBatteryTransport.Failure.invalid }
            }
            if own {
              var accepted: [UUID: SharedSource] = [:]
              if let consentScope, json["scope"] as? String == consentScope,
                let manifest = json["sources"] as? [[String: String]], manifest.count <= 64
              {
                for source in manifest {
                  guard let id = source["physicalDeviceID"].flatMap(UUID.init(uuidString:)),
                    id != pairing.physicalDeviceID,
                    let model = source["model"], model.count <= 128
                  else { continue }
                  let old = sharedSources[pairing.hostID]?[id]
                  accepted[id] = SharedSource(
                    model: model, scope: consentScope,
                    reading: old?.scope == consentScope ? old?.reading : nil,
                    state: old?.state ?? "waiting")
                  if !sourceIDs.contains(id) { sourceIDs.append(id) }
                }
              }
              if sharedSources[pairing.hostID] != accepted {
                sharedSources[pairing.hostID] = accepted
              }
            }
          } else if !own {
            throw LiveBatteryTransport.Failure.unsupported
          } else {
            if sharedSources[pairing.hostID] != [:] {
              sharedSources[pairing.hostID] = [:]
            }
          }
          let reading = try Self.reading(json, previous: previous)
          if own {
            if let reading, readings[pairing.hostID] != reading { readings[pairing.hostID] = reading }
            if states[pairing.hostID] != state { states[pairing.hostID] = state }
          } else if var source = sharedSources[pairing.hostID]?[sourceID] {
            let nextReading = reading ?? previous
            if source.reading != nextReading || source.state != state {
              source.reading = nextReading
              source.state = state
              sharedSources[pairing.hostID]?[sourceID] = source
            }
          }
          received = true
          break
        } catch LiveBatteryTransport.Failure.unsupported {
          if own {
            if states[pairing.hostID] != "update" { states[pairing.hostID] = "update" }
          } else if sharedSources[pairing.hostID]?[sourceID]?.state != "update" {
            sharedSources[pairing.hostID]?[sourceID]?.state = "update"
          }
          received = true; break
        } catch {
          // 次の候補ルートを引き続き試行するため、全ルート失敗後の判定（下段）まで offline 表示へ切り替えない
          continue
        }
      }
      if !received {
        if own {
          if states[pairing.hostID] != "offline" { states[pairing.hostID] = "offline" }
        } else if sharedSources[pairing.hostID]?[sourceID]?.state != "offline" {
          sharedSources[pairing.hostID]?[sourceID]?.state = "offline"
        }
      }
    }
  }

  private static let valueLimits: [String: ClosedRange<Int>] = [
    "CycleCount": 0...100000, "DesignCapacity": 1...200000,
    "FullChargeCapacity": 1...200000, "NominalChargeCapacity": 1...200000,
    "AppleRawMaxCapacity": 1...200000, "CurrentCapacity": 0...100,
  ]
  private static let fractionalISOFormatter: ISO8601DateFormatter = {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter
  }()
  private static let standardISOFormatter = ISO8601DateFormatter()

  static func reading(_ object: [String: Any], previous: LiveBatteryReading?) throws
    -> LiveBatteryReading?
  {
    guard let revision = object["revision"] as? String else { return nil }
    guard RawBatteryField.isValidHex64(revision),
      let timestamp = object["acquiredAt"] as? String,
      let date = Self.date(timestamp)
    else { throw LiveBatteryTransport.Failure.invalid }
    var details = previous?.detailsJSON
    var detailsRevision = previous?.detailsRevision
    var predecodedFields = previous?.fields ?? []
    if let advertised = object["detailsRevision"] as? String {
      guard object["detailsVersion"] as? Int == 1 else {
        throw LiveBatteryTransport.Failure.invalid
      }
      if let fresh = object["detailsJSON"] as? String {
        predecodedFields = try RawBatteryField.decode(fresh, revision: advertised)
        details = fresh; detailsRevision = advertised
      } else {
        guard advertised == detailsRevision, details != nil else {
          throw LiveBatteryTransport.Failure.invalid
        }
      }
    } else {
      details = nil; detailsRevision = nil; predecodedFields = []
    }
    guard let raw = object["values"] as? [String: Any] else {
      guard let previous, previous.revision == revision else {
        throw LiveBatteryTransport.Failure.invalid
      }
      return LiveBatteryReading(
        values: previous.values, charging: previous.charging,
        revision: revision, acquiredAt: date, detailsJSON: details,
        detailsRevision: detailsRevision, predecodedFields: predecodedFields
      )
    }
    var values: [String: Int] = [:]
    for (key, range) in valueLimits {
      if let number = raw[key] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
        number.doubleValue.isFinite, number.doubleValue == Double(number.intValue),
        range.contains(number.intValue)
      {
        values[key] = number.intValue
      }
    }
    guard values.contains(where: { $0.key != "CurrentCapacity" }) || details != nil else {
      throw LiveBatteryTransport.Failure.invalid
    }
    let charging = (object["charging"] as? NSNumber).flatMap {
      CFGetTypeID($0) == CFBooleanGetTypeID() ? $0.boolValue : nil
    }
    var canonical: [String: Any] = values
    if let charging { canonical["IsCharging"] = charging }
    let digest = RawBatteryField.hexString(
      SHA256.hash(
        data: try JSONSerialization.data(withJSONObject: canonical, options: [.sortedKeys])
      ))
    guard digest == revision else { throw LiveBatteryTransport.Failure.invalid }
    return LiveBatteryReading(
      values: values, charging: charging, revision: revision, acquiredAt: date,
      detailsJSON: details, detailsRevision: detailsRevision, predecodedFields: predecodedFields)
  }

  static func date(_ text: String) -> Date? {
    fractionalISOFormatter.date(from: text) ?? standardISOFormatter.date(from: text)
  }
}

@available(iOS 17, *)
final class LiveBatteryTransport: @unchecked Sendable {
  enum Failure: Error { case unavailable, invalid, unsupported }
  private static let sharedTargetQueue = DispatchQueue(
    label: "net.ryuya-dev.MochiLog.live-battery-target", qos: .utility)
  private let connection: NWConnection
  private let queue = DispatchQueue(
    label: "net.ryuya-dev.MochiLog.live-battery", target: sharedTargetQueue)
  private var completion: CheckedContinuation<Data, Error>?
  private var cancelled = false
  private var buffer = Data()
  private var expectedLength: Int?
  private var timeout: DispatchWorkItem?
  private init(_ endpoint: NWEndpoint, allowsCellular: Bool) {
    let parameters = NWParameters.tcp
    parameters.prohibitExpensivePaths = !allowsCellular
    connection = NWConnection(to: endpoint, using: parameters)
  }
  static func exchange(_ endpoint: NWEndpoint, payload: Data, timeoutSeconds: TimeInterval = 15)
    async throws -> Data
  {
    let transport = LiveBatteryTransport(
      endpoint, allowsCellular: MacTransferManager.shared.allowsCellularTransfer)
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        transport.queue.async {
          transport.begin(payload, continuation, timeoutSeconds: timeoutSeconds)
        }
      }
    } onCancel: {
      transport.queue.async {
        transport.cancelled = true
        transport.finish(.failure(CancellationError()))
      }
    }
  }
  private func begin(
    _ payload: Data, _ continuation: CheckedContinuation<Data, Error>, timeoutSeconds: TimeInterval
  ) {
    // onCancel が begin より先に到達していた場合は即座にキャンセルを返す
    if cancelled {
      continuation.resume(throwing: CancellationError())
      return
    }
    completion = continuation
    let deadline = DispatchWorkItem { [weak self] in self?.finish(.failure(Failure.unavailable)) }
    timeout = deadline
    queue.asyncAfter(deadline: .now() + timeoutSeconds, execute: deadline)
    connection.stateUpdateHandler = { [weak self] state in
      guard let self else { return }
      switch state {
      case .ready:
        self.connection.send(
          content: payload,
          completion: .contentProcessed { [weak self] error in
            guard let self else { return }
            if let error { self.finish(.failure(error)) } else { self.receive() }
          })
      case .failed(let error): self.finish(.failure(error))
      case .cancelled: self.finish(.failure(Failure.unavailable))
      default: break
      }
    }
    connection.start(queue: queue)
  }
  private func receive() {
    connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) {
      [weak self] data, _, complete, error in
      guard let self, self.completion != nil else { return }
      if let data { self.buffer.append(data) }
      guard self.buffer.count <= 1048580 else { self.finish(.failure(Failure.unsupported)); return }
      if self.expectedLength == nil, self.buffer.count >= 4 {
        let length = self.buffer.prefix(4).reduce(0) { ($0 << 8) | Int($1) }
        guard (28...1048576).contains(length) else {
          self.finish(.failure(Failure.unsupported)); return
        }
        self.expectedLength = length
        if self.buffer.count < length + 4 {
          self.buffer.reserveCapacity(length + 4)
        }
      }
      if let length = self.expectedLength {
        if self.buffer.count == length + 4 {
          self.finish(.success(self.buffer.dropFirst(4))); return
        }
        if self.buffer.count > length + 4 { self.finish(.failure(Failure.invalid)); return }
      }
      if let error {
        self.finish(.failure(error))
      } else if complete {
        self.finish(.failure(Failure.invalid))
      } else {
        self.receive()
      }
    }
  }
  private func finish(_ result: Result<Data, Error>) {
    guard let completion else { return }
    self.completion = nil
    timeout?.cancel(); timeout = nil
    connection.stateUpdateHandler = nil
    connection.cancel()
    completion.resume(with: result)
  }
}
