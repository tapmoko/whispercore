import SwiftUI
import WhisperCore

/// Creates a key in memory and shows its recovery phrase with
/// `SavePhraseView`, before handing it on. Nothing is saved until then.
///
/// Put it in a `NavigationStack` or a sheet: it's a grouped form with no
/// title of its own. On the Mac it can also be a page of a setup assistant,
/// with `setupAssistantPage(back:cancel:callout:tint:)`.
public struct NewKeyView: View {

  // MARK: - Public properties

  public var body: some View {
    SavePhraseView(
      key: key,
      message: message,
      instructions: instructions,
      warning: warning,
      footnote: footnote,
      confirmTitle: confirmTitle,
      printPage: printPage,
      allowsSkippingConfirmation: allowsSkippingConfirmation,
      onConfirm: onConfirm
    )
  }

  // MARK: - Private properties

  private let message: LocalizedStringKey?
  private let instructions: LocalizedStringKey
  private let warning: LocalizedStringKey
  private let footnote: LocalizedStringKey?
  private let confirmTitle: LocalizedStringKey
  private let printPage: PhrasePrinter.Page
  private let allowsSkippingConfirmation: Bool
  private let onConfirm: @MainActor (RootKey) async throws -> Void

  @State private var key = RootKey.generate()

  // MARK: - Initializers

  /// - Parameters:
  ///   - message: Shown above the phrase, such as what a key change does.
  ///   - instructions: Tells the user to write the words down, and what
  ///     they're for in this app.
  ///   - warning: What losing the phrase means, shown in bold.
  ///   - footnote: Shown below the phrase.
  ///   - confirmTitle: The button that checks the typed words and goes on.
  ///   - printPage: The words around the phrase when it's printed.
  ///   - allowsSkippingConfirmation: Adds a button that saves the key
  ///     without typing any words. For development builds only.
  ///   - onConfirm: Saves the key once the first and last words are typed
  ///     back. A thrown error is shown and the user can retry.
  public init(
    message: LocalizedStringKey? = nil,
    instructions: LocalizedStringKey = "Write down these 24 words in order and keep them somewhere safe. They’re your recovery phrase: the only way to read your data on a new device.",
    warning: LocalizedStringKey = "If you lose every device and this phrase, your data is gone and can’t be recovered.",
    footnote: LocalizedStringKey? = nil,
    confirmTitle: LocalizedStringKey = "Continue",
    printPage: PhrasePrinter.Page = .standard,
    allowsSkippingConfirmation: Bool = false,
    onConfirm: @escaping @MainActor (RootKey) async throws -> Void
  ) {
    self.message = message
    self.instructions = instructions
    self.warning = warning
    self.footnote = footnote
    self.confirmTitle = confirmTitle
    self.printPage = printPage
    self.allowsSkippingConfirmation = allowsSkippingConfirmation
    self.onConfirm = onConfirm
  }

}
