import Combine
import Foundation

final class DeviceProfileStore: ObservableObject {
  static let shared = DeviceProfileStore(catalog: try? DeviceCatalogCache.standard.load())
  @Published private(set) var revision = 0
  private let lock = NSRecursiveLock()
  private let defaults: UserDefaults
  private let key = "deviceProfileOverrides.v1"
  private var stored: [DeviceProfileEntry]
  private var standards: [DeviceProfile]
  private var resolved: [DeviceProfile] = []
  private var nameMap: [String: String] = [:]
  private var capacityMap: [String: Int] = [:]
  private var socMap: [String: String] = [:]
  private var boardMap: [String: String] = [:]
  private var capacityVariantsByName: [String: [DeviceCapacityVariant]] = [:]
  private var firstIdentifierByName: [String: String] = [:]
  private var entryByID: [String: DeviceProfileEntry] = [:]
  private var cachedConflicts: [DeviceProfileEntry] = []
  private var activeCatalog: DeviceCatalog?

  static let bundled: [DeviceProfile] = {
    // 1 パスで識別子と Board ID を事前グルーピングし、起動時の O(N×M) 構築を回避する
    var identifiersByName: [String: [String]] = [:]
    for (identifier, name) in DeviceLibrary.deviceNamesJa {
      identifiersByName[name, default: []].append(identifier)
    }
    var boardsByIdentifier: [String: [(String, String)]] = [:]
    for (board, identifier) in DeviceLibrary.boardToIdentifier {
      boardsByIdentifier[identifier, default: []].append((board, identifier))
    }

    let names = Set(identifiersByName.keys).union(DeviceLibrary.designCapacities.keys)
    return names.sorted().map { name in
      let identifiers = (identifiersByName[name] ?? []).sorted()
      let capacityName = DeviceLibrary.capacityReferenceNames[name] ?? name
      var boards: [String: String] = [:]
      var modelNumbersByIdentifier: [String: [String]] = [:]
      for identifier in identifiers {
        if let matchedBoards = boardsByIdentifier[identifier] {
          for (board, id) in matchedBoards {
            boards[board] = id
          }
        }
        if let numbers = DeviceLibrary.modelNumbersByIdentifier[identifier] {
          modelNumbersByIdentifier[identifier] = numbers
        }
      }
      return DeviceProfile(
        id: "bundled:" + name, name: name, identifiers: identifiers,
        capacity: DeviceLibrary.designCapacities[capacityName] ?? 0,
        soc: DeviceLibrary.socInfo[name] ?? "",
        boards: boards,
        modelNumbers: DeviceLibrary.modelNumbers[name] ?? [],
        modelNumbersByIdentifier: modelNumbersByIdentifier,
        capacityVariants: DeviceLibrary.capacityVariants[name] ?? [])
    }
  }()

  init(defaults: UserDefaults = .standard, catalog: DeviceCatalog? = nil) {
    self.defaults = defaults
    if let catalog, let resolvedStandards = try? catalog.standards(over: Self.bundled) {
      standards = resolvedStandards
      activeCatalog = catalog
    } else {
      standards = Self.bundled
      activeCatalog = nil
    }
    stored =
      defaults.data(forKey: key).flatMap {
        try? JSONDecoder().decode([DeviceProfileEntry].self, from: $0)
      } ?? []
    rebuild()
  }

  var loadedCatalog: DeviceCatalog? { lock.lock(); defer { lock.unlock() }; return activeCatalog }
  var standardProfiles: [DeviceProfile] { lock.lock(); defer { lock.unlock() }; return standards }
  var profiles: [DeviceProfile] { lock.lock(); defer { lock.unlock() }; return resolved }
  var entries: [DeviceProfileEntry] { lock.lock(); defer { lock.unlock() }; return stored }
  var names: [String: String] { lock.lock(); defer { lock.unlock() }; return nameMap }
  var conflicts: [DeviceProfileEntry] {
    lock.lock(); defer { lock.unlock() }
    return cachedConflicts
  }
  func name(for identifier: String) -> String? {
    lock.lock(); defer { lock.unlock() }; return nameMap[identifier]
  }
  func capacity(_ name: String) -> Int? {
    lock.lock(); defer { lock.unlock() }; return capacityMap[name]
  }
  func soc(_ name: String) -> String? { lock.lock(); defer { lock.unlock() }; return socMap[name] }
  func capacityVariant(for name: String, productSku: String?) -> DeviceCapacityVariant? {
    lock.lock(); defer { lock.unlock() }
    return Self.variant(in: capacityVariantsByName[name], productSku: productSku)
  }

  private nonisolated static func variant(
    in variants: [DeviceCapacityVariant]?, productSku: String?
  ) -> DeviceCapacityVariant? {
    let configuration: SIMConfiguration =
      (productSku == "ZP/A" || productSku == "CH/A") ? .physicalSIM : .esim
    return variants?.first { $0.configuration == configuration }
  }

  /// 再解析の開始時点で参照表を固定し、ワーカーから設定や可変状態に触れない。
  func capacityResolver() -> @Sendable (String?, String?, String) -> Int? {
    let (names, capacities, variants) = lock.withLock {
      (nameMap, capacityMap, capacityVariantsByName)
    }
    return { identifier, productSku, fallbackName in
      let name = identifier.flatMap { names[$0] } ?? fallbackName
      let variant = Self.variant(in: variants[name], productSku: productSku)
      return variant?.capacity ?? capacities[name] ?? capacities[fallbackName]
    }
  }

  func capacityVariant(for name: String, capacity: Int) -> DeviceCapacityVariant? {
    lock.lock(); defer { lock.unlock() }
    return capacityVariantsByName[name]?.first { $0.capacity == capacity }
  }
  func identifier(for board: String) -> String? {
    lock.lock(); defer { lock.unlock() }; return boardMap[board]
  }

  func modelIdentifier(for name: String) -> String? {
    lock.lock(); defer { lock.unlock() }
    return firstIdentifierByName[name]
  }

  func entry(for id: String) -> DeviceProfileEntry? {
    lock.lock(); defer { lock.unlock() }
    return entryByID[id]
  }

  /// 変更の確定後にロックを外し、購読者への通知はメインスレッドで行う。
  private func updateProfiles(_ change: () throws -> Bool) rethrows {
    guard try lock.withLock(change) else { return }
    if Thread.isMainThread {
      revision += 1
    } else {
      DispatchQueue.main.async { [weak self] in self?.revision += 1 }
    }
  }

  func save(_ profile: DeviceProfile) throws {
    try updateProfiles {
      if let error = DeviceProfileCatalog.validationError(profile, others: resolved) {
        throw ProfileError(key: error)
      }
      if stored.contains(where: { entry in
        entry.id != profile.id
          && (entry.previousNames.contains(profile.name)
            || !entry.previousIdentifiers.isDisjoint(with: profile.identifiers))
      }) {
        throw ProfileError(key: "profile_duplicate")
      }
      var next = stored
      if let index = next.firstIndex(where: { $0.id == profile.id }) {
        next[index].previousNames.insert(next[index].current.name)
        next[index].previousIdentifiers.formUnion(next[index].current.identifiers)
        next[index].current = profile
      } else {
        let original = standards.first { $0.id == profile.id } ?? profile
        let bundled = standards.filter { $0.matches(profile) || $0.matches(original) }
        next.append(
          DeviceProfileEntry(
            original: original, current: profile,
            acceptedBundled: bundled.sorted { $0.id < $1.id },
            previousNames: [original.name], previousIdentifiers: Set(original.identifiers)))
      }
      try persist(next)
      return true
    }
  }

  func restore(_ id: String) throws {
    try updateProfiles {
      guard let entry = entryByID[id] else { return false }
      var next = stored
      guard let index = next.firstIndex(where: { $0.id == id }) else { return false }
      var validation = entry.original
      validation.capacity = max(1, validation.capacity)
      if let error = DeviceProfileCatalog.validationError(validation, others: resolved) {
        throw ProfileError(key: error)
      }
      next[index].previousNames.insert(entry.current.name)
      next[index].previousIdentifiers.formUnion(entry.current.identifiers)
      next[index].current = entry.original
      try persist(next)
      return true
    }
  }

  func resolve(_ id: String, useBundled: Bool, bundledID: String? = nil) throws {
    try updateProfiles {
      guard let index = stored.firstIndex(where: { $0.id == id }) else { return false }
      var next = stored
      let candidates = standards.filter {
        next[index].current.matches($0) || next[index].original.matches($0)
      }
      .sorted { $0.id < $1.id }
      // 標準プロファイルの候補が複数あるときは、編集画面で明示的に選択する。
      let chosen =
        bundledID.flatMap { id in candidates.first { $0.id == id } }
        ?? (candidates.count == 1 ? candidates.first : nil)
      guard !useBundled || chosen != nil else { throw ProfileError(key: "profile_multiple_matches") }
      if useBundled, var profile = chosen {
        profile.id = id
        var validation = profile
        validation.capacity = max(1, validation.capacity)
        if let error = DeviceProfileCatalog.validationError(validation, others: resolved) {
          throw ProfileError(key: error)
        }
        next[index].previousNames.insert(next[index].current.name)
        next[index].previousIdentifiers.formUnion(next[index].current.identifiers)
        profile.id = id
        next[index].current = profile
      }
      next[index].acceptedBundled = candidates
      try persist(next)
      return true
    }
  }

  /// 保存済みレコードや手動エントリを変更せずに標準参照データを更新する
  func apply(catalog: DeviceCatalog, precomputedStandards: [DeviceProfile]? = nil) throws {
    let next = try precomputedStandards ?? catalog.standards(over: Self.bundled)
    updateProfiles {
      activeCatalog = catalog
      guard standards != next else { return false }
      standards = next
      rebuild()
      return true
    }
  }

  private func persist(_ next: [DeviceProfileEntry]) throws {
    let data = try JSONEncoder().encode(next)
    defaults.set(data, forKey: key)
    stored = next
    rebuild()
  }

  private func rebuild() {
    resolved = DeviceProfileCatalog.merged(bundled: standards, entries: stored)
    nameMap = [:]
    capacityMap = [:]
    socMap = [:]
    boardMap = [:]
    capacityVariantsByName = [:]
    firstIdentifierByName = [:]
    entryByID = [:]

    for profile in resolved {
      for identifier in profile.identifiers {
        nameMap[identifier] = profile.name
        if let existing = firstIdentifierByName[profile.name] {
          if identifier < existing { firstIdentifierByName[profile.name] = identifier }
        } else {
          firstIdentifierByName[profile.name] = identifier
        }
      }
      if profile.capacity > 0 { capacityMap[profile.name] = profile.capacity }
      if !profile.soc.isEmpty { socMap[profile.name] = profile.soc }
      boardMap.merge(profile.boards) { _, new in new }
      if !profile.capacityVariants.isEmpty, capacityVariantsByName[profile.name] == nil {
        capacityVariantsByName[profile.name] = profile.capacityVariants
      }
    }
    // ユーザーが明示的にログ更新するまで、過去の機種名でも解決可能に保つ
    for entry in stored {
      entryByID[entry.id] = entry
      let firstCurrentIdentifier = entry.current.identifiers.min()
      for oldName in entry.previousNames {
        if capacityMap[oldName] == nil, entry.current.capacity > 0 {
          capacityMap[oldName] = entry.current.capacity
        }
        if socMap[oldName] == nil, !entry.current.soc.isEmpty {
          socMap[oldName] = entry.current.soc
        }
        if firstIdentifierByName[oldName] == nil, let firstCurrentIdentifier {
          firstIdentifierByName[oldName] = firstCurrentIdentifier
        }
      }
    }
    cachedConflicts = stored.filter { !DeviceProfileCatalog.conflicts($0, bundled: standards).isEmpty }
  }

  struct ProfileError: LocalizedError {
    let key: String
    var errorDescription: String? { L10n.string(String.LocalizationValue(key), table: "Settings") }
  }
}
