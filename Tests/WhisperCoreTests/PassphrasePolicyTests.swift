import Foundation
import Testing
@testable import WhisperCore

@Suite("PassphrasePolicy")
struct PassphrasePolicyTests {

  // MARK: - Public methods

  @Test func standardTakesSixDigitsOrAPassword() throws {
    for passphrase in ["839274", "051290", "hgdwoxqv", "copper violin tuesday mango", "qJ7#vK2!zM4w"] {
      #expect(throws: Never.self, "\(passphrase)") {
        try PassphrasePolicy.standard.check(passphrase)
      }
    }
    #expect(try PassphrasePolicy.standard.check("839274").isDigitsOnly)
  }

  @Test func standardRefusesWhatIsTooShort() {
    for passcode in ["", "1", "8392", "83927"] {
      #expect(throws: PassphrasePolicy.Rejection.tooShort(minimumLength: 6), "\(passcode)") {
        try PassphrasePolicy.standard.check(passcode)
      }
    }
    for password in ["a", "hgdwo", "hgdwoxq", "8392a"] {
      #expect(throws: PassphrasePolicy.Rejection.tooShort(minimumLength: 8), "\(password)") {
        try PassphrasePolicy.standard.check(password)
      }
    }
  }

  @Test func standardRefusesWhatEveryonePicks() {
    for passphrase in [
      "123456", "654321", "111111", "000000", "121212", "123123", "112233", "12345678",
      "password", "password1", "Password1", "hello123", "qwertyuiop", "Summer2024", "abcdefgh", "letmein1",
    ] {
      expectTooGuessable(passphrase, for: .standard)
    }
    #expect(throws: PassphrasePolicy.Rejection.tooGuessable(.common)) {
      try PassphrasePolicy.standard.check("123456")
    }
    #expect(throws: PassphrasePolicy.Rejection.tooGuessable(.repeated)) {
      try PassphrasePolicy.standard.check("121212")
    }
  }

  @Test func disguiseTakesFourDigits() {
    for passcode in ["7391", "4827", "0512", "839274"] {
      #expect(throws: Never.self, "\(passcode)") {
        try PassphrasePolicy.disguise.check(passcode)
      }
    }
    #expect(throws: PassphrasePolicy.Rejection.tooShort(minimumLength: 4)) {
      try PassphrasePolicy.disguise.check("739")
    }
  }

  @Test func disguiseRefusesWhatEveryonePicks() {
    for passcode in ["1234", "4321", "0000", "1111", "1212", "1987", "2000"] {
      expectTooGuessable(passcode, for: .disguise)
    }
    #expect(throws: PassphrasePolicy.Rejection.tooGuessable(.date)) {
      try PassphrasePolicy.disguise.check("1987")
    }
  }

  @Test func disguiseTakesOnlyDigits() {
    for password in ["abcd", "hgdwoxqv", "7391a"] {
      #expect(throws: PassphrasePolicy.Rejection.digitsRequired, "\(password)") {
        try PassphrasePolicy.disguise.check(password)
      }
    }
  }

  // MARK: - Private methods

  private func expectTooGuessable(_ passphrase: String, for policy: PassphrasePolicy) {
    let rejection = #expect(throws: PassphrasePolicy.Rejection.self, "\(passphrase)") {
      try policy.check(passphrase)
    }
    if case .tooGuessable? = rejection { return }
    Issue.record("\(passphrase) was turned down for another reason: \(String(describing: rejection))")
  }

}
