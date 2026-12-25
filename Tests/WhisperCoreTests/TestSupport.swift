import Foundation
@testable import WhisperCore

extension Data {

  // MARK: - Initializers

  /// The bytes a string of hexadecimal digits spells out.
  init(hex: String) {
    precondition(hex.count.isMultiple(of: 2), "Hex strings have two digits per byte")
    var data = Data(capacity: hex.count / 2)
    var index = hex.startIndex
    while index < hex.endIndex {
      let next = hex.index(index, offsetBy: 2)
      data.append(UInt8(hex[index..<next], radix: 16)!)
      index = next
    }
    self = data
  }

  // MARK: - Public properties

  var hex: String {
    map { String(format: "%02x", $0) }.joined()
  }

}

enum Fixture {

  // MARK: - Public static properties

  /// The bytes 0x00 through 0x1f.
  static let rootKeyData = Data(0..<32)
  static let rootKey = RootKey(data: rootKeyData)!
  static let otherRootKey = RootKey(data: Data(repeating: 0xab, count: 32))!
  static let purpose: KeyPurpose = "test.golden"
  static let keyCode = KeyCode(scheme: "whisper")

}

/// Enclave keys as on a device that can make the P-256 key but not the
/// ML-KEM one, and as every device was before version 3 slots.
struct P256OnlyEnclaveKeys: EnclaveKeys {

  struct Unavailable: Error {}

  // MARK: - Internal properties

  var isAvailable: Bool { true }

  // MARK: - Internal methods

  func makeKey() throws -> (key: any EnclaveKey, data: Data) {
    try SoftwareEnclaveKeys().makeKey()
  }

  func key(from data: Data) throws -> any EnclaveKey {
    try SoftwareEnclaveKeys().key(from: data)
  }

  func makeKEMKey() throws -> (key: any EnclaveKEMKey, data: Data) {
    throw Unavailable()
  }

  func kemKey(from data: Data) throws -> any EnclaveKEMKey {
    throw Unavailable()
  }

}
