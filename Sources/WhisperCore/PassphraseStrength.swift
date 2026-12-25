import Foundation

/// A rough count of the guesses it takes to find a passphrase, for someone
/// who tries the likeliest ones first.
///
/// The count comes from what the passphrase is made of, not from its
/// length or the kinds of character in it. A common word costs its place
/// in a list of common words, a run like `abcdef` or a date costs very
/// little, and only what is left over counts as random characters. So
/// `hello` costs a few hundred guesses and `hgdwo` about twelve million.
///
/// The count is a ceiling. It can show that a passphrase is weak, and
/// can't show that one is strong: a line from a song looks random here.
/// Nothing stored depends on it, so how it counts can change freely.
public struct PassphraseStrength: Equatable, Sendable {

  public enum Level: Int, Comparable, Sendable {

    /// Fewer guesses than a six-digit passcode chosen at random.
    case weak
    /// Enough to hold at the unlock screen, where wrong guesses earn a
    /// wait. Not enough against someone who has taken the Keychain's
    /// contents off the device and can guess as fast as they like.
    case moderate
    /// Holds against that too.
    case strong

    // MARK: - Public methods

    public static func < (lhs: Level, rhs: Level) -> Bool {
      lhs.rawValue < rhs.rawValue
    }

  }

  /// Something that makes a passphrase cheaper to guess than its length
  /// suggests. Ordered with the one most worth telling the user first.
  public enum Weakness: Int, CaseIterable, Comparable, Hashable, Sendable {

    /// A common password or word, perhaps reversed, capitalized or with
    /// digits standing in for letters.
    case common
    /// A year or a date.
    case date
    /// Characters in order, such as `abcd` or `9876`.
    case sequence
    /// The same character or group of characters over and over.
    case repeated
    /// Keys next to each other on the keyboard, such as `asdf`.
    case keyboardRun

    // MARK: - Public methods

    public static func < (lhs: Weakness, rhs: Weakness) -> Bool {
      lhs.rawValue < rhs.rawValue
    }

  }

  /// A stretch of the passphrase and what it costs to guess.
  private struct Match {

    // MARK: - Public properties

    let start: Int
    /// One past the last character.
    let end: Int
    /// The base-10 logarithm of the guesses.
    let cost: Double
    let weakness: Weakness?

  }

  // MARK: - Public static properties

  /// A six-digit passcode chosen at random: a million.
  public static let moderateGuesses = 1e6
  /// At a thousand guesses a second, this many take about three thousand
  /// years.
  public static let strongGuesses = 1e14

  // MARK: - Private static properties

  private static let separators: Set<Character> = [" ", "-", "_", ".", ","]
  /// What an attacker tries between words costs next to nothing.
  private static let separatorGuesses = 4.0

  private static let leetLetters: [Character: Character] = [
    "0": "o", "3": "e", "4": "a", "5": "s", "7": "t", "8": "b", "@": "a", "$": "s", "!": "i",
  ]

  /// Where each key sits on a QWERTY keyboard: how far along, and which row.
  private static let keyPositions: [Character: (x: Double, y: Int)] = {
    let rows: [(keys: String, offset: Double)] = [
      ("`1234567890-=", 0),
      ("qwertyuiop[]\\", 1.5),
      ("asdfghjkl;'", 1.75),
      ("zxcvbnm,./", 2.25),
    ]
    var positions: [Character: (x: Double, y: Int)] = [:]
    for (y, row) in rows.enumerated() {
      for (index, key) in row.keys.enumerated() {
        positions[key] = (Double(index) + row.offset, y)
      }
    }
    return positions
  }()

  /// Runs longer than this are matched whole, not in every part.
  private static let longestRunTakenApart = 24

  // MARK: - Public properties

  /// The base-10 logarithm of `guesses`.
  public let log10Guesses: Double

  /// What makes the passphrase cheaper to guess, if anything was found.
  public let weaknesses: Set<Weakness>

  /// Whether the passphrase is a numeric passcode.
  public let isDigitsOnly: Bool

  /// How many characters the passphrase has.
  public let length: Int

  /// About how many guesses it takes to find the passphrase.
  public var guesses: Double {
    pow(10, log10Guesses)
  }

  public var level: Level {
    if guesses >= Self.strongGuesses { return .strong }
    if guesses >= Self.moderateGuesses { return .moderate }
    return .weak
  }

  /// The weakness most worth telling the user about.
  public var mainWeakness: Weakness? {
    weaknesses.min()
  }

  // MARK: - Initializers

  public init(of passphrase: String) {
    self.init(of: passphrase, referenceYear: Calendar(identifier: .gregorian).component(.year, from: .now))
  }

  /// - Parameter referenceYear: The year that years in a passphrase are
  ///   measured from. Only tests choose it.
  init(of passphrase: String, referenceYear: Int) {
    // Normalized as `PassVault` does, so what is rated is what is stretched.
    let original = Array(passphrase.precomposedStringWithCompatibilityMapping)
    let lower = original.map(Self.lowercased)
    let count = original.count
    length = count
    isDigitsOnly = !original.isEmpty && original.allSatisfy(Self.isDigit)

    // Every character can be guessed on its own, as one of the kinds of
    // character the passphrase uses.
    let alphabet = Self.alphabetSize(of: original)
    var matches = original.enumerated().map { index, character in
      let guesses = Self.separators.contains(character) ? Self.separatorGuesses : alphabet
      return Match(start: index, end: index + 1, cost: log10(guesses), weakness: nil)
    }
    matches += Self.commonMatches(original: original, lower: lower)
    matches += Self.repeatMatches(lower)
    matches += Self.sequenceMatches(lower)
    matches += Self.keyboardMatches(lower)
    matches += Self.dateMatches(original, referenceYear: referenceYear)

    // The cheapest way to cover the whole passphrase with matches.
    var best = [Double](repeating: .infinity, count: count + 1)
    var via = [Match?](repeating: nil, count: count + 1)
    best[0] = 0
    for match in matches.sorted(by: { $0.end < $1.end }) {
      let cost = best[match.start] + match.cost
      if cost < best[match.end] {
        best[match.end] = cost
        via[match.end] = match
      }
    }
    var found: Set<Weakness> = []
    var position = count
    while position > 0, let match = via[position] {
      if let weakness = match.weakness { found.insert(weakness) }
      position = match.start
    }
    log10Guesses = best[count]
    weaknesses = found
  }

  // MARK: - Public methods

  /// How long it takes on average to find the passphrase: half the guesses.
  public func averageTimeToGuess(guessesPerSecond: Double) -> TimeInterval {
    guesses / 2 / guessesPerSecond
  }

  // MARK: - Private methods

  /// Common passwords and words, as typed, reversed, or with digits and
  /// symbols standing in for letters.
  private static func commonMatches(original: [Character], lower: [Character]) -> [Match] {
    let count = lower.count
    let ranks = CommonPassphrases.ranks
    let longest = CommonPassphrases.longestEntry
    // "1" stands in for both "l" and "i".
    let leetL: [Character] = lower.map { $0 == "1" ? "l" : leetLetters[$0] ?? $0 }
    let leetI: [Character] = lower.map { $0 == "1" ? "i" : leetLetters[$0] ?? $0 }
    var matches: [Match] = []
    for start in 0..<count {
      let longestHere = min(longest, count - start)
      guard longestHere >= 3 else { break }
      for length in 3...longestHere {
        let range = start..<(start + length)
        let word = String(lower[range])
        var candidates: [(word: String, multiplier: Double)] = [(word, 1), (String(word.reversed()), 2)]
        if !lower[range].allSatisfy(isDigit) {
          let withL = String(leetL[range])
          let withI = String(leetI[range])
          if withL != word { candidates.append((withL, 2)) }
          if withI != word, withI != withL { candidates.append((withI, 2)) }
        }
        let guesses = candidates
          .compactMap { candidate in ranks[candidate.word].map { Double($0) * candidate.multiplier } }
          .min()
        guard let guesses else { continue }
        let cost = log10(guesses * capitalizationGuesses(original[range]))
        matches.append(Match(start: start, end: start + length, cost: cost, weakness: .common))
      }
    }
    return matches
  }

  /// How many ways of capitalizing a word an attacker tries before this one.
  private static func capitalizationGuesses(_ word: ArraySlice<Character>) -> Double {
    let capitals = word.count(where: \.isUppercase)
    guard capitals > 0 else { return 1 }
    let isUsual = (capitals == 1 && (word.first?.isUppercase == true || word.last?.isUppercase == true))
      || capitals == word.count(where: \.isLetter)
    return isUsual ? 2 : pow(2, Double(min(capitals, 10)))
  }

  /// One character many times, or a group of characters more than once.
  private static func repeatMatches(_ lower: [Character]) -> [Match] {
    let count = lower.count
    var matches: [Match] = []

    var start = 0
    while start < count {
      var end = start + 1
      while end < count, lower[end] == lower[start] { end += 1 }
      if end - start >= 3 {
        let guesses = guessesForOne(lower[start]) * Double(end - start)
        matches.append(Match(start: start, end: end, cost: log10(guesses), weakness: .repeated))
      }
      start = end
    }

    for start in 0..<count {
      let longestGroup = min(16, (count - start) / 2)
      guard longestGroup >= 2 else { continue }
      for size in 2...longestGroup {
        let group = lower[start..<(start + size)]
        // One character over and over is matched above.
        guard Set(group).count > 1 else { continue }
        var times = 1
        while start + (times + 1) * size <= count,
              lower[(start + times * size)..<(start + (times + 1) * size)] == group {
          times += 1
        }
        guard times >= 2 else { continue }
        var guesses = group.reduce(1.0) { $0 * guessesForOne($1) }
        if let rank = CommonPassphrases.ranks[String(group)] {
          guesses = min(guesses, Double(rank))
        }
        matches.append(Match(
          start: start, end: start + times * size, cost: log10(guesses * Double(times)), weakness: .repeated
        ))
      }
    }
    return matches
  }

  /// Digits or letters in order, going up or down by one or two.
  private static func sequenceMatches(_ lower: [Character]) -> [Match] {
    let count = lower.count
    var matches: [Match] = []
    var start = 0
    while start < count - 1 {
      guard let step = step(from: lower[start], to: lower[start + 1]) else {
        start += 1
        continue
      }
      var end = start + 2
      while end < count, Self.step(from: lower[end - 1], to: lower[end]) == step { end += 1 }
      // Steps of two are common by chance, so it takes four to count.
      let shortest = abs(step) == 1 ? 3 : 4
      for range in parts(of: start..<end, shortest: shortest) {
        let first = lower[range.lowerBound]
        // Runs from an end of the alphabet or the digits are tried first.
        let starts: Double = "az019".contains(first) ? 4 : (isDigit(first) ? 10 : 26)
        let guesses = starts * Double(range.count) * Double(abs(step)) * (step < 0 ? 2 : 1)
        matches.append(Match(
          start: range.lowerBound, end: range.upperBound, cost: log10(guesses), weakness: .sequence
        ))
      }
      // The last character may begin a run the other way, as in "12321".
      start = end - 1
    }
    return matches
  }

  /// The step between two digits or two letters, if it's one or two.
  private static func step(from first: Character, to second: Character) -> Int? {
    guard let a = first.asciiValue, let b = second.asciiValue else { return nil }
    let bothDigits = isDigit(first) && isDigit(second)
    let bothLetters = isLowercaseLetter(first) && isLowercaseLetter(second)
    guard bothDigits || bothLetters else { return nil }
    let step = Int(b) - Int(a)
    return (1...2).contains(abs(step)) ? step : nil
  }

  /// Keys next to each other on a QWERTY keyboard.
  private static func keyboardMatches(_ lower: [Character]) -> [Match] {
    let count = lower.count
    var matches: [Match] = []
    var start = 0
    while start < count - 1 {
      var end = start + 1
      while end < count, areNeighbors(lower[end - 1], lower[end]) { end += 1 }
      guard end - start >= 3 else {
        start += 1
        continue
      }
      for range in parts(of: start..<end, shortest: 3) {
        // Digits along the top row are a sequence, and cheaper as one.
        guard !lower[range].allSatisfy(isDigit) else { continue }
        // Each change of direction multiplies what there is to try.
        var turns = 1
        var lastDirection: (Int, Int)?
        for index in (range.lowerBound + 1)..<range.upperBound {
          guard let from = keyPositions[lower[index - 1]], let to = keyPositions[lower[index]] else { continue }
          let direction = (to.x > from.x ? 1 : (to.x < from.x ? -1 : 0), to.y - from.y)
          if let lastDirection, lastDirection != direction { turns += 1 }
          lastDirection = direction
        }
        // 47 keys to start from, and between four and five neighbors each.
        let guesses = 47 * pow(4.6, Double(turns)) * Double(range.count)
        matches.append(Match(
          start: range.lowerBound, end: range.upperBound, cost: log10(guesses), weakness: .keyboardRun
        ))
      }
      start = end - 1
    }
    return matches
  }

  private static func areNeighbors(_ first: Character, _ second: Character) -> Bool {
    guard first != second, let a = keyPositions[first], let b = keyPositions[second] else { return false }
    return abs(a.y - b.y) <= 1 && abs(a.x - b.x) <= 1
  }

  /// Years, and days of the year with or without one.
  private static func dateMatches(_ original: [Character], referenceYear: Int) -> [Match] {
    let count = original.count
    let digits = original.map { character in
      isDigit(character) ? character.wholeNumberValue : nil
    }
    func number(_ range: Range<Int>) -> Int? {
      var value = 0
      for index in range {
        guard let digit = digits[index] else { return nil }
        value = value * 10 + digit
      }
      return value
    }
    func isDay(_ start: Int) -> Bool {
      guard let first = number(start..<(start + 2)), let second = number((start + 2)..<(start + 4)) else {
        return false
      }
      return ((1...31).contains(first) && (1...12).contains(second))
        || ((1...12).contains(first) && (1...31).contains(second))
    }
    func yearGuesses(_ start: Int) -> Double? {
      guard let year = number(start..<(start + 4)), (1900...2049).contains(year) else { return nil }
      return Double(max(abs(year - referenceYear), 20))
    }

    var matches: [Match] = []
    for start in 0..<count {
      if start + 4 <= count {
        let guesses = [yearGuesses(start), isDay(start) ? 365 : nil].compactMap(\.self).min()
        if let guesses {
          matches.append(Match(start: start, end: start + 4, cost: log10(guesses), weakness: .date))
        }
      }
      // A day with a two-digit year before or after it.
      if start + 6 <= count, number(start..<(start + 6)) != nil, isDay(start) || isDay(start + 2) {
        matches.append(Match(start: start, end: start + 6, cost: log10(365.0 * 100), weakness: .date))
      }
      if start + 8 <= count {
        let years = [
          isDay(start) ? yearGuesses(start + 4) : nil,
          isDay(start + 4) ? yearGuesses(start) : nil,
        ]
        if let guesses = years.compactMap(\.self).min() {
          matches.append(Match(start: start, end: start + 8, cost: log10(365 * guesses), weakness: .date))
        }
      }
    }
    return matches
  }

  /// A run, and every part of it at least `shortest` long. The cheapest
  /// way through a passphrase may use only part of a run.
  private static func parts(of run: Range<Int>, shortest: Int) -> [Range<Int>] {
    guard run.count >= shortest else { return [] }
    guard run.count <= longestRunTakenApart else { return [run] }
    var parts: [Range<Int>] = []
    for start in run.lowerBound...(run.upperBound - shortest) {
      for end in (start + shortest)...run.upperBound {
        parts.append(start..<end)
      }
    }
    return parts
  }

  /// How many characters there are to try for each one that follows no
  /// pattern: all of every kind the passphrase uses.
  private static func alphabetSize(of characters: [Character]) -> Double {
    var size = 0.0
    if characters.contains(where: isDigit) { size += 10 }
    if characters.contains(where: isLowercaseLetter) { size += 26 }
    if characters.contains(where: isUppercaseLetter) { size += 26 }
    if characters.contains(where: isSymbol) { size += 33 }
    if characters.contains(where: { !$0.isASCII }) { size += 100 }
    return max(size, separatorGuesses)
  }

  /// How many characters of its own kind a character is one of.
  private static func guessesForOne(_ character: Character) -> Double {
    if separators.contains(character) { return separatorGuesses }
    if isDigit(character) { return 10 }
    if isLowercaseLetter(character) || isUppercaseLetter(character) { return 26 }
    return character.isASCII ? 33 : 100
  }

  private static func isDigit(_ character: Character) -> Bool {
    character.asciiValue.map { (0x30...0x39).contains($0) } ?? false
  }

  private static func isLowercaseLetter(_ character: Character) -> Bool {
    character.asciiValue.map { (0x61...0x7a).contains($0) } ?? false
  }

  private static func isUppercaseLetter(_ character: Character) -> Bool {
    character.asciiValue.map { (0x41...0x5a).contains($0) } ?? false
  }

  private static func isSymbol(_ character: Character) -> Bool {
    character.isASCII && !separators.contains(character) && !isDigit(character)
      && !isLowercaseLetter(character) && !isUppercaseLetter(character)
  }

  /// The character in lowercase, where that is still one character.
  private static func lowercased(_ character: Character) -> Character {
    let lowercased = character.lowercased()
    return lowercased.count == 1 ? Character(lowercased) : character
  }

}
