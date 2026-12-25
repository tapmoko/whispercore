# Using WhisperCore

This is the guide for a developer putting WhisperCore into an app: how to seal data, keep the key, lock with a passcode, and use the ready-made screens. For what WhisperCore is, start with the [README](README.md). For where each key lives and why, read [DESIGN.md](DESIGN.md).

## Sealing data

```swift
let vault = KeyVault(store: KeychainKeyStore(service: "com.example.app.encryption"))
let rootKey = vault.key ?? RootKey.generate()

let key = rootKey.sealingKey(for: "example.note")
let blob = try SealedBlob.seal(Data("hello".utf8), with: key, context: noteID.bytes)
let text = try SealedBlob.open(blob, with: [key], context: noteID.bytes)
```

The context says what the blob belongs to. It isn't stored, and a blob only opens with the same context it was sealed with, so one can't be swapped for another.

## A write-only inbox

A share extension, or anything else that runs without the root key, can still leave things for the app. The app works out a key pair from the root key and writes the public half somewhere the other process can read:

```swift
let inboxKey = try rootKey.inboxKey(for: "example.share-inbox")
try inboxKey.publicKey.data.write(to: publicKeyURL)
```

The other process seals to it, and the app opens what it finds once the root key is unlocked:

```swift
let publicKey = InboxPublicKey(data: try Data(contentsOf: publicKeyURL))!
let envelope = try InboxEnvelope.seal(payload, to: publicKey, context: itemID.bytes)

let payload = try InboxEnvelope.open(envelope, with: [inboxKey, previousInboxKey], context: itemID.bytes)
```

Anyone holding the public key can add to the inbox, but nobody can read it without the root key. The public key isn't secret. Envelopes don't say who sealed them, so treat what is inside like anything else that was typed or pasted in. Nothing new is stored: the private half exists exactly while the root key is unlocked, and a new root key gives a new inbox key, so pass the previous key's inbox key too when opening.

The scheme is a hybrid of X25519 and ML-KEM-768. Reading an envelope takes breaking both.

When the other process must read one thing, such as a list of titles to choose from, seal that under a purpose of its own and hand over only that purpose's key, through a Keychain access group both share:

```swift
let pickerKey = rootKey.sealingKey(for: "example.share-destinations")
try KeychainSecretStore(service: service, accessGroup: sharedGroup)
  .write(pickerKey.exportedData, to: "picker-key", synced: false)

// In the extension:
let key = SealingKey(exportedData: data)
```

That key opens what was sealed for its purpose and nothing else.

## Which key is current

```swift
// When this device creates a key, or changes it:
let record = KeyRecord(key: rootKey)                       // a first key
let changed = KeyRecord(key: newKey, replacing: oldKey)    // a changed key, with its proof
// At launch and after each sync, with every record that has arrived,
// less the ones that would take this device off its key without proof made with
// it, and, once this device has settled on its first key, any other first key.
// The vault gives the current key first, then the previous one, as `trusted` needs:
let records = KeyRecord.trusted(arrived, holding: vault.openingKeys, settled: settledFirstKey)
let current = KeyRecord.current(among: records)
if let current { try vault.reconcile(withCurrent: current.fingerprint) }
let state = KeyState(keyFingerprint: vault.key?.fingerprint, records: records, hasData: hasData)
// Before using a key the user entered, or that Face ID unlocked:
guard KeyRecord.isCurrent(enteredKey, among: arrived, holding: vault.openingKeys, settled: settledFirstKey) else { throw WrongKey() }
// Whether the key was also changed on another device at about the same time:
let rival = KeyRecord.rival(among: arrived, holding: vault.openingKeys, settled: settledFirstKey)
```

Two devices can each create a key before they have synced. The earliest first key wins, and a key gives way to the one that replaced it, so every device with the same records agrees. The device that lost sees `.keyChanged`. If iCloud Keychain holds the winning key, `reconcile` switches to it and keeps the losing key as the previous key, so the app can open what was sealed with it and seal it again. Otherwise the app asks for the winning key. A blob sealed with a key a device doesn't have fails to open with `SealedBlob.Error.unknownKey`, which is how the winning device knows to wait.

Before creating a key, an app should look for key records in iCloud, and say so if it can't reach it. That keeps this rare.

Nothing proves who wrote a first key, so someone who can write to the synced data could add one dated before the real one, and it would win. Once a device has used its key for long enough that no other device could still be setting up beside it (a day, say), the app keeps `KeyRecord.first(among:)`'s fingerprint on the device and passes it to `trusted` as `settled`. From then on only records that follow on from that first key count there. A record of it has to be among the records for this to apply, so deleting every record to start over still lets a new first key in.

A changed key's record carries a proof made with the key it replaced, so only a device that holds that key can check it. A device stays on the key it holds until a record proves, with that key, that another took over. Any other change of a key its own came down from is dropped, proven or not: an old key's proof stays valid for good, so whoever has a retired key could write one at any time. Check a key the user enters with `isCurrent`, not against `current(among:)`: the entered key can check the records about itself, so a forged change doesn't refuse the real one.

Two devices that each change the key before syncing therefore each stay on their own. `rival` gives the device whose change came second the other's record, while it still holds the previous key. Someone who has the previous key could forge that too, so tell the user and let them decide. If they enter the other device's key, rotate to it and add `KeyRecord(key: theirs, replacing: own)`, and every device follows.

## Locking with a passcode or password

```swift
let store = PassVaultStore(
  vaultID: library.id,
  secrets: KeychainSecretStore(service: "com.example.app.passvault")
)

// Setting one. Throws `.rejected` with the reason if the policy turns it down.
let record = try store.setPassphrase("839274", for: rootKey)

// Unlocking. Keep every record of the vault on the device, and pass them all.
switch try store.state(of: records) {
case .noPassphrase: break   // nothing to ask for
case .secretMissing: break  // ask for the 24 words
case .lockedOut(let until): break
case .ready:
  let rootKey = try store.unlock(records, passphrase: typed).rootKey
}
```

A record opens only on a device that holds the Keychain secret it was made with. The secret never leaves the device, and neither should the records: each device makes its own once the 24 words are entered there. `KeychainPasscodeRecordStore` keeps them in the Keychain beside the secret.

Where the device has a Secure Enclave, a record also takes two keys that live in it: a P-256 key, and an ML-KEM-1024 key, which a quantum computer isn't known to break. The Keychain only holds those keys in a form no other chip can use, so someone who copies the Keychain off the device can't try passcodes anywhere else. A record made before either key, or in the Simulator, is made again with the enclave keys the next time its passcode opens it: `PassVaultStore.unlock` hands back the new record as `upgraded`, and `VaultLock` swaps it in.

A vault can have several records under different passphrases, each opening a different root key. That is how a decoy library works.

### VaultLock

`VaultLock` puts this together for an app: one per vault, driven by its lock screen and its comings and goings.

```swift
let secrets = KeychainSecretStore(service: "com.example.app.passcode")
let lock = VaultLock(
  vault: vault,
  vaultID: library.id,
  secrets: secrets,
  records: KeychainPasscodeRecordStore(secrets: secrets, vaultID: library.id),
  biometrics: KeychainBiometricKeyStore(service: "com.example.app.passcode"),
  policy: .standard
)
lock.onKeyChange = { library.reopen() }

try await lock.setPasscode("839274")        // the key leaves the Keychain
lock.lock()                                 // and memory
try await lock.unlock(passcode: typed)
try await lock.unlockWithBiometrics(reason: "Unlock your notes")
try lock.recover(with: keyFromRecoveryWords)  // then set a new passcode
```

While a passcode is set, `KeyVault` keeps the key only in memory: there is no unwrapped copy on the device or in iCloud Keychain, and locking forgets it. Each device sets its own passcode. After a key change, `rewrap(to:passcode:)` puts the new key behind the passcode.

With no passcode, Face ID can still lock the app on its own. That only checks the owner is there: the key stays in the Keychain.

On the Mac the lock watches the system itself: it locks when the app is hidden, the screen locks, the Mac or its displays sleep, or another user switches in, whether or not the app has a window open. On iOS, `vaultLock(_:unlockScreen:)` locks it as the scene leaves. Tests pass their own `SystemLockEvents`.

`PassphrasePolicy.check` can also be called as the user types, to say why a passphrase isn't accepted yet. `PassphraseStrength` gives the estimate behind it: `hello` takes a few hundred guesses, `hgdwo` about twelve million, and four uncommon words far more than either. The estimate can show a passphrase is weak, and can't show one is strong.

## WhisperCoreUI

A second library in the package, with the SwiftUI screens for the key. They were lifted from a TapMoko app, and take anything app-specific as a parameter: the app's `KeyCode`, its own wording, and what to do with the key.

| View | What it does |
| --- | --- |
| `NewKeyView` | Creates a key and shows its 24 words, with Copy and Print, then asks for the first and last words back before handing the key on. |
| `EnterKeyView` | Form sections for entering a key: first a scanned QR code, with where to find it, then typed (or pasted) words with completions. |
| `RecoveryPhraseView` | The words in a numbered grid, with Copy and Print. Hidden while the app isn't in front. |
| `KeyQRCodeView` | The key as a QR code of the app's key code. |
| `QRScannerView` | Scans a QR code with the camera, with instructions over it. The app needs `NSCameraUsageDescription`. |
| `PhrasePrinter`, `SensitiveClipboard` | Print the phrase on one page, and copy it so it leaves the clipboard after 60 seconds. |
| `PasscodeSetupView` | Chooses a PIN or a password, recommends a password, rates it as it is typed, and asks for it twice. |
| `UnlockView` | A `VaultLock`'s lock screen: a number pad or password field, Face ID, the wait after wrong guesses, and "Forgot Passcode?" through the recovery words to a new passcode. |
| `PasscodePromptView`, `PasscodeField` | Asks for the current passcode before something that needs it, and the secure field for one. |
| `vaultLock(_:unlockScreen:)`, `LockedCover` | Covers an app's content while locked and whenever it isn't in front, and on iOS locks it as it leaves. |
| `KeyInput.Error.userMessage` | What's wrong with what the user entered, in words for them. Also `VaultLock.Error`, `PassphrasePolicy.Rejection` and `PassphraseStrength.Level`. |

```swift
NewKeyView(confirmTitle: "Start Using Example") { key in
  try vault.setKey(key)
}

Form {
  EnterKeyView(code: KeyCode(scheme: "example")) { key in
    try vault.setKey(key)
  }
}
```

```swift
ContentView()
  .vaultLock(lock) {
    UnlockView(lock: lock, title: "Example Is Locked", code: KeyCode(scheme: "example"),
               biometricReason: "Unlock your data") { key in
      guard isCurrent(key) else { throw WrongKey() }
    }
  }
```

The app needs `NSFaceIDUsageDescription` for Face ID.

## Every type

| Type | What it does |
| --- | --- |
| `RootKey` | The 256-bit key. Derives a separate key per purpose, and an 8-byte fingerprint that identifies it. |
| `RecoveryPhrase` | The root key as 24 BIP-39 English words, and back. |
| `PhraseConfirmation` | Asks for the first and last words back, to check the user wrote them down. |
| `KeyCode`, `KeyInput` | The key as a QR code string, and reading whatever the user typed or pasted. |
| `KeyVault` | Holds the key in the Keychain, on this device or synced through iCloud Keychain, with rotation. |
| `KeyStore`, `KeychainKeyStore`, `InMemoryKeyStore` | Where `KeyVault` keeps the key. |
| `KeyRecord` | A note that a key came into use, synced with the data. Works out which key is current, the same on every device. |
| `KeyState` | Whether this device needs setup, recovery, or a changed key. |
| `SealedBlob` | The versioned format everything is sealed in. |
| `SealingKey` | The key for one purpose. It can be exported and rebuilt, to hand that one key to an app extension without the root key. |
| `InboxEnvelope`, `InboxKey`, `InboxPublicKey` | A write-only inbox: anything with the public key can seal an item, and only the root key opens it. |
| `PassVault` | Keeps the root key behind a passcode or password instead, with a lockout for wrong guesses. |
| `EnclaveKey`, `EnclaveKEMKey`, `SecureEnclaveKeys`, `SoftwareEnclaveKeys` | Two keys in the Secure Enclave that a passcode is mixed with, so it can only be tried on the device: a P-256 key, and an ML-KEM-1024 key so that holds against a quantum computer too. |
| `PassVaultStore` | One vault's passphrase from setting it to unlocking with it: the Keychain secret, which never leaves the device, and the count of wrong guesses. |
| `PassphrasePolicy` | What an app accepts as a new passcode or password: `.standard` (six digits or a password) and `.disguise` (four digits). |
| `PassphraseStrength` | A rough count of the guesses it takes to find a passphrase, and what makes it easy to guess. |
| `SecretStore`, `KeychainSecretStore`, `InMemorySecretStore` | Where an app keeps the secret a `PassVault` slot is mixed with. |
| `DeviceOwnerAuthentication` | Face ID, Touch ID or the device passcode before showing a key. |
| `VaultLock` | One vault's lock: an optional passcode, with Face ID as a shortcut, or Face ID on its own. Locks and unlocks, and keeps the key only in memory while a passcode is set. |
| `PasscodeRecord`, `PasscodeRecordStore`, `KeychainPasscodeRecordStore`, `InMemoryPasscodeRecordStore` | Where an app keeps a vault's `PassVaultStore` records on the device, and whether each is a PIN or a password. |
| `BiometricKeyStore`, `KeychainBiometricKeyStore`, `InMemoryBiometricKeyStore` | A device-only copy of the key that only Face ID, Touch ID or Optic ID reads, and that stops opening when the enrolled biometrics change. |
| `Biometry` | Which biometrics the device offers. |
