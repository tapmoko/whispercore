import Foundation

/// Where this device is with the encryption key.
///
/// An app records which key is current by syncing `KeyRecord`s with its
/// data. Comparing the current record with the key this device holds
/// gives the state.
public enum KeyState: Equatable, Sendable {

  /// No key and nothing from other devices: create a key.
  case needsSetup

  /// No key, but data or a key record from another device: enter the key.
  case needsRecovery

  case ready

  /// The current key record names a key this device doesn't have: the
  /// key was changed on another device, or another device created its own
  /// first and that one won. Data should be read-only until that key is
  /// entered. `KeyVault.reconcile` does it without asking, when iCloud
  /// Keychain has the key.
  case keyChanged

  // MARK: - Initializers

  /// - Parameters:
  ///   - keyFingerprint: This device's key, or nil if it has none.
  ///   - currentRecordFingerprint: The key that `KeyRecord.current` names,
  ///     or nil with no records.
  ///   - hasData: Whether any encrypted data exists.
  public init(keyFingerprint: KeyFingerprint?, currentRecordFingerprint: KeyFingerprint?, hasData: Bool) {
    switch (keyFingerprint, currentRecordFingerprint) {
    case (nil, nil):
      self = hasData ? .needsRecovery : .needsSetup
    case (nil, _):
      self = .needsRecovery
    case (let key?, let record?) where key != record:
      self = .keyChanged
    default:
      self = .ready
    }
  }

  /// - Parameter records: Every key record that has synced to this device.
  public init(keyFingerprint: KeyFingerprint?, records: some Sequence<KeyRecord>, hasData: Bool) {
    self.init(
      keyFingerprint: keyFingerprint,
      currentRecordFingerprint: KeyRecord.current(among: records)?.fingerprint,
      hasData: hasData
    )
  }

  // MARK: - Public methods

  /// Whether a key may be used: only if it's the one the current key
  /// record names, or if there's no key record yet.
  public static func accepts(_ fingerprint: KeyFingerprint, currentRecordFingerprint: KeyFingerprint?) -> Bool {
    currentRecordFingerprint.map { $0 == fingerprint } ?? true
  }

}
