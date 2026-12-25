import Foundation
import Testing
@testable import WhisperCore

/// What apps keep of WhisperCore's types, pinned to bytes as they're
/// written today. Apps have shipped with these, so a failure means a
/// passcode or a key record people have saved would no longer read: change
/// the code back, don't edit the fixture. A new format adds a fixture
/// beside the old ones, which must still read.
///
/// The bytes of a sealed blob, a passcode slot, a recovery phrase and a
/// key's fingerprint and subkeys are pinned in their own suites
/// (`SealedBlobTests`, `PassVaultTests`, `RootKeyTests`, `KeyCodeTests`,
/// `PassVaultStoreTests`).
@MainActor
@Suite("Frozen formats")
struct FrozenFormatTests {

  // MARK: - Private static properties

  private static let vaultID = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
  private static let passphrase = "correct horse 123"
  /// The secret `PassVaultTests` locks its reference slot with.
  private static let secret = Data(0x80..<0xa0)

  /// The records `KeychainPasscodeRecordStore` keeps in the Keychain: a
  /// JSON array of `PasscodeRecord`, written by `JSONEncoder` with its
  /// default strategies (dates as seconds since 2001, data as Base64). The
  /// slot is `PassVaultTests`' reference slot, so it opens with
  /// `passphrase` and `secret` to `Fixture.rootKey`.
  private static let passcodeRecordsV1 = #"[{"record":{"slot":{"id":"AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE","salt":"QEFCQ0RFRkdISUpLTE1OT1BRUlNUVVZXWFlaW1xdXl8=","iterations":1000,"wrappedKey":"AaChoqOkpaanqKmqq7sivdYcJvvgjTGGN6xZQ6PqjzPHi\/LMHLGuh6wWA+xcIp1fgJPeClu41d+g4jGErw=="},"secretID":"3tBGX1P1CBA="},"kind":"password","createdAt":788000000}]"#

  /// What `passcodeRecordsV1` holds.
  private static var passcodeRecord: PasscodeRecord {
    PasscodeRecord(
      record: PassVaultStore.Record(
        slot: PassVault.Slot(
          id: UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")!,
          salt: Data(0x40..<0x60),
          iterations: 1000,
          wrappedKey: Data(hex: "01a0a1a2a3a4a5a6a7a8a9aaabbb22bdd61c26fbe08d318637ac5943a3ea8f33c78bf2cc1cb1ae87ac1603ec5c229d5f8093de0a5bb8d5dfa0e23184af")
        ),
        secretID: Data(hex: "ded0465f53f50810")
      ),
      kind: .password,
      createdAt: Date(timeIntervalSinceReferenceDate: 788_000_000)
    )
  }

  /// `KeyRecord.proof` of `Fixture.otherRootKey` replacing
  /// `Fixture.rootKey`. Apps sync it with the record, and every device
  /// checks it.
  private static let proofV1 = Data(hex: "8def7d9afd7cd3ec03fef01322ad8b8c1093780b2022a0bb48a0d382f83d2d51")

  /// An inbox envelope v1 holding "hello inbox", sealed with standard
  /// padding to `Fixture.rootKey`'s inbox key for "test.inbox", with the
  /// context "context". Envelopes wait in an app's inbox, so one sealed by
  /// an older version may be opened by a newer one.
  private static let inboxEnvelopeV1 = "AQHGUfz7IxOoCVjyolkDYcFUjKXELQr177Um1i0m04ISmiRyammDtjYeArVki+WM6uACPNyhiYrbeC5t1wB31HKwlf1v0IvwoWUbQTBp0eWx82rYJ4IpBAYsDujHOWpGIF80yT2lXjGPa8aJnyyUeBpgSZcITd+PEdVyiUEGJRmhCHNwGLDw3Fiajtp1BIRJXZxgStO/mvub9XtAfMWqyT6m5XglcAzra1qemkdfOjbIin9gw6SE1iKuNi2+UieaaFUXx8z9MYvmk1Tp2TU1Mb3Zfm6ta58+bTwpXXbYMh2U1yuT+NZy9EGCSmUsvoFl13OzIpHFsdtzJloD2rgmAA9v/UTncqQRsn8MxGz1Ykb/6eh70HEt58sOCycUWp1QAZGO34Tr8KiWqsfpxAZhI/IaGHsgjJJegC1Zxir5GKPDTYzVbiIhptTOrEKnJnsWi4eItE93WxJz5hrA4nEJBGO2sxflvCfiJOJE7OeeM4qQT/NFZljLEc4wJmNtNRoS5lQhxExZ/RPDa3qA23AxX47DDxHOpsoEj0AQBBnN0QdqjYsN8zcl75v+NPsCbdOtbVDCB8rLYJo5gbgs9CykCM7VXl+6/Ky2trnaFww/TVuz4XYejlbFQbOofOTZnE2vf3CxyUpyUQKreMPLXNvltQwEHcIVBPKr/YUYKxf4P0l3UgrvRgA7GIGNhyCjs9/+2d34gtAFq/UwMoYnkQ5sg1J0IKrprwmb0n8oN9FuS2Vy+ujWM37kQsKiRARRzoSsa8y29G6X0efeuLNCauerraQ1a0yc5tLuAfIfi3n09PAsZqa6rg+6/Utoo12Fo1aGV4dWEJI6dIjPp9MZGi7YJoaLGXbVYMNYWUpatXMRXRfBl4kHRVvPYA7AvN3uWMstUEoGPCoXjjQ+IXpMQqngV1HfZ2ySdSW9AL5tNTAdIYmtbwxAWzaozZIYAs/ePcyNdruVA9jDggBWjEWDfsLnSzJNiLY14beApER/eIsCudQBB8nW6cJ/7o8X4PDaVmCA/tQ1otjDIsjII3ztadoJE4ljqO8WHbQNmFND3tB8r3UhFBhU9bINz6pcTiHPvnLqdBPwYuyq1ggkJAaveaJVmaFst1zP1/5AvS2G61eQPiBuZvgoUhfYd+fgfWL8psTngnLWqHvpC6eUL6qC9zWDOdQ5D11B2SsLfiMUuh2tvnFUhTp9OBH0hlIFiUwCQfCjsqDrF/c4nE7qu9tkzhoI8ooTVr8zjIeWOdwAGIX++iDro1X0yaOYA09lhsiM9bp0N5FHVie9jpKyhWWsWwRiw+P05Tf8QfYInpjeFMc0hX8Ce+QHzWENt0i15rVE4cXM9EZLwkrWSW/jGx8xgo+EhuUefVLArTX5ovRIalLWiCkL87nb1eZCpiZQzuWeNbGZ+rB4xBq4lBo2ixmEXRFyjscputbU+R/btIIxMDm4hN057WpBnkpnmpFYOzjIm8BmKgkZSdKSHkzbSuRKXpA7az9jtPTGeAepeyNw7pUROAZLnoMhoDtc1yWflAeSP/NqUHt6jfaDccJ5f3bFaTzNx6F87pq26+6WVXWA3Gpd4kD9IoQJdwpoJqBDELVLcW1zlyP2+wcZHZo2d1n0yr2zliYq8BqCZOXPmXpgUbj8uyfwF5094Xwe19w7awI4bjKqQyPQbJ94yKwDC5QRpMmbT4KsQmJ16ah7DpGJ2lPm62qhgwk67vs5ip7cWAJ+seifE+glJYS0owP1dQysNHmJreXksC/2kgwRrr8XfYxxIA9xRpMc6c/80yE303MyqOUjounfmrcZW25wSAd7usiJwEHCgbJAN3ZomgGCkqKf53vxvrzqS/cE2EzUsS8f/ioays8M8T/xm6aEFA=="

  // MARK: - Public methods

  @Test func inboxEnvelopesStillOpen() throws {
    let key = try Fixture.rootKey.inboxKey(for: "test.inbox")
    let envelope = try #require(Data(base64Encoded: Self.inboxEnvelopeV1))
    #expect(try InboxEnvelope.open(envelope, with: [key], context: Data("context".utf8)) == Data("hello inbox".utf8))
  }

  @Test func passcodeRecordsFromTheKeychainStillOpen() throws {
    let secrets = InMemorySecretStore()
    try secrets.write(Data(Self.passcodeRecordsV1.utf8), to: "passvault.\(Self.vaultID.uuidString).records", synced: false)

    let records = try KeychainPasscodeRecordStore(secrets: secrets, vaultID: Self.vaultID).passcodeRecords()

    #expect(records == [Self.passcodeRecord])
    let record = try #require(records.first?.record)
    #expect(record.secretID == PassVaultStore.secretID(of: Self.secret))
    let opened = try PassVault.unlock(record.slot, passphrase: Self.passphrase, secret: Self.secret, vaultID: Self.vaultID)
    #expect(opened == Fixture.rootKey)
  }

  @Test func passcodeRecordsAreStillWrittenTheSameWay() throws {
    let secrets = InMemorySecretStore()
    let store = KeychainPasscodeRecordStore(secrets: secrets, vaultID: Self.vaultID)

    try store.replacePasscodeRecords([], with: Self.passcodeRecord)

    let written = try #require(try secrets.read("passvault.\(Self.vaultID.uuidString).records"))
    #expect(try Self.json(written) == Self.json(Data(Self.passcodeRecordsV1.utf8)))
  }

  @Test func passcodeKindsKeepTheirNames() {
    #expect(PasscodeKind.allCases.map(\.rawValue) == ["pin", "password"])
  }

  @Test func keyRecordProofsStillCheck() {
    let replaced = Fixture.rootKey
    let key = Fixture.otherRootKey
    #expect(KeyRecord.proof(of: key.fingerprint, replacing: replaced) == Self.proofV1)

    let record = KeyRecord(
      fingerprint: key.fingerprint,
      createdAt: Date(timeIntervalSinceReferenceDate: 788_000_000),
      replaces: replaced.fingerprint,
      proof: Self.proofV1
    )
    #expect(record.isProven(by: replaced))
    #expect(KeyRecord.trusted([record], holding: [replaced]) == [record])
  }

  // MARK: - Private static methods

  /// JSON as values, so key order and escaping don't count.
  private static func json(_ data: Data) throws -> NSArray {
    try #require(try JSONSerialization.jsonObject(with: data) as? NSArray)
  }

}
