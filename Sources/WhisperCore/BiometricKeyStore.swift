import Foundation
import LocalAuthentication
import Security

/// Where an app keeps a copy of a key that only Face ID, Touch ID or
/// Optic ID can read, as a shortcut past typing a passcode.
///
/// The copy never leaves the device, and stops opening when the enrolled
/// faces or fingers change: someone who adds their own can't read it.
public protocol BiometricKeyStore: Sendable {

  /// Whether a copy is saved under `account` that biometrics can still
  /// read. Never asks the user.
  func contains(_ account: String) -> Bool

  /// Saves `data` under `account`, replacing what was there.
  func save(_ data: Data, to account: String) throws

  /// Asks for biometrics, then reads the copy.
  ///
  /// - Returns: The data, or nil if there is none, or the enrolled
  ///   biometrics changed since it was saved.
  /// - Throws: `BiometricKeyStoreError` if the user cancels or isn't
  ///   recognised.
  func read(_ account: String, reason: String) async throws -> Data?

  func remove(_ account: String) throws

}

public enum BiometricKeyStoreError: Error, Equatable, Sendable {

  /// The user cancelled, or chose to type the passcode instead.
  case canceled
  /// The user wasn't recognised, or biometrics are locked.
  case failed

}

/// The system Keychain, with each item readable only after biometrics.
///
/// Items are device-only, need the device to have a passcode, and are
/// tied to the biometrics enrolled when they were saved
/// (`biometryCurrentSet`).
public struct KeychainBiometricKeyStore: BiometricKeyStore {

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

  public func contains(_ account: String) -> Bool {
    let context = LAContext()
    context.interactionNotAllowed = true
    var query = baseQuery(account)
    query[kSecReturnData] = true
    query[kSecUseAuthenticationContext] = context
    let status = SecItemCopyMatching(query as CFDictionary, nil)
    // An item that needs biometrics answers that it can't ask for them.
    return status == errSecSuccess || status == errSecInteractionNotAllowed
  }

  public func save(_ data: Data, to account: String) throws {
    // Removed first, not updated in place: changing an item biometrics
    // guard would ask for Face ID. If the add then fails, Face ID unlock
    // is off and the passcode still opens the vault.
    try remove(account)
    var error: Unmanaged<CFError>?
    guard let access = SecAccessControlCreateWithFlags(
      nil,
      kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly,
      .biometryCurrentSet,
      &error
    ) else {
      throw KeychainError(status: errSecParam)
    }
    var item = baseQuery(account)
    item[kSecAttrAccessControl] = access
    item[kSecValueData] = data
    let status = SecItemAdd(item as CFDictionary, nil)
    guard status == errSecSuccess else { throw KeychainError(status: status) }
  }

  public func read(_ account: String, reason: String) async throws -> Data? {
    let query = baseQuery(account)
    // The Keychain waits for the user, so this runs off the caller's thread.
    return try await Task.detached {
      let context = LAContext()
      context.localizedReason = reason
      var readQuery = query
      readQuery[kSecReturnData] = true
      readQuery[kSecUseAuthenticationContext] = context
      var result: CFTypeRef?
      let status = SecItemCopyMatching(readQuery as CFDictionary, &result)
      switch status {
      case errSecSuccess: return result as? Data
      case errSecItemNotFound: return nil
      case errSecUserCanceled: throw BiometricKeyStoreError.canceled
      case errSecAuthFailed: throw BiometricKeyStoreError.failed
      default: throw KeychainError(status: status)
      }
    }.value
  }

  public func remove(_ account: String) throws {
    let status = SecItemDelete(baseQuery(account) as CFDictionary)
    guard status == errSecSuccess || status == errSecItemNotFound else {
      throw KeychainError(status: status)
    }
  }

  // MARK: - Private methods

  private func baseQuery(_ account: String) -> [CFString: Any] {
    var query: [CFString: Any] = [
      kSecClass: kSecClassGenericPassword,
      kSecAttrService: service,
      kSecAttrAccount: account,
      kSecUseDataProtectionKeychain: true,
    ]
    if let accessGroup {
      query[kSecAttrAccessGroup] = accessGroup
    }
    return query
  }

}

/// A biometric store that forgets everything when it is released, for
/// previews and tests. Biometrics always succeed unless told otherwise.
public final class InMemoryBiometricKeyStore: BiometricKeyStore, @unchecked Sendable {

  // MARK: - Public properties

  /// What the next `read` does: nil reads the copy, an error is thrown
  /// as if the user cancelled or wasn't recognised.
  public var nextReadError: BiometricKeyStoreError? {
    get { lock.withLock { _nextReadError } }
    set { lock.withLock { _nextReadError = newValue } }
  }

  // MARK: - Private properties

  private let lock = NSLock()
  private var items: [String: Data] = [:]
  private var _nextReadError: BiometricKeyStoreError?

  // MARK: - Initializers

  public init() {}

  // MARK: - Public methods

  public func contains(_ account: String) -> Bool {
    lock.withLock { items[account] != nil }
  }

  public func save(_ data: Data, to account: String) throws {
    lock.withLock { items[account] = data }
  }

  public func read(_ account: String, reason: String) async throws -> Data? {
    try lock.withLock {
      if let error = _nextReadError {
        _nextReadError = nil
        throw error
      }
      return items[account]
    }
  }

  public func remove(_ account: String) throws {
    lock.withLock { items[account] = nil }
  }

  /// Acts as if someone enrolled a new face or finger: every copy stops
  /// opening.
  public func changeEnrolledBiometrics() {
    lock.withLock { items.removeAll() }
  }

}
