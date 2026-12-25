import CryptoKit
import Foundation

/// Seals data into the version 1 blob format, and opens it.
///
/// Layout: `[version 0x01][8-byte key fingerprint][12-byte nonce][ciphertext][16-byte tag]`.
///
/// The cipher is AES-256-GCM, under a key derived from the root key for one
/// purpose. The associated data, which isn't stored, is
/// `version || fingerprint || context`, where the context says what the
/// blob belongs to, so one blob can't stand in for another.
///
/// The plaintext is a 4-byte big-endian length, the payload, and zero
/// padding up to a multiple of the padding block size.
///
/// What is written here is read back for as long as the data exists. A
/// change to any of it needs a new version, with this one still opened.
public enum SealedBlob {

  public enum Error: Swift.Error, Equatable, Sendable {
    /// Too short to be a blob.
    case malformed
    /// Sealed by a later version, in a way this one doesn't know.
    case unknownVersion
    /// None of the keys given is the one the blob names.
    case unknownKey
    /// The key or context is wrong, or the blob was changed after it was sealed.
    case authenticationFailed
    /// Opened, but what was inside isn't what was asked for.
    case invalidPayload
    /// More than a single blob can hold.
    case payloadTooLarge
  }

  /// How much a blob's length gives away about its payload's.
  public enum Padding: Equatable, Sendable {

    /// The blob is as long as its payload needs: for photos and videos,
    /// where a few bytes hide nothing.
    case none

    /// The plaintext is rounded up to a multiple of this many bytes: for
    /// text, where the exact length says something.
    case blocks(Int)

    // MARK: - Public static properties

    /// 256-byte blocks.
    public static let standard = Padding.blocks(256)

  }

  // MARK: - Public static properties

  public static let version: UInt8 = 1

  // MARK: - Private static properties

  private static let lengthByteCount = 4
  private static let nonceByteCount = 12
  private static let tagByteCount = 16
  private static let headerByteCount = 1 + KeyFingerprint.byteCount

  // MARK: - Public methods

  /// Seals `payload`.
  ///
  /// - Parameter context: What the blob belongs to, such as a note's
  ///   identifier and a field name. It isn't stored; the same bytes must be
  ///   given to open the blob again.
  public static func seal(
    _ payload: Data,
    with key: SealingKey,
    context: Data,
    padding: Padding = .standard
  ) throws -> Data {
    try seal(payload, with: key, context: context, padding: padding, nonce: AES.GCM.Nonce())
  }

  /// Opens a blob with whichever of `keys` has the blob's fingerprint.
  public static func open(_ blob: Data, with keys: [SealingKey], context: Data) throws(Error) -> Data {
    let blob = Data(blob)
    guard blob.count >= headerByteCount + nonceByteCount + tagByteCount else { throw .malformed }
    guard blob[0] == version else { throw .unknownVersion }
    guard let fingerprint = fingerprint(of: blob),
          let key = keys.first(where: { $0.fingerprint == fingerprint }) else {
      throw .unknownKey
    }

    let header = blob.prefix(headerByteCount)
    let plaintext: Data
    do {
      let sealedBox = try AES.GCM.SealedBox(combined: blob.dropFirst(headerByteCount))
      plaintext = try AES.GCM.open(sealedBox, using: key.key, authenticating: header + context)
    } catch {
      throw .authenticationFailed
    }

    return try payload(from: plaintext)
  }

  /// Opens a blob with one key.
  public static func open(_ blob: Data, with key: SealingKey, context: Data) throws(Error) -> Data {
    try open(blob, with: [key], context: context)
  }

  /// Seals a `Codable` value, encoded as a binary property list.
  public static func seal(
    encoding value: some Encodable,
    with key: SealingKey,
    context: Data,
    padding: Padding = .standard
  ) throws -> Data {
    let encoder = PropertyListEncoder()
    encoder.outputFormat = .binary
    return try seal(encoder.encode(value), with: key, context: context, padding: padding)
  }

  /// Opens a blob sealed with `seal(encoding:with:context:padding:)`.
  public static func open<Value: Decodable>(
    _ type: Value.Type,
    from blob: Data,
    with keys: [SealingKey],
    context: Data
  ) throws(Error) -> Value {
    let payload = try open(blob, with: keys, context: context)
    do {
      return try PropertyListDecoder().decode(type, from: payload)
    } catch {
      throw .invalidPayload
    }
  }

  /// The fingerprint of the root key that sealed `blob`, without opening it.
  public static func fingerprint(of blob: Data) -> KeyFingerprint? {
    guard blob.count >= headerByteCount, blob[blob.startIndex] == version else { return nil }
    return KeyFingerprint(data: Data(blob.dropFirst().prefix(KeyFingerprint.byteCount)))
  }

  // MARK: - Internal methods

  /// Seals with a given nonce. Only tests choose one: a nonce must never
  /// be used twice under the same key.
  static func seal(
    _ payload: Data,
    with key: SealingKey,
    context: Data,
    padding: Padding,
    nonce: AES.GCM.Nonce
  ) throws -> Data {
    let plaintext = try plaintext(for: payload, padding: padding)
    let header = Data([version]) + key.fingerprint.data
    let sealedBox = try AES.GCM.seal(plaintext, using: key.key, nonce: nonce, authenticating: header + context)
    guard let combined = sealedBox.combined else { throw Error.malformed }
    return header + combined
  }

  /// The plaintext that is encrypted for `payload`: a 4-byte big-endian
  /// length, the payload, and zero padding. Shared with `InboxEnvelope`.
  static func plaintext(for payload: Data, padding: Padding) throws(Error) -> Data {
    guard payload.count <= Int(UInt32.max) else { throw .payloadTooLarge }
    let paddedCount = paddedLength(for: payload.count, padding: padding)

    var plaintext = Data()
    plaintext.reserveCapacity(paddedCount)
    withUnsafeBytes(of: UInt32(payload.count).bigEndian) { plaintext.append(contentsOf: $0) }
    plaintext.append(payload)
    plaintext.append(Data(count: paddedCount - plaintext.count))
    return plaintext
  }

  /// The payload inside a decrypted plaintext, without its length and padding.
  static func payload(from plaintext: Data) throws(Error) -> Data {
    guard plaintext.count >= lengthByteCount else { throw .invalidPayload }
    let length = plaintext.prefix(lengthByteCount).reduce(0) { $0 << 8 | Int($1) }
    guard length <= plaintext.count - lengthByteCount else { throw .invalidPayload }
    let start = plaintext.startIndex + lengthByteCount
    return Data(plaintext[start..<start + length])
  }

  // MARK: - Private methods

  private static func paddedLength(for payloadCount: Int, padding: Padding) -> Int {
    let length = lengthByteCount + payloadCount
    switch padding {
    case .blocks(let size) where size > 1:
      return (length + size - 1) / size * size
    default:
      return length
    }
  }

}
