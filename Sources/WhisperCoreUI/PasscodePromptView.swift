import SwiftUI
import WhisperCore

/// Asks for the current passcode before something that needs it, such as
/// changing the key or stopping iCloud Keychain sync.
///
/// On iOS, put it in a `NavigationStack` or a sheet: it's a grouped form
/// with no title of its own. On macOS it's laid out as a native sheet, with
/// its title at the top and Cancel and the button that goes on along the
/// bottom, so show it without a navigation stack.
public struct PasscodePromptView: View {

  // MARK: - Public properties

  public var body: some View {
    #if os(macOS)
    macBody
    #else
    Form {
      Section {
        Text(message)
      }

      Section {
        PasscodeField(kind == .pin ? "PIN" : "Password", kind: kind, text: $entry)
          .focused($isFocused)
          .submitLabel(.go)
          .onSubmit(submit)
          .onChange(of: entry) { errorMessage = nil }
      } header: {
        Text(kind == .pin ? "Your PIN" : "Your Password")
      }

      if let errorMessage {
        Section {
          Label(errorMessage, systemImage: "exclamationmark.triangle")
            .foregroundStyle(.orange)
        }
      }

      Section {
        Button(action: submit) {
          HStack {
            Text(actionTitle)
            if isWorking {
              Spacer()
              ProgressView()
            }
          }
        }
        .bold()
        .disabled(entry.isEmpty || isWorking)
      }
    }
    .formStyle(.grouped)
    .onAppear { isFocused = true }
    #endif
  }

  // MARK: - Private properties

  private let kind: PasscodeKind
  private let title: LocalizedStringKey?
  private let message: LocalizedStringKey
  private let actionTitle: LocalizedStringKey
  private let onCancel: (@MainActor () -> Void)?
  private let onPasscode: @MainActor (String) async throws -> Void

  @State private var entry = ""
  @State private var errorMessage: String?
  @State private var isWorking = false

  @FocusState private var isFocused: Bool

  #if os(macOS)
  private var macBody: some View {
    MacSheetLayout(title: title, message: message) {
      MacSheetRow(kind == .pin ? "PIN:" : "Password:") {
        // The label beside it names it, so it has no placeholder.
        PasscodeField("", kind: kind, text: $entry)
          .textFieldStyle(.roundedBorder)
          .accessibilityLabel(kind == .pin ? "PIN" : "Password")
          .focused($isFocused)
          .onChange(of: entry) { errorMessage = nil }
        if let errorMessage {
          MacSheetNote(error: errorMessage)
        }
      }
    } buttons: {
      Spacer()
      if isWorking {
        ProgressView()
          .controlSize(.small)
      }
      if let onCancel {
        Button("Cancel", action: onCancel)
          .keyboardShortcut(.cancelAction)
      }
      // Return presses it, so the field has no onSubmit of its own.
      Button(actionTitle, action: submit)
        .keyboardShortcut(.defaultAction)
        .buttonStyle(.borderedProminent)
        .buttonPointer(hoverEffect: false)
        .disabled(entry.isEmpty || isWorking)
    }
    .defaultFocus($isFocused, true)
    .onAppear { isFocused = true }
  }
  #endif

  // MARK: - Initializers

  /// - Parameters:
  ///   - kind: Whether the passcode is a PIN or a password, from
  ///     `VaultLock.passcodeKind`.
  ///   - title: On macOS, the bold title at the top of the sheet, such as
  ///     "Stop Syncing". iOS shows the navigation title instead.
  ///   - message: What the passcode is needed for.
  ///   - actionTitle: The button that goes on.
  ///   - onCancel: On macOS, leaves without going on, from a Cancel button
  ///     next to the one that goes on, or Escape. With none, there's no
  ///     Cancel button. iOS leaves it to the navigation bar.
  ///   - onPasscode: Uses the passcode. A thrown error is shown and the
  ///     user can retry.
  public init(
    kind: PasscodeKind?,
    title: LocalizedStringKey? = nil,
    message: LocalizedStringKey,
    actionTitle: LocalizedStringKey = "Continue",
    onCancel: (@MainActor () -> Void)? = nil,
    onPasscode: @escaping @MainActor (String) async throws -> Void
  ) {
    self.kind = kind ?? .password
    self.title = title
    self.message = message
    self.actionTitle = actionTitle
    self.onCancel = onCancel
    self.onPasscode = onPasscode
  }

  // MARK: - Private methods

  private func submit() {
    guard !entry.isEmpty, !isWorking else { return }
    let passcode = entry
    isWorking = true
    Task {
      do {
        try await onPasscode(passcode)
      } catch let error as VaultLock.Error {
        errorMessage = error.userMessage
        entry = ""
      } catch {
        errorMessage = error.localizedDescription
      }
      isWorking = false
    }
  }

}
