import Foundation

/// Whether a passcode is digits, typed on a number pad, or a password.
public enum PasscodeKind: String, Codable, CaseIterable, Sendable {

  /// Digits only.
  case pin
  /// Anything else: letters, words, symbols.
  case password

  // MARK: - Initializers

  /// The kind `passcode` is, the way `PassphrasePolicy` tells them apart.
  public init(of passcode: String) {
    let normalized = passcode.precomposedStringWithCompatibilityMapping
    let isDigits = !normalized.isEmpty && normalized.allSatisfy { ("0"..."9").contains($0) }
    self = isDigits ? .pin : .password
  }

}

/// A `PassVaultStore.Record` as an app keeps it on the device, with what
/// the unlock screen needs to know about it.
public struct PasscodeRecord: Codable, Equatable, Sendable {

  // MARK: - Public properties

  public let record: PassVaultStore.Record
  /// Whether the unlock screen shows a number pad or a password field.
  public let kind: PasscodeKind
  public let createdAt: Date

  // MARK: - Initializers

  public init(record: PassVaultStore.Record, kind: PasscodeKind, createdAt: Date = .now) {
    self.record = record
    self.kind = kind
    self.createdAt = createdAt
  }

}

/// Where an app keeps one vault's passcode records, on the device that
/// made them, normally in the Keychain with `KeychainPasscodeRecordStore`.
/// A record is no use elsewhere: the secret that opens it stays here.
@MainActor
public protocol PasscodeRecordStore: AnyObject {

  /// Every record of the vault, newest first.
  func passcodeRecords() throws -> [PasscodeRecord]

  /// Deletes the records in `old` and saves `new` in their place, in one
  /// save if the store has such a thing.
  func replacePasscodeRecords(_ old: [PassVaultStore.Record], with new: PasscodeRecord?) throws

}

/// A record store that forgets everything when it is released, for
/// previews and tests.
@MainActor
public final class InMemoryPasscodeRecordStore: PasscodeRecordStore {

  // MARK: - Public properties

  public private(set) var records: [PasscodeRecord] = []

  // MARK: - Initializers

  public init() {}

  // MARK: - Public methods

  public func passcodeRecords() -> [PasscodeRecord] {
    records.sorted { $0.createdAt > $1.createdAt }
  }

  public func replacePasscodeRecords(_ old: [PassVaultStore.Record], with new: PasscodeRecord?) throws {
    records.removeAll { old.contains($0.record) }
    if let new { records.append(new) }
  }

}

/// Keeps one vault's passcode records in a `SecretStore`, normally the
/// Keychain, on this device only and out of backups, like the secret that
/// opens them.
@MainActor
public final class KeychainPasscodeRecordStore: PasscodeRecordStore {

  // MARK: - Private properties

  private let secrets: any SecretStore
  private let account: String

  // MARK: - Initializers

  /// - Parameters:
  ///   - secrets: Where the records are kept, normally the same
  ///     `KeychainSecretStore` as the vault's lock.
  ///   - vaultID: The vault the records unlock.
  public init(secrets: any SecretStore, vaultID: UUID) {
    self.secrets = secrets
    account = "passvault.\(vaultID.uuidString).records"
  }

  // MARK: - Public methods

  public func passcodeRecords() throws -> [PasscodeRecord] {
    guard let data = try secrets.read(account) else { return [] }
    // Only this type writes it, so anything unreadable counts as none.
    let records = (try? JSONDecoder().decode([PasscodeRecord].self, from: data)) ?? []
    return records.sorted { $0.createdAt > $1.createdAt }
  }

  public func replacePasscodeRecords(_ old: [PassVaultStore.Record], with new: PasscodeRecord?) throws {
    var records = try passcodeRecords()
    records.removeAll { old.contains($0.record) }
    if let new { records.append(new) }
    if records.isEmpty {
      try secrets.remove(account)
    } else {
      try secrets.write(JSONEncoder().encode(records), to: account, synced: false)
    }
  }

}
