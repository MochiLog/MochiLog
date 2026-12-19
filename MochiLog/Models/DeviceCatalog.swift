import CryptoKit
import Foundation

/// Versioned reference data only; downloaded catalogs cannot supply executable rules.
struct DeviceCatalog: Codable, Equatable {
  static let schemaVersion = 1
  static let bundledRevision = 2026110101
  nonisolated static let maximumBytes = 2 * 1024 * 1024
  // Public verification key. Signing material is held outside the repository.
  static let publicKeyBase64 = "iO6IFzTNuCOwGYj4boiQeKF3G7z1U6pxGXq23HVWUxI="

  let schemaVersion: Int
  let revision: Int
  let profiles: [DeviceProfile]

  struct Envelope: Codable {
    let payload: String
    let signature: String
  }

  enum CatalogError: Error {
    case invalidSignature, unsupportedSchema, invalidData, rollback, revisionCollision
  }

  static func verified(_ data: Data, publicKey: Data? = nil) throws -> DeviceCatalog {
    guard data.count <= maximumBytes,
      let keyBytes = publicKey ?? Data(base64Encoded: publicKeyBase64)
    else { throw CatalogError.invalidData }
    let envelope = try JSONDecoder().decode(Envelope.self, from: data)
    guard let payload = Data(base64Encoded: envelope.payload),
      let signature = Data(base64Encoded: envelope.signature),
      signature.count == 64
    else { throw CatalogError.invalidSignature }
    let key = try Curve25519.Signing.PublicKey(rawRepresentation: keyBytes)
    guard key.isValidSignature(signature, for: payload) else {
      throw CatalogError.invalidSignature
    }
    let catalog = try JSONDecoder().decode(DeviceCatalog.self, from: payload)
    try catalog.validate()
    return catalog
  }

  func validate() throws {
    guard schemaVersion == Self.schemaVersion else { throw CatalogError.unsupportedSchema }
    guard revision > 0, revision <= 9999999999, !profiles.isEmpty, profiles.count <= 2000
    else { throw CatalogError.invalidData }

    var seenIDs = Set<String>()
    seenIDs.reserveCapacity(profiles.count)
    var seenIdentifiers = Set<String>()
    var seenBoards = Set<String>()
    var seenASCIINames = Set<String>()
    seenASCIINames.reserveCapacity(profiles.count)
    var seenNonASCIINames: [String] = []

    @inline(__always)
    func isValidText(_ text: String) -> Bool {
      text.count <= 200
        && !text.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
    }

    for profile in profiles {
      guard !profile.id.isEmpty, seenIDs.insert(profile.id).inserted else {
        throw CatalogError.invalidData
      }
      guard isValidText(profile.id), isValidText(profile.name), isValidText(profile.soc),
        profile.identifiers.count <= 40, profile.boards.count <= 80,
        profile.modelNumbers.count <= 80,
        profile.identifiers.allSatisfy(isValidText),
        profile.boards.keys.allSatisfy(isValidText),
        profile.modelNumbers.allSatisfy(isValidText),
        profile.modelNumbersByIdentifier.values.allSatisfy({
          $0.count <= 80 && $0.allSatisfy(isValidText)
        }),
        profile.capacityVariants.allSatisfy({ ($0.region?.count ?? 0) <= 100 })
      else { throw CatalogError.invalidData }

      // 容量0は実測0ではなく設計容量未確定を表す。
      var checked = profile
      checked.capacity = max(1, checked.capacity)
      guard (0...100000).contains(profile.capacity),
        DeviceProfileCatalog.selfValidationError(checked) == nil
      else { throw CatalogError.invalidData }

      // 機種名の重複チェック（ASCII は Set、非 ASCII を含む場合は caseInsensitiveCompare で厳密照合）
      let isASCII = profile.name.utf8.allSatisfy { $0 < 0x80 }
      if isASCII {
        let lowered = profile.name.lowercased()
        if !seenASCIINames.insert(lowered).inserted
          || seenNonASCIINames.contains(where: {
            profile.name.caseInsensitiveCompare($0) == .orderedSame
          })
        {
          throw CatalogError.invalidData
        }
      } else {
        if seenASCIINames.contains(where: {
          profile.name.caseInsensitiveCompare($0) == .orderedSame
        })
          || seenNonASCIINames.contains(where: {
            profile.name.caseInsensitiveCompare($0) == .orderedSame
          })
        {
          throw CatalogError.invalidData
        }
        seenNonASCIINames.append(profile.name)
      }

      for identifier in profile.identifiers {
        guard seenIdentifiers.insert(identifier).inserted else {
          throw CatalogError.invalidData
        }
      }
      for board in profile.boards.keys {
        guard seenBoards.insert(board).inserted else {
          throw CatalogError.invalidData
        }
      }
    }
  }

  /// Retain bundled devices omitted from an overlay, and keep stable IDs for edits.
  func standards(over bundled: [DeviceProfile]) throws -> [DeviceProfile] {
    try validate()
    let remaining = bundled.filter { baseline in
      !profiles.contains { $0.id == baseline.id || $0.matches(baseline) }
    }
    let result = remaining + profiles
    try DeviceCatalog(schemaVersion: schemaVersion, revision: revision, profiles: result).validate()
    return result
  }
}
