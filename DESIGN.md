# How WhisperCore works

This document describes WhisperCore's design: which keys exist, where each one is stored, what can read it, and what an attacker gets from a stolen device. The exact byte formats are in [FORMATS.md](FORMATS.md), and the threat model is in [SECURITY.md](SECURITY.md).

WhisperCore has not had an independent audit. [What has and hasn't been checked](#what-has-and-hasnt-been-checked) lists what the claims here rest on.

## Overview

Each user has one random 256-bit **root key**, which is also what the 24 recovery words encode. Nothing is encrypted with the root key directly. Each kind of data gets its own key, derived from the root key with HKDF, and is sealed with AES-256-GCM under that key. The security of the design therefore rests on where the root key is stored and what it takes to read it.

## The keys

```
root key (32 random bytes)  ==  24 recovery words  ==  QR key code
 │
 ├─ HKDF("fingerprint")        → 8-byte fingerprint, public, names the key
 ├─ HKDF(purpose, context)     → sealing key, one per purpose (and per item, if the app gives a context)
 │                               AES-256-GCM over the app's data
 ├─ HKDF(inbox purpose)        → seed of the inbox key pair (X-Wing)
 │                               public half is written to a file, private half is never stored
 ├─ HKDF("keyrecord.replaces") → HMAC key that proves a key change
 └─ HKDF("keyvault.previous-key") → seals the previous root key while a passcode is set
```

Everything under the root key is recomputed when needed and never stored. There is one exception: an app can export a single sealing key and hand it to an app extension through a shared Keychain group. Whoever has that key can open what was sealed for that one purpose, and can't work back to the root key or to any other purpose's key. It is stored outside the passcode's protection, so an app should only export a key for data it accepts being readable while the app is locked.

HKDF is one-way, so a leaked derived key exposes only its own purpose.

## Where the root key lives

There are two modes, and they are very different. Which one a device is in depends on whether the user set a passcode in the app.

### Without a passcode

The root key is stored as it is, in the Keychain.

| Item | Where | Leaves the device? | Readable when |
| --- | --- | --- | --- |
| Root key, device copy | Keychain, `root-key` | No, unless the user turns on the backup option, which lets it into backups of the device | The device is unlocked |
| Root key, synced copy | iCloud Keychain, `root-key` | Yes, to the user's other devices. Only present if the app turns sync on | The device is unlocked |
| Previous root key | Keychain, `root-key-previous` | No | The device is unlocked |

Here the app's encryption protects the data in iCloud and in the app's files, and the device's own passcode protects the key. Anyone who can use the unlocked device as its owner can open the app.

Face ID can be turned on as a lock by itself in this mode. That is only a gate in the app's interface. The key is still in the Keychain, and the check accepts the device passcode as well as a face or finger.

The previous root key is what was current before the last key change. It is kept for 14 days by default, so data still sealed with it can be opened and sealed again, and then deleted.

### With a passcode

Setting a passcode deletes the root key from the Keychain and from iCloud Keychain. If it can't be deleted, no passcode is set. From then on the key exists unwrapped only in the app's memory, and only while the app is unlocked. Locking drops it, and an unlock that was still under way when the app was told to lock is discarded.

What is stored instead:

| Item | Where | What it is |
| --- | --- | --- |
| Passcode record | Keychain, `passvault.<vault>.records` | The root key, wrapped. Opens only with the right passcode plus the two items below |
| Keychain secret | Keychain, `passvault.<vault>.secret.local` | 32 random bytes mixed into the unlock key |
| Enclave keys | Secure Enclave. The Keychain holds handles only that chip can use, `passvault.<vault>.enclave-key.local` and `passvault.<vault>.enclave-kem-key.local` | A P-256 key and an ML-KEM-1024 key that never leave the chip |
| Wrong guess count | Keychain, `passvault.<vault>.lockout` | How many wrong passcodes, and when |
| Face ID copy (optional) | Keychain, `vaultlock.<vault>.biometric-key` | The root key as it is, released only after a biometric match |
| Previous root key | Keychain, `root-key-previous` | Sealed under the current root key, so it needs the passcode too |

All of these are marked device-only. None of them sync, and none can be restored onto another device from a backup. A passcode belongs to one device, and each device sets its own.

There are two exceptions to the key being unwrapped only in memory. One is the Face ID copy, described below. The other is iCloud Keychain: if the user turns on syncing the key on another device, a plain copy arrives here too. The app deletes it whenever it opens or comes back to the front, so it is there from when it arrives until the app next runs. Deleting it removes it from the user's other devices as well, which keep their own device copies.

The key that unwraps the root key is built from four things:

```
stretched  = PBKDF2-HMAC-SHA512(passcode, salt, 1,000,000 rounds)
shared     = ECDH(P-256 enclave key, the record's one-time public key)
kem secret = ML-KEM-1024-decapsulate(ML-KEM enclave key, the record's encapsulated secret)
unlock key = HKDF-SHA512(stretched ‖ Keychain secret ‖ shared ‖ kem secret)
root key   = AES-256-GCM-open(record, unlock key)
```

Each part does a different job. The stretching makes every guess cost time. The Keychain secret means the record is useless without the Keychain. The two enclave keys mean a guess can only be made on this physical device, because the chip has to take part in every one. There are two because they fail differently: P-256 is long proven but a large quantum computer would break it, and ML-KEM is built to resist one but is newer. An attacker has to get past both. The only test of a passcode is whether the record opens. Nothing else about the passcode is stored.

The Face ID copy deserves attention. When the user turns on Face ID next to a passcode, a second copy of the root key is stored that doesn't depend on the passcode at all. It depends on the system releasing that Keychain item only after a match against the biometrics that were enrolled when it was saved. Adding a face or finger makes it unreadable, and the device passcode can't stand in for the match. Turning Face ID unlock on asks for the app's passcode first. After a face or finger was added, the app doesn't make the copy again by itself, not even after a passcode unlock or a key change: the user turns Face ID on again.

A device without a Secure Enclave, and the Simulator, make records without the enclave steps. A record made before the ML-KEM key was added has only the P-256 step until its passcode next opens it. Both are weaker, as SECURITY.md explains.

## What is outside the device

- **The 24 words and the QR code.** They are the root key. They open everything, with no passcode, Keychain secret or device. Whoever holds them holds the data. If a user loses the words, forgets the passcode, and has no other set-up device, the data can't be recovered by anyone.
- **Sealed data**, wherever the app syncs it. Each blob shows its version, the fingerprint of the root key that sealed it, and roughly how long it is.
- **Key records**, synced in the clear with the data. A record holds a key's fingerprint, a date, and for a changed key, the fingerprint it replaced and an HMAC made with the old key. They let every device agree on which key is current. They contain no key material.
- **The inbox public key**, in a file. It can only seal.

## If a device is stolen

What the thief gets depends on the state of the device and on the mode.

| Situation | No app passcode | App passcode set |
| --- | --- | --- |
| Device locked, device passcode unknown | Nothing readable. Every item above is in a Keychain class that is only available while the device is unlocked. This rests entirely on the device's own protection | The same |
| Thief can unlock the device | Everything. The root key is in the Keychain, and the app opens | The app is still locked. The thief has to guess the app passcode: four free tries, then waits that grow to three hours per try |
| Thief can unlock the device and run their own code on it | Everything | The waits can be skipped, because the app enforces them, not hardware. Each guess still costs about a third of a second and has to run on this device. A 6-digit PIN falls in about four days at most. A good password doesn't |
| Thief copies the Keychain to another machine | Everything | Nothing usable. The enclave keys can't be copied, so no guess can be made elsewhere. There are two exceptions. A 6-digit PIN on a record made without a Secure Enclave falls in minutes. And a copy of the key that iCloud Keychain brought, if the app hasn't run since to delete it, is the key itself |
| App was unlocked when the device was taken | Everything | Everything, until the app next locks. The root key is in memory |
| Thief can also get past Face ID or Touch ID as an enrolled user, with Face ID unlock on | Everything | Everything. The Face ID copy is the root key |

Three things follow from this table.

1. Without an app passcode, the app is exactly as safe as the unlocked device.
2. With one, the strength of the passcode matters most against someone who can run code on the device. A 6-digit PIN holds off a casual thief, and not a capable one with days to spend.
3. When the app locks matters. On iOS the `vaultLock` view modifier locks as the app leaves the screen. On the Mac `VaultLock` locks when the app is hidden, the screen locks, the Mac or its displays sleep, or another user switches in. An app can add a delay before locking, and each second of delay is a second the key stays in memory.

After a loss, changing the root key from another device stops the old key from opening anything sealed afterwards, once the app has sealed the existing data again. It can't take back copies of old sealed data that someone already made.

## More than one device

A new device gets the root key in one of two ways: the user types the 24 words or scans the QR code, or, with no passcode and sync turned on, the key arrives through iCloud Keychain. That second path relies on Apple's iCloud Keychain to keep the key from Apple and from anyone else.

Two devices can each create a first key before they have synced. Key records settle this: the earliest first key wins. After that, a key gives way only to the one that replaced it.

Records sync in the clear, so a device works from the ones it can trust. It believes two things. The key it holds is current until a record proves, with a valid HMAC made with that key, that another replaced it. And that key came down from the library's first key by the records between them. Any other record about the keys on that line is dropped: an unproven change, a second record of the same key, and also a *proven* change of a key the device has already moved on from. An old key's proof never expires, so whoever has a retired key could make one at any time.

When the user enters a key, or Face ID unlocks one, that key is what checks the records. So the right recovery words are accepted even on a new device that has been shown a forged change.

The price is that a key changed on two devices at once doesn't settle itself, the way two first keys do. Each device stays on its own new key. The one whose change came second sees the other's proven, earlier record, and the app tells the user. If they enter the other device's key, the app moves over to it and adds a record that says its own key gave way to that one, and every other device follows.

A device never seals data with a key it doesn't hold, so a bad record can stop a device from working until it is sorted out, and can't make it leak anything.

This is the part of WhisperCore with the most logic of its own, as opposed to calls into Apple's libraries. It is also the part where an attacker who can write to the synced data has the most room. SECURITY.md describes the known cases: a forged first key before a device settles, and someone who holds a retired key.

## Where to look first

For a reviewer with limited time, in rough order of how much custom logic each holds:

1. `KeyRecord.swift`: which key is current, and what a device believes from records it can't authenticate.
2. `PassVault.swift` and `PassVaultStore.swift`: how the unlock key is built, the record formats, the counting of wrong guesses, and the upgrade of old records.
3. `VaultLock.swift` and `KeyVault.swift`: the state machine that moves the key between the Keychain and memory. The questions here are whether any path leaves an unwrapped key in the Keychain while a passcode is set, whether every way of leaving the app locks, and whether anything that was waiting when it locked can undo that.
4. `KeychainKeyStore.swift`, `SecretStore.swift`, `BiometricKeyStore.swift`, `EnclaveKey.swift`: the Keychain classes and access controls. The table above depends on these being right.
5. `SealedBlob.swift`, `RootKey.swift`, `InboxEnvelope.swift`: thin layers over CryptoKit. The context binding and the nonce handling are what to check.

## What has and hasn't been checked

Checked:

- Every stored format is pinned by tests, most of them against values computed separately in Python, so the code does what FORMATS.md says byte for byte.
- The lock and key logic has unit tests, run against in-memory stand-ins for the Keychain.
- Claude, the AI model that wrote the code, also reviewed it for security. That is not independent, and the review can share the code's blind spots.

Not checked, or resting on something else:

- **No independent review of any kind.** Nobody with a cryptography background has read the design or the code.
- **Apple's guarantees.** The device-only Keychain classes, the biometric access control, iCloud Keychain and the Secure Enclave are trusted to behave as Apple documents them.
- **The Secure Enclave path has no unit tests here.** The library's tests use ordinary software keys in its place. The real path runs in the apps, and was run by hand on one Mac. The ML-KEM enclave key has not been tried on an iPhone or iPad. A device that can't make it keeps making records with the P-256 step alone.
- **The Keychain tests don't run under `swift test`.** They need an app's test target.
- **Timings are estimates.** "A third of a second" and "four days" are estimates for recent hardware, not benchmarks across devices.
- **Memory isn't wiped reliably.** Locking drops the app's references to the key. Swift gives no promise that every copy of the key or of a typed passcode is erased from memory, and derived keys an app holds are its own to drop.
- **The wait after wrong guesses is software.** It is stored in the Keychain and enforced by the app.
- **Quantum computers.** Sealed data, derived keys and key change proofs are symmetric, which a quantum computer weakens but doesn't break. The inbox and the passcode's enclave step each pair a classical scheme with ML-KEM. The exception is a passcode record that has only the P-256 enclave step, as above.
- **A compromised device.** Malware running as the user while the app is unlocked can read the key. No design of this kind prevents that.
- **The passcode strength estimate is a heuristic.** It can show that a passcode is weak. It can't show that one is strong.
