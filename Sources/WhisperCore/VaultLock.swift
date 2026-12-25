import Foundation
import Observation
import OSLog

/// Locks a vault's root key behind a passcode, Face ID, or both, and
/// unlocks it again. An app makes one per vault and drives it: `lock()`
/// when it leaves the screen, `unlock` from its unlock screen.
///
/// With a passcode, the root key is wrapped in a `PassVaultStore` record,
/// and the `KeyVault` keeps the key only in memory: it isn't in the
/// Keychain unwrapped on this device, and locking forgets it. Face ID is
/// then an optional shortcut, through a copy of the key only biometrics
/// can read, and the passcode always works instead. The 24 recovery words
/// unlock too, and then a new passcode is chosen.
///
/// With no passcode, Face ID can still be turned on as a lock on its own:
/// a check that the device's owner is there before the app shows anything.
/// The key stays in the Keychain as usual.
///
/// A passcode belongs to one device: its secret never leaves the device,
/// and the app keeps its records there too. Each device sets its own, and
/// a passcode keeps the key out of iCloud Keychain.
@MainActor
@Observable
public final class VaultLock {

  public enum State: Equatable, Sendable {

    /// Nothing locks the vault on this device.
    case off
    case unlocked
    case locked
    /// Locked, after too many wrong passcodes: none may be tried until then.
    case lockedOut(until: Date)

  }

  public enum Error: Swift.Error, Equatable, Sendable {

    /// The vault has no key to lock, or is locked.
    case noKey
    /// No passcode is set on this device.
    case noPasscode
    /// The current passcode is needed: to change it or turn it off, or to
    /// turn Face ID unlock on.
    case passcodeNeeded
    /// - Parameter lockedUntil: When the next one may be tried, if not now.
    case wrongPasscode(lockedUntil: Date?)
    case lockedOut(until: Date)
    /// The new passcode doesn't meet the policy.
    case rejected(PassphrasePolicy.Rejection)
    /// The device has no biometrics, or none are enrolled.
    case biometricsUnavailable
    /// The enrolled biometrics changed, so the copy of the key they guarded
    /// was turned off. The passcode still unlocks.
    case biometricsChanged
    /// The copy of the key Face ID guards is of a key that has since been
    /// changed. The passcode unlocks, and brings the copy up to date.
    case biometricKeyOutOfDate
    /// The user cancelled.
    case canceled
    /// The user wasn't recognised.
    case notRecognized
    /// iCloud Keychain carries the key, so it can't be removed from this
    /// device alone.
    case syncEnabled
    /// A passcode guards the key, so it isn't stored on this device.
    case keyNotStored
    /// The vault already holds a key or has a passcode, so a passcode
    /// can't be set up for a new key here.
    case alreadySetUp
    /// The vault was told to lock, such as by the screen locking, before
    /// this finished, so it stays locked.
    case interrupted
    /// Something else went wrong, such as the Keychain.
    case failed(String)

  }

  // MARK: - Public properties

  public let vaultID: UUID

  public private(set) var state = State.off

  /// Whether a passcode locks the vault on this device.
  public private(set) var hasPasscode = false

  /// Whether the passcode is digits or a password, so the unlock screen
  /// shows the right field. Nil with no passcode.
  public private(set) var passcodeKind: PasscodeKind?

  /// With a passcode: whether Face ID unlocks too.
  public private(set) var isBiometricUnlockEnabled = false

  /// With no passcode: whether Face ID locks the app on its own.
  public private(set) var isBiometricLockEnabled = false

  /// Set after the recovery words unlocked a forgotten passcode, until a
  /// new one is set or the user skips it.
  public private(set) var needsNewPasscode = false

  /// How many times the vault has locked, so an unlock screen can offer
  /// Face ID once each time.
  public private(set) var lockCount = 0

  /// How many times the vault was told to lock, even while it was locked
  /// or had nothing to lock with yet, so work under way then can tell it
  /// came too late.
  @ObservationIgnored public private(set) var lockRequests = 0

  /// How long the app may be away before it locks. Zero locks as soon as
  /// it leaves.
  public var lockDelay: Duration

  /// How long the device may go untouched, in any app, before the vault
  /// locks, or `nil` to never lock for that. Only macOS can tell how long
  /// it's been, so elsewhere this does nothing.
  public var idleLockDelay: Duration? {
    didSet { if idleLockDelay != oldValue { restartIdleMonitor() } }
  }

  /// Called after locking forgets the key and after unlocking brings it
  /// back, for the app to reopen its data.
  @ObservationIgnored public var onKeyChange: (@MainActor () -> Void)?

  /// Says whether a key is the vault's current one, for the app that
  /// knows: Face ID then refuses to unlock with a copy of a key that was
  /// changed since, and asks for the passcode instead. With none, any
  /// copy unlocks.
  @ObservationIgnored public var isCurrentKey: (@MainActor (RootKey) -> Bool)?

  public var isLocked: Bool {
    switch state {
    case .locked, .lockedOut: true
    case .off, .unlocked: false
    }
  }

  /// Whether a passcode or Face ID locks the vault.
  public var isEnabled: Bool { state != .off }

  /// Whether Face ID unlocks: alongside the passcode, or on its own.
  public var usesBiometrics: Bool {
    hasPasscode ? isBiometricUnlockEnabled : isBiometricLockEnabled
  }

  /// Whether iCloud Keychain carries the key. Never with a passcode,
  /// which keeps the key out of the Keychain.
  public var isSyncEnabled: Bool {
    !hasPasscode && vault.isSyncEnabled
  }

  /// Whether this device's copy of the key may go into an encrypted backup
  /// of the device. Always off with a passcode, which keeps the key out
  /// of the Keychain.
  public var isBackupEnabled: Bool {
    !hasPasscode && vault.isBackupEnabled
  }

  /// What a new passcode has to meet.
  public var policy: PassphrasePolicy { passVault.policy }

  /// The biometrics this device offers right now.
  public var biometry: Biometry { availableBiometry() }

  /// The biometrics this device's hardware offers, even when they can't be
  /// used right now. Settings show a disabled option for these.
  public var supportedBiometry: Biometry {
    let available = availableBiometry()
    return available != .none ? available : hardwareBiometry()
  }

  public var lockedOutUntil: Date? {
    if case .lockedOut(let until) = state { until } else { nil }
  }

  // MARK: - Private properties

  @ObservationIgnored private let vault: KeyVault
  @ObservationIgnored private let passVault: PassVaultStore
  @ObservationIgnored private let records: any PasscodeRecordStore
  @ObservationIgnored private let biometrics: any BiometricKeyStore
  @ObservationIgnored private let secrets: any SecretStore
  @ObservationIgnored private let authenticate: @Sendable (String) async -> Bool
  @ObservationIgnored private let availableBiometry: @Sendable () -> Biometry
  @ObservationIgnored private let hardwareBiometry: @Sendable () -> Biometry
  @ObservationIgnored private let logger: Logger
  @ObservationIgnored private var leftAt: Date?
  @ObservationIgnored private var leftAtTick: PassVault.Lockout.Tick?
  @ObservationIgnored private let clock: (@Sendable () -> PassVault.Lockout.Tick?)?
  /// Whether the records and Keychain have been read once.
  @ObservationIgnored private var hasLoaded = false
  /// Whether the last read of the Keychain failed, so what is known about
  /// the lock may be out of date.
  @ObservationIgnored private var needsReload = false
  @ObservationIgnored private var biometricPromptLockCount: Int?
  @ObservationIgnored private let idleTime: (@Sendable () -> TimeInterval)?
  @ObservationIgnored private var idleMonitor: Task<Void, Never>?
  @ObservationIgnored private var systemObserver: SystemLockObserver?

  private var biometricAccount: String { "vaultlock.\(vaultID.uuidString).biometric-key" }
  private var biometricLockAccount: String { "vaultlock.\(vaultID.uuidString).biometric-lock" }

  // MARK: - Initializers

  /// Starts locked if a passcode or Face ID lock is set, and also if the
  /// Keychain can't be read to find out, such as when the app is launched
  /// in the background while the device is locked. The next `refresh` or
  /// `appDidReturn` that can read it settles the state.
  ///
  /// - Parameters:
  ///   - vault: Holds the key. With a passcode it keeps it only in memory.
  ///   - vaultID: The library, vault or app the lock guards. It never
  ///     changes, and keys the passcode's records and Keychain items.
  ///   - secrets: Where the passcode's secret, the count of wrong
  ///     passcodes and the Face ID setting are kept, normally a
  ///     `KeychainSecretStore`.
  ///   - records: Where the app keeps the passcode records.
  ///   - biometrics: Where the copy of the key for Face ID is kept,
  ///     normally a `KeychainBiometricKeyStore`.
  ///   - policy: What a new passcode has to meet.
  ///   - lockDelay: How long the app may be away before it locks.
  ///   - iterations: Only tests choose fewer.
  ///   - authenticate: Checks the device's owner is there. Only tests
  ///     replace it.
  ///   - availableBiometry: What the device offers. Only tests replace it.
  ///   - hardwareBiometry: What the device's hardware offers, even when
  ///     unavailable. Only tests replace it.
  ///   - idleTime: How long since the person last touched the device, for
  ///     `idleLockDelay`, or `nil` where that can't be told. Only tests
  ///     replace it.
  ///   - clock: Times the wait after wrong passcodes and the time away
  ///     with a clock that changing the date doesn't move. Tests that pass
  ///     their own dates give nil.
  ///   - enclaveKeys: Makes the device's enclave key, which new passcode
  ///     records also take, so a passcode can only be tried on this
  ///     device. Normally the Secure Enclave; nil leaves it out.
  ///   - systemEvents: Where the lock hears that the Mac slept, locked
  ///     its screen or hid the app, so it locks even with no window open.
  ///     Tests give their own or nil.
  ///   - logSubsystem: The app's bundle identifier, for its logs.
  public init(
    vault: KeyVault,
    vaultID: UUID,
    secrets: any SecretStore,
    records: any PasscodeRecordStore,
    biometrics: any BiometricKeyStore,
    policy: PassphrasePolicy = .standard,
    lockDelay: Duration = .zero,
    iterations: Int = PassVault.defaultIterations,
    authenticate: @escaping @Sendable (String) async -> Bool = DeviceOwnerAuthentication.authenticate,
    availableBiometry: @escaping @Sendable () -> Biometry = Biometry.current,
    hardwareBiometry: @escaping @Sendable () -> Biometry = Biometry.supported,
    idleTime: (@Sendable () -> TimeInterval)? = SystemIdleTime.provider,
    clock: (@Sendable () -> PassVault.Lockout.Tick?)? = PassVault.Lockout.Tick.system,
    enclaveKeys: (any EnclaveKeys)? = SecureEnclaveKeys(),
    systemEvents: SystemLockEvents? = .system,
    logSubsystem: String = "WhisperCore"
  ) {
    self.vault = vault
    self.vaultID = vaultID
    self.secrets = secrets
    self.records = records
    self.biometrics = biometrics
    self.lockDelay = lockDelay
    self.authenticate = authenticate
    self.availableBiometry = availableBiometry
    self.hardwareBiometry = hardwareBiometry
    self.idleTime = idleTime
    self.clock = clock
    passVault = PassVaultStore(
      vaultID: vaultID,
      secrets: secrets,
      policy: policy,
      iterations: iterations,
      clock: clock,
      enclaveKeys: enclaveKeys
    )
    logger = Logger(subsystem: logSubsystem, category: "VaultLock")
    update(locking: true)
    if let systemEvents {
      systemObserver = SystemLockObserver(lock: self, events: systemEvents)
    }
  }

  // MARK: - Public methods

  /// Reads the records and Keychain again. Call when the app returns to
  /// the foreground.
  ///
  /// With a passcode, this also deletes a copy of the key that iCloud
  /// Keychain brought here from another device since.
  ///
  /// Records that went missing never unwrap the key: it stays in memory
  /// for as long as the app runs.
  ///
  /// If the Keychain can't be read, such as while the device is locked,
  /// nothing changes: not knowing isn't taken for no lock.
  public func refresh() {
    update(locking: false)
  }

  /// Locks now, forgetting the key if a passcode guards it. An unlock still
  /// under way is discarded when it finishes.
  public func lock() {
    lockRequests += 1
    leftAt = nil
    leftAtTick = nil
    guard state == .unlocked else { return }
    lockCount += 1
    needsNewPasscode = false
    if hasPasscode {
      vault.forgetKeyInMemory()
      setLockedState()
      onKeyChange?()
    } else {
      state = .locked
    }
  }

  /// Call when the app leaves the screen. Locks now, or once it has been
  /// away for `lockDelay`.
  public func appDidLeave(at now: Date = .now) {
    if lockDelay <= .zero {
      lock()
    } else if leftAt == nil {
      leftAt = now
      leftAtTick = clock?()
    }
  }

  /// Call when the app is back on screen. Locks if it was away for
  /// `lockDelay` or longer.
  public func appDidReturn(at now: Date = .now) {
    defer {
      leftAt = nil
      leftAtTick = nil
    }
    if needsReload { update(locking: false) }
    guard let leftAt else { return }
    var away = now.timeIntervalSince(leftAt)
    // A date set back while away says nothing about how long it was.
    if away < 0 { away = .infinity }
    if let leftAtTick, let tick = clock?() {
      away = tick.bootID == leftAtTick.bootID ? max(away, tick.uptime - leftAtTick.uptime) : .infinity
    }
    if away >= Self.seconds(lockDelay) { lock() }
  }

  /// Locks if the device has gone untouched for `idleLockDelay` or longer.
  /// The lock checks this itself on macOS while `idleLockDelay` is set.
  ///
  /// - Parameter idle: How long since the person last used the device.
  public func deviceWasIdle(for idle: TimeInterval) {
    guard state == .unlocked, let idleLockDelay, idle >= Self.seconds(idleLockDelay) else { return }
    lock()
  }

  /// Whether an unlock screen should offer Face ID by itself now: once
  /// each time the vault locks, however many screens ask.
  public func takeBiometricPrompt() -> Bool {
    guard usesBiometrics, isLocked, biometricPromptLockCount != lockCount else { return false }
    biometricPromptLockCount = lockCount
    return true
  }

  /// Ends a lockout whose wait is over.
  public func refreshLockout(at now: Date = .now) {
    if case .lockedOut(let until) = state, until <= now { state = .locked }
  }

  /// Unlocks with the passcode. A wrong one is counted, and enough of them
  /// earn a wait: see `PassVault.Lockout`. Throws `interrupted`, and stays
  /// locked, if the vault was told to lock in the meantime.
  public func unlock(passcode: String, at now: Date = .now) async throws(Error) {
    if needsReload { update(locking: false) }
    guard hasPasscode else { throw .noPasscode }
    let requests = lockRequests
    let unlocked: PassVaultStore.Unlocked
    do {
      unlocked = try await open(passcode: passcode, at: now)
    } catch {
      switch error {
      case .wrongPasscode(let until?), .lockedOut(let until): state = .lockedOut(until: until)
      default: break
      }
      throw error
    }
    guard lockRequests == requests else { throw .interrupted }
    // Keeps Face ID's copy on the key the passcode opens, such as after
    // the key was changed on another device.
    try? updateBiometricCopy(with: unlocked.rootKey)
    useKey(unlocked.rootKey)
  }

  /// Unlocks with Face ID, Touch ID or Optic ID: with the copy of the key
  /// it guards when a passcode is set, or as the lock on its own. Throws
  /// `interrupted`, and stays locked, if the vault was told to lock in the
  /// meantime.
  public func unlockWithBiometrics(reason: String) async throws(Error) {
    if needsReload { update(locking: false) }
    let requests = lockRequests
    if hasPasscode {
      let key = try await readBiometricCopy(reason: reason)
      guard lockRequests == requests else { throw .interrupted }
      if let isCurrentKey, !isCurrentKey(key) { throw .biometricKeyOutOfDate }
      useKey(key)
    } else {
      guard isBiometricLockEnabled else { throw .biometricsUnavailable }
      guard await authenticate(reason) else { throw .notRecognized }
      guard lockRequests == requests else { throw .interrupted }
      if isLocked { state = .unlocked }
    }
  }

  /// Unlocks with the root key itself, from the 24 recovery words, when
  /// the passcode is forgotten. Check first that it is the vault's key.
  /// Sets `needsNewPasscode`.
  public func recover(with key: RootKey) throws(Error) {
    guard hasPasscode else { throw .noPasscode }
    needsNewPasscode = true
    useKey(key)
  }

  /// Leaves the forgotten passcode as it is after recovering, for now.
  public func skipNewPasscode() {
    needsNewPasscode = false
  }

  /// Checks a passcode without unlocking, before something that needs it
  /// later, such as changing the key. A wrong one is counted.
  public func verify(passcode: String, at now: Date = .now) async throws(Error) {
    guard hasPasscode else { throw .noPasscode }
    _ = try await open(passcode: passcode, at: now)
  }

  /// Checks for the face or finger that unlocks beside the passcode,
  /// without unlocking: the other way to confirm something that takes the
  /// passcode, for a user who forgot it. Unlike a check of the device's
  /// owner, the device's own passcode can't stand in for it.
  public func verifyWithBiometrics(reason: String) async throws(Error) {
    guard hasPasscode else { throw .noPasscode }
    _ = try await readBiometricCopy(reason: reason)
  }

  /// Sets the passcode, or changes it, for the key the vault holds now.
  /// Changing it takes the current one, which is checked first, unless
  /// the recovery words just unlocked a forgotten one.
  ///
  /// Setting the first one takes the key out of the Keychain, and out of
  /// iCloud Keychain if it was there. The passcode's secret never leaves
  /// this device. A Face ID lock becomes Face ID unlock. If the key can't
  /// be taken out, no passcode is set: one that guards nothing would only
  /// look safe. Changing it replaces every record the old one opened here.
  public func setPasscode(_ passcode: String, current: String? = nil) async throws(Error) {
    guard let key = vault.key else { throw .noKey }
    let requests = lockRequests
    do {
      try passVault.policy.check(passcode)
    } catch {
      throw .rejected(error)
    }
    let hadPasscode = hasPasscode
    if hadPasscode, !needsNewPasscode {
      guard let current else { throw .passcodeNeeded }
      _ = try await open(passcode: current, at: .now)
    }
    let store = passVault
    var firstRecord: PassVaultStore.Record?
    do {
      let record = try await Task.detached { try store.setPassphrase(passcode, for: key) }.value
      let old = try passVault.openableRecords(records.passcodeRecords().map(\.record))
      try records.replacePasscodeRecords(old, with: PasscodeRecord(record: record, kind: PasscodeKind(of: passcode)))
      if !hadPasscode { firstRecord = record }
      if needsNewPasscode {
        try passVault.resetLockout()
      }
      if !hadPasscode {
        try vault.keepKeyInMemoryOnly()
        if isBiometricLockEnabled {
          try biometrics.save(key.rawData, to: biometricAccount)
          try secrets.remove(biometricLockAccount)
          isBiometricLockEnabled = false
        }
      }
    } catch {
      if let firstRecord { takeBack(firstRecord) }
      throw Self.map(error)
    }
    needsNewPasscode = false
    update(locking: false)
    // Told to lock while there was nothing to lock with yet.
    if lockRequests != requests { lock() }
  }

  /// Sets the first passcode on a device that has no key yet, for a key
  /// just created or entered, such as during setup or recovery. The key is
  /// never written to the device or iCloud Keychain: the vault keeps it
  /// only in memory from the start, wrapped in a new passcode record, and
  /// is left unlocked. Without a passcode, give the key to
  /// `KeyVault.setKey` instead.
  ///
  /// `onKeyChange` isn't called: the app saves what goes with the new key
  /// and reopens its data itself. It then calls `lock()` if `lockRequests`
  /// went up in the meantime, such as when the user left the app.
  public func setPasscode(_ passcode: String, for key: RootKey) async throws(Error) {
    guard !hasPasscode, vault.key == nil else { throw .alreadySetUp }
    do {
      try passVault.policy.check(passcode)
    } catch {
      throw .rejected(error)
    }
    let store = passVault
    do {
      let record = try await Task.detached { try store.setPassphrase(passcode, for: key) }.value
      // A key may have arrived while the record was being made.
      guard !hasPasscode, vault.key == nil else { throw Error.alreadySetUp }
      try vault.keepKeyInMemoryOnly()
      let old = try passVault.openableRecords(records.passcodeRecords().map(\.record))
      try records.replacePasscodeRecords(old, with: PasscodeRecord(record: record, kind: PasscodeKind(of: passcode)))
    } catch {
      if vault.isKeyInMemoryOnly, vault.key == nil {
        // Back to reading the Keychain, which has no key.
        try? vault.keepKeyInKeychain()
      }
      throw Self.map(error)
    }
    vault.useKeyInMemory(key)
    update(locking: false)
  }

  /// Turns the passcode off on this device, putting the key back in the
  /// Keychain on this device only. Face ID unlock becomes a Face ID lock.
  ///
  /// - Parameter passcode: The current passcode, which is checked first.
  public func removePasscode(passcode: String, at now: Date = .now) async throws(Error) {
    guard hasPasscode else { return }
    guard vault.key != nil else { throw .noKey }
    _ = try await open(passcode: passcode, at: now)
    // Locked in the meantime: the record is then all that has the key.
    guard vault.key != nil else { throw .interrupted }
    do {
      let old = try passVault.openableRecords(records.passcodeRecords().map(\.record))
      // The key goes back in the Keychain before anything that opens it
      // is deleted.
      try vault.keepKeyInKeychain()
      if isBiometricUnlockEnabled {
        try secrets.write(Data([1]), to: biometricLockAccount, synced: false)
      }
      try biometrics.remove(biometricAccount)
      try records.replacePasscodeRecords(old, with: nil)
      try passVault.removeAll()
    } catch {
      throw Self.map(error)
    }
    update(locking: false)
  }

  /// Turns Face ID on or off: as a way to unlock beside the passcode, or
  /// as the lock on its own. Turning it on checks the owner first.
  ///
  /// - Parameter passcode: The current passcode, needed to turn Face ID
  ///   unlock on while a passcode is set: otherwise anyone holding the
  ///   unlocked app and the device passcode could add their own face.
  public func setBiometricsEnabled(_ enabled: Bool, reason: String, passcode: String? = nil) async throws(Error) {
    if enabled, hasPasscode {
      guard biometry != .none else { throw .biometricsUnavailable }
      guard let passcode else { throw .passcodeNeeded }
      _ = try await open(passcode: passcode, at: .now)
    }
    do {
      if enabled {
        guard biometry != .none else { throw Error.biometricsUnavailable }
        guard await authenticate(reason) else { throw Error.notRecognized }
        if hasPasscode {
          guard let key = vault.key else { throw Error.noKey }
          try biometrics.save(key.rawData, to: biometricAccount)
          isBiometricUnlockEnabled = true
        } else {
          try secrets.write(Data([1]), to: biometricLockAccount, synced: false)
          isBiometricLockEnabled = true
          if state == .off { state = .unlocked }
        }
      } else if hasPasscode {
        try biometrics.remove(biometricAccount)
        isBiometricUnlockEnabled = false
      } else {
        try secrets.remove(biometricLockAccount)
        isBiometricLockEnabled = false
        state = .off
      }
    } catch {
      throw Self.map(error)
    }
  }

  /// Adds the key to iCloud Keychain, or removes it from there. Refused
  /// with a passcode, which keeps the key out of the Keychain.
  public func setSyncEnabled(_ enabled: Bool) throws(Error) {
    guard !hasPasscode else { throw .keyNotStored }
    do {
      try vault.setSyncEnabled(enabled)
    } catch {
      throw Self.map(error)
    }
  }

  /// Puts a new key behind the passcode, after the app changed the key or
  /// took one changed on another device. Checks the passcode first.
  public func rewrap(to newKey: RootKey, passcode: String, at now: Date = .now) async throws(Error) {
    guard hasPasscode else { throw .noPasscode }
    let store = passVault
    do {
      let all = try records.passcodeRecords().map(\.record)
      _ = try await open(passcode: passcode, at: now)
      let record = try await Task.detached { try store.setPassphrase(passcode, for: newKey) }.value
      let old = try passVault.openableRecords(all)
      try records.replacePasscodeRecords(old, with: PasscodeRecord(record: record, kind: PasscodeKind(of: passcode)))
      try updateBiometricCopy(with: newKey)
    } catch {
      throw Self.map(error)
    }
    update(locking: false)
  }

  /// Lets this device's copy of the key go into encrypted backups of the
  /// device, or keeps it on this device only. Refused with a passcode.
  public func setBackupEnabled(_ enabled: Bool) throws(Error) {
    guard !hasPasscode else { throw .keyNotStored }
    do {
      try vault.setBackupEnabled(enabled)
    } catch {
      throw Self.map(error)
    }
  }

  /// Removes the key from this device, for a user who keeps the recovery
  /// phrase: the key, the previous key, this device's passcode records,
  /// secret and count of wrong passcodes, the Face ID copy and the Face ID
  /// lock. The
  /// recovery phrase brings the key back. Refused while iCloud Keychain
  /// sync is on, and never touches anything synced, so the other devices
  /// are left as they are.
  public func deleteLocalKey() throws(Error) {
    guard !isSyncEnabled else { throw .syncEnabled }
    do {
      try removeOwnRecords()
      try passVault.removeAll()
      try biometrics.remove(biometricAccount)
      try secrets.remove(biometricLockAccount)
      try vault.deleteLocalKey()
    } catch {
      throw Self.map(error)
    }
    needsNewPasscode = false
    update(locking: false)
  }

  /// Forgets the lock on this device: the passcode's records and secret,
  /// the count of wrong passcodes, the Face ID copy and the Face ID lock.
  /// For starting over after the key was lost.
  public func reset() throws(Error) {
    do {
      if vault.isKeyInMemoryOnly {
        // Nothing guards the key from here on.
        try vault.keepKeyInKeychain()
      }
      try removeOwnRecords()
      try passVault.removeAll()
      try biometrics.remove(biometricAccount)
      try secrets.remove(biometricLockAccount)
    } catch {
      throw Self.map(error)
    }
    needsNewPasscode = false
    update(locking: false)
  }

  // MARK: - Private methods

  private static func map(_ error: any Swift.Error) -> Error {
    switch error {
    case let error as Error:
      return error
    case let error as PassVaultStore.Error:
      switch error {
      case .rejected(let rejection): return .rejected(rejection)
      case .noPassphrase, .secretMissing: return .noPasscode
      case .lockedOut(let until): return .lockedOut(until: until)
      case .wrongPassphrase(let until): return .wrongPasscode(lockedUntil: until)
      }
    case let error as PassVault.Error:
      return .failed(String(describing: error))
    case let error as BiometricKeyStoreError:
      return error == .canceled ? .canceled : .notRecognized
    case let error as KeyVault.Error:
      switch error {
      case .keptInMemoryOnly: return .keyNotStored
      case .syncEnabled: return .syncEnabled
      }
    default:
      return .failed(String(describing: error))
    }
  }

  private static func seconds(_ duration: Duration) -> TimeInterval {
    Double(duration.components.seconds) + Double(duration.components.attoseconds) * 1e-18
  }

  /// Opens whichever record the passcode fits, off the main actor: each
  /// record tried takes about a third of a second.
  ///
  /// A record made before this device had an enclave key is replaced by
  /// one that takes it, keeping its kind and date.
  private func open(passcode: String, at now: Date) async throws(Error) -> PassVaultStore.Unlocked {
    let store = passVault
    let unlocked: PassVaultStore.Unlocked
    let stored: [PasscodeRecord]
    do {
      stored = try records.passcodeRecords()
      let all = stored.map(\.record)
      unlocked = try await Task.detached { try store.unlock(all, passphrase: passcode, at: now) }.value
    } catch {
      throw Self.map(error)
    }
    if let upgraded = unlocked.upgraded, let old = stored.first(where: { $0.record == unlocked.record }) {
      do {
        try records.replacePasscodeRecords(
          [old.record],
          with: PasscodeRecord(record: upgraded, kind: old.kind, createdAt: old.createdAt)
        )
      } catch {
        // The old record still opens: the next unlock tries again.
        logger.error("Failed to upgrade a passcode record: \(String(describing: error), privacy: .public)")
      }
    }
    return unlocked
  }

  /// Checks how long the device has been idle while `idleLockDelay` is
  /// set: when it could next reach the delay, or a whole delay later once
  /// it has (the person is back by then if they unlocked).
  private func restartIdleMonitor() {
    idleMonitor?.cancel()
    idleMonitor = nil
    guard let idleLockDelay, idleLockDelay > .zero, let idleTime else { return }
    let delay = Self.seconds(idleLockDelay)
    idleMonitor = Task { [weak self] in
      while !Task.isCancelled {
        let idle = idleTime()
        guard let self else { return }
        self.deviceWasIdle(for: idle)
        let wait = idle < delay ? delay - idle : delay
        try? await Task.sleep(for: .seconds(max(wait, 1)), tolerance: .seconds(1))
      }
    }
  }

  /// Takes back the first passcode's record after the key couldn't be taken
  /// out of the Keychain. The key goes back there first, so if that fails
  /// too, the passcode stays.
  private func takeBack(_ record: PassVaultStore.Record) {
    do {
      try vault.keepKeyInKeychain()
      try records.replacePasscodeRecords([record], with: nil)
    } catch {
      logger.error("Failed to take a new passcode back: \(String(describing: error), privacy: .public)")
    }
    update(locking: false)
  }

  /// Reads the copy of the key that Face ID guards beside a passcode.
  private func readBiometricCopy(reason: String) async throws(Error) -> RootKey {
    guard isBiometricUnlockEnabled else { throw .biometricsUnavailable }
    let data: Data?
    do {
      data = try await biometrics.read(biometricAccount, reason: reason)
    } catch {
      throw Self.map(error)
    }
    guard let data, let key = RootKey(data: data) else {
      // The enrolled biometrics changed, and the copy no longer opens.
      try? biometrics.remove(biometricAccount)
      isBiometricUnlockEnabled = false
      throw .biometricsChanged
    }
    return key
  }

  /// Saves `key` as the copy Face ID guards, if there still is one. Adding
  /// a face or finger voids the copy, and a new one would open to it, so
  /// that is looked at right before, not taken from the last refresh.
  private func updateBiometricCopy(with key: RootKey) throws {
    isBiometricUnlockEnabled = isBiometricUnlockEnabled && biometrics.contains(biometricAccount)
    guard isBiometricUnlockEnabled else { return }
    try biometrics.save(key.rawData, to: biometricAccount)
  }

  private func useKey(_ key: RootKey) {
    vault.useKeyInMemory(key)
    state = .unlocked
    onKeyChange?()
  }

  private func update(locking: Bool) {
    let all: [PasscodeRecord]
    let openable: [PassVaultStore.Record]
    let storedBiometricLock: Bool
    do {
      all = try records.passcodeRecords()
      openable = try passVault.openableRecords(all.map(\.record))
      storedBiometricLock = try secrets.read(biometricLockAccount) != nil
    } catch {
      // The Keychain can't be read, such as while the device is locked.
      // That isn't the same as no lock: what was known stands, and before
      // anything is known the vault counts as locked.
      logger.error("Failed to read the lock from the Keychain: \(String(describing: error), privacy: .public)")
      needsReload = true
      if !hasLoaded, state == .off { state = .locked }
      return
    }
    // The first read that works is the launch, however late it comes.
    let locking = locking || !hasLoaded
    hasLoaded = true
    needsReload = false

    let hadPasscode = hasPasscode
    hasPasscode = !openable.isEmpty
    passcodeKind = all.first { openable.contains($0.record) }?.kind
    if hasPasscode {
      updateWithPasscode(locking: locking)
    } else {
      updateWithoutPasscode(locking: locking, hadPasscode: hadPasscode, storedBiometricLock: storedBiometricLock)
    }
  }

  private func updateWithPasscode(locking: Bool) {
    // Every time, not just at launch: a copy may have been left behind, or
    // arrived through iCloud Keychain from a device with no passcode.
    do {
      if vault.isKeyInMemoryOnly {
        try vault.deleteStoredCopies()
      } else {
        try vault.keepKeyInMemoryOnly()
      }
    } catch {
      logger.error("Failed to take the key out of the Keychain: \(String(describing: error), privacy: .public)")
    }
    isBiometricUnlockEnabled = biometrics.contains(biometricAccount)
    if isBiometricLockEnabled || ((try? secrets.read(biometricLockAccount)) ?? nil) != nil {
      try? secrets.remove(biometricLockAccount)
      isBiometricLockEnabled = false
    }
    if locking, vault.key != nil {
      vault.forgetKeyInMemory()
      onKeyChange?()
    }
    if vault.key != nil {
      if state != .unlocked { state = .unlocked }
    } else {
      setLockedState()
    }
  }

  private func updateWithoutPasscode(locking: Bool, hadPasscode: Bool, storedBiometricLock: Bool) {
    if vault.isKeyInMemoryOnly {
      do {
        if vault.key == nil {
          // Back to reading the Keychain. Nothing is written.
          try vault.keepKeyInKeychain()
        } else if hadPasscode {
          // The records that opened here are gone. The key isn't
          // unwrapped on that alone: it stays in memory while the app
          // runs.
          logger.notice("The passcode records are gone: keeping the key in memory only")
        }
      } catch {
        logger.error("Failed to put the key back in the Keychain: \(String(describing: error), privacy: .public)")
      }
    }
    if hadPasscode || isBiometricUnlockEnabled || biometrics.contains(biometricAccount) {
      try? biometrics.remove(biometricAccount)
    }
    isBiometricUnlockEnabled = false
    needsNewPasscode = false
    isBiometricLockEnabled = storedBiometricLock
    if !isBiometricLockEnabled {
      state = .off
    } else if locking || state == .off {
      // A lock found where none was known starts locked.
      state = .locked
    } else if case .lockedOut = state {
      state = .locked
    }
  }

  private func setLockedState(at now: Date = .now) {
    let until = (try? passVault.lockedUntil(at: now)) ?? nil
    state = until.map { .lockedOut(until: $0) } ?? .locked
  }

  /// Removes the records this device's secret opens, before the secret
  /// goes and they can't be told apart.
  private func removeOwnRecords() throws {
    let own = try passVault.openableRecords(records.passcodeRecords().map(\.record))
    try records.replacePasscodeRecords(own, with: nil)
  }

}
