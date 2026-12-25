import Foundation
import Security

/// Keeps the root key in the Keychain as generic passwords.
///
/// The local and synced copies share an account and differ only in
/// `kSecAttrSynchronizable`, so every query states it explicitly. On macOS,
/// queries use the data protection keychain, which behaves like iOS's.
///
/// Items are found by the service name. Like any stored key, it never changes.
public struct KeychainKeyStore: KeyStore {

  // MARK: - Private properties

  private let service: String

  // MARK: - Initializers

  /// - Parameter service: The app's own name for its keys, such as
  ///   `io.flynote.flynote.encryption`. Tests pass a throwaway one.
  public init(service: String) {
    self.service = service
  }

  // MARK: - Public methods

  public func key(in slot: KeySlot) throws -> StoredKey? {
    var query = baseQuery(for: slot)
    query[kSecReturnData] = true
    query[kSecReturnAttributes] = true
    query[kSecMatchLimit] = kSecMatchLimitOne

    var result: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &result)
    if status == errSecItemNotFound { return nil }
    guard status == errSecSuccess else { throw KeychainError(status: status) }

    guard let attributes = result as? [CFString: Any], let data = attributes[kSecValueData] as? Data else {
      throw KeychainError(status: errSecDecode)
    }
    let savedAt = (attributes[kSecAttrGeneric] as? Data).flatMap(Self.date(from:))
      ?? attributes[kSecAttrModificationDate] as? Date
      ?? .distantPast
    let accessible = attributes[kSecAttrAccessible] as? String
    let isInBackups = slot == .local && accessible == kSecAttrAccessibleWhenUnlocked as String
    return StoredKey(data: data, savedAt: savedAt, isInBackups: isInBackups)
  }

  public func setKey(_ data: Data, in slot: KeySlot, savedAt: Date, inBackups: Bool) throws {
    let attributes: [CFString: Any] = [
      kSecValueData: data,
      kSecAttrGeneric: Self.data(from: savedAt),
      kSecAttrAccessible: Self.accessibility(for: slot, inBackups: inBackups),
    ]

    let status = SecItemUpdate(baseQuery(for: slot) as CFDictionary, attributes as CFDictionary)
    if status == errSecItemNotFound {
      let addQuery = baseQuery(for: slot).merging(attributes) { $1 }
      let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
      guard addStatus == errSecSuccess else { throw KeychainError(status: addStatus) }
    } else if status != errSecSuccess {
      throw KeychainError(status: status)
    }
  }

  public func deleteKey(in slot: KeySlot) throws {
    let status = SecItemDelete(baseQuery(for: slot) as CFDictionary)
    guard status == errSecSuccess || status == errSecItemNotFound else {
      throw KeychainError(status: status)
    }
  }

  // MARK: - Private methods

  private func baseQuery(for slot: KeySlot) -> [CFString: Any] {
    [
      kSecClass: kSecClassGenericPassword,
      kSecAttrService: service,
      kSecAttrAccount: Self.account(for: slot),
      kSecAttrSynchronizable: slot == .synced,
      kSecUseDataProtectionKeychain: true,
    ]
  }

  private static func account(for slot: KeySlot) -> String {
    switch slot {
    case .local, .synced: "root-key"
    case .previous: "root-key-previous"
    }
  }

  /// Readable only while the device is unlocked. The synced copy must be
  /// allowed to leave the device, and so must the local copy when the user
  /// lets it go into encrypted backups. The previous key never leaves.
  private static func accessibility(for slot: KeySlot, inBackups: Bool) -> CFString {
    switch slot {
    case .local: inBackups ? kSecAttrAccessibleWhenUnlocked : kSecAttrAccessibleWhenUnlockedThisDeviceOnly
    case .previous: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
    case .synced: kSecAttrAccessibleWhenUnlocked
    }
  }

  /// The save date, as big-endian seconds since 1970, in `kSecAttrGeneric`.
  private static func data(from date: Date) -> Data {
    withUnsafeBytes(of: date.timeIntervalSince1970.bitPattern.bigEndian) { Data($0) }
  }

  private static func date(from data: Data) -> Date? {
    guard data.count == 8 else { return nil }
    let bitPattern = data.reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
    return Date(timeIntervalSince1970: Double(bitPattern: bitPattern))
  }

}
