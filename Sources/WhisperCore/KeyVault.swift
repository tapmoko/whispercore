import Foundation
import Observation
import OSLog

/// Holds the user's root key, and the key it replaced, and keeps them in
/// step with the key store.
///
/// After a key change, the replaced key stays as `previousKey` so data
/// still sealed with it can be opened and sealed again. It's deleted
/// `previousKeyRetention` after it was replaced, or as soon as the app says
/// it has re-sealed everything.
///
/// While a passcode guards the key (see `VaultLock`), the vault keeps it
/// only in memory: nothing is read from or written to the device or iCloud
/// Keychain copies, and locking forgets it. The previous key is then kept
/// sealed under the current key, so it can't be read without the passcode
/// either.
@MainActor
@Observable
public final class KeyVault {

  /// What `reconcile` did.
  public enum Reconciliation: Equatable, Sendable {

    case unchanged
    /// This device's key gave way to the copy in iCloud Keychain, and is
    /// now the previous key.
    case adoptedSyncedKey
    /// The copy in iCloud Keychain was another device's losing key, and
    /// was replaced with this device's.
    case repairedSyncedKey

  }

  public enum Error: Swift.Error, Equatable, Sendable {

    /// The key is kept only in memory, behind a passcode, so it can't be
    /// put in iCloud Keychain or in a device backup.
    case keptInMemoryOnly
    /// iCloud Keychain has a copy of the key, which would come straight
    /// back to this device.
    case syncEnabled

  }

  // MARK: - Public static properties

  /// How long a replaced key is kept by default: 14 days.
  public static let defaultPreviousKeyRetention: TimeInterval = 14 * 24 * 60 * 60

  // MARK: - Public properties

  /// The current key: seals new blobs and opens current ones.
  public private(set) var key: RootKey?

  /// The key replaced by the last key change, if it's still kept.
  public private(set) var previousKey: RootKey?

  /// When `previousKey` was replaced.
  public private(set) var previousKeyRetiredAt: Date?

  /// Whether a copy of the key is in iCloud Keychain.
  public private(set) var isSyncEnabled = false

  /// Whether the key is kept only in memory, because a passcode guards it.
  public private(set) var isKeyInMemoryOnly = false

  /// Whether this device's copy of the key may go into an encrypted backup
  /// of the device, and from there to a new device. Off unless the user
  /// turns it on, and always off while the key is kept only in memory.
  public private(set) var isBackupEnabled = false

  /// Whether the last `load` couldn't read the key store, such as while
  /// the device is locked. `key` is then whatever it was before, nil at
  /// launch: that doesn't mean the device has no key, so an app shouldn't
  /// offer to create or recover one until a later `load` succeeds.
  public private(set) var loadFailed = false

  public var hasKey: Bool { key != nil }

  /// The keys data can be opened with, current first.
  public var openingKeys: [RootKey] {
    [key, previousKey].compactMap(\.self)
  }

  // MARK: - Private static properties

  /// What the previous key is sealed for while the key is kept only in
  /// memory. Part of what is stored: it never changes.
  private static let previousKeyPurpose: KeyPurpose = "keyvault.previous-key"

  // MARK: - Private properties

  @ObservationIgnored private let store: any KeyStore
  @ObservationIgnored private let previousKeyRetention: TimeInterval
  @ObservationIgnored private let adoptsSyncedKey: Bool
  @ObservationIgnored private let logger: Logger

  // MARK: - Initializers

  /// - Parameters:
  ///   - store: Where the key is kept, normally a `KeychainKeyStore`.
  ///   - previousKeyRetention: How long a replaced key is kept.
  ///   - adoptsSyncedKey: Whether `load` takes the iCloud Keychain copy as
  ///     this device's key when the device has none. An app that checks
  ///     the copy first, against its key records or its lock, passes false
  ///     and calls `setKey` with `syncedKey()` itself.
  ///   - logSubsystem: The app's bundle identifier, for its logs. Keys are
  ///     never logged.
  public init(
    store: any KeyStore,
    previousKeyRetention: TimeInterval = KeyVault.defaultPreviousKeyRetention,
    adoptsSyncedKey: Bool = true,
    logSubsystem: String = "WhisperCore"
  ) {
    self.store = store
    self.previousKeyRetention = previousKeyRetention
    self.adoptsSyncedKey = adoptsSyncedKey
    logger = Logger(subsystem: logSubsystem, category: "KeyVault")
    load()
  }

  // MARK: - Public methods

  /// Reads the device copy of the key, falling back to the iCloud Keychain
  /// copy, which is then saved as the device copy. Also reads the previous
  /// key and whether sync is on. Call at launch and when the app returns to
  /// the foreground.
  public func load() {
    if isKeyInMemoryOnly {
      loadInMemoryOnly()
      return
    }
    do {
      if let stored = try store.key(in: .local) {
        guard let key = RootKey(data: stored.data) else {
          logger.error("The stored key has the wrong length")
          return
        }
        if self.key != key { self.key = key }
        if isBackupEnabled != stored.isInBackups { isBackupEnabled = stored.isInBackups }
      } else if adoptsSyncedKey, let key = try store.key(in: .synced).flatMap({ RootKey(data: $0.data) }) {
        try store.setKey(key.rawData, in: .local, savedAt: .now, inBackups: isBackupEnabled)
        if self.key != key { self.key = key }
      } else {
        if key != nil { key = nil }
        if isBackupEnabled { isBackupEnabled = false }
      }

      try loadPreviousKey()

      let syncEnabled = try store.key(in: .synced) != nil
      if isSyncEnabled != syncEnabled { isSyncEnabled = syncEnabled }
      if loadFailed { loadFailed = false }
    } catch {
      logger.error("Failed to read the key: \(String(describing: error), privacy: .public)")
      if !loadFailed { loadFailed = true }
    }
  }

  /// The copy in iCloud Keychain, if there is a valid one. Always nil
  /// while the key is kept only in memory.
  public func syncedKey() -> RootKey? {
    guard !isKeyInMemoryOnly else { return nil }
    do {
      return try store.key(in: .synced).flatMap { RootKey(data: $0.data) }
    } catch {
      logger.error("Failed to read the synced key: \(String(describing: error), privacy: .public)")
      return nil
    }
  }

  /// Saves the key as this device's copy, and as the iCloud Keychain copy
  /// while sync is on, and starts using it. While the key is kept only in
  /// memory, it is only used.
  public func setKey(_ key: RootKey) throws {
    guard !isKeyInMemoryOnly else {
      self.key = key
      return
    }
    try store.setKey(key.rawData, in: .local, savedAt: .now, inBackups: isBackupEnabled)
    if isSyncEnabled {
      try store.setKey(key.rawData, in: .synced)
    }
    self.key = key
  }

  /// Replaces the current key with `newKey`, keeping the current one as
  /// the previous key, retired at `now`.
  ///
  /// Only one previous key is kept. If one is still there, it is replaced:
  /// an app seals what still carries it again first, or keeps hold of it
  /// to do so afterwards.
  public func rotate(to newKey: RootKey, now: Date = .now) throws {
    guard let oldKey = key, oldKey != newKey else {
      try setKey(newKey)
      return
    }
    try savePreviousKey(oldKey, retiredAt: now, under: newKey)
    try setKey(newKey)
    previousKey = oldKey
    previousKeyRetiredAt = now
  }

  /// Settles which key this device and iCloud Keychain hold, once the
  /// key records say which one is current. Call it after `load`, with the
  /// fingerprint `KeyRecord.current` names.
  ///
  /// Two devices that each created a key before syncing end up with one
  /// key record winning, and iCloud Keychain holding whichever key was
  /// saved there last. The device that lost switches to the winning key if
  /// the Keychain has it, keeping its own as the previous key so what it
  /// sealed can be opened and sealed again. The device that won puts its
  /// key back in the Keychain if the other one overwrote it, for the
  /// losing device to find. With sync off there is nothing to do here: the
  /// losing device asks for the winning key instead.
  @discardableResult
  public func reconcile(withCurrent fingerprint: KeyFingerprint, now: Date = .now) throws -> Reconciliation {
    guard let key, let synced = syncedKey(), synced != key else { return .unchanged }
    if synced.fingerprint == fingerprint {
      try rotate(to: synced, now: now)
      return .adoptedSyncedKey
    }
    if key.fingerprint == fingerprint {
      try store.setKey(key.rawData, in: .synced)
      return .repairedSyncedKey
    }
    return .unchanged
  }

  public func deletePreviousKey() throws {
    try store.deleteKey(in: .previous)
    previousKey = nil
    previousKeyRetiredAt = nil
  }

  /// Deletes the previous key once it's been kept for the retention period.
  /// - Returns: Whether it was deleted.
  @discardableResult
  public func deletePreviousKeyIfExpired(now: Date = .now) throws -> Bool {
    guard previousKey != nil, let retiredAt = previousKeyRetiredAt,
          now.timeIntervalSince(retiredAt) >= previousKeyRetention else { return false }
    try deletePreviousKey()
    return true
  }

  /// Adds the key to iCloud Keychain, or removes it from there.
  public func setSyncEnabled(_ enabled: Bool) throws {
    if enabled {
      guard !isKeyInMemoryOnly else { throw Error.keptInMemoryOnly }
      guard let key else { return }
      try store.setKey(key.rawData, in: .synced)
    } else {
      try store.deleteKey(in: .synced)
    }
    isSyncEnabled = enabled
  }

  /// Lets this device's copy of the key go into encrypted backups of the
  /// device, or keeps it on this device only, rewriting the stored copy.
  /// Without a key there is nothing to rewrite, and nothing changes.
  public func setBackupEnabled(_ enabled: Bool) throws {
    guard !isKeyInMemoryOnly else { throw Error.keptInMemoryOnly }
    guard let key else { return }
    try store.setKey(key.rawData, in: .local, savedAt: .now, inBackups: enabled)
    isBackupEnabled = enabled
  }

  /// Removes the key and the previous key from this device, leaving the
  /// iCloud Keychain copy.
  public func deleteKey() throws {
    try store.deleteKey(in: .local)
    try deletePreviousKey()
    key = nil
    isBackupEnabled = false
  }

  /// Removes the key and the previous key from this device, for a user
  /// who keeps the recovery phrase and doesn't want the key here. Refused
  /// while iCloud Keychain has a copy, which `load` would bring straight
  /// back. Never touches the iCloud Keychain copy.
  public func deleteLocalKey() throws {
    guard !isSyncEnabled else { throw Error.syncEnabled }
    try deleteKey()
  }

  /// Keeps the key only in memory from now on, for a passcode to guard it:
  /// deletes this device's copy and the iCloud Keychain copy. The previous
  /// key stays on the device until it expires.
  ///
  /// If a copy can't be deleted this throws, but the vault has stopped
  /// using it all the same: locking forgets the key, and no copy left
  /// behind brings it back. Call `deleteStoredCopies` to try again.
  public func keepKeyInMemoryOnly() throws {
    isKeyInMemoryOnly = true
    if isSyncEnabled { isSyncEnabled = false }
    if isBackupEnabled { isBackupEnabled = false }
    let deletion = Result { try deleteStoredCopies() }
    // The previous key goes behind the passcode too.
    if let key, let previousKey, let previousKeyRetiredAt {
      try savePreviousKey(previousKey, retiredAt: previousKeyRetiredAt, under: key)
    }
    try deletion.get()
  }

  /// Deletes any copy of the key in this device's Keychain or in iCloud
  /// Keychain while the key is kept only in memory: one that couldn't be
  /// deleted before, or one iCloud Keychain brought from a device that
  /// syncs its key. Deleting that one turns the sync off for every device.
  /// Does nothing unless the key is kept only in memory.
  public func deleteStoredCopies() throws {
    guard isKeyInMemoryOnly else { return }
    let deletions = [KeySlot.local, .synced].map { slot in Result { try store.deleteKey(in: slot) } }
    for deletion in deletions { try deletion.get() }
  }

  /// Saves the key held in memory as this device's copy again, once no
  /// passcode guards it, kept out of device backups until the user lets it
  /// in again. With no key in memory, the vault goes back to reading the
  /// device copy, and finds none.
  public func keepKeyInKeychain() throws {
    if let key {
      try store.setKey(key.rawData, in: .local)
    }
    isKeyInMemoryOnly = false
    if let previousKey, let previousKeyRetiredAt {
      try savePreviousKey(previousKey, retiredAt: previousKeyRetiredAt, under: nil)
    }
    load()
  }

  /// Starts using a key that a passcode or Face ID unlocked, without
  /// saving it anywhere.
  public func useKeyInMemory(_ key: RootKey) {
    if self.key != key { self.key = key }
    loadInMemoryOnly()
  }

  /// Forgets the key held in memory, and the previous key with it, when
  /// the vault locks. Does nothing unless the key is kept only in memory.
  public func forgetKeyInMemory() {
    guard isKeyInMemoryOnly else { return }
    key = nil
    previousKey = nil
    previousKeyRetiredAt = nil
  }

  // MARK: - Private methods

  /// Reads only the previous key, and only while a key is in memory: a
  /// locked vault opens nothing.
  private func loadInMemoryOnly() {
    if isSyncEnabled { isSyncEnabled = false }
    if isBackupEnabled { isBackupEnabled = false }
    guard key != nil else {
      if previousKey != nil { previousKey = nil }
      if previousKeyRetiredAt != nil { previousKeyRetiredAt = nil }
      return
    }
    do {
      try loadPreviousKey()
    } catch {
      logger.error("Failed to read the previous key: \(String(describing: error), privacy: .public)")
    }
  }

  /// Reads the previous key: as it is, or sealed under the current key
  /// while the key is kept only in memory. One that can't be opened, such
  /// as after a different key came into use, is dropped once it's expired.
  private func loadPreviousKey() throws {
    let stored = try store.key(in: .previous)
    var previousKey: RootKey?
    if let stored {
      if let raw = RootKey(data: stored.data) {
        previousKey = raw
        if isKeyInMemoryOnly, let key {
          try savePreviousKey(raw, retiredAt: stored.savedAt, under: key)
        }
      } else if let key,
                let opened = try? SealedBlob.open(stored.data, with: key.sealingKey(for: Self.previousKeyPurpose), context: Data()) {
        previousKey = RootKey(data: opened)
      } else if key != nil, Date.now.timeIntervalSince(stored.savedAt) >= previousKeyRetention {
        try store.deleteKey(in: .previous)
      }
    }
    let retiredAt = previousKey == nil ? nil : stored?.savedAt
    if self.previousKey != previousKey { self.previousKey = previousKey }
    if previousKeyRetiredAt != retiredAt { previousKeyRetiredAt = retiredAt }
  }

  /// Saves the previous key: sealed under `key` while the key is kept
  /// only in memory, so it takes the passcode to read, otherwise as it is.
  private func savePreviousKey(_ previousKey: RootKey, retiredAt: Date, under key: RootKey?) throws {
    if isKeyInMemoryOnly, let key {
      let sealed = try SealedBlob.seal(
        previousKey.rawData,
        with: key.sealingKey(for: Self.previousKeyPurpose),
        context: Data(),
        padding: .none
      )
      try store.setKey(sealed, in: .previous, savedAt: retiredAt)
    } else {
      try store.setKey(previousKey.rawData, in: .previous, savedAt: retiredAt)
    }
  }

}
