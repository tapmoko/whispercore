import Foundation
import Testing
@testable import WhisperCore

@MainActor
@Suite("KeyVault")
struct KeyVaultTests {

  // MARK: - Private properties

  private let store = InMemoryKeyStore()
  private let key = Fixture.rootKey
  private let newKey = Fixture.otherRootKey

  // MARK: - Public methods

  @Test func startsEmpty() {
    let vault = KeyVault(store: store)
    #expect(vault.key == nil)
    #expect(!vault.hasKey)
    #expect(vault.openingKeys.isEmpty)
    #expect(!vault.isSyncEnabled)
  }

  @Test func savesAndReloadsTheKey() throws {
    let vault = KeyVault(store: store)
    try vault.setKey(key)
    #expect(vault.key == key)
    #expect(try store.key(in: .local)?.data == key.rawData)
    #expect(try store.key(in: .synced) == nil)
    #expect(KeyVault(store: store).key == key)
  }

  @Test func syncIsOptIn() throws {
    let vault = KeyVault(store: store)
    try vault.setKey(key)
    try vault.setSyncEnabled(true)
    #expect(vault.isSyncEnabled)
    #expect(try store.key(in: .synced)?.data == key.rawData)

    try vault.setKey(newKey)
    #expect(try store.key(in: .synced)?.data == newKey.rawData)

    try vault.setSyncEnabled(false)
    #expect(!vault.isSyncEnabled)
    #expect(try store.key(in: .synced) == nil)
    #expect(vault.key == newKey)
  }

  @Test func turningSyncOnWithoutAKeyDoesNothing() throws {
    let vault = KeyVault(store: store)
    try vault.setSyncEnabled(true)
    #expect(!vault.isSyncEnabled)
  }

  @Test func picksUpTheSyncedKeyOnANewDevice() throws {
    try store.setKey(key.rawData, in: .synced)
    let vault = KeyVault(store: store)
    #expect(vault.key == key)
    #expect(vault.isSyncEnabled)
    #expect(try store.key(in: .local)?.data == key.rawData)
  }

  @Test func ignoresAStoredKeyOfTheWrongLength() throws {
    try store.setKey(Data(count: 5), in: .local)
    #expect(KeyVault(store: store).key == nil)
  }

  @Test func rotationKeepsThePreviousKey() throws {
    let vault = KeyVault(store: store)
    try vault.setKey(key)
    let retiredAt = Date(timeIntervalSince1970: 1_800_000_000)
    try vault.rotate(to: newKey, now: retiredAt)

    #expect(vault.key == newKey)
    #expect(vault.previousKey == key)
    #expect(vault.previousKeyRetiredAt == retiredAt)
    #expect(vault.openingKeys == [newKey, key])

    let reloaded = KeyVault(store: store)
    #expect(reloaded.key == newKey)
    #expect(reloaded.previousKey == key)
    #expect(reloaded.previousKeyRetiredAt == retiredAt)
  }

  @Test func rotatingToTheSameKeyKeepsNoPreviousKey() throws {
    let vault = KeyVault(store: store)
    try vault.setKey(key)
    try vault.rotate(to: key)
    #expect(vault.previousKey == nil)
  }

  @Test func deletesThePreviousKeyOnlyOnceExpired() throws {
    let vault = KeyVault(store: store, previousKeyRetention: 100)
    try vault.setKey(key)
    let retiredAt = Date(timeIntervalSince1970: 1_800_000_000)
    try vault.rotate(to: newKey, now: retiredAt)

    #expect(try !vault.deletePreviousKeyIfExpired(now: retiredAt.addingTimeInterval(99)))
    #expect(vault.previousKey == key)
    #expect(try vault.deletePreviousKeyIfExpired(now: retiredAt.addingTimeInterval(100)))
    #expect(vault.previousKey == nil)
    #expect(vault.previousKeyRetiredAt == nil)
    #expect(try store.key(in: .previous) == nil)
  }

  @Test func keepsThePreviousKeyFor14DaysByDefault() {
    #expect(KeyVault.defaultPreviousKeyRetention == 14 * 24 * 60 * 60)
  }

  @Test func deletingTheKeyLeavesTheSyncedCopy() throws {
    let vault = KeyVault(store: store)
    try vault.setKey(key)
    try vault.setSyncEnabled(true)
    try vault.rotate(to: newKey)
    try vault.deleteKey()

    #expect(vault.key == nil)
    #expect(vault.previousKey == nil)
    #expect(try store.key(in: .local) == nil)
    #expect(try store.key(in: .previous) == nil)
    #expect(try store.key(in: .synced)?.data == newKey.rawData)
  }

  @Test func deletingTheLocalKeyIsRefusedWhileSyncIsOn() throws {
    let vault = KeyVault(store: store)
    try vault.setKey(key)
    try vault.setSyncEnabled(true)

    #expect(throws: KeyVault.Error.syncEnabled) { try vault.deleteLocalKey() }
    #expect(vault.key == key)
    #expect(try store.key(in: .local)?.data == key.rawData)
    #expect(try store.key(in: .synced)?.data == key.rawData)
  }

  @Test func deletingTheLocalKeyLeavesNothingToLoad() throws {
    let vault = KeyVault(store: store)
    try vault.setKey(key)
    try vault.setBackupEnabled(true)
    try vault.rotate(to: newKey)

    try vault.deleteLocalKey()

    #expect(vault.key == nil)
    #expect(vault.previousKey == nil)
    #expect(!vault.isBackupEnabled)
    #expect(try store.key(in: .local) == nil)
    #expect(try store.key(in: .previous) == nil)
    vault.load()
    #expect(vault.key == nil)
  }

  @Test func backupIsOptInAndSurvivesARelaunch() throws {
    let vault = KeyVault(store: store)
    try vault.setKey(key)
    #expect(!vault.isBackupEnabled)
    #expect(try store.key(in: .local)?.isInBackups == false)

    try vault.setBackupEnabled(true)
    #expect(vault.isBackupEnabled)
    #expect(try store.key(in: .local)?.isInBackups == true)
    #expect(KeyVault(store: store).isBackupEnabled)

    // A new key keeps the choice, and the previous key stays on the device.
    try vault.rotate(to: newKey)
    #expect(try store.key(in: .local)?.data == newKey.rawData)
    #expect(try store.key(in: .local)?.isInBackups == true)
    #expect(try store.key(in: .previous)?.isInBackups == false)

    try vault.setBackupEnabled(false)
    #expect(!vault.isBackupEnabled)
    #expect(try store.key(in: .local)?.isInBackups == false)
    #expect(!KeyVault(store: store).isBackupEnabled)
  }

  @Test func turningBackupOnWithoutAKeyDoesNothing() throws {
    let vault = KeyVault(store: store)
    try vault.setBackupEnabled(true)
    #expect(!vault.isBackupEnabled)
    #expect(try store.key(in: .local) == nil)
  }

  @Test func loadNoticesAKeyRemovedElsewhere() throws {
    let vault = KeyVault(store: store)
    try vault.setKey(key)
    try store.deleteKey(in: .local)
    vault.load()
    #expect(vault.key == nil)
  }

  @Test func theLosingDeviceAdoptsTheWinningKeyFromICloudKeychain() throws {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let vault = KeyVault(store: store)
    try vault.setKey(key)
    try vault.setSyncEnabled(true)
    // Another device created its own key, and iCloud Keychain brought it.
    try store.setKey(newKey.rawData, in: .synced)
    vault.load()
    #expect(vault.key == key)

    #expect(try vault.reconcile(withCurrent: newKey.fingerprint, now: now) == .adoptedSyncedKey)
    #expect(vault.key == newKey)
    #expect(vault.previousKey == key)
    #expect(vault.previousKeyRetiredAt == now)
    #expect(vault.openingKeys == [newKey, key])
    #expect(try store.key(in: .local)?.data == newKey.rawData)
    #expect(try store.key(in: .synced)?.data == newKey.rawData)
    #expect(try vault.reconcile(withCurrent: newKey.fingerprint) == .unchanged)
  }

  @Test func theWinningDevicePutsItsKeyBackInICloudKeychain() throws {
    let vault = KeyVault(store: store)
    try vault.setKey(key)
    try vault.setSyncEnabled(true)
    // The losing device saved its key there last.
    try store.setKey(newKey.rawData, in: .synced)
    vault.load()

    #expect(try vault.reconcile(withCurrent: key.fingerprint) == .repairedSyncedKey)
    #expect(vault.key == key)
    #expect(vault.previousKey == nil)
    #expect(try store.key(in: .synced)?.data == key.rawData)
    #expect(try vault.reconcile(withCurrent: key.fingerprint) == .unchanged)
  }

  @Test func reconcilingLeavesAloneWhatItCannotSettle() throws {
    let vault = KeyVault(store: store)
    // No key at all.
    #expect(try vault.reconcile(withCurrent: key.fingerprint) == .unchanged)
    // Sync off: the winning key has to be entered.
    try vault.setKey(key)
    #expect(try vault.reconcile(withCurrent: newKey.fingerprint) == .unchanged)
    #expect(vault.key == key)
    // Neither this device's key nor the synced one is current.
    try vault.setSyncEnabled(true)
    try store.setKey(newKey.rawData, in: .synced)
    let third = try #require(RootKey(data: Data(repeating: 0xcd, count: 32)))
    #expect(try vault.reconcile(withCurrent: third.fingerprint) == .unchanged)
    #expect(vault.key == key)
    #expect(try store.key(in: .synced)?.data == newKey.rawData)
  }

}

@MainActor
@Suite("KeyVault in memory")
struct KeyVaultInMemoryTests {

  // MARK: - Private properties

  private let store = InMemoryKeyStore()
  private let key = Fixture.rootKey
  private let newKey = Fixture.otherRootKey

  // MARK: - Public methods

  @Test func takesTheKeyOutOfTheKeychain() throws {
    let vault = KeyVault(store: store)
    try vault.setKey(key)
    try vault.setSyncEnabled(true)

    try vault.keepKeyInMemoryOnly()

    #expect(vault.isKeyInMemoryOnly)
    #expect(vault.key == key)
    #expect(!vault.isSyncEnabled)
    #expect(try store.key(in: .local) == nil)
    #expect(try store.key(in: .synced) == nil)
  }

  @Test func neverWritesTheKeyWhileInMemory() throws {
    let vault = KeyVault(store: store)
    try vault.keepKeyInMemoryOnly()

    try vault.setKey(key)
    vault.load()

    #expect(vault.key == key)
    #expect(try store.key(in: .local) == nil)
    #expect(throws: KeyVault.Error.keptInMemoryOnly) { try vault.setSyncEnabled(true) }
  }

  @Test func ignoresAKeyAnotherDeviceSyncedWhileInMemory() throws {
    let vault = KeyVault(store: store)
    try vault.keepKeyInMemoryOnly()
    try store.setKey(key.rawData, in: .synced)

    vault.load()

    #expect(vault.key == nil)
    #expect(vault.syncedKey() == nil)
    #expect(try store.key(in: .local) == nil)
  }

  @Test func forgetsTheKeyAndThePreviousKeyWhenLocked() throws {
    let vault = KeyVault(store: store)
    try vault.setKey(key)
    try vault.keepKeyInMemoryOnly()
    try vault.rotate(to: newKey)
    #expect(vault.openingKeys == [newKey, key])

    vault.forgetKeyInMemory()
    #expect(vault.key == nil)
    #expect(vault.openingKeys.isEmpty)
    vault.load()
    #expect(vault.openingKeys.isEmpty)

    vault.useKeyInMemory(newKey)
    #expect(vault.openingKeys == [newKey, key])
  }

  @Test func forgettingDoesNothingWithTheKeyInTheKeychain() throws {
    let vault = KeyVault(store: store)
    try vault.setKey(key)
    vault.forgetKeyInMemory()
    #expect(vault.key == key)
  }

  @Test func backupStopsWhileTheKeyIsInMemory() throws {
    let vault = KeyVault(store: store)
    try vault.setKey(key)
    try vault.setBackupEnabled(true)

    try vault.keepKeyInMemoryOnly()
    #expect(!vault.isBackupEnabled)
    #expect(throws: KeyVault.Error.keptInMemoryOnly) { try vault.setBackupEnabled(true) }

    // Back in the Keychain, the key stays on this device until the user
    // lets it into backups again.
    try vault.keepKeyInKeychain()
    #expect(!vault.isBackupEnabled)
    #expect(try store.key(in: .local)?.isInBackups == false)
  }

  @Test func putsTheKeyBackInTheKeychain() throws {
    let vault = KeyVault(store: store)
    try vault.setKey(key)
    try vault.keepKeyInMemoryOnly()

    try vault.keepKeyInKeychain()

    #expect(!vault.isKeyInMemoryOnly)
    #expect(vault.key == key)
    #expect(try store.key(in: .local)?.data == key.rawData)
  }

  @Test func aKeychainThatCantBeReadIsntAnEmptyOne() throws {
    try store.setKey(key.rawData, in: .local)
    store.setReadError(KeychainError(status: -25308))
    let vault = KeyVault(store: store)
    #expect(vault.key == nil)
    #expect(vault.loadFailed)

    store.setReadError(nil)
    vault.load()
    #expect(vault.key == key)
    #expect(!vault.loadFailed)
  }

  @Test func leavesTheSyncedKeyAloneWhenAsked() throws {
    try store.setKey(key.rawData, in: .synced)
    let vault = KeyVault(store: store, adoptsSyncedKey: false)

    #expect(vault.key == nil)
    #expect(try store.key(in: .local) == nil)
    #expect(vault.syncedKey() == key)
    #expect(vault.isSyncEnabled)
  }

  @Test func thePreviousKeyGoesBehindThePasscodeToo() throws {
    let vault = KeyVault(store: store)
    try vault.setKey(key)
    try vault.rotate(to: newKey)
    #expect(try store.key(in: .previous)?.data == key.rawData)

    try vault.keepKeyInMemoryOnly()
    let stored = try #require(try store.key(in: .previous))
    #expect(stored.data != key.rawData)
    #expect(RootKey(data: stored.data) == nil)
    #expect(vault.previousKey == key)

    // Locked, nothing opens it. Unlocked, the current key does.
    vault.forgetKeyInMemory()
    #expect(vault.previousKey == nil)
    vault.useKeyInMemory(newKey)
    #expect(vault.previousKey == key)
    #expect(vault.previousKeyRetiredAt == stored.savedAt)

    try vault.keepKeyInKeychain()
    #expect(try store.key(in: .previous)?.data == key.rawData)
    #expect(vault.previousKey == key)
  }

  @Test func aKeyChangedBehindThePasscodeSealsThePreviousKey() throws {
    let vault = KeyVault(store: store)
    try vault.setKey(key)
    try vault.keepKeyInMemoryOnly()

    try vault.rotate(to: newKey)

    let stored = try #require(try store.key(in: .previous))
    #expect(RootKey(data: stored.data) == nil)
    #expect(vault.previousKey == key)
    #expect(try store.key(in: .local) == nil)
  }

}
