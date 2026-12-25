import Foundation
import Security

/// Where an app keeps small secrets that must not sit beside its data, such
/// as the secret a `PassVault` slot is mixed with, or a count of wrong
/// passphrases.
public protocol SecretStore: Sendable {

  /// The data saved under `account`, or nil if there is none.
  func read(_ account: String) throws -> Data?

  /// Saves `data` under `account`, replacing what was there.
  ///
  /// - Parameter synced: Whether iCloud Keychain carries it to the user's
  ///   other devices. Otherwise it never leaves this one, not even in a backup.
  func write(_ data: Data, to account: String, synced: Bool) throws

  func remove(_ account: String) throws

}

/// The system Keychain, as generic passwords under one service name.
public struct KeychainSecretStore: SecretStore {

  // MARK: - Private properties

  private let service: String
  private let accessGroup: String?

  // MARK: - Initializers

  /// - Parameters:
  ///   - service: Stored items are found by this. It never changes.
  ///   - accessGroup: The Keychain access group the items live in, with its
  ///     team prefix, for the few items an app shares with its extensions.
  ///     Nil keeps them in the app's own group, where nothing else reads them.
  public init(service: String, accessGroup: String? = nil) {
    self.service = service
    self.accessGroup = accessGroup
  }

  // MARK: - Public methods

  public func read(_ account: String) throws -> Data? {
    var query = baseQuery(account)
    query[kSecReturnData] = true
    query[kSecMatchLimit] = kSecMatchLimitOne
    var result: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &result)
    switch status {
    case errSecSuccess: return result as? Data
    case errSecItemNotFound: return nil
    default: throw KeychainError(status: status)
    }
  }

  public func write(_ data: Data, to account: String, synced: Bool) throws {
    // Updated in place when it's there, so a failed write never leaves
    // nothing where a secret was.
    var existing = baseQuery(account)
    existing[kSecAttrSynchronizable] = synced
    let updateStatus = SecItemUpdate(existing as CFDictionary, [kSecValueData: data] as CFDictionary)
    if updateStatus == errSecSuccess {
      // A copy of the other kind, synced or not, would be read instead.
      var other = baseQuery(account)
      other[kSecAttrSynchronizable] = !synced
      let deleteStatus = SecItemDelete(other as CFDictionary)
      guard deleteStatus == errSecSuccess || deleteStatus == errSecItemNotFound else {
        throw KeychainError(status: deleteStatus)
      }
      return
    }
    guard updateStatus == errSecItemNotFound else { throw KeychainError(status: updateStatus) }

    try remove(account)
    var item = baseQuery(account)
    item[kSecAttrSynchronizable] = synced
    item[kSecValueData] = data
    // Readable only while the device is unlocked: an app only ever needs it
    // while it is in front.
    item[kSecAttrAccessible] = synced
      ? kSecAttrAccessibleWhenUnlocked
      : kSecAttrAccessibleWhenUnlockedThisDeviceOnly
    let status = SecItemAdd(item as CFDictionary, nil)
    guard status == errSecSuccess else { throw KeychainError(status: status) }
  }

  public func remove(_ account: String) throws {
    let status = SecItemDelete(baseQuery(account) as CFDictionary)
    guard status == errSecSuccess || status == errSecItemNotFound else {
      throw KeychainError(status: status)
    }
  }

  // MARK: - Private methods

  /// Matches the item whether or not it is synced.
  private func baseQuery(_ account: String) -> [CFString: Any] {
    var query: [CFString: Any] = [
      kSecClass: kSecClassGenericPassword,
      kSecAttrService: service,
      kSecAttrAccount: account,
      kSecAttrSynchronizable: kSecAttrSynchronizableAny,
      kSecUseDataProtectionKeychain: true,
    ]
    if let accessGroup {
      query[kSecAttrAccessGroup] = accessGroup
    }
    return query
  }

}

/// A secret store that forgets everything when it is released, for previews
/// and tests.
public final class InMemorySecretStore: SecretStore, @unchecked Sendable {

  // MARK: - Private properties

  private let lock = NSLock()
  private var items: [String: (data: Data, synced: Bool)] = [:]
  private var readError: KeychainError?

  // MARK: - Initializers

  public init() {}

  // MARK: - Public methods

  public func read(_ account: String) throws -> Data? {
    try lock.withLock {
      if let readError { throw readError }
      return items[account]?.data
    }
  }

  /// Makes every read fail with `error`, as the Keychain does while the
  /// device is locked, until set back to nil. For tests.
  public func setReadError(_ error: KeychainError?) {
    lock.withLock { readError = error }
  }

  public func write(_ data: Data, to account: String, synced: Bool) throws {
    lock.withLock { items[account] = (data, synced) }
  }

  /// Whether what is saved under `account` was saved as synced, or nil if
  /// there is nothing there. For tests.
  public func isSynced(_ account: String) -> Bool? {
    lock.withLock { items[account]?.synced }
  }

  public func remove(_ account: String) throws {
    lock.withLock { items[account] = nil }
  }

}
