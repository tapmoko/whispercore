import CryptoKit
import Foundation

/// Seals data to a public key, so that a process without the root key, such
/// as a share extension, can leave things for the app to pick up later.
///
/// Anyone holding the public key can add to the inbox, but nobody can read
/// what is in it without the root key. An envelope doesn't say who sealed
/// it: whoever has the public key can make one, so what is inside is to be
/// treated like anything else typed or pasted in.
///
/// Layout: `[version 0x01][algorithm][8-byte recipient key id][encapsulated key][ciphertext][16-byte tag]`.
///
/// The encapsulated key has a fixed length for each algorithm. The scheme is
/// HPKE (RFC 9180) in base mode, with `"tapmoko/v1/inbox" || 0x00 || context`
/// as its `info` and the first ten bytes, up to the key id, as associated
/// data. The context says what the envelope belongs to, so one envelope
/// can't stand in for another.
///
/// The plaintext is framed and padded exactly as in a `SealedBlob`.
///
/// What is written here is read back for as long as an envelope may be
/// waiting. A new algorithm gets a new algorithm byte, with the old ones
/// still opened.
public enum InboxEnvelope {

  public enum Error: Swift.Error, Equatable, Sendable {
    /// Too short to be an envelope.
    case malformed
    /// Sealed by a later version, in a way this one doesn't know.
    case unknownVersion
    /// Sealed with an algorithm this version doesn't have.
    case unknownAlgorithm
    /// None of the keys given is the one the envelope was sealed to.
    case unknownKey
    /// The key or context is wrong, or the envelope was changed after it was sealed.
    case authenticationFailed
    /// Opened, but what was inside isn't what was asked for.
    case invalidPayload
    /// More than a single envelope can hold.
    case payloadTooLarge
  }

  /// How an envelope is sealed. The raw value is the byte stored in
  /// envelopes and public keys, so it never changes.
  public enum Algorithm: UInt8, CaseIterable, Sendable {

    /// HPKE with the X-Wing KEM (ML-KEM-768 together with X25519),
    /// HKDF-SHA256 and AES-256-GCM. It is a hybrid: reading an envelope
    /// takes breaking both X25519 and ML-KEM, so it holds against an
    /// attacker with a quantum computer as long as ML-KEM does, and against
    /// everyone else even if ML-KEM turns out to be flawed.
    case xWingAES256GCM = 0x01

    // MARK: - Public static properties

    /// The algorithm new keys use.
    public static let current = Algorithm.xWingAES256GCM

    // MARK: - Internal properties

    var ciphersuite: HPKE.Ciphersuite {
      switch self {
      case .xWingAES256GCM: .XWingMLKEM768X25519_SHA256_AES_GCM_256
      }
    }

    var publicKeyByteCount: Int {
      switch self {
      case .xWingAES256GCM: 1216
      }
    }

    var encapsulatedKeyByteCount: Int {
      switch self {
      case .xWingAES256GCM: 1120
      }
    }

  }

  // MARK: - Public static properties

  public static let version: UInt8 = 1

  // MARK: - Private static properties

  private static let label = Data("tapmoko/v1/inbox".utf8)
  private static let headerByteCount = 2 + InboxPublicKey.keyIDByteCount
  private static let tagByteCount = 16

  // MARK: - Public methods

  /// Seals `payload` so that only the holder of `publicKey`'s private half
  /// can open it.
  ///
  /// - Parameter context: What the envelope belongs to, such as an item's
  ///   identifier and a field name. It isn't stored; the same bytes must be
  ///   given to open the envelope again.
  public static func seal(
    _ payload: Data,
    to publicKey: InboxPublicKey,
    context: Data,
    padding: SealedBlob.Padding = .standard
  ) throws -> Data {
    let plaintext: Data
    do {
      plaintext = try SealedBlob.plaintext(for: payload, padding: padding)
    } catch {
      throw Error.payloadTooLarge
    }

    let algorithm = publicKey.algorithm
    let header = Data([version, algorithm.rawValue]) + publicKey.keyID
    var sender: HPKE.Sender
    switch publicKey.material {
    case .xWing(let key):
      sender = try HPKE.Sender(recipientKey: key, ciphersuite: algorithm.ciphersuite, info: info(for: context))
    }
    let ciphertext = try sender.seal(plaintext, authenticating: header)
    guard sender.encapsulatedKey.count == algorithm.encapsulatedKeyByteCount else { throw Error.malformed }
    return header + sender.encapsulatedKey + ciphertext
  }

  /// Opens an envelope with whichever of `keys` it was sealed to.
  ///
  /// Pass the current key and the one before it: an envelope may have been
  /// sealed just before the root key changed.
  public static func open(_ envelope: Data, with keys: [InboxKey], context: Data) throws(Error) -> Data {
    let envelope = Data(envelope)
    guard envelope.count >= headerByteCount else { throw .malformed }
    guard envelope[0] == version else { throw .unknownVersion }
    guard let algorithm = Algorithm(rawValue: envelope[1]) else { throw .unknownAlgorithm }
    guard envelope.count >= headerByteCount + algorithm.encapsulatedKeyByteCount + tagByteCount else {
      throw .malformed
    }

    let header = envelope.prefix(headerByteCount)
    let keyID = Data(header.dropFirst(2))
    guard let key = keys.first(where: { $0.algorithm == algorithm && $0.publicKey.keyID == keyID }) else {
      throw .unknownKey
    }

    let encapsulatedKey = Data(envelope.dropFirst(headerByteCount).prefix(algorithm.encapsulatedKeyByteCount))
    let ciphertext = Data(envelope.dropFirst(headerByteCount + algorithm.encapsulatedKeyByteCount))
    let plaintext: Data
    do {
      switch key.material {
      case .xWing(let privateKey):
        var recipient = try HPKE.Recipient(
          privateKey: privateKey,
          ciphersuite: algorithm.ciphersuite,
          info: info(for: context),
          encapsulatedKey: encapsulatedKey
        )
        plaintext = try recipient.open(ciphertext, authenticating: header)
      }
    } catch {
      throw .authenticationFailed
    }

    do {
      return try SealedBlob.payload(from: plaintext)
    } catch {
      throw .invalidPayload
    }
  }

  /// Seals a `Codable` value, encoded as a binary property list.
  public static func seal(
    encoding value: some Encodable,
    to publicKey: InboxPublicKey,
    context: Data,
    padding: SealedBlob.Padding = .standard
  ) throws -> Data {
    let encoder = PropertyListEncoder()
    encoder.outputFormat = .binary
    return try seal(encoder.encode(value), to: publicKey, context: context, padding: padding)
  }

  /// Opens an envelope sealed with `seal(encoding:to:context:padding:)`.
  public static func open<Value: Decodable>(
    _ type: Value.Type,
    from envelope: Data,
    with keys: [InboxKey],
    context: Data
  ) throws(Error) -> Value {
    let payload = try open(envelope, with: keys, context: context)
    do {
      return try PropertyListDecoder().decode(type, from: payload)
    } catch {
      throw .invalidPayload
    }
  }

  /// The id of the public key `envelope` was sealed to, without opening it.
  public static func keyID(of envelope: Data) -> Data? {
    let envelope = Data(envelope)
    guard envelope.count >= headerByteCount, envelope[0] == version else { return nil }
    return Data(envelope.dropFirst(2).prefix(InboxPublicKey.keyIDByteCount))
  }

  // MARK: - Private methods

  private static func info(for context: Data) -> Data {
    label + [0] + context
  }

}

/// The private half of an inbox's key pair: it opens what was sealed to the
/// matching `InboxPublicKey`.
///
/// It is worked out from the root key each time and never stored, so it
/// exists exactly while the root key is unlocked, and a new root key gives
/// a new inbox key.
public struct InboxKey: Sendable {

  enum Material: Sendable {
    case xWing(XWingMLKEM768X25519.PrivateKey)
  }

  // MARK: - Public properties

  public let algorithm: InboxEnvelope.Algorithm

  /// The half to hand out: whoever has it can seal to this key.
  public let publicKey: InboxPublicKey

  // MARK: - Internal properties

  let material: Material

  // MARK: - Initializers

  /// The inbox key for one purpose.
  ///
  /// The key pair's seed is the root key's 32-byte subkey for `purpose`,
  /// with the algorithm's byte as context, so the same root key and purpose
  /// always give the same key pair.
  public init(
    rootKey: RootKey,
    purpose: KeyPurpose,
    algorithm: InboxEnvelope.Algorithm = .current
  ) throws {
    let seed = rootKey.subkey(for: purpose, context: Data([algorithm.rawValue]))
    self.algorithm = algorithm
    switch algorithm {
    case .xWingAES256GCM:
      let privateKey = try seed.withUnsafeBytes {
        try XWingMLKEM768X25519.PrivateKey(seedRepresentation: Data($0), publicKey: nil)
      }
      material = .xWing(privateKey)
      publicKey = InboxPublicKey(algorithm: algorithm, material: .xWing(privateKey.publicKey))
    }
  }

}

/// The public half of an inbox's key pair: it seals, and opens nothing.
///
/// Not secret. It can sit in a file that is readable while the notes are
/// locked, which is the point: things can be added without unlocking.
///
/// Serialized as `[format version 0x01][algorithm][raw public key]`.
public struct InboxPublicKey: Sendable {

  enum Material: Sendable {
    case xWing(XWingMLKEM768X25519.PublicKey)
  }

  // MARK: - Public static properties

  public static let formatVersion: UInt8 = 1
  public static let keyIDByteCount = 8

  // MARK: - Public properties

  public let algorithm: InboxEnvelope.Algorithm

  /// The serialized key, for a file.
  public let data: Data

  /// Eight bytes that say which key an envelope was sealed to: the start
  /// of the SHA-256 of `data`.
  public let keyID: Data

  // MARK: - Internal properties

  let material: Material

  // MARK: - Initializers

  /// Reads a serialized key.
  ///
  /// - Returns: `nil` if `data` isn't a key this version understands.
  public init?(data: Data) {
    let data = Data(data)
    guard data.count > 2, data[0] == Self.formatVersion,
          let algorithm = InboxEnvelope.Algorithm(rawValue: data[1]),
          data.count == 2 + algorithm.publicKeyByteCount else {
      return nil
    }
    switch algorithm {
    case .xWingAES256GCM:
      guard let key = try? XWingMLKEM768X25519.PublicKey(rawRepresentation: data.dropFirst(2)) else { return nil }
      self.init(algorithm: algorithm, material: .xWing(key))
    }
  }

  init(algorithm: InboxEnvelope.Algorithm, material: Material) {
    self.algorithm = algorithm
    self.material = material
    let raw: Data
    switch material {
    case .xWing(let key): raw = key.rawRepresentation
    }
    data = Data([Self.formatVersion, algorithm.rawValue]) + raw
    keyID = Data(SHA256.hash(data: data).prefix(Self.keyIDByteCount))
  }

}

extension InboxPublicKey: Equatable {

  // MARK: - Public methods

  public static func == (lhs: InboxPublicKey, rhs: InboxPublicKey) -> Bool {
    lhs.data == rhs.data
  }

}

extension RootKey {

  // MARK: - Public methods

  /// The key that opens the inbox for one purpose.
  public func inboxKey(for purpose: KeyPurpose) throws -> InboxKey {
    try InboxKey(rootKey: self, purpose: purpose)
  }

}
