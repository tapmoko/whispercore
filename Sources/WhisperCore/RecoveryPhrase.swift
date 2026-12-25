import CryptoKit
import Foundation

/// Encodes a root key as 24 words from the BIP-39 English wordlist.
///
/// The 256 key bits plus the first 8 bits of their SHA-256 hash make 264
/// bits, split into 24 groups of 11 that each index the 2,048-word list.
/// This is how BIP-39 writes a key, so the words can be checked with any
/// tool that knows it. The hash is only a guard against typing mistakes.
public enum RecoveryPhrase {

  public enum Error: Swift.Error, Equatable, Sendable {
    case wrongWordCount(Int)
    /// - Parameter position: Counted from 1, as the user sees it.
    case unknownWord(position: Int, word: String)
    /// Each is a word from the list, but together they don't add up: one is
    /// wrong, or two have changed places.
    case checksumMismatch
  }

  // MARK: - Public static properties

  public static let wordCount = 24

  /// The 2,048 BIP-39 English words, in order.
  public static var wordlist: [String] { BIP39Wordlist.words }

  // MARK: - Private static properties

  private static let bitsPerWord = 11

  // MARK: - Public methods

  public static func words(for key: RootKey) -> [String] {
    words(forEntropy: key.rawData)
  }

  /// - Precondition: `entropy` is 32 bytes.
  public static func words(forEntropy entropy: Data) -> [String] {
    precondition(entropy.count == RootKey.byteCount, "Recovery phrases encode 256 bits")
    let bytes = [UInt8](entropy) + [checksum(of: entropy)]
    return (0..<wordCount).map { position in
      var index = 0
      for bit in (position * bitsPerWord)..<((position + 1) * bitsPerWord) {
        index = index << 1 | Int(bytes[bit / 8] >> (7 - bit % 8) & 1)
      }
      return BIP39Wordlist.words[index]
    }
  }

  /// Decodes 24 words back into the 32 bytes they encode.
  public static func entropy(from words: [String]) throws(Error) -> Data {
    guard words.count == wordCount else { throw .wrongWordCount(words.count) }

    var bytes = [UInt8](repeating: 0, count: RootKey.byteCount + 1)
    for (position, word) in words.enumerated() {
      guard let index = BIP39Wordlist.indices[normalized(word)] else {
        throw .unknownWord(position: position + 1, word: word)
      }
      for offset in 0..<bitsPerWord where index >> (bitsPerWord - 1 - offset) & 1 == 1 {
        let bit = position * bitsPerWord + offset
        bytes[bit / 8] |= 1 << (7 - bit % 8)
      }
    }

    let entropy = Data(bytes.prefix(RootKey.byteCount))
    guard bytes[RootKey.byteCount] == checksum(of: entropy) else { throw .checksumMismatch }
    return entropy
  }

  public static func key(from words: [String]) throws(Error) -> RootKey {
    let entropy = try entropy(from: words)
    // `entropy(from:)` only returns 32 bytes, so this can't fail.
    return RootKey(data: entropy)!
  }

  /// The words in `text`, however it was typed: in capitals, on several
  /// lines, or as a numbered list.
  public static func words(in text: String) -> [String] {
    text.split(whereSeparator: \.isWhitespace)
      .map { normalized(String($0)) }
      .filter { !$0.isEmpty }
  }

  public static func isWord(_ word: String) -> Bool {
    BIP39Wordlist.indices[normalized(word)] != nil
  }

  /// Wordlist entries that start with `prefix`, for autocompletion.
  public static func completions(forPrefix prefix: String, limit: Int = 5) -> [String] {
    let prefix = normalized(prefix)
    guard !prefix.isEmpty else { return [] }
    return Array(BIP39Wordlist.words.lazy.filter { $0.hasPrefix(prefix) }.prefix(limit))
  }

  /// A typed word reduced to what the wordlist can contain: lowercase
  /// ASCII letters. Drops whitespace, digits and punctuation, such as the
  /// period a keyboard adds after a double space, and folds case, accents
  /// and full-width letters.
  public static func normalized(_ word: String) -> String {
    let folded = word.folding(
      options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
      locale: Locale(identifier: "en_US_POSIX")
    )
    return String(String.UnicodeScalarView(folded.lowercased().unicodeScalars.filter { ("a"..."z").contains($0) }))
  }

  /// The word `typed` stands for: a whole word, or its first four or more
  /// letters, which identify a BIP-39 word uniquely.
  public static func word(matching typed: String) -> String? {
    let typed = normalized(typed)
    if BIP39Wordlist.indices[typed] != nil { return typed }
    guard typed.count >= 4 else { return nil }
    let matches = Array(BIP39Wordlist.words.lazy.filter { $0.hasPrefix(typed) }.prefix(2))
    return matches.count == 1 ? matches[0] : nil
  }

  // MARK: - Private methods

  private static func checksum(of entropy: Data) -> UInt8 {
    SHA256.hash(data: entropy).withUnsafeBytes { $0[0] }
  }

}
