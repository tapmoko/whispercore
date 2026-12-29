# WhisperCore

WhisperCore is the encryption behind the TapMoko apps. It is a Swift package that lets an app keep a user's data private: the data is locked on the device before it is saved or synced, and only the user's own key opens it. Whoever stores or carries the data, such as iCloud, sees only sealed bytes.

It is used in [Letterspace](https://letterspace.app), an end-to-end encrypted notes app for iPhone, iPad and Mac, to seal notes, pictures and files before they are saved or synced.

## What it does

- **One key per user.** Each user gets one random key. Everything the app protects is locked with keys worked out from it, a separate one for each kind of data.
- **24 words to write down.** The key can be shown as 24 ordinary words, or as a QR code. Typing the words into a new device brings the data back. They are the only way back: nobody can reset them, and that includes the developer.
- **Safe storage for the key.** The key is kept in the device's Keychain. An app can also let it sync to the user's other devices through iCloud Keychain.
- **An optional passcode, with Face ID.** With a passcode set, the key leaves the Keychain and the app opens only for the right passcode, or for Face ID if the user turns that on. Wrong guesses earn growing waits. Where the device has a Secure Enclave, guesses can only be made on that device.
- **Changing the key.** A user can replace the key, such as after losing a device. The user's other devices work out which key is current. A device leaves the key it holds only for one that was provably put in its place by someone holding that key.
- **A drop box for extensions.** A share extension can put things in for the app without being able to read anything, including what it put in.
- **Ready-made screens.** SwiftUI screens for showing and entering the 24 words, scanning the QR code, setting a passcode and unlocking.

## A short example

```swift
import WhisperCore

// The user's key, kept in the Keychain.
let vault = KeyVault(store: KeychainKeyStore(service: "com.example.app.encryption"))
let rootKey = vault.key ?? RootKey.generate()

// Lock a note, and open it again.
let key = rootKey.sealingKey(for: "example.note")
let sealed = try SealedBlob.seal(Data("hello".utf8), with: key, context: noteID.bytes)
let opened = try SealedBlob.open(sealed, with: [key], context: noteID.bytes)

// The same key as 24 words, for the user to write down.
let words = RecoveryPhrase.words(for: rootKey)
```

`sealed` is what the app saves and syncs. The context ties it to one note, so it can't be swapped for another note's data.

## Using it

Add the package to an app and import `WhisperCore`, and `WhisperCoreUI` for the screens. It needs iOS 27 or macOS 27.

[GUIDE.md](GUIDE.md) walks through each part with code: sealing, the drop box, working out the current key, passcodes and Face ID, and the screens. It ends with a list of every type.

## How it is built

WhisperCore invents no cryptography. Every building block comes from Apple's CryptoKit and CommonCrypto, and there is no third-party code. For those who want the names: AES-256-GCM seals the data, HKDF-SHA512 works out the keys, PBKDF2-HMAC-SHA512 stretches passcodes, and the two public-key parts (the drop box and the Secure Enclave step of a passcode) each pair an established scheme with ML-KEM, which is built to hold against quantum computers.

The one thing from elsewhere is a list of common passwords and words, used to warn about weak passcodes. It comes from Dropbox's zxcvbn project.

## Read more

| File | What it answers |
| --- | --- |
| [GUIDE.md](GUIDE.md) | How do I use it in an app? |
| [DESIGN.md](DESIGN.md) | Where does each key live, who can read it, and what does a thief get? |
| [SECURITY.md](SECURITY.md) | What does it protect against, what doesn't it, and how do I report a problem? |
| [FORMATS.md](FORMATS.md) | What exactly is written, byte for byte? |

## Status

- **No independent audit.** Nobody with a cryptography background has reviewed the design or the code. [DESIGN.md](DESIGN.md) lists what has and hasn't been checked.
- **Written with Claude,** Anthropic's AI model. Each commit names the model as a co-author.
- **The stored formats are frozen.** Apps have shipped with them, so a change adds a new version and the old ones still open. The tests pin each format, most of them against values computed separately in Python.

## Tests

```
swift test
```

The Keychain suites are skipped under a plain `swift test`, which has no Keychain entitlement. They run from an app's test target. The tests use `SoftwareEnclaveKeys` in place of the Secure Enclave.

## License

MIT, in `LICENSE`. The common passwords and words in `CommonPassphrases.swift` are from Dropbox's zxcvbn, also under the MIT license, with its notice kept in that file.
