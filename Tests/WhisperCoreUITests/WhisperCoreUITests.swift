import CoreGraphics
import Foundation
import Testing
import WhisperCore
@testable import WhisperCoreUI

@Suite("Key input messages")
struct KeyInputMessageTests {

  // MARK: - Public methods

  @Test func saysWhatIsWrongWithTheInput() {
    #expect(KeyInput.Error.empty.userMessage == "Enter your recovery phrase.")
    #expect(KeyInput.Error.invalidCode.userMessage == "That isn’t a valid key code.")
    #expect(KeyInput.Error.phrase(.wrongWordCount(23)).userMessage == "A recovery phrase has 24 words. This one has 23.")
    #expect(RecoveryPhrase.Error.unknownWord(position: 7, word: "whisker").userMessage == "Word 7, “whisker”, isn’t a recovery phrase word.")
    #expect(RecoveryPhrase.Error.checksumMismatch.userMessage.contains("valid recovery phrase"))
  }

  @Test func givesAMessageForWhatKeyInputThrows() {
    let code = KeyCode(scheme: "example")

    #expect(throws: KeyInput.Error.empty) { try KeyInput.key(from: "  ", code: code) }
    #expect(throws: KeyInput.Error.invalidCode) { try KeyInput.key(from: "example:key:v1:!", code: code) }
  }

}

@Suite("Phrase printer")
@MainActor
struct PhrasePrinterTests {

  // MARK: - Public methods

  @Test func laysTheWordsOutInThreeColumnsReadDownwards() {
    let words = RecoveryPhrase.words(for: RootKey(data: Data(0..<32))!)

    let rows = PhrasePrinter.rows(for: words)

    #expect(rows.count == 8)
    #expect(rows[0].hasPrefix("1.  " + words[0]))
    #expect(rows[0].contains("9.  " + words[8]))
    #expect(rows[0].contains("17. " + words[16]))
    #expect(rows[7].hasPrefix("8.  " + words[7]))
    #expect(rows[7].contains("24. " + words[23]))
  }

  @Test func printsTheAppsOwnWording() {
    let words = RecoveryPhrase.words(for: .generate())
    let page = PhrasePrinter.Page(title: "Example Recovery Phrase", footnote: "Keep this page safe.")

    let text = PhrasePrinter.document(for: words, page: page, date: Date(timeIntervalSince1970: 0)).string

    #expect(text.hasPrefix("Example Recovery Phrase\n\n"))
    #expect(text.hasSuffix("Keep this page safe."))
    #expect(words.allSatisfy { text.contains($0) })
  }

}

@Suite("Key QR code")
struct KeyQRCodeTests {

  // MARK: - Public methods

  @Test func makesAQRCodeOfAKeyCode() throws {
    let code = KeyCode(scheme: "example")

    let image = try #require(KeyQRCodeView.image(for: code.string(for: .generate())))

    #expect(image.width == image.height)
    #expect(image.width >= 21)
  }

  @Test func makesAClearMaskWithAQuietZone() throws {
    let string = KeyCode(scheme: "example").string(for: .generate())
    let image = try #require(KeyQRCodeView.image(for: string))

    let mask = try #require(KeyQRCodeView.mask(for: string))

    // The generator leaves one module of margin; the mask has four.
    #expect(mask.width == image.width + 2 * (KeyQRCodeView.quietZone - 1))
    let alpha = try alphaValues(of: mask)
    let quiet = KeyQRCodeView.quietZone
    for y in 0..<mask.height {
      for x in 0..<mask.width where x < quiet || y < quiet || x >= mask.width - quiet || y >= mask.height - quiet {
        #expect(alpha[y * mask.width + x] == 0, "(\(x), \(y)) is in the quiet zone")
      }
    }
    // A finder pattern's corner module is drawn, fully opaque.
    #expect(alpha[quiet * mask.width + quiet] == 255)
  }

  @Test func scalesAMaskWithSharpModules() throws {
    let string = KeyCode(scheme: "example").string(for: .generate())
    let mask = try #require(KeyQRCodeView.mask(for: string))

    let scaled = try #require(KeyQRCodeView.mask(for: string, pixelsPerModule: 4))

    #expect(scaled.width == mask.width * 4)
    let small = try alphaValues(of: mask)
    let large = try alphaValues(of: scaled)
    for y in 0..<scaled.height {
      for x in 0..<scaled.width {
        #expect(large[y * scaled.width + x] == small[(y / 4) * mask.width + x / 4])
      }
    }
  }

  @Test(arguments: [
    (foreground: 0x000000, background: 0xFFFFFF),
    (foreground: 0x6B8C68, background: 0xFFFFFF),
    (foreground: 0x36557A, background: 0xF9F3E9),
    (foreground: 0xFFFFFF, background: 0x1C1C1E),
    (foreground: 0x9CC098, background: 0x1C1C1E),
  ])
  func aTintedMaskScansOnItsPage(colors: (foreground: Int, background: Int)) throws {
    let string = KeyCode(scheme: "example").string(for: .generate())
    let mask = try #require(KeyQRCodeView.mask(for: string))

    let page = try draw(mask, in: colors.foreground, over: colors.background)

    #expect(try QRTestDetector.payloads(in: page) == [string])
  }

  // MARK: - Private methods

  private func alphaValues(of image: CGImage) throws -> [UInt8] {
    var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
    let context = try #require(CGContext(
      data: &pixels, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ))
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    return stride(from: 3, to: pixels.count, by: 4).map { pixels[$0] }
  }

  /// `mask` at eight pixels a module, its opaque pixels in `foreground`
  /// over a page of `background`, as a template image is drawn.
  private func draw(_ mask: CGImage, in foreground: Int, over background: Int) throws -> CGImage {
    func color(_ hex: Int) -> CGColor {
      CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
    let side = mask.width * 8
    let bounds = CGRect(x: 0, y: 0, width: side, height: side)
    let context = try #require(CGContext(
      data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ))
    context.interpolationQuality = .none
    context.setFillColor(color(background))
    context.fill(bounds)
    let tinted = try #require(CGContext(
      data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ))
    tinted.interpolationQuality = .none
    tinted.draw(mask, in: bounds)
    tinted.setBlendMode(.sourceIn)
    tinted.setFillColor(color(foreground))
    tinted.fill(bounds)
    context.draw(try #require(tinted.makeImage()), in: bounds)
    return try #require(context.makeImage())
  }

}

@Suite("Passcode messages")
struct PasscodeMessageTests {

  // MARK: - Public methods

  @Test func saysWhyAPasscodeWasTurnedDown() {
    #expect(PassphrasePolicy.Rejection.tooShort(minimumLength: 6).userMessage(for: .pin) == "Use at least 6 digits.")
    #expect(PassphrasePolicy.Rejection.tooShort(minimumLength: 8).userMessage(for: .password) == "Use at least 8 characters.")
    #expect(PassphrasePolicy.Rejection.digitsRequired.userMessage == "Use digits only.")
    #expect(PassphrasePolicy.Rejection.tooGuessable(.sequence).userMessage == "That’s among the first someone would try. Runs like 1234 or abcd are easy to guess.")
    #expect(PassphrasePolicy.Rejection.tooGuessable(nil).userMessage == "That’s among the first someone would try.")
    #expect(PassphrasePolicy.Rejection.tooGuessable(.common).userMessage(for: .pin) == "That’s among the first someone would try. It’s a common PIN.")
    #expect(PassphrasePolicy.Rejection.tooGuessable(.common).userMessage(for: .password) == "That’s among the first someone would try. It’s a common password or word.")
    #expect(VaultLock.Error.rejected(.digitsRequired).userMessage == "Use digits only.")
  }

  @Test func saysHowLongToWait() {
    let now = Date(timeIntervalSince1970: 0)

    #expect(VaultLock.Error.wait(until: now.addingTimeInterval(59), now: now) == "59 seconds")
    #expect(VaultLock.Error.wait(until: now.addingTimeInterval(61), now: now) == "2 minutes")
    #expect(VaultLock.Error.wait(until: now.addingTimeInterval(3 * 3600), now: now) == "3 hours")
    #expect(VaultLock.Error.wrongPasscode(lockedUntil: nil).userMessage == "That passcode isn’t right.")
  }

  @Test func countsDownTheWait() {
    let now = Date(timeIntervalSince1970: 0)

    #expect(UnlockView.countdown(until: now.addingTimeInterval(299.5), now: now) == "5:00")
    #expect(UnlockView.countdown(until: now.addingTimeInterval(59), now: now) == "0:59")
    #expect(UnlockView.countdown(until: now.addingTimeInterval(3 * 3600), now: now) == "3:00:00")
    #expect(UnlockView.countdown(until: now, now: now.addingTimeInterval(5)) == "0:00")
  }

  @Test func namesTheBiometrics() {
    #expect(Biometry.faceID.name == "Face ID")
    #expect(Biometry.touchID.name == "Touch ID")
    #expect(Biometry.none.name == nil)
  }

}

@Suite("Field commit gate")
struct FieldCommitGateTests {

  // MARK: - Public methods

  @Test func actsAtOnceWhenTheFieldIsntFocused() {
    var gate = FieldCommitGate<String>()

    #expect(gate.request("check", fieldIsFocused: false) == "check")
    #expect(gate.pending == nil)
    #expect(gate.focusChanged(isFocused: false) == nil)
  }

  @Test func waitsForAFocusedFieldToGiveUpFocus() {
    var gate = FieldCommitGate<String>()

    #expect(gate.request("check", fieldIsFocused: true) == nil)
    #expect(gate.pending == "check")
    #expect(gate.focusChanged(isFocused: true) == nil)
    #expect(gate.focusChanged(isFocused: false) == "check")
    #expect(gate.pending == nil)
  }

  @Test func actsOnlyOnce() {
    var gate = FieldCommitGate<String>()

    _ = gate.request("check", fieldIsFocused: true)
    #expect(gate.focusChanged(isFocused: false) == "check")
    #expect(gate.takePending() == nil)

    _ = gate.request("check", fieldIsFocused: true)
    #expect(gate.takePending() == "check")
    #expect(gate.focusChanged(isFocused: false) == nil)
  }

  @Test func dropsAWaitingActionWhenAskedAgainWithoutFocus() {
    var gate = FieldCommitGate<String>()

    _ = gate.request("first", fieldIsFocused: true)
    #expect(gate.request("second", fieldIsFocused: false) == "second")
    #expect(gate.focusChanged(isFocused: false) == nil)
  }

}
