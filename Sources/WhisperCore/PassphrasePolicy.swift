import Foundation

/// What an app accepts as a new passcode or password.
///
/// A check to run before `PassVault.lock`, which takes whatever it is
/// given. `PassVaultStore` runs it for every new passphrase.
public struct PassphrasePolicy: Equatable, Sendable {

  /// Why a passphrase was turned down.
  public enum Rejection: Swift.Error, Equatable, Sendable {

    /// Shorter than this many characters.
    case tooShort(minimumLength: Int)
    /// Only numeric passcodes are taken here.
    case digitsRequired
    /// Long enough, but among the first an attacker would try. The
    /// weakness says why, if one stands out.
    case tooGuessable(PassphraseStrength.Weakness?)

  }

  // MARK: - Public static properties

  /// For anything sold on its security: at least six digits, or a
  /// password of at least eight characters that is no easier to guess
  /// than six digits chosen at random.
  public static let standard = PassphrasePolicy(
    minimumPasscodeLength: 6,
    minimumPasscodeGuesses: 1_000,
    minimumPasswordLength: 8,
    minimumPasswordGuesses: PassphraseStrength.moderateGuesses
  )

  /// For a passcode typed into something that has to look like something
  /// else, such as a calculator: digits only, four or more.
  public static let disguise = PassphrasePolicy(
    minimumPasscodeLength: 4,
    minimumPasscodeGuesses: 250,
    minimumPasswordLength: nil,
    minimumPasswordGuesses: 0
  )

  // MARK: - Public properties

  /// The fewest digits in a numeric passcode.
  public let minimumPasscodeLength: Int

  /// The fewest guesses a numeric passcode may take to find. Set well
  /// below what its length allows, to turn down only the ones everyone
  /// picks: `123456`, `000000`, and for four digits, years.
  public let minimumPasscodeGuesses: Double

  /// The fewest characters in a password, or nil to take only digits.
  public let minimumPasswordLength: Int?

  /// The fewest guesses a password may take to find.
  public let minimumPasswordGuesses: Double

  // MARK: - Initializers

  public init(
    minimumPasscodeLength: Int,
    minimumPasscodeGuesses: Double,
    minimumPasswordLength: Int?,
    minimumPasswordGuesses: Double
  ) {
    self.minimumPasscodeLength = minimumPasscodeLength
    self.minimumPasscodeGuesses = minimumPasscodeGuesses
    self.minimumPasswordLength = minimumPasswordLength
    self.minimumPasswordGuesses = minimumPasswordGuesses
  }

  // MARK: - Public methods

  /// Rates a passphrase, and turns it down if it's too short or too easy
  /// to guess.
  @discardableResult
  public func check(_ passphrase: String) throws(Rejection) -> PassphraseStrength {
    let strength = PassphraseStrength(of: passphrase)
    let minimumLength: Int
    let minimumGuesses: Double
    if strength.isDigitsOnly || strength.length == 0 {
      minimumLength = minimumPasscodeLength
      minimumGuesses = minimumPasscodeGuesses
    } else if let minimumPasswordLength {
      minimumLength = minimumPasswordLength
      minimumGuesses = minimumPasswordGuesses
    } else {
      throw .digitsRequired
    }
    guard strength.length >= minimumLength else {
      throw .tooShort(minimumLength: minimumLength)
    }
    guard strength.guesses >= minimumGuesses else {
      throw .tooGuessable(strength.mainWeakness)
    }
    return strength
  }

}
