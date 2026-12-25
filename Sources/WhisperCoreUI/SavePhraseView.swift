import SwiftUI
import WhisperCore

/// Shows a key's recovery phrase for the user to write down, with Copy
/// and Print, then hands the key on once they've typed back its first and
/// last words.
///
/// Put it in a `NavigationStack` or a sheet: it's a grouped form with no
/// title of its own. On the Mac it can also be a page of a setup assistant,
/// with `setupAssistantPage(back:cancel:callout:tint:)`.
struct SavePhraseView: View {

  private enum Step: Equatable {
    case phrase
    case confirm(PhraseConfirmation)
  }

  // MARK: - Public properties

  var body: some View {
    content
      .disabled(isSaving)
    .alert("Those Words Don’t Match", isPresented: $showingMismatch) {
      Button("Try Again", role: .cancel) {
        isAnswerFocused = true
      }
      Button("Show Phrase Again") {
        step = .phrase
      }
    } message: {
      Text(mismatchMessage)
    }
  }

  // MARK: - Private properties

  private let key: RootKey
  private let message: LocalizedStringKey?
  private let instructions: LocalizedStringKey
  private let warning: LocalizedStringKey
  private let footnote: LocalizedStringKey?
  private let confirmTitle: LocalizedStringKey
  private let printPage: PhrasePrinter.Page
  private let allowsSkippingConfirmation: Bool
  private let onConfirm: @MainActor (RootKey) async throws -> Void

  @State private var step = Step.phrase
  @State private var answerText = ""
  @State private var showingMismatch = false
  @State private var mismatchMessage = ""
  @State private var isSaving = false
  @State private var errorMessage: String?
  @State private var confirmGate = FieldCommitGate<PhraseConfirmation>()

  @FocusState private var isAnswerFocused: Bool

  @Environment(\.setupAssistantPage) private var assistantPage

  @ViewBuilder
  private var content: some View {
    #if os(macOS)
    if assistantPage != nil {
      macAssistantContent
    } else {
      form
    }
    #else
    form
    #endif
  }

  private var form: some View {
    Form {
      SetupFormHeader()
      switch step {
      case .phrase:
        phraseStep
      case .confirm(let confirmation):
        confirmStep(confirmation)
      }
    }
    .formStyle(.grouped)
  }

  private var words: [String] { RecoveryPhrase.words(for: key) }

  /// The typed words, split on anything that isn't a letter.
  private var answers: [String] {
    answerText.split(whereSeparator: { !$0.isLetter }).map(String.init)
  }

  private var confirmHeader: LocalizedStringKey {
    "Confirm Your Phrase"
  }

  /// The confirm step's explanation.
  private var confirmFooter: LocalizedStringKey {
    "Enter the first and last words of your recovery phrase, in that order, to show you’ve written it down."
  }

  private var phraseStep: some View {
    Group {
      Section {
        if let message {
          Text(message)
        }
        Text(instructions)
        Text(warning)
          .bold()
      }

      Section {
        RecoveryPhraseView(words: words, printPage: printPage)
          .padding(.vertical, 4)
      } header: {
        Text("Recovery Phrase")
      } footer: {
        if let footnote {
          Text(footnote)
        }
      }

      Section {
        GoOnButton("I’ve Written It Down", action: startConfirming)
      } footer: {
        if let errorMessage {
          Label(errorMessage, systemImage: "exclamationmark.triangle")
            .foregroundStyle(.orange)
        }
      }
    }
  }

  /// The field for the first and last words.
  private var answerField: some View {
    // One field for all the words: moving focus between fields drops
    // letters typed right after Return while the next field activates.
    TextField("First and Last Words", text: $answerText, prompt: Text("First and last words, separated by a space"))
      .labelsHidden()
      .font(.body.monospaced())
      .autocorrectionDisabled()
      #if os(iOS)
      .textInputAutocapitalization(.never)
      .keyboardType(.asciiCapable)
      #endif
      .textContentType(nil)
      .requiresSystemKeyboard()
      .focused($isAnswerFocused)
  }

  #if os(macOS)
  @ViewBuilder
  private var macAssistantContent: some View {
    switch step {
    case .phrase:
      macPhrasePage
    case .confirm(let confirmation):
      macConfirmPage(confirmation)
    }
  }

  private var macPhrasePage: some View {
    SetupAssistantLayout {
      VStack(alignment: .leading, spacing: 8) {
        if let message {
          Text(message)
        }
        Text(instructions)
      }
      .interfaceFont(.body)
      .fixedSize(horizontal: false, vertical: true)

      RecoveryPhraseView(words: words, printPage: printPage)
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
          RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(.background.opacity(0.7))
            .shadow(color: .black.opacity(0.06), radius: 3, y: 1)
        }
        .overlay {
          RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(.primary.opacity(0.08))
        }

      AssistantCallout(warning)

      if let footnote {
        Text(footnote)
          .interfaceFont(.callout)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }

      if let errorMessage {
        MacSheetNote(error: errorMessage)
      }
    } buttons: {
      Spacer()
      if isSaving {
        ProgressView()
          .controlSize(.small)
      }
      AssistantCancelButton()
      AssistantBackButton()
      Button("I’ve Written It Down", action: startConfirming)
        .defaultActionButton()
    }
  }

  private func macConfirmPage(_ confirmation: PhraseConfirmation) -> some View {
    SetupAssistantLayout {
      VStack(alignment: .leading, spacing: 6) {
        Text(confirmHeader)
          .interfaceFont(.headline)
        Text(confirmFooter)
          .interfaceFont(.callout)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }

      // Return presses the button that goes on, so the field has no
      // onSubmit of its own.
      answerField
        .textFieldStyle(.roundedBorder)
        .onChange(of: isAnswerFocused) { _, isFocused in
          if let pending = confirmGate.focusChanged(isFocused: isFocused) {
            Task { confirm(pending) }
          }
        }

      if let errorMessage {
        MacSheetNote(error: errorMessage)
      }
    } buttons: {
      if allowsSkippingConfirmation {
        Button(action: save) {
          Text(verbatim: "Skip Confirmation")
        }
        .help(Text(verbatim: "Shown only in development builds."))
      }
      Spacer()
      if isSaving {
        ProgressView()
          .controlSize(.small)
      }
      AssistantCancelButton()
      Button("Back", action: showPhrase)
      Button(confirmTitle) {
        submit(confirmation)
      }
      .defaultActionButton()
      .disabled(answers.isEmpty)
    }
    .defaultFocus($isAnswerFocused, true)
    .onAppear { isAnswerFocused = true }
  }
  #endif

  // MARK: - Initializers

  /// - Parameters:
  ///   - key: The key whose phrase is shown.
  ///   - message: Shown above the phrase, such as what a key change does.
  ///   - instructions: Tells the user to save the words, and what they're
  ///     for in this app.
  ///   - warning: What losing the phrase means, shown in bold.
  ///   - footnote: Shown below the phrase.
  ///   - confirmTitle: The button that checks the typed words and goes on.
  ///   - printPage: The words around the phrase when it's printed.
  ///   - allowsSkippingConfirmation: Adds a button that goes on without
  ///     typing any words. For development builds only.
  ///   - onConfirm: Takes the key once the words are typed back. A thrown
  ///     error is shown and the user can retry.
  init(
    key: RootKey,
    message: LocalizedStringKey? = nil,
    instructions: LocalizedStringKey = "Write down these 24 words in order and keep them somewhere safe. They’re your recovery phrase: the only way to read your data on a new device.",
    warning: LocalizedStringKey = "If you lose every device and this phrase, your data is gone and can’t be recovered.",
    footnote: LocalizedStringKey? = nil,
    confirmTitle: LocalizedStringKey = "Continue",
    printPage: PhrasePrinter.Page = .standard,
    allowsSkippingConfirmation: Bool = false,
    onConfirm: @escaping @MainActor (RootKey) async throws -> Void
  ) {
    self.key = key
    self.message = message
    self.instructions = instructions
    self.warning = warning
    self.footnote = footnote
    self.confirmTitle = confirmTitle
    self.printPage = printPage
    self.allowsSkippingConfirmation = allowsSkippingConfirmation
    self.onConfirm = onConfirm
  }

  // MARK: - Private methods

  private func confirmStep(_ confirmation: PhraseConfirmation) -> some View {
    Group {
      Section {
        answerField
          .submitLabel(.done)
          .onSubmit {
            // Lets the field commit any pending text before checking.
            Task { confirm(confirmation) }
          }
          .onChange(of: isAnswerFocused) { _, isFocused in
            if let pending = confirmGate.focusChanged(isFocused: isFocused) {
              // The binding gets the committed text on the next update.
              Task { confirm(pending) }
            }
          }
      } header: {
        Text(confirmHeader)
      } footer: {
        Text(confirmFooter)
      }

      if let errorMessage {
        Section {
          Label(errorMessage, systemImage: "exclamationmark.triangle")
            .foregroundStyle(.orange)
        }
      }

      Section {
        GoOnButton(confirmTitle, isWorking: isSaving) {
          submit(confirmation)
        }
        .disabled(answers.isEmpty)
      }

      Section {
        Button("Show Phrase Again", action: showPhrase)
      }

      if allowsSkippingConfirmation {
        Section {
          Button(action: save) {
            Text(verbatim: "Skip Confirmation")
          }
        } footer: {
          Text(verbatim: "Shown only in development builds.")
        }
      }
    }
  }

  /// Checks the words once the field has committed all of them. The last
  /// word can still be held back by the field, as an inline prediction
  /// or marked text, when the button is tapped right after typing it.
  private func submit(_ confirmation: PhraseConfirmation) {
    if let confirmation = confirmGate.request(confirmation, fieldIsFocused: isAnswerFocused) {
      confirm(confirmation)
      return
    }
    isAnswerFocused = false
    Task {
      // In case focus never changes, check anyway rather than do nothing.
      try? await Task.sleep(for: .milliseconds(300))
      if let pending = confirmGate.takePending() {
        confirm(pending)
      }
    }
  }

  private func confirm(_ confirmation: PhraseConfirmation) {
    guard answers.count == confirmation.positions.count else {
      errorMessage = String(localized: "Enter two words, the first and the last. You entered \(answers.count).")
      isAnswerFocused = true
      return
    }
    let mismatched = confirmation.mismatchedPositions(answers)
    guard mismatched.isEmpty else {
      mismatchMessage = switch mismatched {
      case [confirmation.positions.first]:
        String(localized: "The first word doesn’t match your recovery phrase. Check it and try again.")
      case [confirmation.positions.last]:
        String(localized: "The last word doesn’t match your recovery phrase. Check it and try again.")
      default:
        String(localized: "Neither word matches your recovery phrase. Check them and try again.")
      }
      showingMismatch = true
      return
    }
    save()
  }

  private func startConfirming() {
    answerText = ""
    errorMessage = nil
    step = .confirm(PhraseConfirmation(words: words))
    isAnswerFocused = true
  }

  private func showPhrase() {
    errorMessage = nil
    step = .phrase
  }

  private func save() {
    run(onConfirm)
  }

  /// Hands the key on, showing a thrown error.
  private func run(_ action: @escaping @MainActor (RootKey) async throws -> Void) {
    errorMessage = nil
    isSaving = true
    Task {
      do {
        try await action(key)
      } catch {
        errorMessage = error.localizedDescription
      }
      isSaving = false
    }
  }

}
