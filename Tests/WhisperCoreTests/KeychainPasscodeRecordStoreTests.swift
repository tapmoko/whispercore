import Foundation
import Testing
@testable import WhisperCore

@MainActor
@Suite("KeychainPasscodeRecordStore")
struct KeychainPasscodeRecordStoreTests {

  // MARK: - Private properties

  private let vaultID = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
  private let secrets = InMemorySecretStore()

  private var account: String { "passvault.\(vaultID.uuidString).records" }

  // MARK: - Public methods

  @Test func startsEmpty() throws {
    let store = KeychainPasscodeRecordStore(secrets: secrets, vaultID: vaultID)
    #expect(try store.passcodeRecords().isEmpty)
  }

  @Test func keepsRecordsOnThisDeviceNewestFirst() throws {
    let store = KeychainPasscodeRecordStore(secrets: secrets, vaultID: vaultID)
    let older = makeRecord(createdAt: Date(timeIntervalSince1970: 1_800_000_000), kind: .pin)
    let newer = makeRecord(createdAt: Date(timeIntervalSince1970: 1_800_000_100), kind: .password)

    try store.replacePasscodeRecords([], with: older)
    try store.replacePasscodeRecords([], with: newer)

    #expect(try store.passcodeRecords() == [newer, older])
    #expect(secrets.isSynced(account) == false)
    // A new launch reads them back.
    #expect(try KeychainPasscodeRecordStore(secrets: secrets, vaultID: vaultID).passcodeRecords() == [newer, older])
  }

  @Test func replacesOnlyTheRecordsGiven() throws {
    let store = KeychainPasscodeRecordStore(secrets: secrets, vaultID: vaultID)
    let first = makeRecord(createdAt: .distantPast, kind: .pin)
    let second = makeRecord(createdAt: .now, kind: .pin)
    let third = makeRecord(createdAt: .now, kind: .password)
    try store.replacePasscodeRecords([], with: first)
    try store.replacePasscodeRecords([], with: second)

    try store.replacePasscodeRecords([second.record], with: third)

    #expect(Set(try store.passcodeRecords().map(\.record.slot.id)) == [first.record.slot.id, third.record.slot.id])
  }

  @Test func removingTheLastRecordLeavesNothingBehind() throws {
    let store = KeychainPasscodeRecordStore(secrets: secrets, vaultID: vaultID)
    let record = makeRecord(createdAt: .now, kind: .pin)
    try store.replacePasscodeRecords([], with: record)

    try store.replacePasscodeRecords([record.record], with: nil)

    #expect(try store.passcodeRecords().isEmpty)
    #expect(try secrets.read(account) == nil)
  }

  @Test func passesOnAKeychainThatCantBeRead() throws {
    let store = KeychainPasscodeRecordStore(secrets: secrets, vaultID: vaultID)
    secrets.setReadError(KeychainError(status: errSecInteractionNotAllowed))
    #expect(throws: KeychainError.self) { try store.passcodeRecords() }
  }

  // MARK: - Private methods

  private func makeRecord(createdAt: Date, kind: PasscodeKind) -> PasscodeRecord {
    let slot = PassVault.Slot(id: UUID(), salt: Data(repeating: 1, count: 16), iterations: 1000, wrappedKey: Data(repeating: 2, count: 40))
    return PasscodeRecord(record: PassVaultStore.Record(slot: slot, secretID: Data(repeating: 3, count: 8)), kind: kind, createdAt: createdAt)
  }

}
