import SwiftUI
import WhisperCore

/// The screen a `VaultLock` shows while it is locked: a number pad for a
/// PIN or a field for a password, Face ID, the wait after too many wrong
/// passcodes, and "Forgot Passcode?", which takes the 24 recovery words
/// and then asks for a new passcode.
///
/// Usually shown by `vaultLock(_:unlockScreen:)`, which covers the app's
/// content with it.
public struct UnlockView: View {

  // MARK: - Public properties

  public var body: some View {
    Group {
      if lock.needsNewPasscode {
        newPasscodeScreen
      } else {
        lockScreen
      }
    }
    .sheet(isPresented: $showingRecovery) {
      recoverySheet
    }
    .onChange(of: scenePhase, initial: true) { _, phase in
      if phase == .active, lock.takeBiometricPrompt() { unlockWithBiometrics() }
    }
  }

  // MARK: - Private properties

  private let lock: VaultLock
  private let title: LocalizedStringKey
  private let code: KeyCode
  private let biometricReason: String
  private let recoveryMessage: LocalizedStringKey
  private let scanHelp: LocalizedStringKey?
  private let newPasscodeMessage: LocalizedStringKey?
  private let checkRecoveredKey: @MainActor (RootKey) throws -> Void

  @Environment(\.scenePhase) private var scenePhase

  @State private var entry = ""
  @State private var errorMessage: String?
  @State private var isUnlocking = false
  @State private var showingRecovery = false
  @State private var failureCount = 0

  @FocusState private var isFieldFocused: Bool

  private var lockScreen: some View {
    Group {
      #if os(iOS)
      // In iPhone landscape the number pad alone is taller than the screen,
      // so the screen scrolls when it doesn't fit.
      ViewThatFits(in: .vertical) {
        lockScreenContent
        ScrollView {
          lockScreenContent
        }
        .scrollBounceBehavior(.basedOnSize)
      }
      #else
      lockScreenContent
      #endif
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background {
      Rectangle()
        .fill(.background)
        .ignoresSafeArea()
    }
    .disabled(isUnlocking)
    .sensoryFeedback(.error, trigger: failureCount)
  }

  private var lockScreenContent: some View {
    VStack(spacing: 24) {
      Spacer(minLength: 0)
      Image(systemName: "lock.fill")
        .interfaceFont(.largeTitle)
        .foregroundStyle(.secondary)
      Text(title)
        .interfaceFont(.title2, weight: .bold)
        .multilineTextAlignment(.center)

      if lock.hasPasscode {
        passcodeEntry
      }

      if lock.usesBiometrics || !lock.hasPasscode {
        biometricButton
      }

      if let errorMessage {
        Text(errorMessage)
          .interfaceFont(.callout)
          .foregroundStyle(.secondary)
          .multilineTextAlignment(.center)
          .frame(maxWidth: 360)
      }

      Spacer(minLength: 0)

      if lock.hasPasscode {
        Button("Forgot Passcode?") { showingRecovery = true }
          .buttonStyle(.borderless)
          .buttonPointer(hoverEffect: false)
      }
    }
    .padding()
    .frame(maxWidth: .infinity)
  }

  @ViewBuilder
  private var passcodeEntry: some View {
    if let until = lock.lockedOutUntil {
      TimelineView(.periodic(from: .now, by: 1)) { context in
        Text("Too many wrong passcodes. Try again in \(Self.countdown(until: until, now: context.date)).")
          .multilineTextAlignment(.center)
          .monospacedDigit()
          .foregroundStyle(.secondary)
      }
      .task(id: until) {
        try? await Task.sleep(for: .seconds(max(0, until.timeIntervalSinceNow)))
        lock.refreshLockout()
      }
    } else if lock.passcodeKind == .pin {
      #if os(iOS)
      PINPad(text: $entry, minimumLength: lock.policy.minimumPasscodeLength, onSubmit: unlock)
      #else
      passwordField(title: "PIN", kind: .pin)
      #endif
    } else {
      passwordField(title: "Password", kind: .password)
    }
  }

  @ViewBuilder
  private var biometricButton: some View {
    let biometry = lock.biometry
    if let name = biometry.name {
      Button {
        unlockWithBiometrics()
      } label: {
        Label(String(localized: "Unlock with \(name)"), systemImage: biometry.systemImage)
      }
      .buttonStyle(lock.hasPasscode ? AnyPrimitiveButtonStyle(.bordered) : AnyPrimitiveButtonStyle(.borderedProminent))
      .buttonPointer(hoverEffect: false)
    } else if !lock.hasPasscode {
      Button("Unlock", systemImage: "lock.open", action: unlockWithBiometrics)
        .buttonStyle(.borderedProminent)
        .buttonPointer(hoverEffect: false)
    }
  }

  private var newPasscodeScreen: some View {
    #if os(macOS)
    PasscodeSetupView(
      policy: lock.policy,
      title: "New Passcode",
      message: newPasscodeMessage,
      cancelTitle: "Not Now",
      onCancel: { lock.skipNewPasscode() }
    ) { passcode in
      try await lock.setPasscode(passcode)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background {
      Rectangle()
        .fill(.background)
        .ignoresSafeArea()
    }
    #else
    NavigationStack {
      PasscodeSetupView(policy: lock.policy, message: newPasscodeMessage) { passcode in
        try await lock.setPasscode(passcode)
      }
      .navigationTitle("New Passcode")
      #if os(iOS)
      .navigationBarTitleDisplayMode(.inline)
      #endif
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Not Now") { lock.skipNewPasscode() }
        }
      }
    }
    #endif
  }

  /// Internal, not private, so a preview can show it: a sheet doesn't show
  /// in a Mac preview.
  var recoverySheet: some View {
    NavigationStack {
      Form {
        Section {
          Text(recoveryMessage)
        }
        EnterKeyView(code: code, continueTitle: "Unlock", scanHelp: scanHelp) { key in
          try checkRecoveredKey(key)
          try lock.recover(with: key)
          showingRecovery = false
        }
      }
      .formStyle(.grouped)
      .navigationTitle("Forgot Passcode")
      #if os(iOS)
      .navigationBarTitleDisplayMode(.inline)
      #endif
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel", systemImage: "xmark") { showingRecovery = false }
        }
      }
    }
    #if os(macOS)
    // On iOS a sheet fills the screen, and a minimum wider than an iPhone
    // pushes its content off the sides.
    .frame(minWidth: 460, minHeight: 560)
    #endif
  }

  // MARK: - Initializers

  /// - Parameters:
  ///   - lock: The lock to unlock.
  ///   - title: Above the passcode, such as "Example Is Locked".
  ///   - code: The app's key code, for entering the recovery phrase.
  ///   - biometricReason: Why Face ID is asked for, such as "Unlock your
  ///     notes". Shown by Touch ID and the device passcode prompt.
  ///   - recoveryMessage: Above the recovery phrase, after "Forgot
  ///     Passcode?".
  ///   - scanHelp: Where another device shows the key's QR code, above
  ///     Scan QR Code and over the camera.
  ///   - newPasscodeMessage: Above the new passcode, after recovering.
  ///   - checkRecoveredKey: Throws if the entered key isn't the vault's,
  ///     with a message for the user.
  public init(
    lock: VaultLock,
    title: LocalizedStringKey,
    code: KeyCode,
    biometricReason: String,
    recoveryMessage: LocalizedStringKey = "Enter your 24-word recovery phrase. It unlocks your data, and then you choose a new passcode.",
    scanHelp: LocalizedStringKey? = nil,
    newPasscodeMessage: LocalizedStringKey? = "Choose a new passcode to replace the one you forgot.",
    checkRecoveredKey: @escaping @MainActor (RootKey) throws -> Void
  ) {
    self.lock = lock
    self.title = title
    self.code = code
    self.biometricReason = biometricReason
    self.recoveryMessage = recoveryMessage
    self.scanHelp = scanHelp
    self.newPasscodeMessage = newPasscodeMessage
    self.checkRecoveredKey = checkRecoveredKey
  }

  #if DEBUG
  /// Starts with a message showing, for previews.
  init(lock: VaultLock, title: LocalizedStringKey, errorMessage: String? = nil) {
    self.init(lock: lock, title: title, code: KeyCode(scheme: "example"), biometricReason: "Unlock") { _ in }
    _errorMessage = State(initialValue: errorMessage)
  }
  #endif

  // MARK: - Internal methods

  /// The wait left, such as "4:59" or "2:59:59".
  static func countdown(until date: Date, now: Date) -> String {
    let seconds = Int(max(0, date.timeIntervalSince(now)).rounded(.up))
    let pattern: Duration.TimeFormatStyle.Pattern = seconds >= 3600 ? .hourMinuteSecond : .minuteSecond
    return Duration.seconds(seconds).formatted(.time(pattern: pattern))
  }

  // MARK: - Private methods

  private func passwordField(title: LocalizedStringKey, kind: PasscodeKind) -> some View {
    HStack {
      PasscodeField(title, kind: kind, text: $entry)
        .textFieldStyle(.roundedBorder)
        .focused($isFieldFocused)
        .submitLabel(.go)
        .onSubmit(unlock)
        .frame(maxWidth: 280)
      Button("Unlock", action: unlock)
        .buttonStyle(.borderedProminent)
        .buttonPointer(hoverEffect: false)
        .disabled(entry.isEmpty)
    }
    .onAppear { isFieldFocused = !lock.usesBiometrics }
  }

  private func unlock() {
    guard !entry.isEmpty, !isUnlocking else { return }
    let passcode = entry
    isUnlocking = true
    Task {
      do {
        try await lock.unlock(passcode: passcode)
        errorMessage = nil
      } catch let error as VaultLock.Error {
        failureCount += 1
        switch error {
        case .lockedOut, .wrongPasscode(lockedUntil: .some):
          // The countdown says how long to wait.
          errorMessage = String(localized: "That passcode isn’t right.")
        default:
          errorMessage = error.userMessage
        }
      } catch {
        errorMessage = error.localizedDescription
      }
      entry = ""
      isUnlocking = false
      isFieldFocused = true
    }
  }

  private func unlockWithBiometrics() {
    Task {
      do {
        try await lock.unlockWithBiometrics(reason: biometricReason)
        errorMessage = nil
      } catch VaultLock.Error.canceled {
        isFieldFocused = true
      } catch let error as VaultLock.Error {
        errorMessage = error.userMessage
        isFieldFocused = true
      } catch {
        errorMessage = error.localizedDescription
      }
    }
  }

}

/// A button style chosen at run time.
private struct AnyPrimitiveButtonStyle: PrimitiveButtonStyle {

  // MARK: - Private properties

  private let makeBody: @MainActor (Configuration) -> AnyView

  // MARK: - Initializers

  init<Style: PrimitiveButtonStyle>(_ style: Style) {
    makeBody = { AnyView(style.makeBody(configuration: $0)) }
  }

  // MARK: - Public methods

  func makeBody(configuration: Configuration) -> some View {
    makeBody(configuration)
  }

}
