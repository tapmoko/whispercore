#if DEBUG
import SwiftUI
import WhisperCore

/// Locks set up over in-memory stores for previews. Nothing here touches
/// the Keychain or asks for Face ID.
@MainActor
enum PreviewLock {

  enum Setup {
    case pin
    case pinWithFaceID
    case password
    case lockedOut
    case recovered
    case faceIDOnly
  }

  // MARK: - Internal methods

  /// Builds the lock's Keychain items and records first, so the lock
  /// starts in the state asked for: previews don't wait for tasks.
  static func make(_ setup: Setup) -> VaultLock {
    let vaultID = UUID()
    let key = RootKey.generate()
    let keys = InMemoryKeyStore()
    let secrets = InMemorySecretStore()
    let records = InMemoryPasscodeRecordStore()
    let biometrics = InMemoryBiometricKeyStore()
    try? keys.setKey(key.rawData, in: .local)
    let passVault = PassVaultStore(vaultID: vaultID, secrets: secrets, policy: .standard, iterations: 1_000, enclaveKeys: nil)

    let passcode: String? = switch setup {
    case .pin, .pinWithFaceID, .lockedOut, .recovered: "480215"
    case .password: "copper lantern meadow"
    case .faceIDOnly: nil
    }
    if let passcode, let record = try? passVault.setPassphrase(passcode, for: key) {
      try? records.replacePasscodeRecords([], with: PasscodeRecord(record: record, kind: PasscodeKind(of: passcode)))
    }
    if setup == .lockedOut {
      let all = (try? records.passcodeRecords().map(\.record)) ?? []
      for _ in 0...PassVault.Lockout.freeAttempts { _ = try? passVault.unlock(all, passphrase: "000000") }
    }
    // The accounts VaultLock keeps Face ID under.
    if setup == .pinWithFaceID {
      try? biometrics.save(key.rawData, to: "vaultlock.\(vaultID.uuidString).biometric-key")
    }
    if setup == .faceIDOnly {
      try? secrets.write(Data([1]), to: "vaultlock.\(vaultID.uuidString).biometric-lock", synced: false)
    }

    let usesFaceID = setup == .pinWithFaceID || setup == .faceIDOnly
    let lock = VaultLock(
      vault: KeyVault(store: keys),
      vaultID: vaultID,
      secrets: secrets,
      records: records,
      biometrics: biometrics,
      iterations: 1_000,
      authenticate: { _ in true },
      availableBiometry: { usesFaceID ? .faceID : .none },
      hardwareBiometry: { .none },
      enclaveKeys: nil
    )
    if setup == .recovered {
      try? lock.recover(with: key)
    }
    // So the unlock screen doesn't unlock itself with Face ID.
    _ = lock.takeBiometricPrompt()
    return lock
  }

}

// MARK: - Unlock

#Preview("Unlock, PIN and Face ID") {
  UnlockView(lock: PreviewLock.make(.pinWithFaceID), title: "Example Is Locked")
}

#Preview("Unlock, password") {
  UnlockView(lock: PreviewLock.make(.password), title: "Example Is Locked", errorMessage: "That passcode isn’t right.")
}

#Preview("Unlock, locked out") {
  UnlockView(lock: PreviewLock.make(.lockedOut), title: "Example Is Locked", errorMessage: "That passcode isn’t right.")
}

#Preview("Unlock, Face ID only") {
  UnlockView(lock: PreviewLock.make(.faceIDOnly), title: "Example Is Locked")
}

#Preview("Unlock, Forgot Passcode") {
  UnlockView(lock: PreviewLock.make(.pin), title: "Example Is Locked").recoverySheet
}

#Preview("Unlock, new passcode after recovery") {
  UnlockView(lock: PreviewLock.make(.recovered), title: "Example Is Locked")
}

// MARK: - Setup

#Preview("Setup, weak password") {
  NavigationStack {
    PasscodeSetupView(policy: .standard, title: "Set Passcode", message: "Example asks for it when you open it.", kind: .password, entry: "password1")
      .navigationTitle("Set Passcode")
  }
}

#Preview("Setup, rejected PIN") {
  NavigationStack {
    PasscodeSetupView(
      policy: .standard,
      title: "Set Passcode",
      kind: .pin,
      entry: "123456",
      errorMessage: PassphrasePolicy.standard.rejectionMessage(for: "123456")
    )
    .navigationTitle("Set Passcode")
  }
}

#Preview("Setup, good password") {
  NavigationStack {
    PasscodeSetupView(policy: .standard, title: "Set Passcode", kind: .password, entry: "copper lantern meadow")
      .navigationTitle("Set Passcode")
  }
}

#Preview("Setup, confirm") {
  NavigationStack {
    PasscodeSetupView(policy: .standard, title: "Set Passcode", kind: .pin, entry: "480215", confirming: true)
      .navigationTitle("Set Passcode")
  }
}

#Preview("Setup, PIN only") {
  NavigationStack {
    PasscodeSetupView(policy: .disguise, title: "Set Passcode", kind: .pin, entry: "")
      .navigationTitle("Set Passcode")
  }
}

// MARK: - Prompt and cover

#Preview("Prompt") {
  NavigationStack {
    PasscodePromptView(kind: .pin, title: "Change Key", message: "Enter your passcode to change your key.", onCancel: {}) { _ in }
      .navigationTitle("Change Key")
  }
}

#Preview("Locked cover") {
  LockedCover()
}

#Preview("vaultLock over content") {
  let lock = PreviewLock.make(.pinWithFaceID)
  NavigationStack {
    List(1..<20) { Text("Note \($0)") }
      .navigationTitle("Notes")
  }
  .vaultLock(lock) { UnlockView(lock: lock, title: "Example Is Locked") }
}

private extension PassphrasePolicy {

  // MARK: - Internal methods

  func rejectionMessage(for passcode: String) -> String? {
    do {
      try check(passcode)
      return nil
    } catch {
      return error.userMessage(for: PasscodeKind(of: passcode))
    }
  }

}
#endif
