import Foundation
import Testing
@testable import WhisperCore

@Suite("PhraseConfirmation")
struct PhraseConfirmationTests {

  // MARK: - Private properties

  private let words = RecoveryPhrase.words(for: Fixture.rootKey)

  // MARK: - Public methods

  @Test func asksForTheFirstAndLastWordsByDefault() {
    #expect(words.count == 24)
    let confirmation = PhraseConfirmation(words: words)
    #expect(confirmation.positions == [0, 23])
    #expect(confirmation == PhraseConfirmation(words: words))
  }

  @Test func acceptsTheFirstAndLastWords() {
    let confirmation = PhraseConfirmation(words: words)
    #expect(confirmation.isCorrect([words[0], words[23]]))
    #expect(confirmation.isCorrect([" \(words[0].uppercased()), ", String(words[23].prefix(4))]))
  }

  @Test func namesWhichOfTheFirstAndLastWordsIsWrong() {
    let confirmation = PhraseConfirmation(words: words)
    #expect(!confirmation.isCorrect([words[23], words[0]]))
    #expect(confirmation.mismatchedPositions([words[0], "wrong"]) == [23])
    #expect(confirmation.mismatchedPositions(["wrong", words[23]]) == [0])
    #expect(confirmation.mismatchedPositions(["wrong", "zzzz"]) == [0, 23])
    #expect(!confirmation.isCorrect([words[0]]))
    #expect(!confirmation.isCorrect([words[0], words[23], words[1]]))
    #expect(confirmation.mismatchedPositions([]) == [0, 23])
  }

  @Test func acceptsTheRightWords() {
    let confirmation = PhraseConfirmation(words: words, positions: [7, 2, 19])
    #expect(confirmation.positions == [2, 7, 19])
    #expect(confirmation.isCorrect([words[2], words[7], words[19]]))
    #expect(confirmation.isCorrect([words[2].uppercased(), " \(words[7]). ", String(words[19].prefix(4))]))
  }

  @Test func namesTheWrongAnswers() {
    let confirmation = PhraseConfirmation(words: words, positions: [2, 7, 19])
    #expect(!confirmation.isCorrect([words[2], "wrong", words[19]]))
    #expect(confirmation.mismatchedPositions([words[2], "wrong", words[19]]) == [7])
    #expect(!confirmation.isCorrect([words[2], words[7]]))
    #expect(confirmation.mismatchedPositions([]) == [2, 7, 19])
  }

}
