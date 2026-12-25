import Foundation

/// Asks for some words of a new recovery phrase back, to make sure the user
/// wrote it down before the key is saved. By default, the first and last
/// words.
public struct PhraseConfirmation: Equatable, Sendable {

  // MARK: - Public properties

  /// Zero-based positions of the words to ask for, in ascending order.
  public let positions: [Int]

  // MARK: - Private properties

  private let words: [String]

  // MARK: - Initializers

  /// Asks for the first and last words of the phrase.
  public init(words: [String]) {
    precondition(words.count >= 2, "The phrase needs a first and a last word")
    self.init(words: words, positions: [0, words.count - 1])
  }

  /// Asks for the words at the given zero-based positions.
  public init(words: [String], positions: [Int]) {
    precondition(positions.allSatisfy(words.indices.contains), "Positions must be in the phrase")
    self.words = words
    self.positions = positions.sorted()
  }

  // MARK: - Public methods

  /// Whether `answers`, one per position, match the phrase.
  public func isCorrect(_ answers: [String]) -> Bool {
    answers.count == positions.count && mismatchedPositions(answers).isEmpty
  }

  /// The zero-based positions whose answer doesn't match. An answer matches
  /// ignoring case, whitespace and punctuation, and may be cut to the
  /// word's first four letters.
  public func mismatchedPositions(_ answers: [String]) -> [Int] {
    positions.enumerated().compactMap { index, position in
      let answer = answers.indices.contains(index) ? answers[index] : ""
      return RecoveryPhrase.word(matching: answer) == words[position] ? nil : position
    }
  }

}
