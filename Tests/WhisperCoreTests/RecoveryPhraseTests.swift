import CryptoKit
import Foundation
import Testing
@testable import WhisperCore

@Suite("RecoveryPhrase")
struct RecoveryPhraseTests {

  // MARK: - Private static properties

  /// The official BIP-39 test vectors for 256 bits of entropy.
  private static let vectors: [(entropy: Data, phrase: String)] = [
    (
      Data(repeating: 0x00, count: 32),
      Array(repeating: "abandon", count: 23).joined(separator: " ") + " art"
    ),
    (
      Data(repeating: 0x7f, count: 32),
      "legal winner thank year wave sausage worth useful legal winner thank year wave sausage worth useful legal winner thank year wave sausage worth title"
    ),
    (
      Data(repeating: 0x80, count: 32),
      "letter advice cage absurd amount doctor acoustic avoid letter advice cage absurd amount doctor acoustic avoid letter advice cage absurd amount doctor acoustic bless"
    ),
    (
      Data(repeating: 0xff, count: 32),
      Array(repeating: "zoo", count: 23).joined(separator: " ") + " vote"
    ),
  ]

  // MARK: - Public methods

  @Test func wordlistIsTheBIP39EnglishList() {
    let words = RecoveryPhrase.wordlist
    #expect(words.count == 2048)
    #expect(words.first == "abandon")
    #expect(words.last == "zoo")
    #expect(Set(words).count == 2048)
    // The SHA-256 of the published english.txt, one word per line.
    let file = Data((words.joined(separator: "\n") + "\n").utf8)
    #expect(Data(SHA256.hash(data: file)).hex
      == "2f5eed53a4727b4bf8880d8f3f199efc90e58503646d9ff8eff3a2ed3b24dbda")
  }

  @Test func firstFourLettersIdentifyEveryWord() {
    let prefixes = RecoveryPhrase.wordlist.map { String($0.prefix(4)) }
    #expect(Set(prefixes).count == 2048)
  }

  @Test func encodesTheOfficialVectors() {
    for vector in Self.vectors {
      #expect(RecoveryPhrase.words(forEntropy: vector.entropy).joined(separator: " ") == vector.phrase)
    }
  }

  @Test func decodesTheOfficialVectors() throws {
    for vector in Self.vectors {
      #expect(try RecoveryPhrase.entropy(from: RecoveryPhrase.words(in: vector.phrase)) == vector.entropy)
    }
  }

  @Test func roundTripsRandomKeys() throws {
    for _ in 0..<50 {
      let key = RootKey.generate()
      let words = RecoveryPhrase.words(for: key)
      #expect(words.count == 24)
      #expect(try RecoveryPhrase.key(from: words) == key)
    }
  }

  @Test func rejectsTheWrongNumberOfWords() {
    let words = Array(RecoveryPhrase.words(for: Fixture.rootKey).dropLast())
    #expect(throws: RecoveryPhrase.Error.wrongWordCount(23)) {
      try RecoveryPhrase.entropy(from: words)
    }
  }

  @Test func namesTheUnknownWordByPosition() {
    var words = RecoveryPhrase.words(for: Fixture.rootKey)
    words[4] = "whisker"
    #expect(throws: RecoveryPhrase.Error.unknownWord(position: 5, word: "whisker")) {
      try RecoveryPhrase.entropy(from: words)
    }
  }

  @Test func catchesASwappedPairOfWords() {
    var words = RecoveryPhrase.words(for: Fixture.rootKey)
    #expect(words[0] != words[1])
    words.swapAt(0, 1)
    #expect(throws: RecoveryPhrase.Error.checksumMismatch) {
      try RecoveryPhrase.entropy(from: words)
    }
  }

  @Test func readsPhrasesHoweverTheyWereTyped() throws {
    let words = RecoveryPhrase.words(for: Fixture.rootKey)
    let numbered = words.enumerated().map { "\($0 + 1). \($1.uppercased())" }.joined(separator: "\n")
    #expect(RecoveryPhrase.words(in: numbered) == words)
    let spaced = "  " + words.joined(separator: " \t\n ") + ".  "
    #expect(RecoveryPhrase.words(in: spaced) == words)
    #expect(try RecoveryPhrase.key(from: RecoveryPhrase.words(in: numbered)) == Fixture.rootKey)
  }

  @Test func normalizesTypedWords() {
    #expect(RecoveryPhrase.normalized(" Zebra. ") == "zebra")
    #expect(RecoveryPhrase.normalized("ＺＥＢＲＡ") == "zebra")
    #expect(RecoveryPhrase.normalized("zébra") == "zebra")
    #expect(RecoveryPhrase.normalized("12.") == "")
    #expect(RecoveryPhrase.isWord("Zebra"))
    #expect(!RecoveryPhrase.isWord("whisker"))
  }

  @Test func matchesWholeWordsAndFourLetterPrefixes() {
    #expect(RecoveryPhrase.word(matching: "abandon") == "abandon")
    #expect(RecoveryPhrase.word(matching: "aban") == "abandon")
    #expect(RecoveryPhrase.word(matching: "ABAND") == "abandon")
    #expect(RecoveryPhrase.word(matching: "aba") == nil)
    #expect(RecoveryPhrase.word(matching: "act") == "act")
    #expect(RecoveryPhrase.word(matching: "xyzw") == nil)
  }

  @Test func completesPrefixes() {
    #expect(RecoveryPhrase.completions(forPrefix: "") == [])
    #expect(RecoveryPhrase.completions(forPrefix: "zo") == ["zone", "zoo"])
    #expect(RecoveryPhrase.completions(forPrefix: "a", limit: 3) == ["abandon", "ability", "able"])
  }

}
