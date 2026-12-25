import CryptoKit
import Foundation

/// One vault's passphrase, from setting it to unlocking with it: the
/// Keychain secret and the count of wrong guesses.
///
/// The app keeps the `Record`s this hands back on the device. A record
/// opens only with the secret it was made with, which never leaves the
/// device: each device makes its own, after the 24 recovery words are
/// entered there.
///
/// A vault can have more than one record. A second passphrase can open a
/// second root key, such as a decoy library's.
///
/// Where the device has a Secure Enclave, new records are version 3 slots
/// that also take this device's two enclave keys, kept beside the secret,
/// so a passphrase can only be tried here. Where it can make only the
/// P-256 one, they are version 2. An older record is made again as the
/// newest version the device can make the next time its passphrase opens
/// it: see `Unlocked.upgraded`.
///
/// Stretching a passphrase takes about a third of a second for each record
/// tried, so `setPassphrase` and `unlock` belong off the main actor.
public struct PassVaultStore: Sendable {

  /// One passphrase is tried at a time, across every store in the app, so
  /// two tried at once can't both be counted as one.
  private static let unlocking = NSLock()

  /// A slot, and which secret it was made with.
  public struct Record: Codable, Equatable, Sendable {

    // MARK: - Public properties

    public let slot: PassVault.Slot
    /// Names the secret without giving anything away about it.
    public let secretID: Data

    // MARK: - Initializers

    public init(slot: PassVault.Slot, secretID: Data) {
      self.slot = slot
      self.secretID = secretID
    }

  }

  /// Where this device is with a vault's passphrase.
  public enum State: Equatable, Sendable {

    /// No passphrase has been set.
    case noPassphrase
    /// A passphrase was set, but this device holds no secret that opens
    /// it. The 24 recovery words are needed here.
    case secretMissing
    /// Too many wrong passphrases: none may be tried until then.
    case lockedOut(until: Date)
    case ready

  }

  public enum Error: Swift.Error, Equatable, Sendable {

    /// The new passphrase doesn't meet the policy.
    case rejected(PassphrasePolicy.Rejection)
    case noPassphrase
    case secretMissing
    case lockedOut(until: Date)
    /// - Parameter lockedUntil: When the next one may be tried, if not now.
    case wrongPassphrase(lockedUntil: Date?)

  }

  /// What a right passphrase opens.
  public struct Unlocked: Sendable {

    // MARK: - Public properties

    public let rootKey: RootKey
    /// The record the passphrase opened.
    public let record: Record

    /// The same root key and passphrase as a new record of a later
    /// version, when `record` was made without an enclave key this device
    /// now has to give. Keep it in place of `record`.
    public let upgraded: Record?
  }

  // MARK: - Public static properties

  public static let secretIDByteCount = 8

  // MARK: - Private static properties

  private static let secretIDInfo = Data("tapmoko/v1/passvault.secret-id".utf8)

  // MARK: - Public properties

  public let vaultID: UUID

  /// What a new passphrase has to meet.
  public let policy: PassphrasePolicy

  // MARK: - Private properties

  private let secrets: any SecretStore
  private let iterations: Int
  private let clock: (@Sendable () -> PassVault.Lockout.Tick?)?
  private let enclaveKeys: (any EnclaveKeys)?
  private var secretAccount: String {
    "passvault.\(vaultID.uuidString).secret.local"
  }

  private var lockoutAccount: String {
    "passvault.\(vaultID.uuidString).lockout"
  }

  private var enclaveKeyAccount: String {
    "passvault.\(vaultID.uuidString).enclave-key.local"
  }

  private var enclaveKEMKeyAccount: String {
    "passvault.\(vaultID.uuidString).enclave-kem-key.local"
  }

  // MARK: - Initializers

  /// - Parameters:
  ///   - vaultID: The library, vault or app the passphrase guards. It
  ///     never changes.
  ///   - secrets: Where the secret is kept, normally a
  ///     `KeychainSecretStore`.
  ///   - iterations: Only tests choose fewer.
  ///   - clock: Times the wait after wrong passphrases with a clock that
  ///     changing the date doesn't move. Tests that pass their own dates
  ///     give nil, and the wait goes by those dates alone.
  ///   - enclaveKeys: Makes the device's enclave keys for new records,
  ///     normally the Secure Enclave. Nil makes version 1 records only.
  public init(
    vaultID: UUID,
    secrets: any SecretStore,
    policy: PassphrasePolicy = .standard,
    iterations: Int = PassVault.defaultIterations,
    clock: (@Sendable () -> PassVault.Lockout.Tick?)? = PassVault.Lockout.Tick.system,
    enclaveKeys: (any EnclaveKeys)? = SecureEnclaveKeys()
  ) {
    self.vaultID = vaultID
    self.secrets = secrets
    self.policy = policy
    self.iterations = iterations
    self.clock = clock
    self.enclaveKeys = enclaveKeys
  }

  // MARK: - Public methods

  /// The name a secret goes by in a record: the first 8 bytes of
  /// HKDF-SHA512 of the secret, with the info
  /// `"tapmoko/v1/passvault.secret-id"`.
  public static func secretID(of secret: Data) -> Data {
    let derived = HKDF<SHA512>.deriveKey(
      inputKeyMaterial: SymmetricKey(data: secret),
      salt: Data(),
      info: secretIDInfo,
      outputByteCount: 32
    )
    return derived.withUnsafeBytes { Data($0.prefix(secretIDByteCount)) }
  }

  public func state(of records: [Record], at now: Date = .now) throws -> State {
    guard !records.isEmpty else { return .noPassphrase }
    guard try !openable(records).isEmpty else { return .secretMissing }
    if let until = try lockedUntil(at: now) { return .lockedOut(until: until) }
    return .ready
  }

  /// When the next passphrase may be tried on this device, or nil if one
  /// may be tried now. A wait the device restarted during starts over.
  public func lockedUntil(at now: Date = .now) throws -> Date? {
    let tick = clock?()
    return try settledLockout(at: now, tick: tick).lockedUntil(at: now, tick: tick)
  }

  /// The record of wrong passphrases on this device.
  public func lockout() throws -> PassVault.Lockout {
    guard let data = try secrets.read(lockoutAccount) else { return PassVault.Lockout() }
    // Only this type writes it, so anything unreadable is treated as none.
    return (try? JSONDecoder().decode(PassVault.Lockout.self, from: data)) ?? PassVault.Lockout()
  }

  /// The records this device holds a secret for: the ones a right
  /// passphrase can open here.
  public func openableRecords(_ records: [Record]) throws -> [Record] {
    try openable(records).map(\.record)
  }

  /// Forgets the count of wrong passphrases on this device, such as after
  /// the 24 recovery words were entered instead.
  public func resetLockout() throws {
    try secrets.remove(lockoutAccount)
  }

  /// Puts `rootKey` behind a passphrase, making a record to keep.
  ///
  /// Uses the secret this device holds, or makes one that stays on this
  /// device.
  ///
  /// To change a passphrase, unlock with the old one, call this with the
  /// new one, and replace the old record with the new.
  public func setPassphrase(_ passphrase: String, for rootKey: RootKey) throws -> Record {
    do {
      try policy.check(passphrase)
    } catch {
      throw Error.rejected(error)
    }
    let secret: Data
    if let held = try heldSecret() {
      secret = held
    } else {
      secret = PassVault.makeSecret()
      try write(secret: secret)
    }
    let enclaveKey = try enclaveKeyForNewRecord()
    return try makeRecord(
      rootKey, passphrase: passphrase, secret: secret,
      enclaveKey: enclaveKey, enclaveKEMKey: enclaveKey == nil ? nil : enclaveKEMKeyForNewRecord()
    )
  }

  /// Opens whichever record the passphrase fits.
  ///
  /// A wrong passphrase is counted, and enough of them earn a wait: see
  /// `PassVault.Lockout`.
  public func unlock(_ records: [Record], passphrase: String, at now: Date = .now) throws -> Unlocked {
    Self.unlocking.lock()
    defer { Self.unlocking.unlock() }

    guard !records.isEmpty else { throw Error.noPassphrase }
    let candidates = try openable(records)
    guard !candidates.isEmpty else { throw Error.secretMissing }
    let tick = clock?()
    let before = try settledLockout(at: now, tick: tick)
    if let until = before.lockedUntil(at: now, tick: tick) { throw Error.lockedOut(until: until) }

    // Counted before trying, so stopping the app mid-guess doesn't make
    // the guess free.
    var counted = before
    counted.recordFailure(at: now, tick: tick)
    try write(counted)

    var triedOne = false
    var unreadable: (any Swift.Error)?
    for (record, secret, enclaveKey, enclaveKEMKey) in candidates {
      let rootKey: RootKey
      do {
        rootKey = try PassVault.unlock(
          record.slot, passphrase: passphrase, secret: secret, vaultID: vaultID,
          enclaveKey: enclaveKey, enclaveKEMKey: enclaveKEMKey
        )
      } catch PassVault.Error.wrongPassphraseOrDamaged {
        triedOne = true
        continue
      } catch {
        // The record itself can't be read. The others are still tried,
        // and it never makes a guess at them free.
        unreadable = unreadable ?? error
        continue
      }
      try secrets.remove(lockoutAccount)
      var upgraded: Record?
      if !record.slot.needsEnclaveKEMKey, let enclaveKey = try? enclaveKeyForNewRecord() {
        let enclaveKEMKey = enclaveKEMKeyForNewRecord()
        if enclaveKEMKey != nil || !record.slot.needsEnclaveKey {
          // Best effort: the old record still opens if this fails.
          upgraded = try? makeRecord(
            rootKey, passphrase: passphrase, secret: secret, enclaveKey: enclaveKey, enclaveKEMKey: enclaveKEMKey
          )
        }
      }
      return Unlocked(rootKey: rootKey, record: record, upgraded: upgraded)
    }
    if !triedOne, let unreadable {
      // Not a guess: there was nothing to try it on.
      try write(before)
      throw unreadable
    }
    throw Error.wrongPassphrase(lockedUntil: counted.lockedUntil(at: now, tick: tick))
  }

  /// Forgets the vault on this device: its secret, its enclave keys and
  /// its count of wrong passphrases.
  public func removeAll() throws {
    try secrets.remove(secretAccount)
    try secrets.remove(enclaveKeyAccount)
    try secrets.remove(enclaveKEMKeyAccount)
    try secrets.remove(lockoutAccount)
  }

  // MARK: - Private methods

  private func heldSecret() throws -> Data? {
    try secrets.read(secretAccount)
  }

  private func write(secret: Data) throws {
    try secrets.write(secret, to: secretAccount, synced: false)
  }

  /// The count of wrong passphrases stays on the device it was counted on.
  private func write(_ lockout: PassVault.Lockout) throws {
    try secrets.write(JSONEncoder().encode(lockout), to: lockoutAccount, synced: false)
  }

  /// The record of wrong passphrases, with a wait the device restarted
  /// during started over and saved.
  private func settledLockout(at now: Date, tick: PassVault.Lockout.Tick?) throws -> PassVault.Lockout {
    var lockout = try lockout()
    if lockout.waitWasInterrupted(tick: tick) {
      lockout.restartWait(at: now, tick: tick)
      try write(lockout)
    }
    return lockout
  }

  private func makeRecord(
    _ rootKey: RootKey,
    passphrase: String,
    secret: Data,
    enclaveKey: (any EnclaveKey)?,
    enclaveKEMKey: (any EnclaveKEMKey)?
  ) throws -> Record {
    let slot = try PassVault.lock(
      rootKey, passphrase: passphrase, secret: secret, vaultID: vaultID, iterations: iterations,
      enclaveKey: enclaveKey, enclaveKEMKey: enclaveKEMKey
    )
    return Record(slot: slot, secretID: Self.secretID(of: secret))
  }

  /// The enclave key this device holds for the vault, or nil if it holds
  /// none it can use.
  private func heldEnclaveKey() throws -> (any EnclaveKey)? {
    guard let enclaveKeys, let data = try secrets.read(enclaveKeyAccount) else { return nil }
    return try? enclaveKeys.key(from: data)
  }

  /// The enclave key a new record is made with: the one this device holds,
  /// or a new one. Nil where the device can't make one.
  private func enclaveKeyForNewRecord() throws -> (any EnclaveKey)? {
    guard let enclaveKeys, enclaveKeys.isAvailable else { return nil }
    if let held = try heldEnclaveKey() { return held }
    let (key, data) = try enclaveKeys.makeKey()
    try secrets.write(data, to: enclaveKeyAccount, synced: false)
    return key
  }

  /// The ML-KEM enclave key this device holds for the vault, or nil if it
  /// holds none it can use.
  private func heldEnclaveKEMKey() throws -> (any EnclaveKEMKey)? {
    guard let enclaveKeys, let data = try secrets.read(enclaveKEMKeyAccount) else { return nil }
    return try? enclaveKeys.kemKey(from: data)
  }

  /// The ML-KEM enclave key a new record is made with: the one this
  /// device holds, or a new one. Nil where the device can't make one, or
  /// it can't be kept: the record is then made without.
  private func enclaveKEMKeyForNewRecord() -> (any EnclaveKEMKey)? {
    guard let enclaveKeys, enclaveKeys.isAvailable else { return nil }
    if let held = try? heldEnclaveKEMKey() { return held }
    guard let (key, data) = try? enclaveKeys.makeKEMKey(),
          (try? secrets.write(data, to: enclaveKEMKeyAccount, synced: false)) != nil else { return nil }
    return key
  }

  /// The records this device can open: made with the secret it holds, and
  /// from version 2, with the enclave keys it holds. Each comes with them.
  private func openable(
    _ records: [Record]
  ) throws -> [(record: Record, secret: Data, enclaveKey: (any EnclaveKey)?, enclaveKEMKey: (any EnclaveKEMKey)?)] {
    guard let secret = try heldSecret() else { return [] }
    let id = Self.secretID(of: secret)
    let mine = records.filter { $0.secretID == id }
    let enclaveKey = mine.contains { $0.slot.needsEnclaveKey } ? try heldEnclaveKey() : nil
    let enclaveKEMKey = mine.contains { $0.slot.needsEnclaveKEMKey } ? try heldEnclaveKEMKey() : nil
    return mine
      .filter { !$0.slot.needsEnclaveKey || enclaveKey != nil }
      .filter { !$0.slot.needsEnclaveKEMKey || enclaveKEMKey != nil }
      .map { ($0, secret, enclaveKey, enclaveKEMKey) }
  }

}
