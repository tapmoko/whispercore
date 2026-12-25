import CryptoKit
import Foundation
import Testing
@testable import WhisperCore

@Suite("PassVault")
struct PassVaultTests {

  // MARK: - Private static properties

  /// Few enough rounds to keep the tests quick. Real slots use a million.
  private static let iterations = 1000

  // MARK: - Private properties

  private let rootKey = Fixture.rootKey
  private let secret = Data(0x80..<0xa0)
  private let vaultID = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
  private let slotID = UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")!

  // MARK: - Public methods

  /// The expected bytes come from an independent PBKDF2, HKDF and
  /// AES-256-GCM in Python, so any change to the format fails here.
  @Test func matchesTheReferenceSlot() throws {
    let slot = try PassVault.lock(
      rootKey,
      passphrase: "correct horse 123",
      secret: secret,
      vaultID: vaultID,
      slotID: slotID,
      iterations: Self.iterations,
      salt: Data(0x40..<0x60),
      nonce: AES.GCM.Nonce(data: Data(hex: "a0a1a2a3a4a5a6a7a8a9aaab"))
    )
    #expect(slot.wrappedKey.hex == "01a0a1a2a3a4a5a6a7a8a9aaabbb22bdd61c26fbe08d318637ac5943a3ea8f33c78bf2cc1cb1ae87ac1603ec5c229d5f8093de0a5bb8d5dfa0e23184af")
    #expect(try PassVault.unlock(slot, passphrase: "correct horse 123", secret: secret, vaultID: vaultID) == rootKey)
  }

  /// The peer key, shared secret and unlock key come from an independent
  /// P-256, PBKDF2 and HKDF in Python. The whole slot is pinned as first
  /// made, so any change to the format fails here.
  @Test func matchesTheReferenceEnclaveSlot() throws {
    let enclaveKey = try SoftwareEnclaveKeys().key(from: Data(repeating: 0x11, count: 32))
    let peer = try P256.KeyAgreement.PrivateKey(rawRepresentation: Data(repeating: 0x22, count: 32))
    let slot = try PassVault.lock(
      rootKey,
      passphrase: "correct horse 123",
      secret: secret,
      vaultID: vaultID,
      slotID: slotID,
      iterations: Self.iterations,
      salt: Data(0x40..<0x60),
      nonce: AES.GCM.Nonce(data: Data(hex: "a0a1a2a3a4a5a6a7a8a9aaab")),
      enclave: (enclaveKey, peer)
    )
    let peerKey = "04d65a93977caa3d1b081852ff57a79e465f1660577304baead505dd3a48589cf350185e895372df6221ea3a137557e473fddb6755f05bd507c3c533fce9c91285"
    #expect(try enclaveKey.sharedSecret(with: peer.publicKey).hex == "ccfc261f58193c98ca4ad4a53bbac6f0ee29bc4d48438090446908622ca79af6")
    #expect(slot.wrappedKey.prefix(66).hex == "02" + peerKey)

    let unlockKey = SymmetricKey(data: Data(hex: "df38849c323a7a09d110166573f87be1c82cdcba463e86d9dae6e3d68a9dff84"))
    let sealedBox = try AES.GCM.SealedBox(combined: slot.wrappedKey.dropFirst(66))
    let associatedData = Data([2]) + vaultID.bytes + slotID.bytes
    #expect(try AES.GCM.open(sealedBox, using: unlockKey, authenticating: associatedData) == rootKey.rawData)

    #expect(slot.wrappedKey.hex == "0204d65a93977caa3d1b081852ff57a79e465f1660577304baead505dd3a48589cf350185e895372df6221ea3a137557e473fddb6755f05bd507c3c533fce9c91285a0a1a2a3a4a5a6a7a8a9aaab00acc7f52c87367642d278905502035d76a216aa21b22d9689c6f63dc113ddc34d9b61f17679856b7228a81893bc7792")
    #expect(try PassVault.unlock(
      slot, passphrase: "correct horse 123", secret: secret, vaultID: vaultID, enclaveKey: enclaveKey
    ) == rootKey)
  }

  /// The slot is pinned as first made, and its unlock key comes from an
  /// independent PBKDF2 and HKDF in Python, so any change to the format
  /// fails here.
  @Test func matchesTheReferenceKEMSlot() throws {
    let enclave = SoftwareEnclaveKeys()
    let enclaveKey = try enclave.key(from: Data(repeating: 0x11, count: 32))
    let kemKey = try enclave.kemKey(from: PassVaultKEMFixture.kemKeySeed)
    let peer = try P256.KeyAgreement.PrivateKey(rawRepresentation: Data(repeating: 0x22, count: 32))
    let wrappedKey = try #require(Data(base64Encoded: PassVaultKEMFixture.wrappedKey))
    #expect(wrappedKey.count == 1 + 65 + 1568 + 12 + 32 + 16)
    let encapsulated = Data(wrappedKey.dropFirst(66).prefix(1568))
    #expect(wrappedKey.prefix(66) == Data([3]) + peer.publicKey.x963Representation)
    #expect(try kemKey.decapsulate(encapsulated).hex == PassVaultKEMFixture.kemSecret)

    // Made again with the same encapsulated secret, it is the same slot.
    let slot = try PassVault.lock(
      rootKey,
      passphrase: "correct horse 123",
      secret: secret,
      vaultID: vaultID,
      slotID: slotID,
      iterations: Self.iterations,
      salt: Data(0x40..<0x60),
      nonce: AES.GCM.Nonce(data: Data(hex: "a0a1a2a3a4a5a6a7a8a9aaab")),
      enclave: (enclaveKey, peer),
      encapsulation: (Data(hex: PassVaultKEMFixture.kemSecret), encapsulated)
    )
    #expect(slot.wrappedKey == wrappedKey)
    #expect(slot.needsEnclaveKey && slot.needsEnclaveKEMKey)

    let unlockKey = SymmetricKey(data: Data(hex: PassVaultKEMFixture.unlockKey))
    let sealedBox = try AES.GCM.SealedBox(combined: wrappedKey.dropFirst(66 + 1568))
    let associatedData = Data([3]) + vaultID.bytes + slotID.bytes + wrappedKey.dropFirst().prefix(65 + 1568)
    #expect(try AES.GCM.open(sealedBox, using: unlockKey, authenticating: associatedData) == rootKey.rawData)

    let pinned = PassVault.Slot(id: slotID, salt: Data(0x40..<0x60), iterations: Self.iterations, wrappedKey: wrappedKey)
    #expect(try PassVault.unlock(
      pinned, passphrase: "correct horse 123", secret: secret, vaultID: vaultID,
      enclaveKey: enclaveKey, enclaveKEMKey: kemKey
    ) == rootKey)
  }

  @Test func aKEMSlotOpensOnlyWithBothEnclaveKeys() throws {
    let enclave = SoftwareEnclaveKeys()
    let enclaveKey = try enclave.makeKey().key
    let kemKey = try enclave.makeKEMKey().key
    let slot = try PassVault.lock(
      rootKey, passphrase: "1234", secret: secret, vaultID: vaultID, iterations: Self.iterations,
      enclaveKey: enclaveKey, enclaveKEMKey: kemKey
    )
    #expect(slot.needsEnclaveKey && slot.needsEnclaveKEMKey)
    #expect(try PassVault.unlock(
      slot, passphrase: "1234", secret: secret, vaultID: vaultID, enclaveKey: enclaveKey, enclaveKEMKey: kemKey
    ) == rootKey)
    #expect(throws: PassVault.Error.enclaveKeyNeeded) {
      try PassVault.unlock(slot, passphrase: "1234", secret: secret, vaultID: vaultID, enclaveKey: enclaveKey)
    }
    #expect(throws: PassVault.Error.enclaveKeyNeeded) {
      try PassVault.unlock(slot, passphrase: "1234", secret: secret, vaultID: vaultID, enclaveKEMKey: kemKey)
    }
    // Another ML-KEM key, or another P-256 key, doesn't open it.
    #expect(throws: PassVault.Error.wrongPassphraseOrDamaged) {
      try PassVault.unlock(
        slot, passphrase: "1234", secret: secret, vaultID: vaultID,
        enclaveKey: enclaveKey, enclaveKEMKey: try enclave.makeKEMKey().key
      )
    }
    #expect(throws: PassVault.Error.wrongPassphraseOrDamaged) {
      try PassVault.unlock(
        slot, passphrase: "1234", secret: secret, vaultID: vaultID,
        enclaveKey: try enclave.makeKey().key, enclaveKEMKey: kemKey
      )
    }
    #expect(throws: PassVault.Error.wrongPassphraseOrDamaged) {
      try PassVault.unlock(
        slot, passphrase: "1235", secret: secret, vaultID: vaultID, enclaveKey: enclaveKey, enclaveKEMKey: kemKey
      )
    }
    // A changed peer key or encapsulated secret doesn't either.
    for index in [1, 66] {
      var changed = slot.wrappedKey
      changed[index] ^= 1
      let damaged = PassVault.Slot(id: slot.id, salt: slot.salt, iterations: slot.iterations, wrappedKey: changed)
      #expect(throws: PassVault.Error.self) {
        try PassVault.unlock(
          damaged, passphrase: "1234", secret: secret, vaultID: vaultID, enclaveKey: enclaveKey, enclaveKEMKey: kemKey
        )
      }
    }
    // The ML-KEM key never stands in for the P-256 one.
    #expect(throws: PassVault.Error.enclaveKeyNeeded) {
      try PassVault.lock(
        rootKey, passphrase: "1234", secret: secret, vaultID: vaultID, iterations: Self.iterations,
        enclaveKEMKey: kemKey
      )
    }
  }

  @Test func anEnclaveSlotOpensOnlyWithItsEnclaveKey() throws {
    let enclave = SoftwareEnclaveKeys()
    let enclaveKey = try enclave.makeKey().key
    let slot = try PassVault.lock(
      rootKey, passphrase: "1234", secret: secret, vaultID: vaultID, iterations: Self.iterations,
      enclaveKey: enclaveKey
    )
    #expect(slot.needsEnclaveKey)
    #expect(slot.wrappedKey.count == 1 + 65 + 12 + 32 + 16)
    #expect(try PassVault.unlock(
      slot, passphrase: "1234", secret: secret, vaultID: vaultID, enclaveKey: enclaveKey
    ) == rootKey)
    #expect(throws: PassVault.Error.enclaveKeyNeeded) {
      try PassVault.unlock(slot, passphrase: "1234", secret: secret, vaultID: vaultID)
    }
    #expect(throws: PassVault.Error.wrongPassphraseOrDamaged) {
      try PassVault.unlock(
        slot, passphrase: "1234", secret: secret, vaultID: vaultID, enclaveKey: try enclave.makeKey().key
      )
    }
    #expect(throws: PassVault.Error.wrongPassphraseOrDamaged) {
      try PassVault.unlock(slot, passphrase: "1235", secret: secret, vaultID: vaultID, enclaveKey: enclaveKey)
    }
    #expect(!(try makeSlot(passphrase: "1234")).needsEnclaveKey)
  }

  @Test func opensWithTheRightPassphrase() throws {
    for passphrase in ["1234", "a much longer alphanumeric password 42!", "пароль"] {
      let slot = try makeSlot(passphrase: passphrase)
      #expect(slot.salt.count == 32)
      #expect(slot.iterations == Self.iterations)
      #expect(slot.wrappedKey.count == 1 + 12 + 32 + 16)
      #expect(try PassVault.unlock(slot, passphrase: passphrase, secret: secret, vaultID: vaultID) == rootKey)
    }
  }

  @Test func refusesAWrongPassphrase() throws {
    let slot = try makeSlot(passphrase: "1234")
    #expect(throws: PassVault.Error.wrongPassphraseOrDamaged) {
      try PassVault.unlock(slot, passphrase: "1235", secret: secret, vaultID: vaultID)
    }
  }

  @Test func refusesAWrongSecret() throws {
    let slot = try makeSlot(passphrase: "1234")
    #expect(throws: PassVault.Error.wrongPassphraseOrDamaged) {
      try PassVault.unlock(slot, passphrase: "1234", secret: PassVault.makeSecret(), vaultID: vaultID)
    }
  }

  @Test func refusesAnotherVault() throws {
    let slot = try makeSlot(passphrase: "1234")
    #expect(throws: PassVault.Error.wrongPassphraseOrDamaged) {
      try PassVault.unlock(slot, passphrase: "1234", secret: secret, vaultID: UUID())
    }
  }

  @Test func refusesASlotCopiedOverAnother() throws {
    let slot = try makeSlot(passphrase: "1234")
    let moved = PassVault.Slot(id: UUID(), salt: slot.salt, iterations: slot.iterations, wrappedKey: slot.wrappedKey)
    #expect(throws: PassVault.Error.wrongPassphraseOrDamaged) {
      try PassVault.unlock(moved, passphrase: "1234", secret: secret, vaultID: vaultID)
    }
  }

  @Test func refusesAChangedSlot() throws {
    let slot = try makeSlot(passphrase: "1234")
    var wrapped = slot.wrappedKey
    wrapped[20] ^= 0x01
    let changed = PassVault.Slot(id: slot.id, salt: slot.salt, iterations: slot.iterations, wrappedKey: wrapped)
    #expect(throws: PassVault.Error.wrongPassphraseOrDamaged) {
      try PassVault.unlock(changed, passphrase: "1234", secret: secret, vaultID: vaultID)
    }
    let fewerRounds = PassVault.Slot(id: slot.id, salt: slot.salt, iterations: 999, wrappedKey: slot.wrappedKey)
    #expect(throws: PassVault.Error.wrongPassphraseOrDamaged) {
      try PassVault.unlock(fewerRounds, passphrase: "1234", secret: secret, vaultID: vaultID)
    }
  }

  @Test func refusesWhatIsNotASlot() throws {
    let slot = try makeSlot(passphrase: "1234")
    let empty = PassVault.Slot(id: slot.id, salt: slot.salt, iterations: slot.iterations, wrappedKey: Data())
    #expect(throws: PassVault.Error.malformed) {
      try PassVault.unlock(empty, passphrase: "1234", secret: secret, vaultID: vaultID)
    }
    let later = PassVault.Slot(
      id: slot.id, salt: slot.salt, iterations: slot.iterations, wrappedKey: Data([9]) + slot.wrappedKey.dropFirst()
    )
    #expect(throws: PassVault.Error.unknownVersion) {
      try PassVault.unlock(later, passphrase: "1234", secret: secret, vaultID: vaultID)
    }
  }

  @Test func refusesValuesThatDidNotComeFromHere() throws {
    #expect(throws: PassVault.Error.keyDerivationFailed) {
      try PassVault.lock(rootKey, passphrase: "1234", secret: secret, vaultID: vaultID, iterations: 0)
    }
    #expect(throws: PassVault.Error.keyDerivationFailed) {
      try PassVault.lock(
        rootKey, passphrase: "1234", secret: secret, vaultID: vaultID,
        iterations: PassVault.maximumIterations + 1
      )
    }
    #expect(throws: PassVault.Error.keyDerivationFailed) {
      try PassVault.lock(
        rootKey, passphrase: "1234", secret: Data(count: 8), vaultID: vaultID, iterations: Self.iterations
      )
    }
    let slot = try makeSlot(passphrase: "1234")
    let noSalt = PassVault.Slot(id: slot.id, salt: Data(), iterations: slot.iterations, wrappedKey: slot.wrappedKey)
    #expect(throws: PassVault.Error.keyDerivationFailed) {
      try PassVault.unlock(noSalt, passphrase: "1234", secret: secret, vaultID: vaultID)
    }
  }

  @Test func theSamePassphraseTypedAnotherWayOpens() throws {
    // "é" as one character, and as "e" followed by a combining accent.
    let slot = try makeSlot(passphrase: "caf\u{00e9}")
    #expect(try PassVault.unlock(slot, passphrase: "cafe\u{0301}", secret: secret, vaultID: vaultID) == rootKey)
    // Full-width digits, as some keyboards type them.
    let digits = try makeSlot(passphrase: "1234")
    #expect(try PassVault.unlock(digits, passphrase: "１２３４", secret: secret, vaultID: vaultID) == rootKey)
  }

  @Test func everySlotIsDifferent() throws {
    let first = try makeSlot(passphrase: "1234")
    let second = try makeSlot(passphrase: "1234")
    #expect(first.id != second.id)
    #expect(first.salt != second.salt)
    #expect(first.wrappedKey != second.wrappedKey)
  }

  @Test func slotsSurviveCoding() throws {
    let slot = try makeSlot(passphrase: "1234")
    let decoded = try JSONDecoder().decode(PassVault.Slot.self, from: JSONEncoder().encode(slot))
    #expect(decoded == slot)
    #expect(try PassVault.unlock(decoded, passphrase: "1234", secret: secret, vaultID: vaultID) == rootKey)
  }

  @Test func secretsAre32RandomBytes() {
    #expect(PassVault.makeSecret().count == 32)
    #expect(PassVault.makeSecret() != PassVault.makeSecret())
  }

  @Test func usesAMillionRoundsByDefault() {
    #expect(PassVault.defaultIterations == 1_000_000)
  }

  @Test func lockoutGrowsWithWrongPassphrases() {
    var lockout = PassVault.Lockout()
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    for _ in 0..<4 {
      lockout.recordFailure(at: start)
      #expect(lockout.lockedUntil(at: start) == nil)
    }
    lockout.recordFailure(at: start)
    #expect(lockout.lockedUntil(at: start) == start.addingTimeInterval(60))
    #expect(lockout.lockedUntil(at: start.addingTimeInterval(60)) == nil)

    #expect(PassVault.Lockout.delay(afterFailures: 6) == 300)
    #expect(PassVault.Lockout.delay(afterFailures: 7) == 900)
    #expect(PassVault.Lockout.delay(afterFailures: 8) == 3600)
    #expect(PassVault.Lockout.delay(afterFailures: 9) == 10_800)
    #expect(PassVault.Lockout.delay(afterFailures: 50) == 10_800)

    lockout.reset()
    #expect(lockout == PassVault.Lockout())
  }

  @Test func settingTheClockBackDoesNotShortenTheWait() {
    var lockout = PassVault.Lockout()
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    for _ in 0..<5 { lockout.recordFailure(at: start) }
    let earlier = start.addingTimeInterval(-3600)
    #expect(lockout.lockedUntil(at: earlier) == earlier.addingTimeInterval(60))
  }

  // MARK: - Private methods

  private func makeSlot(passphrase: String) throws -> PassVault.Slot {
    try PassVault.lock(
      rootKey, passphrase: passphrase, secret: secret, vaultID: vaultID, iterations: Self.iterations
    )
  }

}
