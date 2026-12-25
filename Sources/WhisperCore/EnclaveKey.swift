import CryptoKit
import Foundation
import Security

/// A private key that is used without being read: on a real device, one in
/// the Secure Enclave, which never leaves the chip.
///
/// A `PassVault` slot mixes a P-256 key agreement with it into the unlock
/// key, so trying a passphrase takes this device's hardware. Someone who
/// takes the Keychain's contents off the device gets the key's encrypted
/// form, which no other chip can use, and can't try passphrases elsewhere.
public protocol EnclaveKey: Sendable {

  /// The raw P-256 shared secret with `publicKey`, 32 bytes.
  func sharedSecret(with publicKey: P256.KeyAgreement.PublicKey) throws -> Data

}

/// A second private key that is used without being read, of a kind a
/// quantum computer isn't known to break: ML-KEM-1024, on a real device in
/// the Secure Enclave.
///
/// A version 3 `PassVault` slot mixes a secret sealed to this key into the
/// unlock key, beside the `EnclaveKey`'s. P-256 would fall to a large
/// quantum computer, which could then try passphrases away from the device
/// with only the Keychain's contents. With this key that takes breaking
/// ML-KEM as well.
public protocol EnclaveKEMKey: Sendable {

  /// A new 32-byte shared secret, and its encapsulated form, which only
  /// this key turns back into the secret.
  func encapsulate() throws -> (sharedSecret: Data, encapsulated: Data)

  /// The shared secret inside `encapsulated`, 32 bytes. One that was
  /// changed gives a different secret, not an error.
  func decapsulate(_ encapsulated: Data) throws -> Data

}

/// Makes `EnclaveKey`s, and brings one back from the data it was saved as.
public protocol EnclaveKeys: Sendable {

  /// Whether this device can make a key. Where it can't, new passphrase
  /// slots are made without one.
  var isAvailable: Bool { get }

  /// A new key, and the data that brings it back on this device.
  func makeKey() throws -> (key: any EnclaveKey, data: Data)

  /// The key saved as `data`.
  func key(from data: Data) throws -> any EnclaveKey

  /// A new ML-KEM key, and the data that brings it back on this device.
  /// Throws where the device can't make one: new slots then do without.
  func makeKEMKey() throws -> (key: any EnclaveKEMKey, data: Data)

  /// The ML-KEM key saved as `data`.
  func kemKey(from data: Data) throws -> any EnclaveKEMKey

}

/// Keys in the Secure Enclave. A key's data is a blob that only the chip
/// that made it can use, and it is used only while the device is unlocked.
public struct SecureEnclaveKeys: EnclaveKeys {

  private struct Key: EnclaveKey {

    let key: SecureEnclave.P256.KeyAgreement.PrivateKey

    func sharedSecret(with publicKey: P256.KeyAgreement.PublicKey) throws -> Data {
      try key.sharedSecretFromKeyAgreement(with: publicKey).withUnsafeBytes { Data($0) }
    }

  }

  private struct KEMKey: EnclaveKEMKey {

    let key: SecureEnclave.MLKEM1024.PrivateKey

    func encapsulate() throws -> (sharedSecret: Data, encapsulated: Data) {
      let result = try key.publicKey.encapsulate()
      return (result.sharedSecret.withUnsafeBytes { Data($0) }, result.encapsulated)
    }

    func decapsulate(_ encapsulated: Data) throws -> Data {
      try key.decapsulate(encapsulated).withUnsafeBytes { Data($0) }
    }

  }

  // MARK: - Public properties

  /// False in the Simulator.
  public var isAvailable: Bool { SecureEnclave.isAvailable }

  // MARK: - Initializers

  public init() {}

  // MARK: - Public methods

  public func makeKey() throws -> (key: any EnclaveKey, data: Data) {
    let key = try SecureEnclave.P256.KeyAgreement.PrivateKey(accessControl: try Self.accessControl())
    return (Key(key: key), key.dataRepresentation)
  }

  public func key(from data: Data) throws -> any EnclaveKey {
    Key(key: try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: data))
  }

  public func makeKEMKey() throws -> (key: any EnclaveKEMKey, data: Data) {
    let key = try SecureEnclave.MLKEM1024.PrivateKey(accessControl: try Self.accessControl())
    return (KEMKey(key: key), key.dataRepresentation)
  }

  public func kemKey(from data: Data) throws -> any EnclaveKEMKey {
    KEMKey(key: try SecureEnclave.MLKEM1024.PrivateKey(dataRepresentation: data))
  }

  // MARK: - Private methods

  /// Used only on this device, and only while it is unlocked.
  private static func accessControl() throws -> SecAccessControl {
    var error: Unmanaged<CFError>?
    guard let access = SecAccessControlCreateWithFlags(
      nil,
      kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
      .privateKeyUsage,
      &error
    ) else {
      throw error!.takeRetainedValue() as Swift.Error
    }
    return access
  }

}

/// Ordinary P-256 and ML-KEM keys, whose data is the private key itself
/// (for ML-KEM, its 64-byte seed): no better than the Keychain secret.
/// Only for tests and previews.
public struct SoftwareEnclaveKeys: EnclaveKeys {

  private struct Key: EnclaveKey {

    let key: P256.KeyAgreement.PrivateKey

    func sharedSecret(with publicKey: P256.KeyAgreement.PublicKey) throws -> Data {
      try key.sharedSecretFromKeyAgreement(with: publicKey).withUnsafeBytes { Data($0) }
    }

  }

  private struct KEMKey: EnclaveKEMKey {

    let key: MLKEM1024.PrivateKey

    func encapsulate() throws -> (sharedSecret: Data, encapsulated: Data) {
      let result = try key.publicKey.encapsulate()
      return (result.sharedSecret.withUnsafeBytes { Data($0) }, result.encapsulated)
    }

    func decapsulate(_ encapsulated: Data) throws -> Data {
      try key.decapsulate(encapsulated).withUnsafeBytes { Data($0) }
    }

  }

  // MARK: - Public properties

  public var isAvailable: Bool { true }

  // MARK: - Initializers

  public init() {}

  // MARK: - Public methods

  public func makeKey() throws -> (key: any EnclaveKey, data: Data) {
    let key = P256.KeyAgreement.PrivateKey()
    return (Key(key: key), key.rawRepresentation)
  }

  public func key(from data: Data) throws -> any EnclaveKey {
    Key(key: try P256.KeyAgreement.PrivateKey(rawRepresentation: data))
  }

  public func makeKEMKey() throws -> (key: any EnclaveKEMKey, data: Data) {
    let key = try MLKEM1024.PrivateKey()
    return (KEMKey(key: key), key.seedRepresentation)
  }

  public func kemKey(from data: Data) throws -> any EnclaveKEMKey {
    KEMKey(key: try MLKEM1024.PrivateKey(seedRepresentation: data, publicKey: nil))
  }

}
