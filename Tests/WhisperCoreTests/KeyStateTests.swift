import Foundation
import Testing
@testable import WhisperCore

@Suite("KeyState")
struct KeyStateTests {

  // MARK: - Private properties

  private let mine = Fixture.rootKey.fingerprint
  private let other = Fixture.otherRootKey.fingerprint

  // MARK: - Public methods

  @Test func decidesTheState() {
    #expect(KeyState(keyFingerprint: nil, currentRecordFingerprint: nil, hasData: false) == .needsSetup)
    #expect(KeyState(keyFingerprint: nil, currentRecordFingerprint: nil, hasData: true) == .needsRecovery)
    #expect(KeyState(keyFingerprint: nil, currentRecordFingerprint: other, hasData: false) == .needsRecovery)
    #expect(KeyState(keyFingerprint: mine, currentRecordFingerprint: nil, hasData: false) == .ready)
    #expect(KeyState(keyFingerprint: mine, currentRecordFingerprint: mine, hasData: true) == .ready)
    #expect(KeyState(keyFingerprint: mine, currentRecordFingerprint: other, hasData: true) == .keyChanged)
  }

  @Test func decidesTheStateFromTheRecords() {
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    let first = KeyRecord(fingerprint: other, createdAt: start)
    let second = KeyRecord(fingerprint: mine, createdAt: start.addingTimeInterval(60))
    #expect(KeyState(keyFingerprint: mine, records: [], hasData: false) == .ready)
    #expect(KeyState(keyFingerprint: nil, records: [first], hasData: false) == .needsRecovery)
    #expect(KeyState(keyFingerprint: mine, records: [second], hasData: true) == .ready)
    // Two devices each created a key: the earlier one is current.
    #expect(KeyState(keyFingerprint: mine, records: [second, first], hasData: true) == .keyChanged)
    #expect(KeyState(keyFingerprint: other, records: [second, first], hasData: true) == .ready)
  }

  @Test func acceptsOnlyTheRecordedKey() {
    #expect(KeyState.accepts(mine, currentRecordFingerprint: nil))
    #expect(KeyState.accepts(mine, currentRecordFingerprint: mine))
    #expect(!KeyState.accepts(mine, currentRecordFingerprint: other))
  }

}
