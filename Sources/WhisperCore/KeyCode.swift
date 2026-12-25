import Foundation

/// A root key as a QR code string: `<scheme>:key:v1:` followed by the 32
/// key bytes in unpadded Base64URL.
///
/// Each app has its own scheme, such as `flynote`, so one app's code is
/// never taken for another's.
public struct KeyCode: Sendable, Equatable {

  // MARK: - Public properties

  /// What every code starts with, such as `flynote:key:v1:`.
  public let prefix: String

  // MARK: - Initializers

  /// - Parameter scheme: The app's name in lowercase ASCII letters.
  public init(scheme: String) {
    prefix = scheme.lowercased() + ":key:v1:"
  }

  // MARK: - Public methods

  public func string(for key: RootKey) -> String {
    let base64URL = key.rawData.base64EncodedString()
      .replacing("+", with: "-")
      .replacing("/", with: "_")
      .replacing("=", with: "")
    return prefix + base64URL
  }

  /// - Returns: `nil` unless `string` is a version 1 key code for 32 bytes.
  public func key(from string: String) -> RootKey? {
    let string = string.trimmingCharacters(in: .whitespacesAndNewlines)
    guard hasPrefix(string) else { return nil }
    let body = string.dropFirst(prefix.count)
    guard !body.isEmpty,
          body.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else {
      return nil
    }
    var base64 = String(body).replacing("-", with: "+").replacing("_", with: "/")
    base64.append(String(repeating: "=", count: (4 - base64.count % 4) % 4))
    return Data(base64Encoded: base64).flatMap(RootKey.init(data:))
  }

  /// Whether `string` starts the way a key code does, in any letter case.
  public func hasPrefix(_ string: String) -> Bool {
    string.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix(prefix)
  }

}

/// Reads a key typed or pasted by the user: 24 recovery words, or a key code.
public enum KeyInput {

  public enum Error: Swift.Error, Equatable, Sendable {
    case empty
    case invalidCode
    case phrase(RecoveryPhrase.Error)
  }

  // MARK: - Public methods

  public static func key(from text: String, code: KeyCode) throws(Error) -> RootKey {
    let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { throw .empty }
    if code.hasPrefix(text) {
      guard let key = code.key(from: text) else { throw .invalidCode }
      return key
    }
    do {
      return try RecoveryPhrase.key(from: RecoveryPhrase.words(in: text))
    } catch {
      throw .phrase(error)
    }
  }

  /// Whether `text` looks like a whole key rather than one word, such as
  /// when the user pastes into a word field.
  public static func looksLikeWholeKey(_ text: String, code: KeyCode) -> Bool {
    code.hasPrefix(text) || RecoveryPhrase.words(in: text).count == RecoveryPhrase.wordCount
  }

}
