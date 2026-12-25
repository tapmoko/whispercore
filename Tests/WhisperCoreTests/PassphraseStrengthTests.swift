import Foundation
import Testing
@testable import WhisperCore

@Suite("PassphraseStrength")
struct PassphraseStrengthTests {

  // MARK: - Public methods

  @Test func aWordIsWeakerThanRandomLettersOfTheSameLength() {
    let word = PassphraseStrength(of: "hello")
    let letters = PassphraseStrength(of: "hgdwo")
    #expect(word.guesses < 1000)
    #expect(word.weaknesses == [.common])
    #expect(isClose(letters.log10Guesses, 5 * log10(26)))
    #expect(letters.weaknesses.isEmpty)
    #expect(word.guesses < letters.guesses)
    #expect(word.level == .weak)
  }

  @Test func disguisingAWordAddsLittle() {
    let word = PassphraseStrength(of: "hello").guesses
    for disguised in ["Hello", "HELLO", "olleh", "h3llo", "hell0"] {
      let strength = PassphraseStrength(of: disguised)
      #expect(strength.guesses > word, "\(disguised)")
      #expect(strength.guesses <= word * 2.001, "\(disguised)")
      #expect(strength.weaknesses == [.common], "\(disguised)")
    }
    #expect(PassphraseStrength(of: "hElLo").guesses > word * 2.001)
  }

  @Test func randomDigitsCostTenGuessesEach() {
    let strength = PassphraseStrength(of: "839274")
    #expect(isClose(strength.log10Guesses, 6))
    #expect(strength.weaknesses.isEmpty)
    #expect(strength.isDigitsOnly)
    #expect(strength.length == 6)
    #expect(strength.level == .moderate)
    #expect(isClose(strength.averageTimeToGuess(guessesPerSecond: 4), 125_000))
  }

  @Test func thePasscodesEveryonePicksCostAlmostNothing() {
    for passcode in ["123456", "654321", "111111", "000000", "121212", "123123", "112233", "1234", "0000"] {
      #expect(PassphraseStrength(of: passcode).guesses < 1000, "\(passcode)")
    }
  }

  @Test func findsRepeats() {
    let digits = PassphraseStrength(of: "121212")
    #expect(isClose(digits.log10Guesses, log10(300)))
    #expect(digits.weaknesses == [.repeated])

    let word = PassphraseStrength(of: "hellohello")
    #expect(word.guesses < 1000)
    #expect(word.weaknesses.contains(.repeated))

    let one = PassphraseStrength(of: "wwwwwwww")
    #expect(isClose(one.log10Guesses, log10(26 * 8)))
    #expect(one.weaknesses == [.repeated])
  }

  @Test func findsSequences() {
    let up = PassphraseStrength(of: "hijklmn")
    #expect(isClose(up.log10Guesses, log10(26 * 7)))
    #expect(up.weaknesses == [.sequence])

    let down = PassphraseStrength(of: "nmlkjih")
    #expect(isClose(down.log10Guesses, log10(26 * 7 * 2)))

    // Up, then back down from the same digit.
    let both = PassphraseStrength(of: "4567654")
    #expect(both.weaknesses == [.sequence])
    #expect(both.guesses < 10_000)
  }

  @Test func findsKeyboardRuns() {
    let strength = PassphraseStrength(of: "rtyui")
    #expect(isClose(strength.log10Guesses, log10(47 * 4.6 * 5)))
    #expect(strength.weaknesses == [.keyboardRun])
  }

  @Test func findsYearsAndDates() {
    let year = PassphraseStrength(of: "1987", referenceYear: 2026)
    #expect(isClose(year.log10Guesses, log10(39)))
    #expect(year.weaknesses == [.date])

    #expect(isClose(PassphraseStrength(of: "2024", referenceYear: 2026).log10Guesses, log10(20)))
    #expect(isClose(PassphraseStrength(of: "0512", referenceYear: 2026).log10Guesses, log10(365)))
    #expect(isClose(PassphraseStrength(of: "051290", referenceYear: 2026).log10Guesses, log10(36_500)))
    #expect(isClose(PassphraseStrength(of: "05121990", referenceYear: 2026).log10Guesses, log10(365 * 36)))
    #expect(isClose(PassphraseStrength(of: "19901205", referenceYear: 2026).log10Guesses, log10(365 * 36)))
  }

  @Test func aWordWithAYearIsStillWeak() {
    let strength = PassphraseStrength(of: "Summer2024", referenceYear: 2026)
    #expect(strength.weaknesses == [.common, .date])
    #expect(strength.mainWeakness == .common)
    #expect(strength.level == .weak)
  }

  @Test func severalUncommonWordsAreStrong() {
    let strength = PassphraseStrength(of: "copper violin tuesday mango")
    #expect(strength.level == .strong)
    #expect(strength.weaknesses == [.common])
    // Far fewer guesses than the same number of random letters.
    #expect(strength.log10Guesses < 24 * log10(26))
  }

  @Test func randomCharactersOfEveryKindAreStrong() {
    let strength = PassphraseStrength(of: "qJ7#vK2!zM4w")
    #expect(strength.level == .strong)
    #expect(strength.weaknesses.isEmpty)
    #expect(isClose(strength.log10Guesses, 12 * log10(95)))
  }

  @Test func ratesWhatPassVaultStretches() {
    // Full-width digits, as some keyboards type them.
    let strength = PassphraseStrength(of: "８３９２７４")
    #expect(strength.isDigitsOnly)
    #expect(isClose(strength.log10Guesses, 6))
  }

  @Test func nothingCostsOneGuess() {
    let strength = PassphraseStrength(of: "")
    #expect(strength.length == 0)
    #expect(strength.guesses == 1)
    #expect(!strength.isDigitsOnly)
    #expect(strength.level == .weak)
  }

  @Test func levelsAreOrdered() {
    #expect(PassphraseStrength.Level.weak < .moderate)
    #expect(PassphraseStrength.Level.moderate < .strong)
  }

  @Test func theListHasEveryEntryOnce() {
    #expect(CommonPassphrases.ranks.count == 29_937)
    #expect(CommonPassphrases.ranks["123456"] == 1)
    #expect(CommonPassphrases.ranks["hello"] == 201)
    #expect(CommonPassphrases.longestEntry == 19)
  }

  // MARK: - Private methods

  private func isClose(_ value: Double, _ expected: Double) -> Bool {
    abs(value - expected) < 1e-9 * max(1, abs(expected))
  }

}
