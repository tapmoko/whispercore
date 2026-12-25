import SwiftUI
import WhisperCore

/// The 24 recovery words in a numbered grid, with Copy and Print.
///
/// The words are hidden while the app isn't in front, to keep them out of
/// the app switcher.
public struct RecoveryPhraseView: View {

  // MARK: - Public properties

  public var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .leading), count: columnCount), spacing: 10) {
        ForEach(Array(words.enumerated()), id: \.offset) { index, word in
          HStack(spacing: 6) {
            Text("\(index + 1)")
              .foregroundStyle(.secondary)
              .monospacedDigit()
              .frame(minWidth: 22, alignment: .trailing)
            Text(word)
              .font(.body.monospaced())
          }
          .accessibilityElement(children: .combine)
        }
      }
      .privacySensitive()
      .redacted(reason: isObscured ? .placeholder : [])

      HStack {
        Button("Copy", systemImage: "doc.on.doc") {
          SensitiveClipboard.copy(words.joined(separator: " "))
          copyTrigger += 1
        }
        Button("Print", systemImage: "printer") {
          PhrasePrinter.print(words, page: printPage)
        }
      }
      .buttonStyle(.bordered)
      .buttonPointer(hoverEffect: false)
      .sensoryFeedback(.success, trigger: copyTrigger)

      if copyTrigger > 0 {
        Text("Copied. The clipboard clears in \(SensitiveClipboard.lifetime.components.seconds) seconds.")
          .interfaceFont(.footnote)
          .foregroundStyle(.secondary)
      }
    }
  }

  // MARK: - Private properties

  private let words: [String]
  private let printPage: PhrasePrinter.Page

  #if os(iOS)
  @Environment(\.horizontalSizeClass) private var horizontalSizeClass
  #endif

  @Environment(\.scenePhase) private var scenePhase

  @State private var copyTrigger = 0

  /// Keeps the words out of the app switcher snapshot.
  private var isObscured: Bool {
    #if os(iOS)
    scenePhase != .active
    #else
    scenePhase == .background
    #endif
  }

  private var columnCount: Int {
    #if os(iOS)
    horizontalSizeClass == .compact ? 2 : 3
    #else
    3
    #endif
  }

  // MARK: - Initializers

  /// - Parameters:
  ///   - words: The phrase, from `RecoveryPhrase.words(for:)`.
  ///   - printPage: The words around the phrase when it's printed.
  public init(words: [String], printPage: PhrasePrinter.Page = .standard) {
    self.words = words
    self.printPage = printPage
  }

  public init(key: RootKey, printPage: PhrasePrinter.Page = .standard) {
    self.init(words: RecoveryPhrase.words(for: key), printPage: printPage)
  }

}
