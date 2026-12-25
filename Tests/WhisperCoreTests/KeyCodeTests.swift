import Foundation
import Testing
@testable import WhisperCore

@Suite("KeyCode and KeyInput")
struct KeyCodeTests {

  // MARK: - Private properties

  private let code = Fixture.keyCode

  // MARK: - Public methods

  @Test func writesTheKeyAsUnpaddedBase64URL() {
    #expect(code.prefix == "whisper:key:v1:")
    #expect(code.string(for: Fixture.rootKey) == "whisper:key:v1:AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8")
    let allOnes = RootKey(data: Data(repeating: 0xff, count: 32))!
    #expect(code.string(for: allOnes) == "whisper:key:v1:" + String(repeating: "_", count: 42) + "8")
  }

  @Test func roundTripsRandomKeys() {
    for _ in 0..<50 {
      let key = RootKey.generate()
      #expect(code.key(from: code.string(for: key)) == key)
    }
  }

  @Test func rejectsWhatIsNotAKeyCode() {
    #expect(code.key(from: "") == nil)
    #expect(code.key(from: "whisper:key:v1:") == nil)
    #expect(code.key(from: "whisper:key:v1:AAEC") == nil)
    #expect(code.key(from: "whisper:key:v2:AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8") == nil)
    #expect(code.key(from: "whisper:key:v1:AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdH h8") == nil)
    let other = KeyCode(scheme: "other")
    #expect(other.key(from: code.string(for: Fixture.rootKey)) == nil)
  }

  @Test func readsACodeWithSpaceAroundIt() {
    #expect(code.key(from: "  \(code.string(for: Fixture.rootKey))\n") == Fixture.rootKey)
  }

  @Test func inputTakesWordsOrACode() throws {
    let phrase = RecoveryPhrase.words(for: Fixture.rootKey).joined(separator: " ")
    #expect(try KeyInput.key(from: phrase, code: code) == Fixture.rootKey)
    #expect(try KeyInput.key(from: code.string(for: Fixture.rootKey), code: code) == Fixture.rootKey)
  }

  @Test func inputExplainsWhatIsWrong() {
    #expect(throws: KeyInput.Error.empty) { try KeyInput.key(from: "  \n", code: code) }
    #expect(throws: KeyInput.Error.invalidCode) { try KeyInput.key(from: "whisper:key:v1:nope", code: code) }
    #expect(throws: KeyInput.Error.phrase(.wrongWordCount(2))) {
      try KeyInput.key(from: "abandon ability", code: code)
    }
  }

  @Test func recognisesAWholeKey() {
    let phrase = RecoveryPhrase.words(for: Fixture.rootKey).joined(separator: " ")
    #expect(KeyInput.looksLikeWholeKey(phrase, code: code))
    #expect(KeyInput.looksLikeWholeKey("WHISPER:key:v1:abc", code: code))
    #expect(!KeyInput.looksLikeWholeKey("abandon", code: code))
  }

}
