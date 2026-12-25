import Foundation

/// A version 3 passcode slot, pinned as first made. People's passcodes are
/// kept in this form: never capture it again to make a test pass.
///
/// Made from `Fixture.rootKey` with the passphrase "correct horse 123", the
/// secret `0x80..<0xa0`, the salt `0x40..<0x60`, 1000 rounds, the nonce
/// `a0a1…ab`, the vault and slot identifiers `PassVaultTests` uses, a
/// software enclave key of 32 `0x11` bytes agreeing with a peer key of 32
/// `0x22` bytes, and a software ML-KEM-1024 enclave key with the seed
/// `0x00..<0x40`.
enum PassVaultKEMFixture {

  // MARK: - Internal static properties

  /// The seed of the ML-KEM enclave key.
  static let kemKeySeed = Data(0x00..<0x40)

  /// The secret that was encapsulated to the ML-KEM key.
  static let kemSecret = "c4fe4cb67c82732a1c8f8717d760b987c5ec7409a1ebf47a92c6460702cba7a5"

  /// The unlock key, from an independent PBKDF2 and HKDF in Python over
  /// the stretched passphrase, the secret, the P-256 shared secret and
  /// `kemSecret`.
  static let unlockKey = "2bea6b71e4cb0f318187a3d0a77ddc93e2a14e35f19fae35e0c30cffefa7778d"

  /// The slot's wrapped key, in Base64.
  static let wrappedKey = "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"

}
