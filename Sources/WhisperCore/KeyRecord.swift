import CryptoKit
import Foundation

/// A note that a key came into use, which an app syncs with its data so
/// every device can work out which key is current.
///
/// A device writes one when it creates a key, and another when it changes
/// the key. No record is ever edited or deleted. `current(among:)` gives
/// the same answer on every device that has the same records, in whatever
/// order they arrived, including when two devices each created a key
/// before they had synced.
///
/// The records sync in the clear, so whoever can write to the app's synced
/// data could add one. A record that replaces a key therefore carries a
/// proof made with the key it replaces, and `trusted(_:holding:settled:)`
/// keeps a device on its own key whatever else is claimed.
public struct KeyRecord: Codable, Hashable, Sendable {

  // MARK: - Public properties

  /// The key the record is about.
  public let fingerprint: KeyFingerprint

  /// When the key came into use, by the clock of the device that wrote
  /// the record.
  public let createdAt: Date

  /// The key this one took over from, or nil for a first key.
  public let replaces: KeyFingerprint?

  /// Shows that whoever wrote the record held the key it replaces: a
  /// code over both fingerprints, made with that key. Nil for a first key.
  public let proof: Data?

  // MARK: - Private static properties

  /// What the proof's key is derived for. Part of what is stored: it
  /// never changes.
  private static let proofPurpose: KeyPurpose = "keyrecord.replaces"

  // MARK: - Initializers

  public init(fingerprint: KeyFingerprint, createdAt: Date = .now, replaces: KeyFingerprint? = nil, proof: Data? = nil) {
    self.fingerprint = fingerprint
    self.createdAt = createdAt
    self.replaces = replaces
    self.proof = proof
  }

  /// The record of `key` taking over from `replacedKey`, with its proof.
  public init(key: RootKey, createdAt: Date = .now, replacing replacedKey: RootKey) {
    self.init(
      fingerprint: key.fingerprint,
      createdAt: createdAt,
      replaces: replacedKey.fingerprint,
      proof: Self.proof(of: key.fingerprint, replacing: replacedKey)
    )
  }

  /// The record of a first key, which replaces nothing. For a changed key,
  /// use `init(key:createdAt:replacing:)`, which carries the proof other
  /// devices check.
  public init(key: RootKey, createdAt: Date = .now) {
    self.init(fingerprint: key.fingerprint, createdAt: createdAt)
  }

  // MARK: - Public methods

  /// The record of the key every device should be using.
  ///
  /// Of the first keys, the earliest wins: when two devices each created
  /// one, it's most likely the one with more data behind it. From there,
  /// each key gives way to the one that replaced it. Wherever two records
  /// have an equal claim, the earlier wins, and for the same moment, the
  /// lower fingerprint.
  public static func current(among records: some Sequence<KeyRecord>) -> KeyRecord? {
    let all = unique(records)
    guard var current = first(among: all) else { return nil }
    var seen: Set<KeyFingerprint> = [current.fingerprint]
    while let next = all
      .filter({ $0.replaces == current.fingerprint && !seen.contains($0.fingerprint) })
      .min(by: { $0.precedes($1) }) {
      current = next
      seen.insert(next.fingerprint)
    }
    return current
  }

  /// The record of the first key, which `current(among:)` follows to the
  /// key every device should be using.
  public static func first(among records: some Sequence<KeyRecord>) -> KeyRecord? {
    let all = unique(records)
    let fingerprints = Set(all.map(\.fingerprint))
    // A first key replaces nothing, or nothing there is a record of.
    let firsts = all.filter { record in
      guard let replaced = record.replaces else { return true }
      return replaced == record.fingerprint || !fingerprints.contains(replaced)
    }
    // Records that only replace each other in a circle have no first:
    // nothing here writes such records, but they must not leave no key.
    return (firsts.isEmpty ? all : firsts).min(by: { $0.precedes($1) })
  }

  /// The code that shows `replacedKey`'s holder put `fingerprint` in its
  /// place.
  public static func proof(of fingerprint: KeyFingerprint, replacing replacedKey: RootKey) -> Data {
    let code = HMAC<SHA256>.authenticationCode(
      for: fingerprint.data + replacedKey.fingerprint.data,
      using: replacedKey.subkey(for: proofPurpose)
    )
    return Data(code)
  }

  /// Whether the record's proof shows it was written by a holder of
  /// `replacedKey`, the key it replaces.
  public func isProven(by replacedKey: RootKey) -> Bool {
    guard replaces == replacedKey.fingerprint, let proof else { return false }
    return HMAC<SHA256>.isValidAuthenticationCode(
      proof,
      authenticating: fingerprint.data + replacedKey.fingerprint.data,
      using: replacedKey.subkey(for: Self.proofPurpose)
    )
  }

  /// The records a device should work from: `current(among:)` and
  /// `first(among:)` of these can't be steered by a record someone forged.
  ///
  /// A device that holds the current key believes two things only. The key
  /// it holds is current until a record proves, with that key, that another
  /// took over. And that key came down from the library's first key by the
  /// records between them. Everything else about that line is dropped:
  ///
  /// - A record that claims to replace a key the device holds, with no
  ///   valid proof.
  /// - Another change of a key further back on the line, proven or not. An
  ///   old key's proof stays valid for good, so whoever has a retired key,
  ///   such as a leaked recovery phrase, can write one at any time. A
  ///   genuine change made on two devices at once looks the same, and is
  ///   reported by `rival(among:holding:settled:)` for the user to settle.
  /// - Second records of the keys on the line, which could give them
  ///   another past or another date.
  ///
  /// Nothing proves who wrote a first key, so a forged one dated before
  /// the real one would win `current(among:)`. Once a device has used its
  /// first key long enough that no other device can still be setting up
  /// beside it, it passes that key as `settled`: then only records that
  /// follow on from it are trusted, and other first keys are dropped. While
  /// no record of `settled` is here, such as after every record was
  /// deleted to start over, nothing is dropped for it.
  ///
  /// - Parameters:
  ///   - keys: The keys this device holds, the current one first, then the
  ///     previous one.
  ///   - settled: The first key this device has settled on, or nil.
  public static func trusted(
    _ records: some Sequence<KeyRecord>,
    holding keys: [RootKey],
    settled: KeyFingerprint? = nil
  ) -> [KeyRecord] {
    let all = Array(records)
    let checked = checked(all, holding: keys)
    // Applies only while there is a record of it.
    let settled = settled.flatMap { settled in all.contains { $0.fingerprint == settled } ? settled : nil }

    if let key = keys.first,
       let line = line(
         to: key.fingerprint,
         before: followers(of: key.fingerprint, among: checked),
         among: all, holding: keys, settled: settled
       ) {
      let onLine = Set(line.map(\.fingerprint))
      let later = followers(of: key.fingerprint, among: checked, excluding: onLine)
      guard settled == nil else { return line + later }
      // Other first keys still count, with what followed on from them.
      let known = onLine.union(later.map(\.fingerprint))
      return line + later + checked.filter { record in
        !known.contains(record.fingerprint) && !(record.replaces.map(onLine.contains) ?? false)
      }
    }

    guard let settled, let first = root(settled, among: checked) else { return checked }
    return [first] + followers(of: settled, among: checked)
  }

  /// Whether `key` is one the vault's data is sealed with now, for
  /// checking a key the user entered or Face ID unlocked: it has a record,
  /// comes down from the library's first key, and hasn't given way to
  /// another. Also true if no record says anything that can be trusted.
  ///
  /// Whoever has the key can check a change of it, so this is right even
  /// where `current(among:)` was steered by a forged change. After a change
  /// made on two devices at once, each new key counts until one of the
  /// devices moves over to the other's.
  ///
  /// - Parameters:
  ///   - held: The keys this device holds already, if any. A record that
  ///     claims `key` replaced one of them has to prove it.
  ///   - settled: The first key this device has settled on, or nil.
  public static func isCurrent(
    _ key: RootKey,
    among records: some Sequence<KeyRecord>,
    holding held: [RootKey] = [],
    settled: KeyFingerprint? = nil
  ) -> Bool {
    let checked = checked(Array(records), holding: held)
    let current = current(among: trusted(checked, holding: [key], settled: settled))
    return current.map { $0.fingerprint == key.fingerprint } ?? true
  }

  /// Another change of this device's previous key, proven and dated before
  /// the one that led to its current key: the sign that the key was changed
  /// on two devices at once.
  ///
  /// It is also what someone who got hold of the previous key could forge,
  /// so it must not take the device off its key. An app tells the user, who
  /// knows whether they did it. If they enter the other device's key, the
  /// app moves over to it and adds a record of that key replacing its own,
  /// which settles it for every device. The device whose change came first
  /// gets nil here: the other one is the one to move.
  ///
  /// Takes the same parameters as `trusted(_:holding:settled:)`.
  public static func rival(
    among records: some Sequence<KeyRecord>,
    holding keys: [RootKey],
    settled: KeyFingerprint? = nil
  ) -> KeyRecord? {
    guard let key = keys.first else { return nil }
    let trusted = trusted(records, holding: keys, settled: settled)
    guard current(among: trusted)?.fingerprint == key.fingerprint,
          let own = trusted.first(where: { $0.fingerprint == key.fingerprint }),
          let previous = keys.dropFirst().first(where: { $0.fingerprint == own.replaces }) else { return nil }
    let onLine = Set(trusted.map(\.fingerprint))
    return records
      .filter { !onLine.contains($0.fingerprint) && $0.isProven(by: previous) && $0.precedes(own) }
      .min { $0.precedes($1) }
  }

  // MARK: - Private methods

  /// The records without the ones that claim to replace a held key and
  /// don't prove it.
  private static func checked(_ records: [KeyRecord], holding keys: [RootKey]) -> [KeyRecord] {
    records.filter { record in
      guard let replaced = record.replaces, replaced != record.fingerprint,
            let key = keys.first(where: { $0.fingerprint == replaced }) else { return true }
      return record.isProven(by: key)
    }
  }

  /// How the key `fingerprint` came down from the first key: one record for
  /// each key, from the first to it. Nil with no record of it, or if it
  /// doesn't come down from `settled`.
  ///
  /// - Parameter later: The records that follow on from the key. None of
  ///   their keys can also have come before it, whatever a record claims.
  private static func line(
    to fingerprint: KeyFingerprint,
    before later: [KeyRecord],
    among records: [KeyRecord],
    holding keys: [RootKey],
    settled: KeyFingerprint?
  ) -> [KeyRecord]? {
    guard records.contains(where: { $0.fingerprint == fingerprint }) else { return nil }
    var notBefore = Set(later.map(\.fingerprint)).union([fingerprint])
    if let settled, settled != fingerprint { notBefore.remove(settled) }

    if let settled {
      // The shortest way back. Forged records can add ways, but every one
      // ends in the settled key and this one.
      var after: [KeyFingerprint: KeyRecord] = [:]
      var reached = notBefore
      var latest: Set<KeyFingerprint> = [fingerprint]
      while !reached.contains(settled) {
        var next: Set<KeyFingerprint> = []
        for record in records.sorted(by: { $0.precedes($1) }) where latest.contains(record.fingerprint) {
          guard let replaced = record.replaces, !reached.contains(replaced), !next.contains(replaced) else { continue }
          after[replaced] = record
          next.insert(replaced)
        }
        guard !next.isEmpty else { return nil }
        reached.formUnion(next)
        latest = next
      }
      guard let first = root(settled, among: records) else { return nil }
      var line = [first]
      while let last = line.last, last.fingerprint != fingerprint, let record = after[last.fingerprint] {
        line.append(record)
      }
      return line
    }

    // Not settled, so a forged first key could win anyway: this only has to
    // follow genuine records. One this device can prove comes first, then
    // one that leads on to another record.
    let known = Set(records.map(\.fingerprint))
    var line: [KeyRecord] = []
    var visited = notBefore
    var current = fingerprint
    while true {
      let own = records.filter { $0.fingerprint == current }.sorted { $0.precedes($1) }
      let leading = own.filter { record in
        guard let replaced = record.replaces else { return false }
        return known.contains(replaced) && !visited.contains(replaced)
      }
      let proven = leading.first { record in keys.contains { record.isProven(by: $0) } }
      guard let record = proven ?? leading.first, let replaced = record.replaces else {
        if let first = root(current, among: records) { line.append(first) }
        return line.reversed()
      }
      line.append(record)
      visited.insert(replaced)
      current = replaced
    }
  }

  /// The record of `fingerprint` as a first key. One that says it replaced
  /// another key is taken without that claim, so nothing comes before it.
  private static func root(_ fingerprint: KeyFingerprint, among records: [KeyRecord]) -> KeyRecord? {
    let own = records.filter { $0.fingerprint == fingerprint }.sorted { $0.precedes($1) }
    if let first = own.first(where: { $0.replaces == nil }) { return first }
    return own.first.map { KeyRecord(fingerprint: $0.fingerprint, createdAt: $0.createdAt) }
  }

  /// What followed on from `fingerprint`, closest first: one record for each key,
  /// the earliest of those that lead to it.
  private static func followers(
    of fingerprint: KeyFingerprint,
    among records: [KeyRecord],
    excluding excluded: Set<KeyFingerprint> = []
  ) -> [KeyRecord] {
    let records = records.sorted { $0.precedes($1) }
    var reached = excluded.union([fingerprint])
    var latest: Set<KeyFingerprint> = [fingerprint]
    var result: [KeyRecord] = []
    while !latest.isEmpty {
      var next: Set<KeyFingerprint> = []
      for record in records {
        guard let replaced = record.replaces, latest.contains(replaced),
              !reached.contains(record.fingerprint), !next.contains(record.fingerprint) else { continue }
        result.append(record)
        next.insert(record.fingerprint)
      }
      reached.formUnion(next)
      latest = next
    }
    return result
  }

  /// Each key once, as its earliest record.
  private static func unique(_ records: some Sequence<KeyRecord>) -> [KeyRecord] {
    var byFingerprint: [KeyFingerprint: KeyRecord] = [:]
    for record in records {
      if let known = byFingerprint[record.fingerprint], !record.precedes(known) { continue }
      byFingerprint[record.fingerprint] = record
    }
    return Array(byFingerprint.values)
  }

  private func precedes(_ other: KeyRecord) -> Bool {
    if createdAt != other.createdAt { return createdAt < other.createdAt }
    return fingerprint.data.lexicographicallyPrecedes(other.fingerprint.data)
  }

}
