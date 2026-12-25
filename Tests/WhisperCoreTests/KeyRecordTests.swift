import Foundation
import Testing
@testable import WhisperCore

@Suite("KeyRecord")
struct KeyRecordTests {

  // MARK: - Private properties

  private let start = Date(timeIntervalSince1970: 1_800_000_000)
  private let a = KeyFingerprint(data: Data(repeating: 0x0a, count: 8))!
  private let b = KeyFingerprint(data: Data(repeating: 0x0b, count: 8))!
  private let c = KeyFingerprint(data: Data(repeating: 0x0c, count: 8))!
  private let d = KeyFingerprint(data: Data(repeating: 0x0d, count: 8))!

  // MARK: - Public methods

  @Test func noRecordsMeansNoKey() {
    #expect(KeyRecord.current(among: []) == nil)
  }

  @Test func aSingleKeyIsCurrent() {
    let record = KeyRecord(key: Fixture.rootKey, createdAt: start)
    #expect(record.fingerprint == Fixture.rootKey.fingerprint)
    #expect(record.replaces == nil)
    #expect(KeyRecord.current(among: [record]) == record)
  }

  @Test func ofTwoFirstKeysTheEarlierWins() {
    let first = record(a, at: 0)
    let second = record(b, at: 60)
    expectCurrent(first, among: [first, second])
    // Whichever fingerprint is lower.
    let earlier = record(b, at: -60)
    expectCurrent(earlier, among: [first, earlier])
  }

  @Test func atTheSameMomentTheLowerFingerprintWins() {
    let lower = record(a, at: 0)
    let higher = record(b, at: 0)
    expectCurrent(lower, among: [lower, higher])
  }

  @Test func aKeyGivesWayToTheOneThatReplacedIt() {
    let first = record(a, at: 0)
    let second = record(b, at: 60, replaces: a)
    let third = record(c, at: 120, replaces: b)
    expectCurrent(third, among: [first, second, third])
    // Even if the replacement's clock was behind.
    let behind = record(b, at: -3600, replaces: a)
    expectCurrent(behind, among: [first, behind])
  }

  @Test func aChangedKeyStillLosesToAnEarlierFirstKey() {
    // One device created a key and changed it before syncing with another
    // that had created its own earlier.
    let winner = record(a, at: 0)
    let loser = record(b, at: 60)
    let loserChanged = record(c, at: 120, replaces: b)
    expectCurrent(winner, among: [winner, loser, loserChanged])
  }

  @Test func ofTwoReplacementsTheEarlierWins() {
    let first = record(a, at: 0)
    let one = record(c, at: 60, replaces: a)
    let other = record(b, at: 120, replaces: a)
    expectCurrent(one, among: [first, one, other])
    // And what replaced the winner follows on from it.
    let next = record(d, at: 180, replaces: c)
    expectCurrent(next, among: [first, one, other, next])
  }

  @Test func aReplacementOfAnUnknownKeyCountsAsAFirstKey() {
    let orphan = record(b, at: 60, replaces: a)
    expectCurrent(orphan, among: [orphan])
    let first = record(c, at: 0)
    expectCurrent(first, among: [orphan, first])
  }

  @Test func aKeyRecordedTwiceCountsOnce() {
    let first = record(a, at: 0)
    let again = record(a, at: 600)
    let other = record(b, at: 300)
    #expect(KeyRecord.current(among: [again, other, first]) == first)
    #expect(KeyRecord.current(among: [first, other, again]) == first)
  }

  @Test func recordsInACircleStillGiveAKey() {
    let one = record(a, at: 0, replaces: b)
    let other = record(b, at: 60, replaces: a)
    expectCurrent(other, among: [one, other])
    let itself = record(c, at: 0, replaces: c)
    expectCurrent(itself, among: [itself])
  }

  @Test func recordsSurviveCoding() throws {
    let changed = record(b, at: 60, replaces: a)
    let decoded = try JSONDecoder().decode(KeyRecord.self, from: JSONEncoder().encode(changed))
    #expect(decoded == changed)
  }

  // MARK: - Private methods

  // MARK: Proofs

  @Test func aReplacementProvesItHeldTheOldKey() {
    let oldKey = Fixture.rootKey
    let newKey = Fixture.otherRootKey
    let record = KeyRecord(key: newKey, createdAt: start, replacing: oldKey)

    #expect(record.replaces == oldKey.fingerprint)
    #expect(record.isProven(by: oldKey))
    #expect(!record.isProven(by: newKey))
    #expect(KeyRecord.trusted([record], holding: [oldKey]) == [record])
  }

  @Test func aForgedReplacementIsDropped() {
    let oldKey = Fixture.rootKey
    let first = KeyRecord(key: oldKey, createdAt: start)
    let stranger = RootKey.generate()
    let unproven = KeyRecord(fingerprint: stranger.fingerprint, createdAt: start.addingTimeInterval(60), replaces: oldKey.fingerprint)
    let wronglyProven = KeyRecord(
      fingerprint: stranger.fingerprint,
      createdAt: start.addingTimeInterval(60),
      replaces: oldKey.fingerprint,
      proof: KeyRecord.proof(of: stranger.fingerprint, replacing: stranger)
    )

    for forged in [unproven, wronglyProven] {
      let trusted = KeyRecord.trusted([first, forged], holding: [oldKey])
      #expect(trusted == [first])
      #expect(KeyRecord.current(among: trusted) == first)
    }
    // A device without the old key can't tell, and lets it pass.
    #expect(KeyRecord.trusted([first, unproven], holding: []) == [first, unproven])
  }

  // MARK: Settled first keys

  @Test func theFirstKeyIsWhereTheCurrentOneStarts() {
    let first = record(a, at: 0)
    let changed = record(b, at: 60, replaces: a)
    let later = record(c, at: 30)
    #expect(KeyRecord.first(among: [later, changed, first]) == first)
    #expect(KeyRecord.first(among: []) == nil)
  }

  @Test func aSettledDeviceDropsOtherFirstKeys() {
    let settled = record(a, at: 0)
    let changed = record(b, at: 60, replaces: a)
    let changedAgain = record(c, at: 120, replaces: b)
    // Dated before the settled key, to win if it were trusted.
    let forged = record(d, at: -60)
    let forgedOrphan = record(d, at: -60, replaces: c.flipped)
    let followsForged = record(c.flipped, at: 200, replaces: d)

    for extra in [[forged], [forgedOrphan], [forged, followsForged]] {
      let records = [settled, changed, changedAgain] + extra
      #expect(KeyRecord.current(among: records) != changedAgain)
      let trusted = KeyRecord.trusted(records, holding: [], settled: a)
      #expect(Set(trusted) == [settled, changed, changedAgain])
      #expect(KeyRecord.current(among: trusted) == changedAgain)
    }
  }

  @Test func aSettledKeyStillChecksProofs() {
    let oldKey = Fixture.rootKey
    let first = KeyRecord(key: oldKey, createdAt: start)
    let stranger = RootKey.generate()
    let forged = KeyRecord(fingerprint: stranger.fingerprint, createdAt: start.addingTimeInterval(60), replaces: oldKey.fingerprint)
    #expect(KeyRecord.trusted([first, forged], holding: [oldKey], settled: oldKey.fingerprint) == [first])
  }

  @Test func aSettledKeyWithNoRecordDropsNothing() {
    // After every record was deleted to start over, a new first key is
    // the library's.
    let fresh = record(b, at: 600)
    #expect(KeyRecord.trusted([fresh], holding: [], settled: a) == [fresh])
  }

  // MARK: Branches that can't be checked

  @Test func aForgedReplacementOfAKeyNoLongerHeldIsDropped() {
    let old = RootKey.generate(), new = RootKey.generate(), stranger = RootKey.generate()
    let first = KeyRecord(key: old, createdAt: start)
    let real = KeyRecord(key: new, createdAt: start.addingTimeInterval(120), replacing: old)
    // Dated before the real change, so it would win.
    let forged = KeyRecord(
      fingerprint: stranger.fingerprint,
      createdAt: start.addingTimeInterval(60),
      replaces: old.fingerprint,
      proof: Data(repeating: 0, count: 32)
    )
    // Follows on from the forged record, and is dated before everything.
    let following = KeyRecord(fingerprint: c, createdAt: start.addingTimeInterval(-60), replaces: stranger.fingerprint)

    #expect(KeyRecord.current(among: KeyRecord.trusted([first, forged, real], holding: [new])) == real)
    // Once settled, nothing that followed the forged record stands either.
    let trusted = KeyRecord.trusted([first, forged, following, real], holding: [new], settled: old.fingerprint)
    #expect(Set(trusted) == [first, real])
    #expect(KeyRecord.current(among: trusted) == real)
    // The same further back: the device's key came from a key that came
    // from the one the forged record replaces.
    let newest = RootKey.generate()
    let latest = KeyRecord(key: newest, createdAt: start.addingTimeInterval(180), replacing: new)
    #expect(KeyRecord.current(among: KeyRecord.trusted([first, forged, real, latest], holding: [newest])) == latest)
  }

  // MARK: Attacks on a device's own line

  /// A second forged record that puts the forged key before the first one
  /// used to make the forged branch look like the device's own history.
  @Test func aForgedPastDoesntVouchForAForgedChange() {
    let line = ChangedKey(start: start)
    let forged = line.forgedChange(at: 60)
    for date in [-600.0, 30, 600] {
      let past = record(line.old.fingerprint, at: date, replaces: forged.fingerprint)
      let records = line.records + [forged, past]
      expectTrusted(line.changed, among: records, holding: [line.new], settled: line.old.fingerprint)
      expectTrusted(line.changed, among: records, holding: [line.new, line.old], settled: line.old.fingerprint)
    }
  }

  /// Whoever holds the replaced key, such as a leaked recovery phrase, can
  /// write a change with a valid proof and any date.
  @Test func aRetiredKeyCantChangeTheKeyAgain() {
    let line = ChangedKey(start: start)
    let stranger = RootKey.generate()
    let again = KeyRecord(key: stranger, createdAt: start.addingTimeInterval(60), replacing: line.old)
    let next = KeyRecord(key: .generate(), createdAt: start.addingTimeInterval(70), replacing: stranger)
    for settled in [nil, line.old.fingerprint] {
      for keys in [[line.new, line.old], [line.new]] {
        expectTrusted(line.changed, among: line.records + [again, next], holding: keys, settled: settled)
      }
    }
  }

  /// Only one record of each key counts, so a second one with an earlier
  /// date could hide the real one.
  @Test func aForgedCopyOfTheDevicesOwnRecordDoesntHideIt() {
    let line = ChangedKey(start: start)
    for date in [-60.0, 60] {
      let copies = [
        record(line.new.fingerprint, at: date),
        record(line.new.fingerprint, at: date, replaces: c),
        record(line.new.fingerprint, at: date, replaces: line.new.fingerprint),
      ]
      for copy in copies {
        for keys in [[line.new, line.old], [line.new]] {
          let trusted = KeyRecord.trusted(line.records + [copy], holding: keys, settled: line.old.fingerprint)
          #expect(KeyRecord.current(among: trusted)?.fingerprint == line.new.fingerprint)
        }
      }
    }
  }

  @Test func aForgedCopyDoesntHideAGenuineChange() {
    let line = ChangedKey(start: start)
    let copy = record(line.new.fingerprint, at: -60, replaces: c)
    let trusted = KeyRecord.trusted(line.records + [copy], holding: [line.old], settled: line.old.fingerprint)
    #expect(KeyRecord.current(among: trusted)?.fingerprint == line.new.fingerprint)
  }

  /// Forged records that put the next key before the device's own.
  @Test func aForgedPastDoesntHideAGenuineChange() {
    let line = ChangedKey(start: start)
    let next = RootKey.generate()
    let change = KeyRecord(key: next, createdAt: start.addingTimeInterval(180), replacing: line.new)
    let past = [
      record(line.new.fingerprint, at: -60, replaces: next.fingerprint),
      record(next.fingerprint, at: -60, replaces: line.old.fingerprint),
    ]
    for settled in [nil, line.old.fingerprint] {
      for keys in [[line.new, line.old], [line.new]] {
        expectTrusted(change, among: line.records + [change] + past, holding: keys, settled: settled)
        #expect(KeyRecord.isCurrent(next, among: line.records + [change] + past, settled: settled))
        #expect(!KeyRecord.isCurrent(line.new, among: line.records + [change] + past, settled: settled))
      }
    }
  }

  /// Nor do records that put the first key after the next one.
  @Test func aForgedFutureDoesntHideAGenuineChange() {
    let line = ChangedKey(start: start)
    let next = RootKey.generate()
    let change = KeyRecord(key: next, createdAt: start.addingTimeInterval(180), replacing: line.new)
    let forged = [record(line.old.fingerprint, at: -60, replaces: next.fingerprint), line.forgedChange(at: 60)]
    let records = line.records + [change] + forged
    expectTrusted(change, among: records, holding: [line.new], settled: line.old.fingerprint)
    #expect(KeyRecord.isCurrent(next, among: records, settled: line.old.fingerprint))
  }

  /// Whatever is added by someone without the current key, in any mix, a
  /// settled device stays on its key.
  @Test func noMixOfForgedRecordsTakesASettledDeviceOffItsKey() {
    let keys = (0..<3).map { _ in RootKey.generate() }
    let genuine = [
      KeyRecord(key: keys[0], createdAt: start),
      KeyRecord(key: keys[1], createdAt: start.addingTimeInterval(100), replacing: keys[0]),
      KeyRecord(key: keys[2], createdAt: start.addingTimeInterval(200), replacing: keys[1]),
    ]
    let strangers = (0..<2).map { _ in RootKey.generate() }
    let names = keys + strangers
    for _ in 0..<3000 {
      let forged = (0..<Int.random(in: 1...6)).map { _ -> KeyRecord in
        let date = start.addingTimeInterval(.random(in: -100...300))
        let key = names.randomElement()!, replaced = names.randomElement()!
        switch Int.random(in: 0..<4) {
        case 0: return KeyRecord(key: key, createdAt: date)
        // They hold the retired keys and their own, not the current one.
        case 1 where replaced != keys[2]: return KeyRecord(key: key, createdAt: date, replacing: replaced)
        default: return KeyRecord(fingerprint: key.fingerprint, createdAt: date, replaces: replaced.fingerprint)
        }
      }
      let records = (genuine + forged).shuffled()
      for held in [[keys[2]], [keys[2], keys[1]]] {
        let trusted = KeyRecord.trusted(records, holding: held, settled: keys[0].fingerprint)
        #expect(KeyRecord.current(among: trusted)?.fingerprint == keys[2].fingerprint, "\(forged)")
        #expect(KeyRecord.first(among: trusted)?.fingerprint == keys[0].fingerprint)
      }
      #expect(KeyRecord.isCurrent(keys[2], among: records, settled: keys[0].fingerprint))
    }
  }

  @Test func theSettledFirstKeyStaysFirst() {
    let line = ChangedKey(start: start)
    let forged = line.forgedChange(at: -600)
    let past = record(line.old.fingerprint, at: -300, replaces: forged.fingerprint)
    let trusted = KeyRecord.trusted(line.records + [forged, past], holding: [line.new], settled: line.old.fingerprint)
    #expect(KeyRecord.first(among: trusted)?.fingerprint == line.old.fingerprint)
  }

  // MARK: Checking an entered key

  @Test func anEnteredKeyIsCurrentUntilItProvesAnotherTookOver() {
    let line = ChangedKey(start: start)
    #expect(KeyRecord.isCurrent(line.new, among: line.records))
    #expect(!KeyRecord.isCurrent(line.old, among: line.records))
    #expect(!KeyRecord.isCurrent(.generate(), among: line.records))
    // Forged changes don't turn the real key away.
    let again = KeyRecord(key: .generate(), createdAt: start.addingTimeInterval(60), replacing: line.old)
    for extra in [line.forgedChange(at: 60), again] {
      for settled in [nil, line.old.fingerprint] {
        #expect(KeyRecord.isCurrent(line.new, among: line.records + [extra], settled: settled))
        #expect(!KeyRecord.isCurrent(line.old, among: line.records + [extra], settled: settled))
      }
    }
    // Another first key loses to the earlier one, or to the settled one.
    let other = RootKey.generate()
    let later = KeyRecord(key: other, createdAt: start.addingTimeInterval(30))
    #expect(!KeyRecord.isCurrent(other, among: line.records + [later]))
    #expect(!KeyRecord.isCurrent(other, among: line.records + [later], settled: line.old.fingerprint))
  }

  @Test func aKeyThatOnlyClaimsToReplaceAHeldKeyIsntCurrent() {
    let held = RootKey.generate(), next = RootKey.generate(), stranger = RootKey.generate()
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    let first = KeyRecord(key: held, createdAt: start)
    let forged = KeyRecord(
      fingerprint: stranger.fingerprint, createdAt: start.addingTimeInterval(10), replaces: held.fingerprint
    )
    let genuine = KeyRecord(key: next, createdAt: start.addingTimeInterval(20), replacing: held)

    #expect(!KeyRecord.isCurrent(stranger, among: [first, forged], holding: [held]))
    #expect(KeyRecord.isCurrent(held, among: [first, forged], holding: [held]))
    #expect(KeyRecord.isCurrent(next, among: [first, forged, genuine], holding: [held]))
    #expect(!KeyRecord.isCurrent(stranger, among: [first, forged, genuine], holding: [held]))
    // Nothing left that can be trusted to say otherwise.
    #expect(KeyRecord.isCurrent(held, among: [forged]))
    #expect(KeyRecord.isCurrent(held, among: []))
  }

  // MARK: Changes made on two devices at once

  @Test func aChangeMadeOnTwoDevicesAtOnceIsReportedToTheLaterOne() {
    let old = RootKey.generate(), mine = RootKey.generate(), theirs = RootKey.generate()
    let first = KeyRecord(key: old, createdAt: start)
    let later = KeyRecord(key: mine, createdAt: start.addingTimeInterval(120), replacing: old)
    let earlier = KeyRecord(key: theirs, createdAt: start.addingTimeInterval(60), replacing: old)
    let records = [first, later, earlier]

    for settled in [nil, old.fingerprint] {
      // Neither device is taken off its key.
      expectTrusted(later, among: records, holding: [mine, old], settled: settled)
      expectTrusted(earlier, among: records, holding: [theirs, old], settled: settled)
      // The one that changed it later hears of the other.
      #expect(KeyRecord.rival(among: records, holding: [mine, old], settled: settled) == earlier)
      #expect(KeyRecord.rival(among: records, holding: [theirs, old], settled: settled) == nil)
      // Without the old key it can't be told from a forgery.
      #expect(KeyRecord.rival(among: records, holding: [mine], settled: settled) == nil)
    }
    let forged = record(c, at: 30, replaces: old.fingerprint)
    #expect(KeyRecord.rival(among: [first, later, forged], holding: [mine, old]) == nil)

    // Once it moves over, its own key gives way for every device.
    let joined = KeyRecord(key: theirs, createdAt: start.addingTimeInterval(600), replacing: mine)
    for settled in [nil, old.fingerprint] {
      for keys in [[mine, old], [mine], [theirs, mine], [theirs, old], [theirs]] {
        let trusted = KeyRecord.trusted(records + [joined], holding: keys, settled: settled)
        #expect(KeyRecord.current(among: trusted)?.fingerprint == theirs.fingerprint)
        #expect(KeyRecord.rival(among: records + [joined], holding: keys, settled: settled) == nil)
      }
      #expect(!KeyRecord.isCurrent(mine, among: records + [joined], settled: settled))
      #expect(KeyRecord.isCurrent(theirs, among: records + [joined], settled: settled))
    }
  }

  @Test func aDeviceThatIsBehindStillFollowsLaterChanges() {
    let old = RootKey.generate(), middle = RootKey.generate(), new = RootKey.generate()
    let first = KeyRecord(key: old, createdAt: start)
    let second = KeyRecord(key: middle, createdAt: start.addingTimeInterval(60), replacing: old)
    let third = KeyRecord(key: new, createdAt: start.addingTimeInterval(120), replacing: middle)
    // Claims the device's key came down from the middle one.
    let backwards = KeyRecord(fingerprint: old.fingerprint, createdAt: start.addingTimeInterval(-60), replaces: middle.fingerprint)

    #expect(KeyRecord.current(among: KeyRecord.trusted([first, second, third], holding: [old])) == third)
    let trusted = KeyRecord.trusted([first, second, third, backwards], holding: [old])
    #expect(trusted.contains(third))
    // And once the device has the new key, with the old one as its previous.
    #expect(KeyRecord.current(among: KeyRecord.trusted([first, second, third], holding: [new, old])) == third)
    #expect(KeyRecord.current(among: KeyRecord.trusted([first, second, third], holding: [new])) == third)
  }

  @Test func theProofSurvivesCoding() throws {
    let record = KeyRecord(key: Fixture.otherRootKey, createdAt: start, replacing: Fixture.rootKey)
    let decoded = try JSONDecoder().decode(KeyRecord.self, from: JSONEncoder().encode(record))
    #expect(decoded == record)
    #expect(decoded.isProven(by: Fixture.rootKey))
  }

  // MARK: - Private methods

  private func record(_ fingerprint: KeyFingerprint, at offset: TimeInterval, replaces: KeyFingerprint? = nil) -> KeyRecord {
    KeyRecord(fingerprint: fingerprint, createdAt: start.addingTimeInterval(offset), replaces: replaces)
  }

  private func expectTrusted(_ expected: KeyRecord, among records: [KeyRecord], holding keys: [RootKey], settled: KeyFingerprint?) {
    for records in [records, records.reversed()] {
      #expect(KeyRecord.current(among: KeyRecord.trusted(records, holding: keys, settled: settled)) == expected)
    }
  }

  /// Every device has to agree, whatever order the records arrived in.
  private func expectCurrent(_ expected: KeyRecord, among records: [KeyRecord]) {
    #expect(KeyRecord.current(among: records) == expected)
    #expect(KeyRecord.current(among: records.reversed()) == expected)
  }

}

/// A library whose key was changed once.
private struct ChangedKey {

  // MARK: - Internal properties

  let old = RootKey.generate()
  let new = RootKey.generate()
  let start: Date

  var changed: KeyRecord { KeyRecord(key: new, createdAt: start.addingTimeInterval(120), replacing: old) }
  var records: [KeyRecord] { [KeyRecord(key: old, createdAt: start), changed] }

  // MARK: - Internal methods

  /// A change of the old key by someone who doesn't hold it.
  func forgedChange(at offset: TimeInterval) -> KeyRecord {
    KeyRecord(
      fingerprint: KeyFingerprint(data: Data(repeating: 0xee, count: 8))!,
      createdAt: start.addingTimeInterval(offset),
      replaces: old.fingerprint,
      proof: Data(repeating: 0, count: 32)
    )
  }

}

private extension KeyFingerprint {

  /// Another fingerprint, made from this one.
  var flipped: KeyFingerprint {
    KeyFingerprint(data: Data(data.map { ~$0 }))!
  }

}
