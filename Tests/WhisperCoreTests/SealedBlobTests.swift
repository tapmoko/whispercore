import CryptoKit
import Foundation
import Testing
@testable import WhisperCore

@Suite("SealedBlob")
struct SealedBlobTests {

  private struct Note: Codable, Equatable {

    var title: String
    var tags: [String]

  }

  // MARK: - Private properties

  private let key = Fixture.rootKey.sealingKey(for: Fixture.purpose)
  private let otherKey = Fixture.otherRootKey.sealingKey(for: Fixture.purpose)
  private let context = Data("context".utf8)
  private let payload = Data("hello whisper".utf8)

  // MARK: - Public methods

  /// The expected bytes come from an independent AES-256-GCM in Python, so
  /// any change to the format fails here.
  @Test func matchesTheReferenceBlob() throws {
    let nonce = try AES.GCM.Nonce(data: Data(hex: "a0a1a2a3a4a5a6a7a8a9aaab"))
    let blob = try SealedBlob.seal(payload, with: key, context: context, padding: .none, nonce: nonce)
    #expect(blob.hex == "019c557dc73b8e3847a0a1a2a3a4a5a6a7a8a9aaabf2116ed47151517665743532edf91ee9f3358da21e8ee3969ef26a683a2eb34cd9")

    let padded = try SealedBlob.seal(payload, with: key, context: context, padding: .standard, nonce: nonce)
    #expect(padded.count == 293)
    #expect(Data(SHA256.hash(data: padded)).hex
      == "1066cbd4070ebd1b85b097119b27ed5832f32f29ebd224ea166fb6c66dddd078")
  }

  @Test func opensTheReferenceBlob() throws {
    let blob = Data(hex: "019c557dc73b8e3847a0a1a2a3a4a5a6a7a8a9aaabf2116ed47151517665743532edf91ee9f3358da21e8ee3969ef26a683a2eb34cd9")
    #expect(try SealedBlob.open(blob, with: key, context: context) == payload)
  }

  @Test func roundTripsPayloadsOfManySizes() throws {
    for count in [0, 1, 251, 252, 253, 256, 1000, 70_000] {
      let payload = Data((0..<count).map { UInt8(truncatingIfNeeded: $0) })
      for padding in [SealedBlob.Padding.none, .standard, .blocks(64)] {
        let blob = try SealedBlob.seal(payload, with: key, context: context, padding: padding)
        #expect(try SealedBlob.open(blob, with: [key], context: context) == payload)
      }
    }
  }

  @Test func padsToWholeBlocks() throws {
    // 9 header + 12 nonce + 16 tag bytes surround the plaintext.
    let overhead = 37
    #expect(try SealedBlob.seal(Data(), with: key, context: context).count == overhead + 256)
    #expect(try SealedBlob.seal(Data(count: 252), with: key, context: context).count == overhead + 256)
    #expect(try SealedBlob.seal(Data(count: 253), with: key, context: context).count == overhead + 512)
    #expect(try SealedBlob.seal(Data(count: 253), with: key, context: context, padding: .none).count == overhead + 257)
  }

  @Test func neverSealsTheSameWayTwice() throws {
    let first = try SealedBlob.seal(payload, with: key, context: context)
    let second = try SealedBlob.seal(payload, with: key, context: context)
    #expect(first != second)
  }

  @Test func startsWithTheVersionAndFingerprint() throws {
    let blob = try SealedBlob.seal(payload, with: key, context: context)
    #expect(blob[0] == 1)
    #expect(SealedBlob.fingerprint(of: blob) == Fixture.rootKey.fingerprint)
    #expect(SealedBlob.fingerprint(of: Data([1, 2, 3])) == nil)
    #expect(SealedBlob.fingerprint(of: Data([2]) + blob.dropFirst()) == nil)
  }

  @Test func picksTheRightKeyAmongSeveral() throws {
    let blob = try SealedBlob.seal(payload, with: otherKey, context: context)
    #expect(try SealedBlob.open(blob, with: [key, otherKey], context: context) == payload)
  }

  @Test func refusesAnotherContext() throws {
    let blob = try SealedBlob.seal(payload, with: key, context: context)
    #expect(throws: SealedBlob.Error.authenticationFailed) {
      try SealedBlob.open(blob, with: key, context: Data("other".utf8))
    }
  }

  @Test func refusesAnotherPurpose() throws {
    let blob = try SealedBlob.seal(payload, with: key, context: context)
    let wrongPurpose = Fixture.rootKey.sealingKey(for: "test.other")
    #expect(throws: SealedBlob.Error.authenticationFailed) {
      try SealedBlob.open(blob, with: wrongPurpose, context: context)
    }
  }

  @Test func refusesAKeyItDoesNotName() throws {
    let blob = try SealedBlob.seal(payload, with: key, context: context)
    #expect(throws: SealedBlob.Error.unknownKey) {
      try SealedBlob.open(blob, with: otherKey, context: context)
    }
    #expect(throws: SealedBlob.Error.unknownKey) {
      try SealedBlob.open(blob, with: [], context: context)
    }
  }

  @Test func refusesAnyChangedByte() throws {
    let blob = try SealedBlob.seal(payload, with: key, context: context, padding: .none)
    for index in blob.indices {
      var changed = blob
      changed[index] ^= 0x01
      #expect(throws: SealedBlob.Error.self) {
        try SealedBlob.open(changed, with: key, context: context)
      }
    }
  }

  @Test func refusesWhatIsNotABlob() throws {
    #expect(throws: SealedBlob.Error.malformed) {
      try SealedBlob.open(Data(), with: key, context: context)
    }
    #expect(throws: SealedBlob.Error.malformed) {
      try SealedBlob.open(Data(count: 36), with: key, context: context)
    }
    let blob = try SealedBlob.seal(payload, with: key, context: context)
    #expect(throws: SealedBlob.Error.unknownVersion) {
      try SealedBlob.open(Data([2]) + blob.dropFirst(), with: key, context: context)
    }
  }

  @Test func opensASliceOfLargerData() throws {
    let blob = try SealedBlob.seal(payload, with: key, context: context)
    let wrapped = Data([9, 9, 9]) + blob
    #expect(try SealedBlob.open(wrapped.dropFirst(3), with: key, context: context) == payload)
    #expect(SealedBlob.fingerprint(of: wrapped.dropFirst(3)) == Fixture.rootKey.fingerprint)
  }

  @Test func roundTripsCodableValues() throws {
    let note = Note(title: "Groceries", tags: ["home", "weekly"])
    let blob = try SealedBlob.seal(encoding: note, with: key, context: context)
    #expect(try SealedBlob.open(Note.self, from: blob, with: [key], context: context) == note)
    #expect(throws: SealedBlob.Error.invalidPayload) {
      try SealedBlob.open([Int].self, from: blob, with: [key], context: context)
    }
  }

}
