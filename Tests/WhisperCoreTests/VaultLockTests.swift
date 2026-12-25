import Foundation
import Testing
#if os(macOS)
import AppKit
#endif
@testable import WhisperCore

/// The copies in `store`, with something happening while Face ID is asked for.
private struct AskingBiometricKeyStore: BiometricKeyStore {

  let store: InMemoryBiometricKeyStore
  let whileAsking: @MainActor @Sendable () -> Void

  func contains(_ account: String) -> Bool { store.contains(account) }
  func save(_ data: Data, to account: String) throws { try store.save(data, to: account) }
  func remove(_ account: String) throws { try store.remove(account) }

  func read(_ account: String, reason: String) async throws -> Data? {
    await whileAsking()
    return try await store.read(account, reason: reason)
  }

}

/// Software keys, with something happening on the main thread while a
/// passcode is being tried or a record made in the background.
private struct WorkingEnclaveKeys: EnclaveKeys {

  let keys = SoftwareEnclaveKeys()
  let whileWorking: @MainActor @Sendable () -> Void

  var isAvailable: Bool { keys.isAvailable }

  func makeKey() throws -> (key: any EnclaveKey, data: Data) {
    work()
    return try keys.makeKey()
  }

  func key(from data: Data) throws -> any EnclaveKey {
    work()
    return try keys.key(from: data)
  }

  func makeKEMKey() throws -> (key: any EnclaveKEMKey, data: Data) { try keys.makeKEMKey() }
  func kemKey(from data: Data) throws -> any EnclaveKEMKey { try keys.kemKey(from: data) }

  private func work() {
    guard !Thread.isMainThread else { return }
    DispatchQueue.main.sync { MainActor.assumeIsolated { whileWorking() } }
  }

}

@MainActor
@Suite("VaultLock")
struct VaultLockTests {

  /// One device's Keychain, key vault and lock. Devices may share one
  /// record store: a record opens only where its secret is.
  @MainActor
  final class Device {

    // MARK: - Public properties

    let keys = InMemoryKeyStore()
    let secrets = InMemorySecretStore()
    let biometrics = InMemoryBiometricKeyStore()
    let records: InMemoryPasscodeRecordStore
    /// Stand in for the app's, the workspace's and the distributed
    /// notification centers.
    let appEvents = NotificationCenter()
    let workspaceEvents = NotificationCenter()
    let distributedEvents = NotificationCenter()
    var vault: KeyVault
    var lock: VaultLock
    var recognizesOwner = true
    /// What happens while Face ID or the device's passcode is asked for.
    var whileAsking: (() -> Void)?
    /// What happens once while a passcode is tried or set.
    var whileWorking: (() -> Void)?
    var keyChanges = 0

    // MARK: - Initializers

    init(records: InMemoryPasscodeRecordStore, key: RootKey? = nil, lockDelay: Duration = .zero) {
      self.records = records
      if let key { try? keys.setKey(key.rawData, in: .local) }
      vault = KeyVault(store: keys)
      lock = VaultLock(
        vault: vault, vaultID: VaultLockTests.vaultID, secrets: secrets, records: records, biometrics: biometrics,
        enclaveKeys: SoftwareEnclaveKeys()
      )
      lock = makeLock(lockDelay: lockDelay)
    }

    // MARK: - Public methods

    /// The vault and lock a new launch would make, over the same Keychain.
    func relaunch() {
      vault = KeyVault(store: keys)
      lock = makeLock(lockDelay: lock.lockDelay)
    }

    /// What iCloud Keychain does: brings this device's synced key to
    /// `other`, or removes it there once it's gone.
    func syncKeychain(to other: Device) throws {
      if let synced = try keys.key(in: .synced) {
        try other.keys.setKey(synced.data, in: .synced)
      } else {
        try other.keys.deleteKey(in: .synced)
      }
    }

    // MARK: - Private methods

    private func makeLock(lockDelay: Duration) -> VaultLock {
      let lock = VaultLock(
        vault: vault,
        vaultID: VaultLockTests.vaultID,
        secrets: secrets,
        records: records,
        biometrics: AskingBiometricKeyStore(store: biometrics) { [weak self] in self?.whileAsking?() },
        lockDelay: lockDelay,
        iterations: VaultLockTests.iterations,
        authenticate: { [weak self] _ in
          await MainActor.run {
            self?.whileAsking?()
            return self?.recognizesOwner ?? false
          }
        },
        availableBiometry: { .faceID },
        hardwareBiometry: { .none },
        idleTime: nil,
        clock: nil,
        enclaveKeys: WorkingEnclaveKeys { [weak self] in
          guard let work = self?.whileWorking else { return }
          self?.whileWorking = nil
          work()
        },
        systemEvents: SystemLockEvents(app: appEvents, workspace: workspaceEvents, distributed: distributedEvents)
      )
      lock.onKeyChange = { [weak self] in self?.keyChanges += 1 }
      return lock
    }

  }

  // MARK: - Public static properties

  nonisolated static let vaultID = UUID(uuidString: "99999999-8888-7777-6666-555555555555")!

  /// Few enough rounds to keep the tests quick. Real records use a million.
  nonisolated static let iterations = 1000

  // MARK: - Private static properties

  private static var localSecretAccount: String { "passvault.\(vaultID.uuidString).secret.local" }
  private static var biometricAccount: String { "vaultlock.\(vaultID.uuidString).biometric-key" }

  // MARK: - Private properties

  private let key = Fixture.rootKey
  private let newKey = Fixture.otherRootKey
  private let passcode = "839274"
  private let password = "hgdwo xqvz plmk"
  private let records = InMemoryPasscodeRecordStore()

  // MARK: - Public methods

  @Test func startsOffWithNoPasscode() {
    let device = Device(records: records, key: key)

    #expect(device.lock.state == .off)
    #expect(!device.lock.hasPasscode)
    #expect(!device.lock.isLocked)
    #expect(device.vault.key == key)
    #expect(!device.vault.isKeyInMemoryOnly)
  }

  @Test func aPasscodeKeepsTheKeyOnlyInMemory() async throws {
    let device = Device(records: records, key: key)

    try await device.lock.setPasscode(passcode)

    #expect(device.lock.state == .unlocked)
    #expect(device.lock.hasPasscode)
    #expect(device.lock.passcodeKind == .pin)
    #expect(device.vault.key == key)
    #expect(device.vault.isKeyInMemoryOnly)
    #expect(try device.keys.key(in: .local) == nil)
    #expect(try device.keys.key(in: .synced) == nil)
    #expect(records.records.count == 1)
  }

  @Test func aPasscodeSetForANewKeyNeverStoresIt() async throws {
    let keys = RecordingKeyStore()
    let secrets = InMemorySecretStore()
    let vault = KeyVault(store: keys)
    let lock = VaultLock(
      vault: vault,
      vaultID: Self.vaultID,
      secrets: secrets,
      records: records,
      biometrics: InMemoryBiometricKeyStore(),
      iterations: Self.iterations,
      enclaveKeys: SoftwareEnclaveKeys()
    )

    try await lock.setPasscode(passcode, for: key)

    #expect(keys.writtenSlots.isEmpty)
    #expect(lock.state == .unlocked)
    #expect(lock.hasPasscode)
    #expect(vault.key == key)
    #expect(vault.isKeyInMemoryOnly)
    #expect(records.records.count == 1)

    // A new launch is locked, and the passcode brings the key back.
    let relaunchedVault = KeyVault(store: keys)
    let relaunched = VaultLock(
      vault: relaunchedVault,
      vaultID: Self.vaultID,
      secrets: secrets,
      records: records,
      biometrics: InMemoryBiometricKeyStore(),
      iterations: Self.iterations,
      enclaveKeys: SoftwareEnclaveKeys()
    )
    #expect(relaunched.state == .locked)
    try await relaunched.unlock(passcode: passcode)
    #expect(relaunchedVault.key == key)
    #expect(keys.writtenSlots.isEmpty)
  }

  @Test func aPasscodeFromBeforeTheEnclaveKeyIsMadeAgainWithIt() async throws {
    let keys = RecordingKeyStore()
    let secrets = InMemorySecretStore()
    func makeLock(_ vault: KeyVault, enclaveKeys: (any EnclaveKeys)?) -> VaultLock {
      VaultLock(
        vault: vault,
        vaultID: Self.vaultID,
        secrets: secrets,
        records: records,
        biometrics: InMemoryBiometricKeyStore(),
        iterations: Self.iterations,
        enclaveKeys: enclaveKeys
      )
    }

    // Set by a version that made records without an enclave key.
    try await makeLock(KeyVault(store: keys), enclaveKeys: nil).setPasscode(passcode, for: key)
    let old = try #require(records.records.first)
    #expect(!old.record.slot.needsEnclaveKey)

    let vault = KeyVault(store: keys)
    let lock = makeLock(vault, enclaveKeys: SoftwareEnclaveKeys())
    #expect(lock.state == .locked)
    try await lock.unlock(passcode: passcode)
    #expect(vault.key == key)
    #expect(records.records.count == 1)
    let upgraded = try #require(records.records.first)
    #expect(upgraded.record.slot.needsEnclaveKey)
    #expect(upgraded.kind == old.kind)
    #expect(upgraded.createdAt == old.createdAt)

    // The new record is the one that opens from here on.
    let relaunchedVault = KeyVault(store: keys)
    let relaunched = makeLock(relaunchedVault, enclaveKeys: SoftwareEnclaveKeys())
    #expect(relaunched.state == .locked)
    try await relaunched.unlock(passcode: passcode)
    #expect(relaunchedVault.key == key)
    #expect(records.records == [upgraded])
  }

  @Test func aPasscodeForANewKeyIsRefusedOnceTheDeviceHasOne() async throws {
    let device = Device(records: records, key: key)

    await #expect(throws: VaultLock.Error.alreadySetUp) {
      try await device.lock.setPasscode(passcode, for: newKey)
    }
    #expect(!device.lock.hasPasscode)
    #expect(device.vault.key == key)
    #expect(records.records.isEmpty)
  }

  @Test func aRejectedPasscodeForANewKeyChangesNothing() async throws {
    let device = Device(records: records)

    await #expect(throws: VaultLock.Error.self) {
      try await device.lock.setPasscode("1234", for: key)
    }
    #expect(device.lock.state == .off)
    #expect(device.vault.key == nil)
    #expect(!device.vault.isKeyInMemoryOnly)
    #expect(records.records.isEmpty)
  }

  @Test func locksAndUnlocksWithThePasscode() async throws {
    let device = Device(records: records, key: key)
    try await device.lock.setPasscode(password)
    #expect(device.lock.passcodeKind == .password)

    device.lock.lock()
    #expect(device.lock.state == .locked)
    #expect(device.vault.key == nil)
    #expect(device.vault.openingKeys.isEmpty)
    #expect(device.keyChanges == 1)

    await #expect(throws: VaultLock.Error.wrongPasscode(lockedUntil: nil)) {
      try await device.lock.unlock(passcode: "hgdwo xqvz plmj")
    }
    #expect(device.lock.state == .locked)

    try await device.lock.unlock(passcode: password)
    #expect(device.lock.state == .unlocked)
    #expect(device.vault.key == key)
    #expect(device.keyChanges == 2)
  }

  #if os(macOS)
  /// A Mac app can run with every window closed, so the lock hears these
  /// itself rather than through a view.
  @Test(arguments: [
    (VaultLockTests.SystemEvent.hide, VaultLockTests.SystemEvent.unhide),
    (.sleep, .wake),
    (.screensSleep, .screensWake),
    (.screenLock, .screenUnlock),
  ])
  func locksOnTheMacsEventsWithNoView(leave: VaultLockTests.SystemEvent, back: VaultLockTests.SystemEvent) async throws {
    let device = Device(records: records, key: key)
    try await device.lock.setPasscode(passcode)

    leave.post(to: device)
    #expect(device.lock.state == .locked)
    #expect(device.vault.key == nil)

    try await device.lock.unlock(passcode: passcode)
    back.post(to: device)
    #expect(device.lock.state == .unlocked)
  }

  @Test func locksWhenAnotherUserTakesTheMacWithNoView() async throws {
    let device = Device(records: records, key: key)
    try await device.lock.setPasscode(passcode)

    device.workspaceEvents.post(name: NSWorkspace.sessionDidResignActiveNotification, object: nil)

    #expect(device.lock.state == .locked)
  }

  @Test func aLockDelayStillLocksOnReturnWithNoView() async throws {
    let device = Device(records: records, key: key, lockDelay: .seconds(60))
    try await device.lock.setPasscode(passcode)

    VaultLockTests.SystemEvent.sleep.post(to: device)
    #expect(device.lock.state == .unlocked)
    // Waking within the delay leaves it open.
    VaultLockTests.SystemEvent.wake.post(to: device)
    #expect(device.lock.state == .unlocked)
  }
  #endif

  @Test func aNewLaunchStartsLocked() async throws {
    let device = Device(records: records, key: key)
    try await device.lock.setPasscode(passcode)

    device.relaunch()

    #expect(device.lock.state == .locked)
    #expect(device.vault.key == nil)
    try await device.lock.unlock(passcode: passcode)
    #expect(device.vault.key == key)
  }

  @Test func aKeyLeftInTheKeychainIsTakenOutAtLaunch() async throws {
    let device = Device(records: records, key: key)
    try await device.lock.setPasscode(passcode)
    // Say a crash left a copy behind.
    try device.keys.setKey(key.rawData, in: .local)

    device.relaunch()

    #expect(device.lock.state == .locked)
    #expect(device.vault.key == nil)
    #expect(try device.keys.key(in: .local) == nil)
  }

  // MARK: A plain copy of the key beside a passcode

  @Test func aKeyICloudKeychainBringsIsDeletedOnRefresh() async throws {
    let device = Device(records: records, key: key)
    try await device.lock.setPasscode(passcode)
    let other = Device(records: InMemoryPasscodeRecordStore(), key: key)
    try other.lock.setSyncEnabled(true)

    for locked in [false, true] {
      if locked { device.lock.lock() }
      try other.syncKeychain(to: device)
      #expect(try device.keys.key(in: .synced) != nil)
      device.lock.refresh()
      #expect(try device.keys.key(in: .synced) == nil)
      #expect(device.lock.isLocked == locked)
    }
    // The other device keeps its own copy.
    try device.syncKeychain(to: other)
    other.vault.load()
    #expect(other.vault.key == key)
    #expect(!other.lock.isSyncEnabled)
  }

  @Test(arguments: [KeySlot.local, .synced])
  func aCopyThatCantBeDeletedDoesntOpenTheVault(slot: KeySlot) async throws {
    let device = Device(records: records, key: key)
    try await device.lock.setPasscode(passcode)
    try device.keys.setKey(key.rawData, in: slot)
    device.keys.setDeleteError(KeychainError(status: -25308), in: slot)

    device.relaunch()
    #expect(device.lock.state == .locked)
    #expect(device.vault.key == nil)
    device.vault.load()
    device.lock.refresh()
    #expect(device.vault.key == nil)

    try await device.lock.unlock(passcode: passcode)
    device.lock.lock()
    #expect(device.vault.key == nil)

    // It goes as soon as the Keychain allows.
    device.keys.setDeleteError(nil, in: slot)
    device.lock.refresh()
    #expect(try device.keys.key(in: slot) == nil)
  }

  @Test(arguments: [KeySlot.local, .synced])
  func aPasscodeThatCantGuardTheKeyIsntSet(slot: KeySlot) async throws {
    let device = Device(records: records, key: key)
    try await device.lock.setBiometricsEnabled(true, reason: "Lock")
    device.keys.setDeleteError(KeychainError(status: -25308), in: slot)

    await #expect(throws: VaultLock.Error.self) { try await device.lock.setPasscode(passcode) }

    #expect(!device.lock.hasPasscode)
    #expect(records.records.isEmpty)
    #expect(device.lock.state == .unlocked)
    #expect(device.lock.isBiometricLockEnabled)
    #expect(!device.vault.isKeyInMemoryOnly)
    #expect(device.vault.key == key)
    #expect(try device.keys.key(in: .local)?.data == key.rawData)

    device.keys.setDeleteError(nil, in: slot)
    try await device.lock.setPasscode(passcode)
    #expect(try device.keys.key(in: slot) == nil)
  }

  // MARK: Locking while something is under way

  @Test func anUnlockThatFinishesAfterTheAppLeftIsDiscarded() async throws {
    let device = Device(records: records, key: key)
    try await device.lock.setPasscode(passcode)
    device.lock.lock()
    let changes = device.keyChanges

    device.whileWorking = { device.lock.appDidLeave() }
    await #expect(throws: VaultLock.Error.interrupted) { try await device.lock.unlock(passcode: passcode) }

    #expect(device.lock.state == .locked)
    #expect(device.vault.key == nil)
    #expect(device.keyChanges == changes)
    device.lock.appDidReturn()
    try await device.lock.unlock(passcode: passcode)
    #expect(device.lock.state == .unlocked)
  }

  @Test(arguments: [false, true])
  func aFaceIDUnlockThatFinishesAfterTheAppLeftIsDiscarded(withPasscode: Bool) async throws {
    let device = Device(records: records, key: key)
    if withPasscode { try await device.lock.setPasscode(passcode) }
    try await device.lock.setBiometricsEnabled(true, reason: "Lock", passcode: withPasscode ? passcode : nil)
    device.lock.lock()

    device.whileAsking = { device.lock.appDidLeave() }
    await #expect(throws: VaultLock.Error.interrupted) { try await device.lock.unlockWithBiometrics(reason: "Unlock") }
    #expect(device.lock.state == .locked)
    device.whileAsking = nil
    try await device.lock.unlockWithBiometrics(reason: "Unlock")
    #expect(device.lock.state == .unlocked)
  }

  @Test(arguments: [(30.0, true), (90, false)])
  func aLockDelayCountsWhileAnUnlockIsUnderWay(away: TimeInterval, opens: Bool) async throws {
    let device = Device(records: records, key: key, lockDelay: .seconds(60))
    try await device.lock.setPasscode(passcode)
    device.lock.lock()
    let start = Date.now

    device.whileWorking = { device.lock.appDidLeave(at: start) }
    try await device.lock.unlock(passcode: passcode)
    #expect(device.whileWorking == nil)
    device.lock.appDidReturn(at: start.addingTimeInterval(away))
    #expect(device.lock.isLocked == !opens)
  }

  @Test func aFirstPasscodeSetAsTheAppLeavesLocksAtOnce() async throws {
    let device = Device(records: records, key: key)
    device.whileWorking = { device.lock.appDidLeave() }
    try await device.lock.setPasscode(passcode)
    #expect(device.lock.state == .locked)
    #expect(device.vault.key == nil)
  }

  /// Once locked, only the passcode's record has the key.
  @Test func lockingWhileThePasscodeIsTurnedOffKeepsTheKey() async throws {
    let device = Device(records: records, key: key)
    try await device.lock.setPasscode(passcode)
    device.whileWorking = { device.lock.lock() }
    await #expect(throws: VaultLock.Error.interrupted) { try await device.lock.removePasscode(passcode: passcode) }

    #expect(device.lock.state == .locked)
    try await device.lock.unlock(passcode: passcode)
    #expect(device.vault.key == key)
  }

  // MARK: Newly added faces and fingers

  @Test func aPasscodeUnlockDoesntLetANewFaceIn() async throws {
    let device = Device(records: records, key: key)
    try await device.lock.setPasscode(passcode)
    try await device.lock.setBiometricsEnabled(true, reason: "Unlock", passcode: passcode)
    device.lock.lock()
    device.biometrics.changeEnrolledBiometrics()

    // With no refresh in between.
    try await device.lock.unlock(passcode: passcode)
    #expect(!device.lock.isBiometricUnlockEnabled)
    #expect(!device.biometrics.contains(Self.biometricAccount))
  }

  @Test func aNewKeyDoesntLetANewFaceIn() async throws {
    let device = Device(records: records, key: key)
    try await device.lock.setPasscode(passcode)
    try await device.lock.setBiometricsEnabled(true, reason: "Unlock", passcode: passcode)
    device.biometrics.changeEnrolledBiometrics()

    try device.vault.rotate(to: newKey)
    try await device.lock.rewrap(to: newKey, passcode: passcode)
    #expect(!device.lock.isBiometricUnlockEnabled)
    #expect(!device.biometrics.contains(Self.biometricAccount))
  }

  @Test func faceIDCanConfirmInThePasscodesPlace() async throws {
    let device = Device(records: records, key: key)
    await #expect(throws: VaultLock.Error.noPasscode) { try await device.lock.verifyWithBiometrics(reason: "Check") }
    try await device.lock.setPasscode(passcode)
    // The device's owner alone isn't enough.
    await #expect(throws: VaultLock.Error.biometricsUnavailable) { try await device.lock.verifyWithBiometrics(reason: "Check") }
    try await device.lock.setBiometricsEnabled(true, reason: "Unlock", passcode: passcode)
    try await device.lock.verifyWithBiometrics(reason: "Check")
    device.biometrics.nextReadError = .failed
    await #expect(throws: VaultLock.Error.notRecognized) { try await device.lock.verifyWithBiometrics(reason: "Check") }
    device.biometrics.changeEnrolledBiometrics()
    await #expect(throws: VaultLock.Error.biometricsChanged) { try await device.lock.verifyWithBiometrics(reason: "Check") }
  }

  @Test func wrongPasscodesEarnAWait() async throws {
    let device = Device(records: records, key: key)
    try await device.lock.setPasscode(passcode)
    device.lock.lock()
    let start = Date.now

    for attempt in 1...PassVault.Lockout.freeAttempts {
      await #expect(throws: VaultLock.Error.wrongPasscode(lockedUntil: nil)) {
        try await device.lock.unlock(passcode: "58391\(attempt)", at: start)
      }
    }
    let until = start.addingTimeInterval(60)
    await #expect(throws: VaultLock.Error.wrongPasscode(lockedUntil: until)) {
      try await device.lock.unlock(passcode: "583919", at: start)
    }
    #expect(device.lock.state == .lockedOut(until: until))
    #expect(device.lock.lockedOutUntil == until)
    await #expect(throws: VaultLock.Error.lockedOut(until: until)) {
      try await device.lock.unlock(passcode: passcode, at: start)
    }

    device.lock.refreshLockout(at: start.addingTimeInterval(30))
    #expect(device.lock.state == .lockedOut(until: until))
    device.lock.refreshLockout(at: until)
    #expect(device.lock.state == .locked)
    try await device.lock.unlock(passcode: passcode, at: until)
    #expect(device.lock.state == .unlocked)
  }

  @Test func refusesAPasscodeThePolicyTurnsDown() async throws {
    let device = Device(records: records, key: key)

    await #expect(throws: VaultLock.Error.rejected(.tooShort(minimumLength: 6))) {
      try await device.lock.setPasscode("1234")
    }
    await #expect(throws: VaultLock.Error.rejected(.tooGuessable(.common))) {
      try await device.lock.setPasscode("123456")
    }
    #expect(!device.lock.hasPasscode)
    #expect(records.records.isEmpty)
  }

  @Test func changesThePasscode() async throws {
    let device = Device(records: records, key: key)
    try await device.lock.setPasscode(passcode)

    await #expect(throws: VaultLock.Error.passcodeNeeded) {
      try await device.lock.setPasscode(password)
    }
    await #expect(throws: VaultLock.Error.wrongPasscode(lockedUntil: nil)) {
      try await device.lock.setPasscode(password, current: "583916")
    }
    try await device.lock.setPasscode(password, current: passcode)
    device.lock.lock()

    #expect(records.records.count == 1)
    #expect(device.lock.passcodeKind == .password)
    await #expect(throws: VaultLock.Error.wrongPasscode(lockedUntil: nil)) {
      try await device.lock.unlock(passcode: passcode)
    }
    try await device.lock.unlock(passcode: password)
    #expect(device.vault.key == key)
  }

  @Test func turningThePasscodeOffPutsTheKeyBack() async throws {
    let device = Device(records: records, key: key)
    try await device.lock.setPasscode(passcode)

    try await device.lock.removePasscode(passcode: passcode)

    #expect(device.lock.state == .off)
    #expect(!device.lock.hasPasscode)
    #expect(records.records.isEmpty)
    #expect(!device.vault.isKeyInMemoryOnly)
    #expect(try device.keys.key(in: .local)?.data == key.rawData)
    #expect(try device.secrets.read("passvault.\(Self.vaultID.uuidString).secret.local") == nil)
    device.relaunch()
    #expect(device.lock.state == .off)
    #expect(device.vault.key == key)
  }

  @Test func theRecoveryPhraseUnlocksAndAsksForANewPasscode() async throws {
    let device = Device(records: records, key: key)
    try await device.lock.setPasscode(passcode)
    device.lock.lock()
    for attempt in 1...3 {
      _ = try? await device.lock.unlock(passcode: "58391\(attempt)")
    }

    try device.lock.recover(with: key)

    #expect(device.lock.state == .unlocked)
    #expect(device.lock.needsNewPasscode)
    #expect(device.vault.key == key)

    try await device.lock.setPasscode(password)
    #expect(!device.lock.needsNewPasscode)
    #expect(try PassVaultStore(vaultID: Self.vaultID, secrets: device.secrets, enclaveKeys: nil).lockout().failedAttempts == 0)
    device.lock.lock()
    try await device.lock.unlock(passcode: password)
  }

  @Test func faceIDUnlocksBesideThePasscode() async throws {
    let device = Device(records: records, key: key)
    try await device.lock.setPasscode(passcode)
    try await device.lock.setBiometricsEnabled(true, reason: "Test", passcode: passcode)
    #expect(device.lock.isBiometricUnlockEnabled)
    #expect(device.lock.usesBiometrics)
    device.lock.lock()

    device.biometrics.nextReadError = .canceled
    await #expect(throws: VaultLock.Error.canceled) {
      try await device.lock.unlockWithBiometrics(reason: "Test")
    }
    #expect(device.lock.isLocked)

    try await device.lock.unlockWithBiometrics(reason: "Test")
    #expect(device.lock.state == .unlocked)
    #expect(device.vault.key == key)

    try await device.lock.setBiometricsEnabled(false, reason: "Test")
    #expect(!device.lock.isBiometricUnlockEnabled)
    #expect(!device.biometrics.contains("vaultlock.\(Self.vaultID.uuidString).biometric-key"))
  }

  @Test func faceIDStopsWhenTheEnrolledBiometricsChange() async throws {
    let device = Device(records: records, key: key)
    try await device.lock.setPasscode(passcode)
    try await device.lock.setBiometricsEnabled(true, reason: "Test", passcode: passcode)
    device.lock.lock()

    device.biometrics.changeEnrolledBiometrics()

    await #expect(throws: VaultLock.Error.biometricsChanged) {
      try await device.lock.unlockWithBiometrics(reason: "Test")
    }
    #expect(!device.lock.isBiometricUnlockEnabled)
    #expect(device.lock.isLocked)
    try await device.lock.unlock(passcode: passcode)
    #expect(device.vault.key == key)
  }

  @Test func turningFaceIDOnChecksTheOwner() async throws {
    let device = Device(records: records, key: key)
    device.recognizesOwner = false

    await #expect(throws: VaultLock.Error.notRecognized) {
      try await device.lock.setBiometricsEnabled(true, reason: "Test")
    }
    #expect(device.lock.state == .off)
  }

  @Test func faceIDCanLockOnItsOwn() async throws {
    let device = Device(records: records, key: key)

    try await device.lock.setBiometricsEnabled(true, reason: "Test")
    #expect(device.lock.state == .unlocked)
    #expect(device.lock.isBiometricLockEnabled)
    #expect(!device.lock.hasPasscode)

    device.lock.lock()
    #expect(device.lock.state == .locked)
    // Only the screen is locked: the key stays in the Keychain.
    #expect(device.vault.key == key)
    #expect(device.keyChanges == 0)

    device.recognizesOwner = false
    await #expect(throws: VaultLock.Error.notRecognized) {
      try await device.lock.unlockWithBiometrics(reason: "Test")
    }
    device.recognizesOwner = true
    try await device.lock.unlockWithBiometrics(reason: "Test")
    #expect(device.lock.state == .unlocked)

    device.relaunch()
    #expect(device.lock.state == .locked)

    try await device.lock.setBiometricsEnabled(false, reason: "Test")
    #expect(device.lock.state == .off)
  }

  @Test func aFaceIDLockBecomesFaceIDUnlockWithAPasscode() async throws {
    let device = Device(records: records, key: key)
    try await device.lock.setBiometricsEnabled(true, reason: "Test")

    try await device.lock.setPasscode(passcode)
    #expect(!device.lock.isBiometricLockEnabled)
    #expect(device.lock.isBiometricUnlockEnabled)
    device.lock.lock()
    try await device.lock.unlockWithBiometrics(reason: "Test")
    #expect(device.vault.key == key)

    try await device.lock.removePasscode(passcode: passcode)
    #expect(device.lock.isBiometricLockEnabled)
    #expect(!device.lock.isBiometricUnlockEnabled)
    #expect(device.lock.state == .unlocked)
  }

  @Test func aPasscodeTakesTheKeyOutOfICloudKeychain() async throws {
    let device = Device(records: records, key: key)
    let other = Device(records: records)
    try device.lock.setSyncEnabled(true)
    #expect(device.lock.isSyncEnabled)
    try device.syncKeychain(to: other)
    other.relaunch()
    #expect(other.vault.key == key)

    try await device.lock.setPasscode(passcode)

    #expect(!device.lock.isSyncEnabled)
    #expect(try device.keys.key(in: .synced) == nil)
    #expect(device.secrets.isSynced(Self.localSecretAccount) == false)
    #expect(throws: VaultLock.Error.keyNotStored) { try device.lock.setSyncEnabled(true) }

    // The other device keeps its own copy, and no passcode.
    try device.syncKeychain(to: other)
    other.lock.refresh()
    #expect(!other.lock.hasPasscode)
    #expect(other.vault.key == key)
  }


  @Test func eachDeviceSetsItsOwnPasscode() async throws {
    let device = Device(records: records, key: key)
    let other = Device(records: records, key: key)
    try await device.lock.setPasscode(passcode)

    other.lock.refresh()

    #expect(other.lock.state == .off)
    #expect(!other.lock.hasPasscode)
    #expect(other.vault.key == key)

    try await other.lock.setPasscode(password)
    #expect(records.records.count == 2)
    other.lock.lock()
    await #expect(throws: VaultLock.Error.wrongPasscode(lockedUntil: nil)) {
      try await other.lock.unlock(passcode: passcode)
    }
    try await other.lock.unlock(passcode: password)
    // Each device's change replaces only its own record.
    try await device.lock.setPasscode("583916", current: passcode)
    #expect(records.records.count == 2)
    // And starting over removes only its own.
    try other.lock.reset()
    #expect(records.records.count == 1)
    device.lock.lock()
    try await device.lock.unlock(passcode: "583916")
  }

  @Test func locksOnceAwayForTheDelay() async throws {
    let device = Device(records: records, key: key, lockDelay: .seconds(60))
    try await device.lock.setPasscode(passcode)
    let start = Date.now

    device.lock.appDidLeave(at: start)
    device.lock.appDidReturn(at: start.addingTimeInterval(59))
    #expect(device.lock.state == .unlocked)

    device.lock.appDidLeave(at: start)
    device.lock.appDidReturn(at: start.addingTimeInterval(60))
    #expect(device.lock.state == .locked)
  }

  @Test func locksAsSoonAsTheAppLeavesByDefault() async throws {
    let device = Device(records: records, key: key)
    device.lock.appDidLeave()
    #expect(device.lock.state == .off)

    try await device.lock.setPasscode(passcode)
    device.lock.appDidLeave()
    #expect(device.lock.state == .locked)
    #expect(device.vault.key == nil)
  }

  @Test func locksOnceIdleForTheIdleDelay() async throws {
    let device = Device(records: records, key: key)
    try await device.lock.setPasscode(passcode)

    device.lock.deviceWasIdle(for: 3600)
    #expect(device.lock.state == .unlocked)

    device.lock.idleLockDelay = .seconds(300)
    device.lock.deviceWasIdle(for: 299)
    #expect(device.lock.state == .unlocked)

    device.lock.deviceWasIdle(for: 300)
    #expect(device.lock.state == .locked)
    #expect(device.vault.key == nil)
  }

  @Test func idleDoesNothingWithoutALock() async throws {
    let device = Device(records: records, key: key)
    device.lock.idleLockDelay = .seconds(60)
    device.lock.deviceWasIdle(for: 120)
    #expect(device.lock.state == .off)
    #expect(device.vault.key != nil)
  }

  @Test func offersFaceIDOnceEachTimeItLocks() async throws {
    let device = Device(records: records, key: key)
    try await device.lock.setPasscode(passcode)
    try await device.lock.setBiometricsEnabled(true, reason: "Test", passcode: passcode)
    #expect(!device.lock.takeBiometricPrompt())

    device.lock.lock()
    #expect(device.lock.takeBiometricPrompt())
    #expect(!device.lock.takeBiometricPrompt())

    try await device.lock.unlock(passcode: passcode)
    device.lock.lock()
    #expect(device.lock.takeBiometricPrompt())
  }

  @Test func putsANewKeyBehindThePasscode() async throws {
    let device = Device(records: records, key: key)
    try await device.lock.setPasscode(passcode)
    try await device.lock.setBiometricsEnabled(true, reason: "Test", passcode: passcode)
    try device.vault.rotate(to: newKey)
    #expect(try device.keys.key(in: .local) == nil)

    await #expect(throws: VaultLock.Error.wrongPasscode(lockedUntil: nil)) {
      try await device.lock.rewrap(to: newKey, passcode: "583916")
    }
    try await device.lock.rewrap(to: newKey, passcode: passcode)

    #expect(records.records.count == 1)
    device.lock.lock()
    try await device.lock.unlock(passcode: passcode)
    #expect(device.vault.key == newKey)
    #expect(device.vault.previousKey == key)
    device.lock.lock()
    try await device.lock.unlockWithBiometrics(reason: "Test")
    #expect(device.vault.key == newKey)
  }

  @Test func checksAPasscodeWithoutUnlocking() async throws {
    let device = Device(records: records, key: key)
    try await device.lock.setPasscode(passcode)

    try await device.lock.verify(passcode: passcode)
    await #expect(throws: VaultLock.Error.wrongPasscode(lockedUntil: nil)) {
      try await device.lock.verify(passcode: "583916")
    }
    #expect(device.lock.state == .unlocked)
  }

  @Test func resetForgetsTheLockOnThisDevice() async throws {
    let device = Device(records: records, key: key)
    try await device.lock.setPasscode(passcode)
    try await device.lock.setBiometricsEnabled(true, reason: "Test", passcode: passcode)

    try device.lock.reset()

    #expect(device.lock.state == .off)
    #expect(!device.lock.hasPasscode)
    #expect(records.records.isEmpty)
    #expect(!device.vault.isKeyInMemoryOnly)
    #expect(try device.keys.key(in: .local)?.data == key.rawData)
    #expect(!device.biometrics.contains("vaultlock.\(Self.vaultID.uuidString).biometric-key"))
  }

  @Test func deletingTheLocalKeyIsRefusedWhileSyncIsOn() async throws {
    let device = Device(records: records, key: key)
    try device.lock.setSyncEnabled(true)

    #expect(throws: VaultLock.Error.syncEnabled) { try device.lock.deleteLocalKey() }
    #expect(device.vault.key == key)
  }

  @Test func deletingTheLocalKeyLeavesOnlyTheRecoveryPhrase() async throws {
    let device = Device(records: records, key: key)
    try device.vault.rotate(to: newKey)

    try device.lock.deleteLocalKey()

    #expect(device.lock.state == .off)
    #expect(device.vault.key == nil)
    #expect(device.vault.previousKey == nil)
    #expect(try device.keys.key(in: .local) == nil)
    #expect(try device.keys.key(in: .previous) == nil)
    device.relaunch()
    #expect(device.vault.key == nil)
  }

  @Test func deletingTheLocalKeyForgetsThisDevicesPasscode() async throws {
    let device = Device(records: records, key: key)
    try await device.lock.setPasscode(passcode)
    try await device.lock.setBiometricsEnabled(true, reason: "Test", passcode: passcode)

    try device.lock.deleteLocalKey()

    #expect(device.lock.state == .off)
    #expect(!device.lock.hasPasscode)
    #expect(records.records.isEmpty)
    #expect(device.vault.key == nil)
    #expect(!device.vault.isKeyInMemoryOnly)
    #expect(try device.keys.key(in: .local) == nil)
    #expect(try device.secrets.read(Self.localSecretAccount) == nil)
    #expect(!device.biometrics.contains(Self.biometricAccount))
    device.relaunch()
    #expect(device.vault.key == nil)

    // The recovery phrase brings the key back.
    try device.vault.setKey(key)
    #expect(try device.keys.key(in: .local)?.data == key.rawData)
  }

  @Test func backupIsOffWithAPasscode() async throws {
    let device = Device(records: records, key: key)
    try device.lock.setBackupEnabled(true)
    #expect(device.lock.isBackupEnabled)
    #expect(try device.keys.key(in: .local)?.isInBackups == true)

    try await device.lock.setPasscode(passcode)
    #expect(!device.lock.isBackupEnabled)
    #expect(throws: VaultLock.Error.keyNotStored) { try device.lock.setBackupEnabled(true) }

    try await device.lock.removePasscode(passcode: passcode)
    #expect(!device.lock.isBackupEnabled)
    #expect(try device.keys.key(in: .local)?.isInBackups == false)
  }

  // MARK: Keychain that can't be read

  @Test func aFaceIDLockSurvivesAKeychainThatCantBeRead() async throws {
    let device = Device(records: records, key: key)
    try await device.lock.setBiometricsEnabled(true, reason: "Test")
    device.lock.lock()
    #expect(device.lock.state == .locked)

    device.secrets.setReadError(KeychainError(status: -25308))
    device.lock.refresh()
    #expect(device.lock.state == .locked)
    #expect(device.lock.isBiometricLockEnabled)

    device.secrets.setReadError(nil)
    device.lock.refresh()
    #expect(device.lock.state == .locked)
    #expect(device.lock.isBiometricLockEnabled)
  }

  @Test func aLaunchThatCantReadTheKeychainStartsLocked() async throws {
    let device = Device(records: records, key: key)
    try await device.lock.setBiometricsEnabled(true, reason: "Test")

    device.secrets.setReadError(KeychainError(status: -25308))
    device.relaunch()
    #expect(device.lock.state == .locked)

    device.secrets.setReadError(nil)
    device.lock.appDidReturn()
    #expect(device.lock.state == .locked)
    #expect(device.lock.isBiometricLockEnabled)
    try await device.lock.unlockWithBiometrics(reason: "Test")
    #expect(device.lock.state == .unlocked)
  }

  @Test func aLaunchThatCantReadTheKeychainSettlesToOffWithNoLock() {
    let device = Device(records: records, key: key)
    device.secrets.setReadError(KeychainError(status: -25308))
    device.relaunch()
    #expect(device.lock.state == .locked)

    device.secrets.setReadError(nil)
    device.lock.refresh()
    #expect(device.lock.state == .off)
  }

  @Test func aPasscodeSurvivesAKeychainThatCantBeRead() async throws {
    let device = Device(records: records, key: key)
    try await device.lock.setPasscode(passcode)
    try await device.lock.setBiometricsEnabled(true, reason: "Test", passcode: passcode)

    device.secrets.setReadError(KeychainError(status: -25308))
    device.lock.refresh()

    #expect(device.lock.hasPasscode)
    #expect(device.lock.isBiometricUnlockEnabled)
    #expect(device.biometrics.contains(Self.biometricAccount))
    #expect(try device.keys.key(in: .local) == nil)
    #expect(device.vault.isKeyInMemoryOnly)
  }

  // MARK: Records that go missing

  @Test func passcodeRecordsThatGoMissingDontPutTheKeyBack() async throws {
    let device = Device(records: records, key: key)
    try await device.lock.setPasscode(passcode)

    // Deleted from the store, not turned off.
    try records.replacePasscodeRecords(records.records.map(\.record), with: nil)
    device.lock.refresh()

    #expect(try device.keys.key(in: .local) == nil)
    #expect(device.vault.isKeyInMemoryOnly)
    #expect(device.vault.key == key)
  }

  // MARK: Passcode needed

  @Test func turningThePasscodeOffTakesThePasscode() async throws {
    let device = Device(records: records, key: key)
    try await device.lock.setPasscode(passcode)

    await #expect(throws: VaultLock.Error.wrongPasscode(lockedUntil: nil)) {
      try await device.lock.removePasscode(passcode: "583916")
    }
    #expect(device.lock.hasPasscode)
    #expect(try device.keys.key(in: .local) == nil)
  }

  @Test func turningFaceIDUnlockOnTakesThePasscode() async throws {
    let device = Device(records: records, key: key)
    try await device.lock.setPasscode(passcode)

    await #expect(throws: VaultLock.Error.passcodeNeeded) {
      try await device.lock.setBiometricsEnabled(true, reason: "Test")
    }
    await #expect(throws: VaultLock.Error.wrongPasscode(lockedUntil: nil)) {
      try await device.lock.setBiometricsEnabled(true, reason: "Test", passcode: "583916")
    }
    #expect(!device.lock.isBiometricUnlockEnabled)
  }

  // MARK: Face ID copy of a changed key

  @Test func thePasscodeBringsFaceIDsCopyUpToDate() async throws {
    let device = Device(records: records, key: key)
    try await device.lock.setPasscode(passcode)
    try await device.lock.setBiometricsEnabled(true, reason: "Test", passcode: passcode)
    // The key was changed on another device, which wrapped it again.
    let store = PassVaultStore(
      vaultID: Self.vaultID, secrets: device.secrets, iterations: Self.iterations, clock: nil,
      enclaveKeys: SoftwareEnclaveKeys()
    )
    let old = records.records.map(\.record)
    let record = try store.setPassphrase(passcode, for: newKey)
    try records.replacePasscodeRecords(old, with: PasscodeRecord(record: record, kind: .pin))
    device.lock.isCurrentKey = { [newKey] in $0 == newKey }
    device.lock.lock()

    await #expect(throws: VaultLock.Error.biometricKeyOutOfDate) {
      try await device.lock.unlockWithBiometrics(reason: "Test")
    }
    #expect(device.lock.state == .locked)

    try await device.lock.unlock(passcode: passcode)
    #expect(device.vault.key == newKey)
    device.lock.lock()
    try await device.lock.unlockWithBiometrics(reason: "Test")
    #expect(device.vault.key == newKey)
  }

  // MARK: Time away

  @Test func settingTheDateBackDoesntSkipTheLock() async throws {
    let device = Device(records: records, key: key, lockDelay: .seconds(60))
    try await device.lock.setPasscode(passcode)
    let left = Date(timeIntervalSince1970: 1_800_000_000)

    device.lock.appDidLeave(at: left)
    device.lock.appDidReturn(at: left.addingTimeInterval(-3600))

    #expect(device.lock.state == .locked)
  }

  @Test func tellsAPINFromAPassword() {
    #expect(PasscodeKind(of: "839274") == .pin)
    #expect(PasscodeKind(of: "８３９２７４") == .pin)
    #expect(PasscodeKind(of: "83927a") == .password)
    #expect(PasscodeKind(of: "") == .password)
  }

}

/// A key store that remembers which slots were written to.
private final class RecordingKeyStore: KeyStore, @unchecked Sendable {

  // MARK: - Public properties

  var writtenSlots: [KeySlot] {
    lock.withLock { slots }
  }

  // MARK: - Private properties

  private let base = InMemoryKeyStore()
  private let lock = NSLock()
  private var slots: [KeySlot] = []

  // MARK: - Public methods

  func key(in slot: KeySlot) throws -> StoredKey? {
    try base.key(in: slot)
  }

  func setKey(_ data: Data, in slot: KeySlot, savedAt: Date, inBackups: Bool) throws {
    lock.withLock { slots.append(slot) }
    try base.setKey(data, in: slot, savedAt: savedAt, inBackups: inBackups)
  }

  func deleteKey(in slot: KeySlot) throws {
    try base.deleteKey(in: slot)
  }

}

// MARK: - System events

#if os(macOS)
extension VaultLockTests {

  enum SystemEvent: Sendable, CustomTestStringConvertible {
    case hide, unhide, sleep, wake, screensSleep, screensWake, screenLock, screenUnlock

    var testDescription: String { "\(self)" }

    @MainActor
    func post(to device: VaultLockTests.Device) {
      switch self {
      case .hide: device.appEvents.post(name: NSApplication.didHideNotification, object: nil)
      case .unhide: device.appEvents.post(name: NSApplication.didUnhideNotification, object: nil)
      case .sleep: device.workspaceEvents.post(name: NSWorkspace.willSleepNotification, object: nil)
      case .wake: device.workspaceEvents.post(name: NSWorkspace.didWakeNotification, object: nil)
      case .screensSleep: device.workspaceEvents.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
      case .screensWake: device.workspaceEvents.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
      case .screenLock: device.distributedEvents.post(name: SystemLockEvents.screenIsLocked, object: nil)
      case .screenUnlock: device.distributedEvents.post(name: SystemLockEvents.screenIsUnlocked, object: nil)
      }
    }
  }

}
#endif
