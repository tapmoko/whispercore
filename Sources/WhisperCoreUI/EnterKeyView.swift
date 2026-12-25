import SwiftUI
import WhisperCore

/// Enters a key: first by scanning its QR code from another device with
/// the camera, or else by typing its recovery phrase with completions.
/// Pasting the phrase or a key code into the field works too.
///
/// It's a run of form sections: put it inside a grouped `Form`, with
/// whatever the app wants to say above or below it. On the Mac it can also
/// be a page of a setup assistant, with `setupAssistantPage(back:cancel:callout:tint:)`;
/// then it's the whole page, so don't put it in a form.
///
/// The words go in one field, shown back in a numbered grid. Separate
/// fields would need focus to move between words, and letters typed while
/// focus moves are dropped or land in the previous field.
public struct EnterKeyView: View {

  // MARK: - Public properties

  public var body: some View {
    #if os(macOS)
    if assistantPage != nil {
      macAssistantPage
    } else {
      sections
    }
    #else
    sections
    #endif
  }

  // MARK: - Private properties

  private let code: KeyCode
  private let continueTitle: LocalizedStringKey
  private let scanHelp: LocalizedStringKey?
  private let onKey: @MainActor (RootKey) async throws -> Void

  #if os(iOS)
  @Environment(\.horizontalSizeClass) private var horizontalSizeClass
  #endif

  @State private var text = ""
  @State private var errorMessage: String?
  @State private var isSaving = false
  @State private var showingScanner = false

  @FocusState private var isFocused: Bool

  @Environment(\.setupAssistantPage) private var assistantPage
  @Environment(\.setupForm) private var setupForm

  @ViewBuilder
  private var sections: some View {
    Section {
      scanCard
      // In a setup flow the button is a capsule on the page, under the
      // card; elsewhere it's a row of the card.
      if setupForm == nil {
        scanButton
      }
    }

    if setupForm != nil {
      Section {
        scanButton
      }
    }

    Section {
      phraseField

      if !suggestions.isEmpty {
        suggestionBar
      }

      if !words.isEmpty {
        wordGrid
      }
    } header: {
      Text("Or Type Your Recovery Phrase")
    } footer: {
      Text(countText)
    }

    if let errorMessage {
      Section {
        Label(errorMessage, systemImage: "exclamationmark.triangle")
          .foregroundStyle(.orange)
      }
    }

    // Only once there's a phrase to use, so the one button to press at
    // first is Scan QR Code.
    if showsContinue {
      Section {
        GoOnButton(continueTitle, isWorking: isSaving, action: submit)
          .disabled(!canSubmit)
      }
    }
  }

  /// What scanning is, and where the QR code comes from.
  private var scanCard: some View {
    HStack(alignment: .top, spacing: 14) {
      Image(systemName: "qrcode.viewfinder")
        .font(.system(size: 34))
        .foregroundStyle(setupForm?.buttonTint ?? assistantPage?.tint ?? .accentColor)
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 4) {
        Text("Scan the QR Code")
          .interfaceFont(.headline)
        Text(scanHelp ?? "Show the key’s QR code on a device that has it, then scan it with this device’s camera.")
          .interfaceFont(.subheadline)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
    .padding(.vertical, 6)
    .accessibilityElement(children: .combine)
  }

  private var phraseField: some View {
    TextField("Recovery Phrase", text: $text, prompt: Text("24 words separated by spaces"), axis: .vertical)
      .labelsHidden()
      .lineLimit(3...8)
      .font(.body.monospaced())
      .autocorrectionDisabled()
      #if os(iOS)
      .textInputAutocapitalization(.never)
      .keyboardType(.asciiCapable)
      #endif
      .textContentType(nil)
      .requiresSystemKeyboard()
      .focused($isFocused)
      .onChange(of: text) { _, newValue in
        errorMessage = nil
        if newValue.lowercased().contains(code.prefix) {
          fill(from: newValue)
        }
      }
  }

  private var suggestionBar: some View {
    ScrollView(.horizontal) {
      HStack {
        ForEach(suggestions, id: \.self) { suggestion in
          Button(suggestion) { complete(with: suggestion) }
            .buttonStyle(.bordered)
            .buttonPointer(hoverEffect: false)
            .font(.body.monospaced())
        }
      }
    }
    .scrollIndicators(.hidden)
  }

  private var wordGrid: some View {
    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .leading), count: columnCount), spacing: 6) {
      ForEach(0..<RecoveryPhrase.wordCount, id: \.self) { index in
        wordCell(index)
      }
    }
    .padding(.vertical, 4)
    .accessibilityHidden(true)
  }

  private var scanButton: some View {
    GoOnButton("Scan QR Code", systemImage: "camera") { showingScanner = true }
      .sheet(isPresented: $showingScanner) {
        scanner
      }
  }

  private var scanner: some View {
    QRScannerView(instructions: scanHelp) { scanned in
      showingScanner = false
      fill(from: scanned)
    }
  }

  private var canSubmit: Bool {
    !isSaving && words.count == RecoveryPhrase.wordCount
  }

  private var showsContinue: Bool {
    isSaving || !words.isEmpty
  }

  #if os(macOS)
  private var macAssistantPage: some View {
    SetupAssistantLayout {
      macScanBox

      Text("Or Type Your Recovery Phrase")
        .interfaceFont(.headline)
        .padding(.top, 4)

      VStack(alignment: .leading, spacing: 6) {
        phraseField
          .textFieldStyle(.roundedBorder)
          .defaultFocus($isFocused, true)
        Text(countText)
          .interfaceFont(.callout)
          .foregroundStyle(.secondary)
      }

      if !suggestions.isEmpty {
        suggestionBar
      }

      if !words.isEmpty {
        wordGrid
          .padding(12)
          .background {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
              .fill(.background.opacity(0.7))
          }
          .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
              .strokeBorder(.primary.opacity(0.08))
          }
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
      // Return in the field presses it.
      Button(continueTitle, action: submit)
        .defaultActionButton()
        .disabled(!canSubmit)
    }
    .sheet(isPresented: $showingScanner) {
      scanner
    }
  }

  /// The card and its button in a box at the top of the page, so scanning
  /// comes first.
  private var macScanBox: some View {
    VStack(alignment: .leading, spacing: 12) {
      scanCard
      Button {
        showingScanner = true
      } label: {
        Label("Scan QR Code", systemImage: "camera")
          .padding(.horizontal, 4)
      }
      .buttonStyle(.borderedProminent)
      .controlSize(.large)
      .tint(assistantPage?.tint)
      .buttonPointer()
      .padding(.leading, 48)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(14)
    .background {
      RoundedRectangle(cornerRadius: 12, style: .continuous)
        .fill(.background.opacity(0.7))
    }
    .overlay {
      RoundedRectangle(cornerRadius: 12, style: .continuous)
        .strokeBorder(.primary.opacity(0.08))
    }
  }
  #endif

  private var columnCount: Int {
    #if os(iOS)
    horizontalSizeClass == .compact ? 2 : 3
    #else
    3
    #endif
  }

  /// The typed words, split on anything that isn't a letter.
  private var words: [String] {
    text.split(whereSeparator: { !$0.isLetter }).map { RecoveryPhrase.normalized(String($0)) }
  }

  /// The word being typed, if the text doesn't end with a separator.
  private var currentWord: String? {
    guard let last = text.last, last.isLetter else { return nil }
    return words.last
  }

  /// Completions for the word being typed, unless it's already a whole word.
  private var suggestions: [String] {
    guard let currentWord else { return [] }
    let completions = RecoveryPhrase.completions(forPrefix: currentWord)
    return completions == [currentWord] ? [] : completions
  }

  private var countText: String {
    let count = words.count
    if count == 0 {
      return String(localized: "Type or paste all \(RecoveryPhrase.wordCount) words.")
    }
    return String(localized: "\(count) of \(RecoveryPhrase.wordCount) words")
  }

  // MARK: - Initializers

  /// - Parameters:
  ///   - code: The app's key code, so a pasted or scanned code is
  ///     recognised.
  ///   - continueTitle: The button that uses the key.
  ///   - scanHelp: Where another device shows the key's QR code, as
  ///     exactly as the app can say it. Shown above Scan QR Code and over
  ///     the camera while it scans.
  ///   - onKey: Uses the entered key. A thrown error is shown and the user
  ///     can retry.
  public init(
    code: KeyCode,
    continueTitle: LocalizedStringKey = "Continue",
    scanHelp: LocalizedStringKey? = nil,
    onKey: @escaping @MainActor (RootKey) async throws -> Void
  ) {
    self.code = code
    self.continueTitle = continueTitle
    self.scanHelp = scanHelp
    self.onKey = onKey
  }

  // MARK: - Private methods

  private func wordCell(_ index: Int) -> some View {
    let word = words.indices.contains(index) ? words[index] : ""
    let isCurrent = index == words.count - 1 && currentWord != nil
    let isInvalid = !word.isEmpty && !isCurrent && !RecoveryPhrase.isWord(word)
    return HStack(spacing: 6) {
      Text("\(index + 1)")
        .foregroundStyle(.secondary)
        .monospacedDigit()
        .frame(minWidth: 22, alignment: .trailing)
      Text(word.isEmpty ? "–" : word)
        .font(.body.monospaced())
        .foregroundStyle(isInvalid ? AnyShapeStyle(.red) : word.isEmpty ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.primary))
    }
  }

  /// Replaces the word being typed with `word` and a space.
  private func complete(with word: String) {
    guard let range = text.range(of: "[A-Za-z]+$", options: .regularExpression) else { return }
    text.replaceSubrange(range, with: word + " ")
    isFocused = true
  }

  /// Shows a pasted or scanned key code as the phrase, and uses it.
  private func fill(from input: String) {
    do {
      let key = try KeyInput.key(from: input, code: code)
      text = RecoveryPhrase.words(for: key).joined(separator: " ")
      errorMessage = nil
      submit()
    } catch {
      errorMessage = error.userMessage
    }
  }

  private func submit() {
    let key: RootKey
    do {
      key = try KeyInput.key(from: words.joined(separator: " "), code: code)
    } catch {
      errorMessage = error.userMessage
      return
    }
    errorMessage = nil
    isSaving = true
    Task {
      do {
        try await onKey(key)
      } catch {
        errorMessage = error.localizedDescription
      }
      isSaving = false
    }
  }

}
