import CommonCrypto
import CryptoKit
import Foundation

/// Keeps a root key behind something the user types: a numeric passcode or
/// a longer alphanumeric password.
///
/// The root key is wrapped with AES-256-GCM under an unlock key made from
/// the passphrase, stretched with PBKDF2-HMAC-SHA512 so each guess costs
/// something, and a 256-bit secret the app keeps in the Keychain. The
/// passphrase alone is never enough: without the secret there are 2^256
/// keys to try, however short the passphrase.
///
/// The secret sits in the same Keychain as everything else, so on its own
/// it doesn't help against someone who takes the Keychain's contents off
/// the device. Version 2 slots therefore also mix in a key agreement with
/// an `EnclaveKey`, which on a real device lives in the Secure Enclave:
/// every guess then has to be made on this device, at its pace. Version 3
/// slots mix in a second secret as well, sealed to an `EnclaveKEMKey`, so
/// that still holds against a quantum computer. Version 1 and 2 slots,
/// made where the device couldn't do better or before version 3, still
/// open.
///
/// The result is a `Slot` the app stores beside its data. A slot holds
/// nothing that says whether a passphrase is right short of trying to open
/// it. The 24 recovery words are the root key itself, so they open the data
/// with no slot, passphrase or secret.
///
/// What is written here is read back for as long as the data exists. A
/// change to any of it needs a new version, with this one still opened.
public enum PassVault {

  public enum Error: Swift.Error, Equatable, Sendable {
    /// There is nothing to open.
    case malformed
    /// Wrapped by a later version, in a way this one doesn't know.
    case unknownVersion
    /// The passphrase or secret is wrong, or the slot was changed or moved
    /// after it was made.
    case wrongPassphraseOrDamaged
    /// The system couldn't stretch the passphrase, or was asked to with
    /// values that didn't come from here.
    case keyDerivationFailed
    /// The slot was made with an `EnclaveKey`, and none was given.
    case enclaveKeyNeeded
  }

  /// A root key, wrapped under one passphrase.
  public struct Slot: Codable, Equatable, Sendable {

    // MARK: - Public properties

    /// The slot's identity. The key is wrapped to it, so a slot copied
    /// over another one doesn't open.
    public let id: UUID
    /// Random bytes the passphrase is stretched with.
    public let salt: Data
    /// How many rounds of PBKDF2 the passphrase is put through. Recorded
    /// per slot so a later version can use more without losing this one.
    public let iterations: Int
    /// The version byte, then from version 2 the public key the enclave
    /// key agreed with, then for version 3 the secret encapsulated to the
    /// enclave's ML-KEM key, then the root key as AES-256-GCM sealed it.
    public let wrappedKey: Data

    /// Whether opening the slot takes an `EnclaveKey`.
    public var needsEnclaveKey: Bool {
      wrappedKey.first == PassVault.enclaveVersion || needsEnclaveKEMKey
    }

    /// Whether opening the slot takes an `EnclaveKEMKey` too.
    public var needsEnclaveKEMKey: Bool {
      wrappedKey.first == PassVault.enclaveKEMVersion
    }

    // MARK: - Initializers

    public init(id: UUID, salt: Data, iterations: Int, wrappedKey: Data) {
      self.id = id
      self.salt = salt
      self.iterations = iterations
      self.wrappedKey = wrappedKey
    }

  }

  /// A device's record of wrong passphrases, and the wait each one earns.
  ///
  /// It slows down someone trying passphrases on the unlock screen. It is
  /// no defence against someone who has taken the Keychain's contents off
  /// the device: that is what a longer passphrase is for.
  public struct Lockout: Codable, Equatable, Sendable {

    /// A reading of a clock that changing the date doesn't move: how long
    /// the device has been running since it started, sleep included, and
    /// which start that was.
    public struct Tick: Codable, Equatable, Sendable {

      // MARK: - Public properties

      /// Names one run of the device, from start to shutdown.
      public let bootID: String
      /// Seconds since the device started.
      public let uptime: TimeInterval

      // MARK: - Initializers

      public init(bootID: String, uptime: TimeInterval) {
        self.bootID = bootID
        self.uptime = uptime
      }

      // MARK: - Public methods

      /// The system's reading, or nil if it can't be had.
      public static func system() -> Tick? {
        var size = 0
        guard sysctlbyname("kern.bootsessionuuid", nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctlbyname("kern.bootsessionuuid", &buffer, &size, nil, 0) == 0 else { return nil }
        let bootID = String(decoding: buffer.prefix { $0 != 0 }, as: UTF8.self)
        guard !bootID.isEmpty else { return nil }
        // Keeps counting while the device sleeps.
        let nanoseconds = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)
        guard nanoseconds > 0 else { return nil }
        return Tick(bootID: bootID, uptime: TimeInterval(nanoseconds) / 1_000_000_000)
      }

    }

    // MARK: - Public static properties

    /// How many wrong passphrases in a row cost nothing.
    public static let freeAttempts = 4

    // MARK: - Public properties

    /// Wrong passphrases since the last right one.
    public var failedAttempts = 0
    public var lastFailure: Date?
    /// The clock reading at the last wrong passphrase, if there was one to
    /// take. The wait is measured with it, so setting the date forward
    /// doesn't end the wait.
    public var lastFailureTick: Tick?

    // MARK: - Initializers

    public init() {}

    // MARK: - Public methods

    /// How long to wait after the given number of wrong passphrases in a
    /// row: nothing at first, then a minute, and up to three hours from the
    /// ninth on.
    public static func delay(afterFailures count: Int) -> TimeInterval {
      switch count {
      case ...freeAttempts: 0
      case 5: 60
      case 6: 5 * 60
      case 7: 15 * 60
      case 8: 60 * 60
      default: 3 * 60 * 60
      }
    }

    /// When the next passphrase may be tried, or nil if one may be tried now.
    ///
    /// - Parameter tick: The clock reading now. With one from the same run
    ///   of the device as the last wrong passphrase, the wait is measured
    ///   by it and the date is only used to say when the wait ends.
    public func lockedUntil(at now: Date = .now, tick: Tick? = nil) -> Date? {
      guard let lastFailure else { return nil }
      let delay = Self.delay(afterFailures: failedAttempts)
      guard delay > 0 else { return nil }
      if let tick, let lastFailureTick, tick.bootID == lastFailureTick.bootID {
        let remaining = delay - max(0, tick.uptime - lastFailureTick.uptime)
        return remaining > 0 ? now.addingTimeInterval(remaining) : nil
      }
      // A clock set back doesn't shorten the wait: it starts again from now.
      let until = min(lastFailure, now).addingTimeInterval(delay)
      return until > now ? until : nil
    }

    /// Whether the device restarted during a wait. How much of the wait
    /// had passed can't be told from the date alone, which can be set, so
    /// the wait starts over: see `restartWait(at:tick:)`.
    public func waitWasInterrupted(tick: Tick?) -> Bool {
      guard let tick, let lastFailureTick, lastFailure != nil else { return false }
      return tick.bootID != lastFailureTick.bootID && Self.delay(afterFailures: failedAttempts) > 0
    }

    /// Starts the current wait again from now, keeping the count.
    public mutating func restartWait(at date: Date = .now, tick: Tick?) {
      lastFailure = date
      lastFailureTick = tick
    }

    public mutating func recordFailure(at date: Date = .now, tick: Tick? = nil) {
      failedAttempts += 1
      lastFailure = date
      lastFailureTick = tick
    }

    public mutating func reset() {
      failedAttempts = 0
      lastFailure = nil
      lastFailureTick = nil
    }

  }

  // MARK: - Public static properties

  /// The first byte of a wrapped key made without an `EnclaveKey`.
  public static let version: UInt8 = 1

  /// The first byte of a wrapped key made with an `EnclaveKey`.
  public static let enclaveVersion: UInt8 = 2

  /// The first byte of a wrapped key made with an `EnclaveKey` and an
  /// `EnclaveKEMKey`.
  public static let enclaveKEMVersion: UInt8 = 3
  /// How many times a new passphrase is put through PBKDF2-HMAC-SHA512:
  /// about a third of a second on a recent iPhone or Mac.
  public static let defaultIterations = 1_000_000
  /// The most iterations a stored slot is trusted to ask for: ten times
  /// the default, a few seconds. A count beyond this didn't come from
  /// here, and would hang the unlock.
  public static let maximumIterations = 10_000_000
  public static let secretByteCount = 32
  public static let saltByteCount = 32

  // MARK: - Private static properties

  private static let unlockInfo = Data("tapmoko/v1/passvault.unlock".utf8)
  private static let enclaveUnlockInfo = Data("tapmoko/v1/passvault.unlock.enclave".utf8)
  private static let enclaveKEMUnlockInfo = Data("tapmoko/v1/passvault.unlock.enclave-kem".utf8)
  /// An ML-KEM-1024 encapsulated secret.
  private static let encapsulatedByteCount = 1568
  /// An uncompressed P-256 public key, in X9.63 form.
  private static let peerKeyByteCount = 65
  private static let stretchedByteCount = 64

  // MARK: - Public methods

  /// A new 256-bit secret for the Keychain, from the system's secure
  /// random numbers.
  public static func makeSecret() -> Data {
    randomBytes(count: secretByteCount)
  }

  /// Wraps `rootKey` under a passphrase, making a new slot.
  ///
  /// - Parameters:
  ///   - secret: The 256-bit secret from the Keychain.
  ///   - vaultID: What the slot belongs to. The same one must be given to
  ///     unlock it.
  ///   - enclaveKey: This device's enclave key, for a version 2 slot that
  ///     only opens here. Nil makes a version 1 slot.
  ///   - enclaveKEMKey: This device's ML-KEM enclave key, for a version 3
  ///     slot. It goes with `enclaveKey`, never in its place.
  public static func lock(
    _ rootKey: RootKey,
    passphrase: String,
    secret: Data,
    vaultID: UUID,
    slotID: UUID = UUID(),
    iterations: Int = defaultIterations,
    enclaveKey: (any EnclaveKey)? = nil,
    enclaveKEMKey: (any EnclaveKEMKey)? = nil
  ) throws -> Slot {
    guard enclaveKEMKey == nil || enclaveKey != nil else { throw Error.enclaveKeyNeeded }
    return try lock(
      rootKey,
      passphrase: passphrase,
      secret: secret,
      vaultID: vaultID,
      slotID: slotID,
      iterations: iterations,
      salt: randomBytes(count: saltByteCount),
      nonce: AES.GCM.Nonce(),
      enclave: enclaveKey.map { ($0, P256.KeyAgreement.PrivateKey()) },
      encapsulation: try enclaveKEMKey?.encapsulate()
    )
  }

  /// Opens a slot. Fails with `wrongPassphraseOrDamaged` for a wrong
  /// passphrase: this is the only check of a passphrase there is, and
  /// nothing else about one is ever stored.
  ///
  /// - Parameters:
  ///   - enclaveKey: The enclave key a version 2 or 3 slot was made with.
  ///     A version 1 slot doesn't use it.
  ///   - enclaveKEMKey: The ML-KEM enclave key a version 3 slot was made
  ///     with.
  public static func unlock(
    _ slot: Slot,
    passphrase: String,
    secret: Data,
    vaultID: UUID,
    enclaveKey: (any EnclaveKey)? = nil,
    enclaveKEMKey: (any EnclaveKEMKey)? = nil
  ) throws(Error) -> RootKey {
    guard let version = slot.wrappedKey.first else { throw .malformed }
    var sealed = Data(slot.wrappedKey.dropFirst())
    var enclaveSecret: Data?
    var kemSecret: Data?
    var bound = Data()
    switch version {
    case Self.version:
      break
    case Self.enclaveVersion, Self.enclaveKEMVersion:
      guard let enclaveKey else { throw .enclaveKeyNeeded }
      guard sealed.count > peerKeyByteCount,
            let peerKey = try? P256.KeyAgreement.PublicKey(x963Representation: sealed.prefix(peerKeyByteCount)) else {
        throw .malformed
      }
      do {
        enclaveSecret = try enclaveKey.sharedSecret(with: peerKey)
      } catch {
        // Not a guess: the enclave couldn't be asked.
        throw .keyDerivationFailed
      }
      let peerKeyBytes = Data(sealed.prefix(peerKeyByteCount))
      sealed = Data(sealed.dropFirst(peerKeyByteCount))
      guard version == Self.enclaveKEMVersion else { break }
      guard let enclaveKEMKey else { throw .enclaveKeyNeeded }
      guard sealed.count > encapsulatedByteCount else { throw .malformed }
      let encapsulated = Data(sealed.prefix(encapsulatedByteCount))
      do {
        kemSecret = try enclaveKEMKey.decapsulate(encapsulated)
      } catch {
        // Not a guess: the enclave couldn't be asked.
        throw .keyDerivationFailed
      }
      sealed = Data(sealed.dropFirst(encapsulatedByteCount))
      bound = peerKeyBytes + encapsulated
    default:
      throw .unknownVersion
    }
    let unlockKey = try unlockKey(
      passphrase: passphrase,
      secret: secret,
      enclaveSecret: enclaveSecret,
      kemSecret: kemSecret,
      salt: slot.salt,
      iterations: slot.iterations,
      slotID: slot.id
    )
    let rawKey: Data
    do {
      let sealedBox = try AES.GCM.SealedBox(combined: sealed)
      rawKey = try AES.GCM.open(
        sealedBox,
        using: unlockKey,
        authenticating: associatedData(version: version, vaultID: vaultID, slotID: slot.id) + bound
      )
    } catch {
      throw .wrongPassphraseOrDamaged
    }
    guard let rootKey = RootKey(data: rawKey) else { throw .malformed }
    return rootKey
  }

  // MARK: - Internal methods

  /// Wraps with a given salt and nonce, from version 2 a given key to
  /// agree with the enclave key, and for version 3 a given secret
  /// encapsulated to the ML-KEM enclave key. Only tests choose them.
  static func lock(
    _ rootKey: RootKey,
    passphrase: String,
    secret: Data,
    vaultID: UUID,
    slotID: UUID,
    iterations: Int,
    salt: Data,
    nonce: AES.GCM.Nonce,
    enclave: (key: any EnclaveKey, peer: P256.KeyAgreement.PrivateKey)? = nil,
    encapsulation: (sharedSecret: Data, encapsulated: Data)? = nil
  ) throws -> Slot {
    guard encapsulation == nil || enclave != nil else { throw Error.enclaveKeyNeeded }
    let version = enclave == nil ? Self.version : encapsulation == nil ? Self.enclaveVersion : Self.enclaveKEMVersion
    var header = Data([version])
    var enclaveSecret: Data?
    if let enclave {
      enclaveSecret = try enclave.key.sharedSecret(with: enclave.peer.publicKey)
      header += enclave.peer.publicKey.x963Representation
    }
    if let encapsulation {
      guard encapsulation.encapsulated.count == encapsulatedByteCount else { throw Error.malformed }
      header += encapsulation.encapsulated
    }
    let unlockKey = try unlockKey(
      passphrase: passphrase,
      secret: secret,
      enclaveSecret: enclaveSecret,
      kemSecret: encapsulation?.sharedSecret,
      salt: salt,
      iterations: iterations,
      slotID: slotID
    )
    let sealedBox = try AES.GCM.seal(
      rootKey.rawData,
      using: unlockKey,
      nonce: nonce,
      // Version 3 also binds what the enclave keys are given to work on.
      authenticating: associatedData(version: version, vaultID: vaultID, slotID: slotID)
        + (encapsulation == nil ? Data() : Data(header.dropFirst()))
    )
    guard let combined = sealedBox.combined else { throw Error.malformed }
    return Slot(id: slotID, salt: salt, iterations: iterations, wrappedKey: header + combined)
  }

  // MARK: - Private methods

  /// The key that wraps the root key: the passphrase, stretched, mixed
  /// with the secret from the Keychain, from version 2 with the enclave
  /// key's shared secret, and for version 3 with the ML-KEM enclave key's
  /// too.
  ///
  /// The passphrase is normalized first (NFKC), so the same one typed on
  /// another keyboard gives the same key.
  private static func unlockKey(
    passphrase: String,
    secret: Data,
    enclaveSecret: Data?,
    kemSecret: Data?,
    salt: Data,
    iterations: Int,
    slotID: UUID
  ) throws(Error) -> SymmetricKey {
    guard (1...maximumIterations).contains(iterations), !salt.isEmpty,
          secret.count == secretByteCount,
          kemSecret == nil || (enclaveSecret != nil && kemSecret?.count == 32) else {
      throw .keyDerivationFailed
    }
    let info = kemSecret != nil ? enclaveKEMUnlockInfo : enclaveSecret != nil ? enclaveUnlockInfo : unlockInfo
    var password = Array(passphrase.precomposedStringWithCompatibilityMapping.utf8CString.dropLast())
    let saltBytes = [UInt8](salt)
    var stretched = [UInt8](repeating: 0, count: stretchedByteCount)
    // The passphrase and what it stretches to don't outlive this call.
    defer {
      password.withUnsafeMutableBytes { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
      stretched.withUnsafeMutableBytes { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
    }
    let status = CCKeyDerivationPBKDF(
      CCPBKDFAlgorithm(kCCPBKDF2),
      password, password.count,
      saltBytes, saltBytes.count,
      CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA512),
      UInt32(iterations),
      &stretched, stretched.count
    )
    guard status == kCCSuccess else { throw .keyDerivationFailed }
    var material = Data(stretched) + secret + (enclaveSecret ?? Data()) + (kemSecret ?? Data())
    defer { material.resetBytes(in: 0..<material.count) }
    return HKDF<SHA512>.deriveKey(
      inputKeyMaterial: SymmetricKey(data: material),
      salt: salt,
      info: info + slotID.bytes,
      outputByteCount: 32
    )
  }

  private static func associatedData(version: UInt8, vaultID: UUID, slotID: UUID) -> Data {
    Data([version]) + vaultID.bytes + slotID.bytes
  }

  private static func randomBytes(count: Int) -> Data {
    var generator = SystemRandomNumberGenerator()
    return Data((0..<count).map { _ in UInt8.random(in: .min ... .max, using: &generator) })
  }

}
