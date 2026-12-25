import Foundation

/// Where a copy of the root key lives.
public enum KeySlot: CaseIterable, Sendable {

  /// The device-only copy, present on every set-up device.
  case local

  /// The copy shared through iCloud Keychain, present only while sync is on.
  case synced

  /// The key replaced by the last rotation, kept for a while to re-seal
  /// data that still carries it.
  case previous

}

/// A key as read from a store, with when it was written.
public struct StoredKey: Equatable, Sendable {

  // MARK: - Public properties

  public let data: Data
  public let savedAt: Date

  /// Whether the key may go into an encrypted backup of the device, and
  /// from there to a new device. Only ever true for the local copy.
  public let isInBackups: Bool

  // MARK: - Initializers

  public init(data: Data, savedAt: Date, isInBackups: Bool = false) {
    self.data = data
    self.savedAt = savedAt
    self.isInBackups = isInBackups
  }

}

/// Persists the raw bytes of the root key.
public protocol KeyStore: Sendable {

  func key(in slot: KeySlot) throws -> StoredKey?

  /// - Parameter inBackups: Whether the local copy may go into an
  ///   encrypted backup of the device. Ignored for the other slots: the
  ///   synced copy is in iCloud Keychain already, and the previous key
  ///   never leaves the device.
  func setKey(_ data: Data, in slot: KeySlot, savedAt: Date, inBackups: Bool) throws

  func deleteKey(in slot: KeySlot) throws

}

extension KeyStore {

  // MARK: - Public methods

  public func setKey(_ data: Data, in slot: KeySlot, savedAt: Date = .now) throws {
    try setKey(data, in: slot, savedAt: savedAt, inBackups: false)
  }

}

/// A key store that forgets everything when it is released, for previews
/// and tests.
public final class InMemoryKeyStore: KeyStore, @unchecked Sendable {

  // MARK: - Private properties

  private let lock = NSLock()
  private var keys: [KeySlot: StoredKey] = [:]
  private var readError: KeychainError?
  private var deleteErrors: [KeySlot: KeychainError] = [:]

  // MARK: - Initializers

  public init() {}

  // MARK: - Public methods

  public func key(in slot: KeySlot) throws -> StoredKey? {
    try lock.withLock {
      if let readError { throw readError }
      return keys[slot]
    }
  }

  /// Makes every read fail with `error`, as the Keychain does while the
  /// device is locked, until set back to nil. For tests.
  public func setReadError(_ error: KeychainError?) {
    lock.withLock { readError = error }
  }

  /// Makes every deletion from `slot` fail with `error`, until set back to
  /// nil. For tests.
  public func setDeleteError(_ error: KeychainError?, in slot: KeySlot) {
    lock.withLock { deleteErrors[slot] = error }
  }

  public func setKey(_ data: Data, in slot: KeySlot, savedAt: Date, inBackups: Bool) throws {
    let stored = StoredKey(data: data, savedAt: savedAt, isInBackups: slot == .local && inBackups)
    lock.withLock { keys[slot] = stored }
  }

  public func deleteKey(in slot: KeySlot) throws {
    try lock.withLock {
      if let error = deleteErrors[slot] { throw error }
      keys[slot] = nil
    }
  }

}
