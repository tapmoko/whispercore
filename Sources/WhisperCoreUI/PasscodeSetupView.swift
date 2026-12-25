import SwiftUI
import WhisperCore

/// Chooses a new passcode, a PIN or a password, and asks for it twice
/// before handing it on. Shows how well it holds up as it is typed, and
/// why the policy turns it down in plain words.
///
/// On iOS, put it in a `NavigationStack` or a sheet: it's a grouped form
/// with no title of its own. On macOS it's laid out as a native sheet, with
/// its title at the top and Cancel and the button that goes on along the
/// bottom, so show it without a navigation stack. It can also be a page of
/// a setup assistant there, with `setupAssistantPage(back:cancel:callout:tint:)`.
public struct PasscodeSetupView: View {

  private enum Step: Equatable {
    case enter
    case confirm(String)
  }

  // MARK: - Private static properties

  /// The button that goes on, scrolled to above the keyboard.
  private static let goOnButtonID = "goOn"

  // MARK: - Public properties

  public var body: some View {
    #if os(macOS)
    macBody
    #else
    ScrollViewReader { proxy in
      Form {
        SetupFormHeader()
        switch step {
        case .enter:
          enterStep
        case .confirm(let first):
          confirmStep(first)
        }
      }
      .formStyle(.grouped)
      // In a setup flow any swipe puts the keyboard away, as on the
      // app's other setup pages.
      .scrollDismissesKeyboard(setupForm == nil ? .interactively : .immediately)
      .disabled(isSaving)
      #if os(iOS)
      // The form scrolls the field above the keyboard but leaves the
      // button that goes on, and any error, under it.
      .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidShowNotification)) { _ in
        scrollToGoOnButton(proxy)
      }
      .onChange(of: errorMessage) { _, errorMessage in
        if errorMessage != nil, isFocused { scrollToGoOnButton(proxy) }
      }
      .toolbar {
        // A number pad has no Return key, so it gets this button instead.
        if kind == .pin {
          ToolbarItemGroup(placement: .keyboard) {
            Spacer()
            switch step {
            case .enter:
              Button("Continue", action: next)
                .bold()
                .disabled(entry.isEmpty)
            case .confirm(let first):
              Button(confirmTitle) { save(first) }
                .bold()
                .disabled(confirmation.isEmpty)
            }
          }
        }
      }
      #endif
    }
    #endif
  }

  // MARK: - Private properties

  private let policy: PassphrasePolicy
  private let title: LocalizedStringKey?
  private let message: LocalizedStringKey?
  private let confirmTitle: LocalizedStringKey
  private let cancelTitle: LocalizedStringKey
  private let onCancel: (@MainActor () -> Void)?
  private let onSet: @MainActor (String) async throws -> Void

  @State private var kind: PasscodeKind
  @State private var step = Step.enter
  @State private var entry = ""
  @State private var confirmation = ""
  @State private var errorMessage: String?
  @State private var isSaving = false

  @FocusState private var isFocused: Bool

  @Environment(\.setupForm) private var setupForm

  private var allowsPasswords: Bool { policy.minimumPasswordLength != nil }

  private var enterStep: some View {
    Group {
      if let message {
        Section {
          Text(message)
        }
      }

      if allowsPasswords {
        Section {
          Picker("Passcode Type", selection: $kind) {
            Text("Password").tag(PasscodeKind.password)
            Text("PIN").tag(PasscodeKind.pin)
          }
          .pickerStyle(.segmented)
          .labelsHidden()
          .onChange(of: kind) {
            entry = ""
            errorMessage = nil
            // The field is a new one for the new kind, which takes focus
            // once it's there.
            Task { isFocused = true }
          }
        } footer: {
          kindHelp
        }
      }

      Section {
        PasscodeField(kind == .pin ? "New PIN" : "New Password", kind: kind, text: $entry)
          .focused($isFocused)
          .submitLabel(.next)
          .onSubmit(next)
          .onChange(of: entry) { errorMessage = nil }
          // A field that has focus keeps the keyboard it opened with, so
          // switching between PIN and password makes a new one, which
          // brings up the number pad or the letters.
          .id(kind)
      } header: {
        Text(kind == .pin ? "PIN" : "Password")
      } footer: {
        // The error below says why, so the footer doesn't say it again.
        if errorMessage == nil {
          strengthText
        }
      }

      errorSection

      Section {
        GoOnButton("Continue", action: next)
          .disabled(entry.isEmpty)
          .id(Self.goOnButtonID)
      }
    }
    #if !os(iOS)
    // On iPhone the keyboard would scroll the form down past the message
    // as it opens, so there the user taps the field.
    .onAppear { isFocused = true }
    #endif
  }

  private var strengthText: Text {
    guard !entry.isEmpty else {
      return kind == .pin
        ? Text("At least \(policy.minimumPasscodeLength) digits.")
        : Text("At least \(policy.minimumPasswordLength ?? policy.minimumPasscodeLength) characters.")
    }
    do {
      let strength = try policy.check(entry)
      return Text(strength.level.userMessage)
    } catch {
      return Text(error.userMessage(for: PasscodeKind(of: entry)))
    }
  }

  @ViewBuilder
  private var errorSection: some View {
    if let errorMessage {
      Section {
        Label(errorMessage, systemImage: "exclamationmark.triangle")
          .foregroundStyle(.orange)
      }
    }
  }

  private var kindHelp: Text {
    Text(kind == .password
      ? "Recommended. A password of a few uncommon words is far harder to find than a PIN, even for someone who copies the data off this device."
      : "Quicker to type. Wrong guesses here earn a wait, but someone who copies the data off this device can try every PIN in a short time. A password is stronger.")
  }

  #if os(macOS)
  private var macBody: some View {
    Group {
      switch step {
      case .enter:
        macEnterStep
      case .confirm(let first):
        macConfirmStep(first)
      }
    }
    .disabled(isSaving)
    .defaultFocus($isFocused, true)
  }

  private var macEnterStep: some View {
    MacSheetLayout(title: title, message: message) {
      if allowsPasswords {
        MacSheetRow("Type:") {
          Picker("Passcode Type", selection: $kind) {
            Text("Password").tag(PasscodeKind.password)
            Text("PIN").tag(PasscodeKind.pin)
          }
          .pickerStyle(.segmented)
          .labelsHidden()
          .fixedSize()
          .onChange(of: kind) {
            entry = ""
            errorMessage = nil
            isFocused = true
          }
          MacSheetNote(kindHelp)
        }
      }

      MacSheetRow(kind == .pin ? "New PIN:" : "New password:") {
        // The label beside it names it, so it has no placeholder.
        PasscodeField("", kind: kind, text: $entry)
          .textFieldStyle(.roundedBorder)
          .accessibilityLabel(kind == .pin ? "New PIN" : "New Password")
          .focused($isFocused)
          .onChange(of: entry) { errorMessage = nil }
        if let errorMessage {
          MacSheetNote(error: errorMessage)
        } else {
          MacSheetNote(strengthText)
        }
      }
    } buttons: {
      Spacer()
      AssistantBackButton()
      macCancelButton
      // Return presses it, so the field has no onSubmit of its own.
      Button("Continue", action: next)
        .defaultActionButton()
        .disabled(entry.isEmpty)
    }
    .onAppear { isFocused = true }
  }

  @ViewBuilder
  private var macCancelButton: some View {
    if let onCancel {
      Button(cancelTitle, action: onCancel)
        .keyboardShortcut(.cancelAction)
    }
  }
  #endif

  // MARK: - Initializers

  /// - Parameters:
  ///   - policy: What the passcode has to meet. A policy that takes only
  ///     digits offers only a PIN.
  ///   - title: On macOS, the bold title at the top of the sheet, such as
  ///     "Set Passcode". iOS shows the navigation title instead.
  ///   - message: Shown above the choice, such as what the passcode locks.
  ///   - confirmTitle: The button that sets the passcode.
  ///   - cancelTitle: On macOS, the button that leaves without a passcode.
  ///   - onCancel: On macOS, leaves without a passcode, from the button
  ///     next to the one that goes on, or Escape. With none, there's no
  ///     such button. iOS leaves it to the navigation bar.
  ///   - onSet: Sets the passcode, such as with `VaultLock.setPasscode`. A
  ///     thrown error is shown and the user can retry.
  public init(
    policy: PassphrasePolicy,
    title: LocalizedStringKey? = nil,
    message: LocalizedStringKey? = nil,
    confirmTitle: LocalizedStringKey = "Set Passcode",
    cancelTitle: LocalizedStringKey = "Cancel",
    onCancel: (@MainActor () -> Void)? = nil,
    onSet: @escaping @MainActor (String) async throws -> Void
  ) {
    self.policy = policy
    self.title = title
    self.message = message
    self.confirmTitle = confirmTitle
    self.cancelTitle = cancelTitle
    self.onCancel = onCancel
    self.onSet = onSet
    _kind = State(initialValue: policy.minimumPasswordLength == nil ? .pin : .password)
  }

  #if DEBUG
  /// Starts part way through, for previews.
  init(
    policy: PassphrasePolicy,
    title: LocalizedStringKey? = nil,
    message: LocalizedStringKey? = nil,
    kind: PasscodeKind,
    entry: String,
    confirming: Bool = false,
    errorMessage: String? = nil
  ) {
    self.init(policy: policy, title: title, message: message, onCancel: {}) { _ in }
    _kind = State(initialValue: kind)
    _entry = State(initialValue: entry)
    _step = State(initialValue: confirming ? .confirm(entry) : .enter)
    _errorMessage = State(initialValue: errorMessage)
  }
  #endif

  // MARK: - Private methods

  private func confirmStep(_ first: String) -> some View {
    Group {
      Section {
        PasscodeField(kind == .pin ? "Confirm PIN" : "Confirm Password", kind: kind, text: $confirmation)
          .focused($isFocused)
          .submitLabel(.done)
          .onSubmit { save(first) }
      } header: {
        Text("Confirm")
      } footer: {
        Text(kind == .pin ? "Enter the PIN again." : "Enter the password again.")
      }

      errorSection

      Section {
        GoOnButton(confirmTitle, isWorking: isSaving) {
          save(first)
        }
        .disabled(confirmation.isEmpty)
        .id(Self.goOnButtonID)
      }

      Section {
        Button("Start Over") {
          entry = ""
          confirmation = ""
          errorMessage = nil
          step = .enter
        }
      }
    }
    .onAppear { isFocused = true }
  }

  #if os(iOS)
  private func scrollToGoOnButton(_ proxy: ScrollViewProxy) {
    withAnimation { proxy.scrollTo(Self.goOnButtonID, anchor: .bottom) }
  }
  #endif

  #if os(macOS)
  private func macConfirmStep(_ first: String) -> some View {
    MacSheetLayout(title: title, message: message) {
      MacSheetRow(kind == .pin ? "Confirm PIN:" : "Confirm password:") {
        PasscodeField("", kind: kind, text: $confirmation)
          .textFieldStyle(.roundedBorder)
          .accessibilityLabel(kind == .pin ? "Confirm PIN" : "Confirm Password")
          .focused($isFocused)
        if let errorMessage {
          MacSheetNote(error: errorMessage)
        } else {
          MacSheetNote(Text(kind == .pin ? "Enter the PIN again." : "Enter the password again."))
        }
      }
    } buttons: {
      Button("Start Over") {
        entry = ""
        confirmation = ""
        errorMessage = nil
        step = .enter
      }
      Spacer()
      if isSaving {
        ProgressView()
          .controlSize(.small)
      }
      macCancelButton
      Button(confirmTitle) { save(first) }
        .defaultActionButton()
        .disabled(confirmation.isEmpty)
    }
    .onAppear { isFocused = true }
  }
  #endif

  private func next() {
    do {
      try policy.check(entry)
    } catch {
      errorMessage = error.userMessage(for: PasscodeKind(of: entry))
      return
    }
    errorMessage = nil
    confirmation = ""
    step = .confirm(entry)
  }

  private func save(_ first: String) {
    guard !isSaving else { return }
    guard confirmation == first else {
      errorMessage = String(localized: "Those don’t match. Enter it again.")
      confirmation = ""
      return
    }
    errorMessage = nil
    isSaving = true
    Task {
      do {
        try await onSet(first)
      } catch let error as VaultLock.Error {
        errorMessage = error.userMessage
      } catch {
        errorMessage = error.localizedDescription
      }
      isSaving = false
    }
  }

}
