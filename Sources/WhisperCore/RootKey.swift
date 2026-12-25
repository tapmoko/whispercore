import CryptoKit
import Foundation

/// What a key derived from a root key is for, such as `"flynote.note"`.
///
/// Different purposes give keys that have nothing to do with each other.
/// A purpose is part of what was sealed: once data exists under one, its
/// name can never change.
public struct KeyPurpose: RawRepresentable, Hashable, Sendable, ExpressibleByStringLiteral {

  // MARK: - Public properties

  public let rawValue: String

  // MARK: - Initializers

  public init(rawValue: String) {
    self.rawValue = rawValue
  }

  public init(stringLiteral value: String) {
    self.init(rawValue: value)
  }

}

/// Eight bytes that identify a root key without revealing it.
///
/// Stored in the clear at the front of every sealed blob, and wherever an
/// app records which key is current.
public struct KeyFingerprint: Hashable, Sendable, Codable {

  // MARK: - Public static properties

  public static let byteCount = 8

  // MARK: - Public properties

  public let data: Data

  // MARK: - Initializers

  /// - Returns: `nil` unless `data` is exactly 8 bytes.
  public init?(data: Data) {
    guard data.count == Self.byteCount else { return nil }
    self.data = Data(data)
  }

  public init(from decoder: any Decoder) throws {
    let data = try decoder.singleValueContainer().decode(Data.self)
    guard let fingerprint = KeyFingerprint(data: data) else {
      throw DecodingError.dataCorrupted(
        .init(codingPath: decoder.codingPath, debugDescription: "A key fingerprint is 8 bytes")
      )
    }
    self = fingerprint
  }

  // MARK: - Public methods

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.singleValueContainer()
    try container.encode(data)
  }

}

/// A key derived from a root key for one purpose, ready to seal and open
/// blobs, together with the fingerprint of the root key it came from.
public struct SealingKey: Sendable {

  // MARK: - Public static properties

  /// How long `exportedData` is: the fingerprint, then the 32-byte key.
  public static let exportedByteCount = KeyFingerprint.byteCount + 32

  // MARK: - Public properties

  /// The fingerprint of the root key this was derived from.
  public let fingerprint: KeyFingerprint

  /// The key itself with its fingerprint, 40 bytes, for handing this one
  /// key to another process, such as an app extension, through a shared
  /// Keychain group. Whoever holds it opens everything sealed for this
  /// key's purpose and nothing else: the root key can't be worked out
  /// from it, nor can the key for any other purpose.
  public var exportedData: Data {
    fingerprint.data + key.withUnsafeBytes { Data($0) }
  }

  // MARK: - Internal properties

  let key: SymmetricKey

  // MARK: - Initializers

  init(fingerprint: KeyFingerprint, key: SymmetricKey) {
    self.fingerprint = fingerprint
    self.key = key
  }

  /// Rebuilds a key from its `exportedData`.
  ///
  /// - Returns: `nil` unless `exportedData` is exactly 40 bytes.
  public init?(exportedData: Data) {
    let data = Data(exportedData)
    guard data.count == Self.exportedByteCount,
          let fingerprint = KeyFingerprint(data: data.prefix(KeyFingerprint.byteCount)) else {
      return nil
    }
    self.fingerprint = fingerprint
    key = SymmetricKey(data: data.dropFirst(KeyFingerprint.byteCount))
  }

}

/// The user's 256-bit root key and the values derived from it.
///
/// Nothing is ever sealed with the root key itself. HKDF-SHA512 derives a
/// separate key for each purpose, and the fingerprint, each under its own
/// `info` label.
public struct RootKey: Sendable {

  // MARK: - Public static properties

  public static let byteCount = 32

  // MARK: - Private static properties

  private static let labelPrefix = "tapmoko/v1/"
  private static let fingerprintInfo = Data("tapmoko/v1/fingerprint".utf8)

  // MARK: - Public properties

  /// Identifies this key in sealed blobs and key records. Not secret.
  public let fingerprint: KeyFingerprint

  /// The raw key bytes, for the Keychain, the recovery phrase and the QR code.
  public var rawData: Data {
    key.withUnsafeBytes { Data($0) }
  }

  // MARK: - Private properties

  private let key: SymmetricKey

  // MARK: - Initializers

  /// - Returns: `nil` unless `data` is exactly 32 bytes.
  public init?(data: Data) {
    guard data.count == Self.byteCount else { return nil }
    self.init(key: SymmetricKey(data: data))
  }

  private init(key: SymmetricKey) {
    self.key = key
    let derived = HKDF<SHA512>.deriveKey(
      inputKeyMaterial: key,
      salt: Data(),
      info: Self.fingerprintInfo,
      outputByteCount: 32
    )
    let bytes = derived.withUnsafeBytes { Data($0.prefix(KeyFingerprint.byteCount)) }
    // Always 8 bytes, so this can't fail.
    fingerprint = KeyFingerprint(data: bytes)!
  }

  // MARK: - Public methods

  /// A new key, from the system's secure random numbers.
  public static func generate() -> RootKey {
    RootKey(key: SymmetricKey(size: .bits256))
  }

  /// The 256-bit key for one purpose.
  ///
  /// The HKDF `info` is `"tapmoko/v1/" || purpose || 0x00 || context`.
  ///
  /// - Parameter context: Narrows the key further, such as a library's or a
  ///   note's identifier, so each has a key of its own.
  public func subkey(for purpose: KeyPurpose, context: Data = Data()) -> SymmetricKey {
    HKDF<SHA512>.deriveKey(
      inputKeyMaterial: key,
      salt: Data(),
      info: Data((Self.labelPrefix + purpose.rawValue).utf8) + [0] + context,
      outputByteCount: 32
    )
  }

  /// The key that seals and opens blobs for one purpose.
  public func sealingKey(for purpose: KeyPurpose, context: Data = Data()) -> SealingKey {
    SealingKey(fingerprint: fingerprint, key: subkey(for: purpose, context: context))
  }

}

extension RootKey: Equatable {

  // MARK: - Public methods

  public static func == (lhs: RootKey, rhs: RootKey) -> Bool {
    lhs.key == rhs.key
  }

}

extension UUID {

  // MARK: - Public properties

  /// The identifier's 16 bytes, for key contexts and associated data.
  public var bytes: Data {
    withUnsafeBytes(of: uuid) { Data($0) }
  }

}
