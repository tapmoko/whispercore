import Foundation
import Testing
@testable import WhisperCore

@Suite("PassVaultStore")
struct PassVaultStoreTests {

  // MARK: - Private static properties

  /// Few enough rounds to keep the tests quick. Real slots use a million.
  private static let iterations = 1000

  // MARK: - Private properties

  private let rootKey = Fixture.rootKey
  private let vaultID = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
  private let passcode = "839274"
  private let otherPasscode = "583916"
  private let start = Date(timeIntervalSince1970: 1_800_000_000)
  private let secrets = InMemorySecretStore()

  private var store: PassVaultStore {
    makeStore(secrets)
  }

  private var localAccount: String { "passvault.\(vaultID.uuidString).secret.local" }
  private var lockoutAccount: String { "passvault.\(vaultID.uuidString).lockout" }
  private var enclaveKeyAccount: String { "passvault.\(vaultID.uuidString).enclave-key.local" }
  private var enclaveKEMKeyAccount: String { "passvault.\(vaultID.uuidString).enclave-kem-key.local" }

  // MARK: - Public methods

  /// The expected bytes come from an independent HKDF in Python, so any
  /// change to how a secret is named fails here.
  @Test func matchesTheReferenceSecretID() {
    #expect(PassVaultStore.secretID(of: Data(0x80..<0xa0)).hex == "ded0465f53f50810")
  }

  @Test func startsWithNoPassphrase() throws {
    #expect(try store.state(of: []) == .noPassphrase)
    #expect(throws: PassVaultStore.Error.noPassphrase) {
      try store.unlock([], passphrase: passcode)
    }
  }

  @Test func setsAPassphraseAndUnlocksWithIt() throws {
    let record = try store.setPassphrase(passcode, for: rootKey)
    #expect(record.secretID.count == 8)
    #expect(record.slot.iterations == Self.iterations)
    #expect(try store.state(of: [record]) == .ready)

    let unlocked = try store.unlock([record], passphrase: passcode)
    #expect(unlocked.rootKey == rootKey)
    #expect(unlocked.record == record)
  }

  @Test func keepsTheSecretOnThisDevice() throws {
    let record = try store.setPassphrase(passcode, for: rootKey)
    #expect(secrets.isSynced(localAccount) == false)
    let secret = try #require(try secrets.read(localAccount))
    #expect(secret.count == 32)
    #expect(record.secretID == PassVaultStore.secretID(of: secret))
  }

  @Test func refusesAPassphraseThePolicyTurnsDown() throws {
    #expect(throws: PassVaultStore.Error.rejected(.tooGuessable(.common))) {
      try store.setPassphrase("123456", for: rootKey)
    }
    #expect(throws: PassVaultStore.Error.rejected(.tooShort(minimumLength: 6))) {
      try store.setPassphrase("8392", for: rootKey)
    }
    // Nothing was made for it.
    #expect(try secrets.read(localAccount) == nil)

    let disguised = makeStore(secrets, policy: .disguise)
    #expect(throws: Never.self) {
      try disguised.setPassphrase("7391", for: rootKey)
    }
  }

  @Test func wrongPassphrasesEarnAWait() throws {
    let record = try store.setPassphrase(passcode, for: rootKey)
    for _ in 0..<4 {
      #expect(throws: PassVaultStore.Error.wrongPassphrase(lockedUntil: nil)) {
        try store.unlock([record], passphrase: otherPasscode, at: start)
      }
    }
    let until = start.addingTimeInterval(60)
    #expect(throws: PassVaultStore.Error.wrongPassphrase(lockedUntil: until)) {
      try store.unlock([record], passphrase: otherPasscode, at: start)
    }
    #expect(try store.state(of: [record], at: start) == .lockedOut(until: until))
    #expect(try store.lockout().failedAttempts == 5)
    #expect(secrets.isSynced(lockoutAccount) == false)

    // Not even the right one is tried during the wait.
    #expect(throws: PassVaultStore.Error.lockedOut(until: until)) {
      try store.unlock([record], passphrase: passcode, at: start)
    }
    #expect(try store.lockout().failedAttempts == 5)

    #expect(try store.state(of: [record], at: until) == .ready)
    #expect(try store.unlock([record], passphrase: passcode, at: until).rootKey == rootKey)
    #expect(try store.lockout() == PassVault.Lockout())
  }

  @Test func aRecordThatCannotBeReadIsNotAGuess() throws {
    let record = try store.setPassphrase(passcode, for: rootKey)
    let slot = record.slot
    let later = PassVaultStore.Record(
      slot: PassVault.Slot(
        id: slot.id, salt: slot.salt, iterations: slot.iterations, wrappedKey: Data([9]) + slot.wrappedKey.dropFirst()
      ),
      secretID: record.secretID
    )
    #expect(throws: PassVault.Error.unknownVersion) {
      try store.unlock([later], passphrase: passcode)
    }
    #expect(try store.lockout().failedAttempts == 0)
  }

  @Test func aDeviceWithoutTheSecretCannotTry() throws {
    let record = try store.setPassphrase(passcode, for: rootKey)
    let otherDevice = makeStore(InMemorySecretStore())
    #expect(try otherDevice.state(of: [record]) == .secretMissing)
    #expect(throws: PassVaultStore.Error.secretMissing) {
      try otherDevice.unlock([record], passphrase: passcode)
    }
    #expect(try otherDevice.lockout().failedAttempts == 0)
  }

  @Test func eachDeviceMakesItsOwnRecordWithSyncOff() throws {
    let record = try store.setPassphrase(passcode, for: rootKey)
    // The other device was given the 24 words, and sets the same passcode.
    let otherDevice = makeStore(InMemorySecretStore())
    let otherRecord = try otherDevice.setPassphrase(passcode, for: rootKey)
    #expect(otherRecord.secretID != record.secretID)

    let records = [record, otherRecord]
    #expect(try store.unlock(records, passphrase: passcode).record == record)
    #expect(try otherDevice.unlock(records, passphrase: passcode).record == otherRecord)
  }

  @Test func aSecondPassphraseOpensASecondKey() throws {
    let record = try store.setPassphrase(passcode, for: rootKey)
    let decoy = try store.setPassphrase(otherPasscode, for: Fixture.otherRootKey)
    #expect(decoy.secretID == record.secretID)

    let records = [record, decoy]
    let real = try store.unlock(records, passphrase: passcode)
    #expect(real.rootKey == rootKey)
    #expect(real.record == record)
    let other = try store.unlock(records, passphrase: otherPasscode)
    #expect(other.rootKey == Fixture.otherRootKey)
    #expect(other.record == decoy)

    // One wrong guess is counted once, however many records it was tried on.
    #expect(throws: PassVaultStore.Error.wrongPassphrase(lockedUntil: nil)) {
      try store.unlock(records, passphrase: "274839")
    }
    #expect(try store.lockout().failedAttempts == 1)
  }

  @Test func changingThePassphraseMakesANewRecord() throws {
    let record = try store.setPassphrase(passcode, for: rootKey)
    let unlocked = try store.unlock([record], passphrase: passcode)
    let changed = try store.setPassphrase("hgdwoxqv", for: unlocked.rootKey)
    #expect(changed.secretID == record.secretID)
    #expect(try store.unlock([changed], passphrase: "hgdwoxqv").rootKey == rootKey)
    #expect(throws: PassVaultStore.Error.wrongPassphrase(lockedUntil: nil)) {
      try store.unlock([changed], passphrase: passcode)
    }
  }

  @Test func recordsSurviveCoding() throws {
    let record = try store.setPassphrase(passcode, for: rootKey)
    let decoded = try JSONDecoder().decode(PassVaultStore.Record.self, from: JSONEncoder().encode(record))
    #expect(decoded == record)
    #expect(try store.unlock([decoded], passphrase: passcode).rootKey == rootKey)
  }

  @Test func newRecordsTakeTheEnclaveKey() throws {
    let record = try store.setPassphrase(passcode, for: rootKey)
    #expect(record.slot.needsEnclaveKey)
    #expect(record.slot.needsEnclaveKEMKey)
    #expect(try secrets.read(enclaveKeyAccount) != nil)
    #expect(try secrets.read(enclaveKEMKeyAccount) != nil)
    #expect(secrets.isSynced(enclaveKEMKeyAccount) == false)

    // A second record uses the same enclave keys.
    let enclaveKey = try secrets.read(enclaveKeyAccount)
    let enclaveKEMKey = try secrets.read(enclaveKEMKeyAccount)
    let second = try store.setPassphrase(otherPasscode, for: .generate())
    #expect(try secrets.read(enclaveKeyAccount) == enclaveKey)
    #expect(try secrets.read(enclaveKEMKeyAccount) == enclaveKEMKey)

    let unlocked = try store.unlock([record, second], passphrase: passcode)
    #expect(unlocked.rootKey == rootKey)
    #expect(unlocked.upgraded == nil)
  }

  @Test func aDeviceWithoutAnEnclaveMakesVersionOneRecords() throws {
    let plain = PassVaultStore(
      vaultID: vaultID, secrets: secrets, iterations: Self.iterations, clock: nil, enclaveKeys: nil
    )
    let record = try plain.setPassphrase(passcode, for: rootKey)
    #expect(!record.slot.needsEnclaveKey)
    #expect(try secrets.read(enclaveKeyAccount) == nil)
    let unlocked = try plain.unlock([record], passphrase: passcode)
    #expect(unlocked.rootKey == rootKey)
    #expect(unlocked.upgraded == nil)
  }

  @Test func aVersionOneRecordIsMadeAgainWithTheEnclaveKey() throws {
    let plain = PassVaultStore(
      vaultID: vaultID, secrets: secrets, iterations: Self.iterations, clock: nil, enclaveKeys: nil
    )
    let old = try plain.setPassphrase(passcode, for: rootKey)

    // A wrong passcode upgrades nothing.
    #expect(throws: PassVaultStore.Error.wrongPassphrase(lockedUntil: nil)) {
      try store.unlock([old], passphrase: otherPasscode)
    }
    #expect(try secrets.read(enclaveKeyAccount) == nil)

    let unlocked = try store.unlock([old], passphrase: passcode)
    #expect(unlocked.rootKey == rootKey)
    #expect(unlocked.record == old)
    let upgraded = try #require(unlocked.upgraded)
    #expect(upgraded.slot.needsEnclaveKey)
    #expect(upgraded.secretID == old.secretID)
    #expect(upgraded.slot.id != old.slot.id)

    let again = try store.unlock([upgraded], passphrase: passcode)
    #expect(again.rootKey == rootKey)
    #expect(again.upgraded == nil)
    #expect(throws: PassVaultStore.Error.wrongPassphrase(lockedUntil: nil)) {
      try store.unlock([upgraded], passphrase: otherPasscode)
    }
  }

  @Test func aVersionTwoRecordIsMadeAgainWithTheKEMKey() throws {
    let older = PassVaultStore(
      vaultID: vaultID, secrets: secrets, iterations: Self.iterations, clock: nil, enclaveKeys: P256OnlyEnclaveKeys()
    )
    let old = try older.setPassphrase(passcode, for: rootKey)
    #expect(old.slot.needsEnclaveKey)
    #expect(!old.slot.needsEnclaveKEMKey)
    #expect(try secrets.read(enclaveKEMKeyAccount) == nil)
    // A device that can't make the ML-KEM key keeps the record as it is.
    #expect(try older.unlock([old], passphrase: passcode).upgraded == nil)

    let enclaveKey = try secrets.read(enclaveKeyAccount)
    let unlocked = try store.unlock([old], passphrase: passcode)
    #expect(unlocked.rootKey == rootKey)
    let upgraded = try #require(unlocked.upgraded)
    #expect(upgraded.slot.needsEnclaveKEMKey)
    #expect(upgraded.secretID == old.secretID)
    // It keeps the P-256 enclave key the old record was made with.
    #expect(try secrets.read(enclaveKeyAccount) == enclaveKey)

    let again = try store.unlock([upgraded], passphrase: passcode)
    #expect(again.rootKey == rootKey)
    #expect(again.upgraded == nil)
    // The old record still opens, if the new one was never saved.
    #expect(try store.unlock([old], passphrase: passcode).rootKey == rootKey)
  }

  @Test func aKEMRecordNeedsTheKEMKeyThisDeviceHolds() throws {
    let record = try store.setPassphrase(passcode, for: rootKey)
    try secrets.remove(enclaveKEMKeyAccount)
    #expect(try store.state(of: [record]) == .secretMissing)
    #expect(throws: PassVaultStore.Error.secretMissing) {
      try store.unlock([record], passphrase: passcode)
    }
    #expect(try store.lockout().failedAttempts == 0)
    try secrets.write(Data([1, 2, 3]), to: enclaveKEMKeyAccount, synced: false)
    #expect(try store.state(of: [record]) == .secretMissing)
  }

  @Test func anEnclaveRecordNeedsTheEnclaveKeyThisDeviceHolds() throws {
    let record = try store.setPassphrase(passcode, for: rootKey)
    #expect(try store.state(of: [record]) == .ready)

    // Without the enclave key, as on a device the Keychain was copied to,
    // the record can't be tried: the recovery words are needed.
    try secrets.remove(enclaveKeyAccount)
    #expect(try store.state(of: [record]) == .secretMissing)
    #expect(throws: PassVaultStore.Error.secretMissing) {
      try store.unlock([record], passphrase: passcode)
    }
    #expect(try store.lockout().failedAttempts == 0)

    // An enclave key this device can't use counts the same.
    try secrets.write(Data([1, 2, 3]), to: enclaveKeyAccount, synced: false)
    #expect(try store.state(of: [record]) == .secretMissing)
  }

  @Test func forgetsTheVault() throws {
    let record = try store.setPassphrase(passcode, for: rootKey)
    #expect(throws: PassVaultStore.Error.wrongPassphrase(lockedUntil: nil)) {
      try store.unlock([record], passphrase: otherPasscode)
    }
    try store.removeAll()
    #expect(try secrets.read(localAccount) == nil)
    #expect(try secrets.read(enclaveKeyAccount) == nil)
    #expect(try secrets.read(enclaveKEMKeyAccount) == nil)
    #expect(try secrets.read(lockoutAccount) == nil)
    #expect(try store.state(of: [record]) == .secretMissing)
  }

  @Test func aRecordThatCantBeReadDoesntMakeGuessesFree() throws {
    let record = try store.setPassphrase(passcode, for: rootKey)
    let slot = record.slot
    // What a record made to look wrong would be: far too many rounds.
    let damaged = PassVaultStore.Record(
      slot: PassVault.Slot(
        id: UUID(),
        salt: slot.salt,
        iterations: PassVault.maximumIterations + 1,
        wrappedKey: slot.wrappedKey
      ),
      secretID: record.secretID
    )

    for _ in 0..<PassVault.Lockout.freeAttempts {
      #expect(throws: PassVaultStore.Error.wrongPassphrase(lockedUntil: nil)) {
        try store.unlock([damaged, record], passphrase: otherPasscode, at: start)
      }
    }
    #expect(try store.lockout().failedAttempts == PassVault.Lockout.freeAttempts)
    #expect(try store.unlock([damaged, record], passphrase: passcode, at: start).rootKey == rootKey)
  }

  @Test func settingTheDateForwardDoesntEndTheWait() throws {
    let ticks = Ticks()
    let store = PassVaultStore(vaultID: vaultID, secrets: secrets, iterations: Self.iterations, clock: { ticks.now }, enclaveKeys: SoftwareEnclaveKeys())
    let record = try store.setPassphrase(passcode, for: rootKey)
    for _ in 0...PassVault.Lockout.freeAttempts {
      _ = try? store.unlock([record], passphrase: otherPasscode, at: start)
    }
    #expect(try store.lockedUntil(at: start) == start.addingTimeInterval(60))

    // A day later by the date, ten seconds later by the clock.
    ticks.advance(by: 10)
    let later = start.addingTimeInterval(86_400)
    #expect(try store.lockedUntil(at: later) == later.addingTimeInterval(50))
    #expect(throws: PassVaultStore.Error.lockedOut(until: later.addingTimeInterval(50))) {
      try store.unlock([record], passphrase: passcode, at: later)
    }

    ticks.advance(by: 50)
    #expect(try store.unlock([record], passphrase: passcode, at: later).rootKey == rootKey)
  }

  @Test func aRestartStartsTheWaitOver() throws {
    let ticks = Ticks()
    let store = PassVaultStore(vaultID: vaultID, secrets: secrets, iterations: Self.iterations, clock: { ticks.now }, enclaveKeys: SoftwareEnclaveKeys())
    let record = try store.setPassphrase(passcode, for: rootKey)
    for _ in 0...PassVault.Lockout.freeAttempts {
      _ = try? store.unlock([record], passphrase: otherPasscode, at: start)
    }

    ticks.restart()
    let later = start.addingTimeInterval(86_400)
    #expect(try store.lockedUntil(at: later) == later.addingTimeInterval(60))
    ticks.advance(by: 60)
    #expect(try store.lockedUntil(at: later) == nil)
  }

  // MARK: - Private methods

  private func makeStore(_ secrets: any SecretStore, policy: PassphrasePolicy = .standard) -> PassVaultStore {
    PassVaultStore(
      vaultID: vaultID, secrets: secrets, policy: policy, iterations: Self.iterations, clock: nil,
      enclaveKeys: SoftwareEnclaveKeys()
    )
  }

}

/// A clock tests move by hand.
final class Ticks: @unchecked Sendable {

  // MARK: - Private properties

  private let lock = NSLock()
  private var boot = 1
  private var uptime: TimeInterval = 1000

  // MARK: - Public properties

  var now: PassVault.Lockout.Tick {
    lock.withLock { PassVault.Lockout.Tick(bootID: "boot-\(boot)", uptime: uptime) }
  }

  // MARK: - Public methods

  func advance(by seconds: TimeInterval) {
    lock.withLock { uptime += seconds }
  }

  func restart() {
    lock.withLock {
      boot += 1
      uptime = 5
    }
  }

}
