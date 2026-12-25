import Foundation
import WhisperCore

extension VaultLock.Error {

  // MARK: - Public properties

  /// What went wrong, in words for the user.
  public var userMessage: String {
    switch self {
    case .noKey:
      String(localized: "There’s no key to lock right now.")
    case .noPasscode:
      String(localized: "No passcode is set on this device.")
    case .passcodeNeeded:
      String(localized: "Enter your passcode to continue.")
    case .wrongPasscode(nil):
      String(localized: "That passcode isn’t right.")
    case .wrongPasscode(let until?):
      String(localized: "That passcode isn’t right. Try again in \(Self.wait(until: until)).")
    case .lockedOut(let until):
      String(localized: "Too many wrong passcodes. Try again in \(Self.wait(until: until)).")
    case .rejected(let rejection):
      rejection.userMessage
    case .biometricsUnavailable:
      String(localized: "Face ID or Touch ID isn’t set up on this device.")
    case .biometricsChanged:
      String(localized: "Face ID or Touch ID changed on this device, so it was turned off. Enter your passcode, then turn it on again in Settings.")
    case .biometricKeyOutOfDate:
      String(localized: "Your key was changed, so Face ID or Touch ID can’t unlock this time. Enter your passcode.")
    case .canceled:
      String(localized: "Cancelled.")
    case .notRecognized:
      String(localized: "You weren’t recognized. Try again, or enter your passcode.")
    case .syncEnabled:
      String(localized: "Turn off iCloud Keychain sync first. While it’s on, your key would come straight back to this device.")
    case .keyNotStored:
      String(localized: "Your passcode keeps the key off this device, so there’s no stored copy.")
    case .alreadySetUp:
      String(localized: "This device already has a key or a passcode.")
    case .interrupted:
      String(localized: "It locked again before that finished. Try again.")
    case .failed(let detail):
      String(localized: "Something went wrong. \(detail)")
    }
  }

  // MARK: - Internal methods

  /// How long until `date`, such as "4 minutes" or "1 hour".
  static func wait(until date: Date, now: Date = .now) -> String {
    let seconds = max(1, date.timeIntervalSince(now).rounded(.up))
    let formatter = DateComponentsFormatter()
    formatter.unitsStyle = .full
    formatter.maximumUnitCount = 1
    formatter.allowedUnits = seconds >= 3600 ? [.hour, .minute] : seconds >= 60 ? [.minute] : [.second]
    // Rounded up, so it never says less than the real wait.
    let rounded = seconds >= 3600 ? (seconds / 3600).rounded(.up) * 3600
      : seconds >= 60 ? (seconds / 60).rounded(.up) * 60
      : seconds
    return formatter.string(from: rounded) ?? ""
  }

}

extension PassphrasePolicy.Rejection {

  // MARK: - Public properties

  /// Why a new passcode wasn't accepted, in words for the user.
  public var userMessage: String {
    userMessage(for: nil)
  }

  // MARK: - Public methods

  /// Why a new PIN or password wasn't accepted, in words for the user.
  public func userMessage(for kind: PasscodeKind?) -> String {
    switch self {
    case .tooShort(let minimumLength):
      switch kind {
      case .pin: String(localized: "Use at least \(minimumLength) digits.")
      case .password: String(localized: "Use at least \(minimumLength) characters.")
      case nil: String(localized: "Use at least \(minimumLength) digits or characters.")
      }
    case .digitsRequired:
      String(localized: "Use digits only.")
    case .tooGuessable(.common) where kind == .pin:
      [String(localized: "That’s among the first someone would try."), String(localized: "It’s a common PIN.")]
        .joined(separator: " ")
    case .tooGuessable(let weakness):
      [String(localized: "That’s among the first someone would try."), weakness?.userMessage]
        .compactMap(\.self)
        .joined(separator: " ")
    }
  }

}

extension PassphraseStrength.Weakness {

  // MARK: - Public properties

  /// What makes a passphrase easy to guess, in words for the user.
  public var userMessage: String {
    switch self {
    case .common: String(localized: "It’s a common password or word.")
    case .date: String(localized: "Dates and years are easy to guess.")
    case .sequence: String(localized: "Runs like 1234 or abcd are easy to guess.")
    case .repeated: String(localized: "Repeated characters are easy to guess.")
    case .keyboardRun: String(localized: "Keys next to each other, like qwerty, are easy to guess.")
    }
  }

}

extension PassphraseStrength.Level {

  // MARK: - Public properties

  /// How well a passphrase holds up, in words for the user.
  public var userMessage: String {
    switch self {
    case .weak:
      String(localized: "Weak: easy to guess.")
    case .moderate:
      String(localized: "Fair: holds up here, where wrong guesses earn a wait, but not against someone who copies the data off this device.")
    case .strong:
      String(localized: "Strong: holds up even against someone who copies the data off this device.")
    }
  }

}

extension Biometry {

  // MARK: - Public properties

  /// "Face ID", "Touch ID" or "Optic ID", or nil for none.
  public var name: String? {
    switch self {
    case .none: nil
    case .touchID: String(localized: "Touch ID")
    case .faceID: String(localized: "Face ID")
    case .opticID: String(localized: "Optic ID")
    }
  }

  /// The SF Symbol for it.
  public var systemImage: String {
    switch self {
    case .none: "lock"
    case .touchID: "touchid"
    case .faceID: "faceid"
    case .opticID: "opticid"
    }
  }

}
