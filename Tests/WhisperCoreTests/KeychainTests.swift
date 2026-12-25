import Foundation
import Security
import Testing
@testable import WhisperCore

/// Whether the tests can reach the data protection Keychain. A plain
/// `swift test` run has no entitlement for it, and a locked Mac refuses
/// access, so the Keychain suites are skipped there. They run when the
/// package is tested from inside an app's test target.
enum KeychainProbe {

  // MARK: - Public static properties

  static let isAvailable: Bool = {
    let store = KeychainSecretStore(service: "com.tapmoko.whispercore.tests.probe.\(UUID().uuidString)")
    do {
      try store.write(Data([1]), to: "probe", synced: false)
      try store.remove("probe")
      return true
    } catch {
      return false
    }
  }()

}

@Suite(
  "KeychainKeyStore",
  .serialized,
  .enabled(if: KeychainProbe.isAvailable, "The Keychain can't be reached from this test run")
)
struct KeychainKeyStoreTests {

  // MARK: - Private properties

  private let store = KeychainKeyStore(service: "com.tapmoko.whispercore.tests.\(UUID().uuidString)")

  // MARK: - Public methods

  @Test func storesReplacesAndDeletesTheLocalKey() throws {
    defer { try? store.deleteKey(in: .local) }
    let first = Data(repeating: 1, count: 32)
    let second = Data(repeating: 2, count: 32)

    #expect(try store.key(in: .local) == nil)
    try store.setKey(first, in: .local)
    #expect(try store.key(in: .local)?.data == first)
    try store.setKey(second, in: .local)
    #expect(try store.key(in: .local)?.data == second)
    try store.deleteKey(in: .local)
    #expect(try store.key(in: .local) == nil)
    try store.deleteKey(in: .local)
  }

  @Test func letsOnlyTheLocalKeyIntoBackups() throws {
    defer {
      try? store.deleteKey(in: .local)
      try? store.deleteKey(in: .previous)
    }
    let data = Data(repeating: 1, count: 32)
    try store.setKey(data, in: .local)
    #expect(try store.key(in: .local)?.isInBackups == false)
    try store.setKey(data, in: .local, savedAt: .now, inBackups: true)
    #expect(try store.key(in: .local)?.isInBackups == true)
    try store.setKey(data, in: .local, savedAt: .now, inBackups: false)
    #expect(try store.key(in: .local)?.isInBackups == false)

    try store.setKey(data, in: .previous, savedAt: .now, inBackups: true)
    #expect(try store.key(in: .previous)?.isInBackups == false)
  }

  @Test func keepsThePreviousKeyApartWithItsDate() throws {
    defer {
      try? store.deleteKey(in: .local)
      try? store.deleteKey(in: .previous)
    }
    let savedAt = Date(timeIntervalSince1970: 1_800_000_000)
    try store.setKey(Data(repeating: 1, count: 32), in: .local)
    try store.setKey(Data(repeating: 2, count: 32), in: .previous, savedAt: savedAt)

    #expect(try store.key(in: .local)?.data == Data(repeating: 1, count: 32))
    #expect(try store.key(in: .previous) == StoredKey(data: Data(repeating: 2, count: 32), savedAt: savedAt))
  }

}

@Suite(
  "KeychainSecretStore",
  .serialized,
  .enabled(if: KeychainProbe.isAvailable, "The Keychain can't be reached from this test run")
)
struct KeychainSecretStoreTests {

  // MARK: - Private properties

  private let store = KeychainSecretStore(service: "com.tapmoko.whispercore.tests.\(UUID().uuidString)")

  // MARK: - Public methods

  @Test func storesReplacesAndRemoves() throws {
    defer { try? store.remove("secret") }
    #expect(try store.read("secret") == nil)
    try store.write(Data([1, 2, 3]), to: "secret", synced: false)
    #expect(try store.read("secret") == Data([1, 2, 3]))
    try store.write(Data([4]), to: "secret", synced: false)
    #expect(try store.read("secret") == Data([4]))
    try store.remove("secret")
    #expect(try store.read("secret") == nil)
    try store.remove("secret")
  }

}

@Suite("In-memory stores")
struct InMemoryStoreTests {

  // MARK: - Public methods

  @Test func keyStoreKeepsSlotsApart() throws {
    let store = InMemoryKeyStore()
    let savedAt = Date(timeIntervalSince1970: 1_800_000_000)
    try store.setKey(Data([1]), in: .local, savedAt: savedAt)
    try store.setKey(Data([2]), in: .synced)
    #expect(try store.key(in: .local) == StoredKey(data: Data([1]), savedAt: savedAt))
    #expect(try store.key(in: .synced)?.data == Data([2]))
    #expect(try store.key(in: .previous) == nil)
    try store.deleteKey(in: .local)
    #expect(try store.key(in: .local) == nil)
  }

  @Test func secretStoreRemembersWhetherItSynced() throws {
    let store = InMemorySecretStore()
    #expect(try store.read("a") == nil)
    #expect(store.isSynced("a") == nil)
    try store.write(Data([1]), to: "a", synced: true)
    #expect(try store.read("a") == Data([1]))
    #expect(store.isSynced("a") == true)
    try store.remove("a")
    #expect(try store.read("a") == nil)
  }

}
