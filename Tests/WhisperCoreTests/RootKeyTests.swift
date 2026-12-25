import CryptoKit
import Foundation
import Testing
@testable import WhisperCore

/// The expected values come from an independent HKDF-SHA512 written in
/// Python, so a change to a label or to the derivation fails here.
@Suite("RootKey")
struct RootKeyTests {

  // MARK: - Public methods

  @Test func acceptsOnly32Bytes() {
    #expect(RootKey(data: Data(count: 31)) == nil)
    #expect(RootKey(data: Data(count: 33)) == nil)
    #expect(RootKey(data: Data(count: 32)) != nil)
  }

  @Test func keepsItsRawBytes() {
    #expect(Fixture.rootKey.rawData == Fixture.rootKeyData)
  }

  @Test func generatesDifferentKeys() {
    #expect(RootKey.generate() != RootKey.generate())
    #expect(RootKey.generate().rawData.count == 32)
  }

  @Test func fingerprintMatchesTheReferenceValue() {
    #expect(Fixture.rootKey.fingerprint.data.hex == "9c557dc73b8e3847")
  }

  @Test func subkeyMatchesTheReferenceValue() {
    let subkey = Fixture.rootKey.subkey(for: Fixture.purpose)
    #expect(subkey.withUnsafeBytes { Data($0) }.hex
      == "6a86fa03eded7e423d0be995becf981384a6480792681b6cb3d72a987db32584")
  }

  @Test func subkeyWithContextMatchesTheReferenceValue() {
    let id = UUID(uuidString: "00112233-4455-6677-8899-AABBCCDDEEFF")!
    let subkey = Fixture.rootKey.subkey(for: Fixture.purpose, context: id.bytes)
    #expect(subkey.withUnsafeBytes { Data($0) }.hex
      == "6805674458ca3e8d24c887e33f04000e017d83191d8f4aaf80f402c2b02b7db4")
  }

  @Test func purposesAndContextsGiveUnrelatedKeys() {
    let key = Fixture.rootKey
    let note = key.subkey(for: "app.note")
    #expect(note == key.subkey(for: "app.note"))
    #expect(note != key.subkey(for: "app.photo"))
    #expect(note != key.subkey(for: "app.note", context: Data([1])))
    #expect(note != Fixture.otherRootKey.subkey(for: "app.note"))
  }

  @Test func purposeAndContextCannotBeConfused() {
    // "ab" with context "c" must differ from "a" with context "bc".
    let key = Fixture.rootKey
    #expect(key.subkey(for: "ab", context: Data("c".utf8)) != key.subkey(for: "a", context: Data("bc".utf8)))
  }

  @Test func fingerprintAcceptsOnly8Bytes() {
    #expect(KeyFingerprint(data: Data(count: 7)) == nil)
    #expect(KeyFingerprint(data: Data(count: 8)) != nil)
  }

  @Test func fingerprintSurvivesCoding() throws {
    let fingerprint = Fixture.rootKey.fingerprint
    let encoded = try JSONEncoder().encode([fingerprint])
    #expect(try JSONDecoder().decode([KeyFingerprint].self, from: encoded) == [fingerprint])
    let wrongLength = try JSONEncoder().encode([Data(count: 5)])
    #expect(throws: DecodingError.self) {
      try JSONDecoder().decode([KeyFingerprint].self, from: wrongLength)
    }
  }

  @Test func uuidBytesAreInOrder() {
    let id = UUID(uuidString: "00112233-4455-6677-8899-AABBCCDDEEFF")!
    #expect(id.bytes.hex == "00112233445566778899aabbccddeeff")
  }

}
