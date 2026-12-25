import CryptoKit
import Foundation
import Testing
@testable import WhisperCore

@Suite("InboxEnvelope")
struct InboxEnvelopeTests {

  private struct Item: Codable, Equatable {

    var text: String
    var count: Int

  }

  // MARK: - Private static properties

  private static let purpose: KeyPurpose = "test.inbox"
  /// Version, algorithm and key id.
  private static let headerByteCount = 10
  private static let encapsulatedKeyByteCount = 1120
  private static let tagByteCount = 16

  // MARK: - Private properties

  private let key: InboxKey
  private let otherKey: InboxKey
  private let context = Data("context".utf8)
  private let payload = Data("hello inbox".utf8)

  // MARK: - Initializers

  init() throws {
    key = try Fixture.rootKey.inboxKey(for: Self.purpose)
    otherKey = try Fixture.otherRootKey.inboxKey(for: Self.purpose)
  }

  // MARK: - Public methods

  @Test func roundTripsPayloadsOfManySizes() throws {
    for count in [0, 1, 251, 252, 253, 256, 1000, 70_000] {
      let payload = Data((0..<count).map { UInt8(truncatingIfNeeded: $0) })
      for padding in [SealedBlob.Padding.none, .standard, .blocks(64)] {
        let envelope = try InboxEnvelope.seal(payload, to: key.publicKey, context: context, padding: padding)
        #expect(try InboxEnvelope.open(envelope, with: [key], context: context) == payload)
      }
    }
  }

  @Test func theSameRootKeyAndPurposeGiveTheSameKey() throws {
    let again = try Fixture.rootKey.inboxKey(for: Self.purpose)
    #expect(again.publicKey == key.publicKey)
    #expect(again.publicKey.keyID == key.publicKey.keyID)

    // Sealed to one, opened by the other.
    let envelope = try InboxEnvelope.seal(payload, to: key.publicKey, context: context)
    #expect(try InboxEnvelope.open(envelope, with: [again], context: context) == payload)
  }

  /// Pins the key pair a root key gives, so a change to how the seed is
  /// derived fails here. The value is this implementation's own.
  @Test func derivesThePinnedPublicKey() {
    #expect(key.publicKey.data.count == 1218)
    #expect(Array(key.publicKey.data.prefix(2)) == [0x01, 0x01])
    #expect(Data(SHA256.hash(data: key.publicKey.data)).hex == "c651fcfb2313a809af06c758566ff83f1c3afb8fdfc0176f0d5d8a541925dd20")
  }

  @Test func differentRootKeysAndPurposesGiveDifferentKeys() throws {
    let otherPurpose = try Fixture.rootKey.inboxKey(for: "test.inbox-2")
    #expect(otherKey.publicKey != key.publicKey)
    #expect(otherPurpose.publicKey != key.publicKey)
    #expect(otherKey.publicKey.keyID != key.publicKey.keyID)
    #expect(otherPurpose.publicKey.keyID != key.publicKey.keyID)
  }

  @Test func sealingTwiceGivesDifferentEnvelopes() throws {
    let first = try InboxEnvelope.seal(payload, to: key.publicKey, context: context)
    let second = try InboxEnvelope.seal(payload, to: key.publicKey, context: context)
    #expect(first != second)
    #expect(first.count == second.count)
  }

  @Test func layoutStartsWithVersionAlgorithmAndKeyID() throws {
    let envelope = try InboxEnvelope.seal(payload, to: key.publicKey, context: context, padding: .none)
    #expect(envelope[0] == 0x01)
    #expect(envelope[1] == 0x01)
    #expect(envelope.dropFirst(2).prefix(8) == key.publicKey.keyID)
    #expect(InboxEnvelope.keyID(of: envelope) == key.publicKey.keyID)
    // The plaintext is a 4-byte length and the payload.
    let overhead = Self.headerByteCount + Self.encapsulatedKeyByteCount + Self.tagByteCount
    #expect(envelope.count == overhead + 4 + payload.count)
  }

  @Test func paddingHidesTheLength() throws {
    let overhead = Self.headerByteCount + Self.encapsulatedKeyByteCount + Self.tagByteCount
    let short = try InboxEnvelope.seal(Data("a".utf8), to: key.publicKey, context: context)
    let longer = try InboxEnvelope.seal(Data(count: 200), to: key.publicKey, context: context)
    #expect(short.count == overhead + 256)
    #expect(longer.count == short.count)
    #expect(try InboxEnvelope.seal(Data(count: 253), to: key.publicKey, context: context).count == overhead + 512)
  }

  @Test func theWrongKeyIsUnknown() throws {
    let envelope = try InboxEnvelope.seal(payload, to: key.publicKey, context: context)
    #expect(throws: InboxEnvelope.Error.unknownKey) {
      try InboxEnvelope.open(envelope, with: [otherKey], context: context)
    }
    #expect(throws: InboxEnvelope.Error.unknownKey) {
      try InboxEnvelope.open(envelope, with: [], context: context)
    }
  }

  @Test func opensWithAListThatIncludesThePreviousKey() throws {
    let envelope = try InboxEnvelope.seal(payload, to: otherKey.publicKey, context: context)
    #expect(try InboxEnvelope.open(envelope, with: [key, otherKey], context: context) == payload)
  }

  @Test func theWrongContextFails() throws {
    let envelope = try InboxEnvelope.seal(payload, to: key.publicKey, context: context)
    #expect(throws: InboxEnvelope.Error.authenticationFailed) {
      try InboxEnvelope.open(envelope, with: [key], context: Data("other".utf8))
    }
  }

  @Test func anyChangedByteFails() throws {
    let envelope = try InboxEnvelope.seal(payload, to: key.publicKey, context: context, padding: .none)
    // The key id, the encapsulated key, the ciphertext and the tag.
    let offsets = [2, 9, 10, 500, 10 + 1119, 10 + 1120, envelope.count - 17, envelope.count - 1]
    for offset in offsets {
      var changed = envelope
      changed[offset] ^= 0x01
      #expect(throws: InboxEnvelope.Error.self) {
        try InboxEnvelope.open(changed, with: [key], context: context)
      }
    }
  }

  /// The key id is authenticated too: an envelope relabelled for another
  /// key doesn't open with it.
  @Test func aSwappedKeyIDFails() throws {
    var envelope = try InboxEnvelope.seal(payload, to: key.publicKey, context: context)
    envelope.replaceSubrange(2..<10, with: otherKey.publicKey.keyID)
    #expect(throws: InboxEnvelope.Error.authenticationFailed) {
      try InboxEnvelope.open(envelope, with: [otherKey], context: context)
    }
  }

  @Test func truncatedEnvelopesAreMalformed() throws {
    let envelope = try InboxEnvelope.seal(Data(), to: key.publicKey, context: context, padding: .none)
    let shortest = Self.headerByteCount + Self.encapsulatedKeyByteCount + Self.tagByteCount
    for count in [0, 1, 9, 10, 600, shortest - 1] {
      #expect(throws: InboxEnvelope.Error.malformed) {
        try InboxEnvelope.open(envelope.prefix(count), with: [key], context: context)
      }
    }
    #expect(throws: InboxEnvelope.Error.authenticationFailed) {
      try InboxEnvelope.open(envelope.dropLast(), with: [key], context: context)
    }
    #expect(InboxEnvelope.keyID(of: envelope.prefix(9)) == nil)
  }

  @Test func unknownVersionsAndAlgorithmsAreRefused() throws {
    let envelope = try InboxEnvelope.seal(payload, to: key.publicKey, context: context)

    var laterVersion = envelope
    laterVersion[0] = 0x02
    #expect(throws: InboxEnvelope.Error.unknownVersion) {
      try InboxEnvelope.open(laterVersion, with: [key], context: context)
    }
    #expect(InboxEnvelope.keyID(of: laterVersion) == nil)

    var otherAlgorithm = envelope
    otherAlgorithm[1] = 0x7f
    #expect(throws: InboxEnvelope.Error.unknownAlgorithm) {
      try InboxEnvelope.open(otherAlgorithm, with: [key], context: context)
    }
  }

  @Test func publicKeysSurviveSerialization() throws {
    let data = key.publicKey.data
    let restored = try #require(InboxPublicKey(data: data))
    #expect(restored == key.publicKey)
    #expect(restored.keyID == key.publicKey.keyID)
    #expect(restored.algorithm == .xWingAES256GCM)
    #expect(restored.keyID.count == 8)
    #expect(restored.keyID == Data(SHA256.hash(data: data).prefix(8)))

    let envelope = try InboxEnvelope.seal(payload, to: restored, context: context)
    #expect(try InboxEnvelope.open(envelope, with: [key], context: context) == payload)
  }

  @Test func badPublicKeysAreRefused() {
    let data = key.publicKey.data
    #expect(InboxPublicKey(data: Data()) == nil)
    #expect(InboxPublicKey(data: data.dropLast()) == nil)
    #expect(InboxPublicKey(data: data + [0]) == nil)

    var laterVersion = data
    laterVersion[0] = 0x02
    #expect(InboxPublicKey(data: laterVersion) == nil)

    var otherAlgorithm = data
    otherAlgorithm[1] = 0x7f
    #expect(InboxPublicKey(data: otherAlgorithm) == nil)
  }

  @Test func roundTripsCodableValues() throws {
    let item = Item(text: "Buy milk", count: 3)
    let envelope = try InboxEnvelope.seal(encoding: item, to: key.publicKey, context: context)
    #expect(try InboxEnvelope.open(Item.self, from: envelope, with: [key], context: context) == item)

    let notAnItem = try InboxEnvelope.seal(payload, to: key.publicKey, context: context)
    #expect(throws: InboxEnvelope.Error.invalidPayload) {
      try InboxEnvelope.open(Item.self, from: notAnItem, with: [key], context: context)
    }
  }

}

@Suite("SealingKey export")
struct SealingKeyExportTests {

  // MARK: - Private properties

  private let key = Fixture.rootKey.sealingKey(for: Fixture.purpose)
  private let context = Data("context".utf8)

  // MARK: - Public methods

  @Test func anExportedKeyOpensWhatTheOriginalSealed() throws {
    let exported = key.exportedData
    #expect(exported.count == SealingKey.exportedByteCount)
    #expect(exported.prefix(8) == Fixture.rootKey.fingerprint.data)

    let rebuilt = try #require(SealingKey(exportedData: exported))
    #expect(rebuilt.fingerprint == key.fingerprint)

    let blob = try SealedBlob.seal(Data("titles".utf8), with: key, context: context)
    #expect(try SealedBlob.open(blob, with: [rebuilt], context: context) == Data("titles".utf8))

    let back = try SealedBlob.seal(Data("back".utf8), with: rebuilt, context: context)
    #expect(try SealedBlob.open(back, with: [key], context: context) == Data("back".utf8))
  }

  /// The exported key is for one purpose: it opens nothing sealed for another.
  @Test func anExportedKeyOpensNothingElse() throws {
    let rebuilt = try #require(SealingKey(exportedData: key.exportedData))
    let other = Fixture.rootKey.sealingKey(for: "test.other")
    let blob = try SealedBlob.seal(Data("note".utf8), with: other, context: context)
    #expect(throws: SealedBlob.Error.authenticationFailed) {
      try SealedBlob.open(blob, with: [rebuilt], context: context)
    }
    #expect(key.exportedData.suffix(32) != Fixture.rootKeyData)
  }

  @Test func exportsOfTheWrongLengthAreRefused() {
    #expect(SealingKey(exportedData: Data()) == nil)
    #expect(SealingKey(exportedData: key.exportedData.dropLast()) == nil)
    #expect(SealingKey(exportedData: key.exportedData + [0]) == nil)
  }

}
