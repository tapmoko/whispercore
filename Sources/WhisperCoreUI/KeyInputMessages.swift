import Foundation
import WhisperCore

extension KeyInput.Error {

  // MARK: - Public properties

  /// What's wrong with the key the user entered, in words for them.
  public var userMessage: String {
    switch self {
    case .empty:
      String(localized: "Enter your recovery phrase.")
    case .invalidCode:
      String(localized: "That isn’t a valid key code.")
    case .phrase(let error):
      error.userMessage
    }
  }

}

extension RecoveryPhrase.Error {

  // MARK: - Public properties

  /// What's wrong with the phrase the user entered, in words for them.
  public var userMessage: String {
    switch self {
    case .wrongWordCount(let count):
      String(localized: "A recovery phrase has \(RecoveryPhrase.wordCount) words. This one has \(count).")
    case .unknownWord(let position, let word):
      String(localized: "Word \(position), “\(word)”, isn’t a recovery phrase word.")
    case .checksumMismatch:
      String(localized: "These words don’t form a valid recovery phrase. Check for a misspelled or swapped word.")
    }
  }

}
