# Security

WhisperCore is the encryption behind the TapMoko apps, starting with Flynote. It has not had an outside audit. Reviews are welcome, and so are reports of anything that looks wrong.

## Reporting a vulnerability

Please report it privately through GitHub: open the repository's **Security** tab and choose **Report a vulnerability**. Don't open a public issue for it. You'll get a reply within a week, and credit in the fix if you want it.

## What it is

One 256-bit root key per user, made from the system's secure random numbers and written down as 24 BIP-39 words. Everything an app stores or syncs is sealed with AES-256-GCM under keys derived from it with HKDF-SHA512, one per purpose. The primitives are Apple's CryptoKit and CommonCrypto. There is no third-party code. The exact formats are in [FORMATS.md](FORMATS.md), and tests pin each one, most against values computed independently in Python.

## What it protects against

- **Someone who reads the synced data**, such as the iCloud servers, or anyone who gets into the user's iCloud account without their devices. They see sealed blobs, each tagged with an 8-byte fingerprint of the root key, and the key records, which are public by design. Each blob is bound to what it belongs to (its context), so one can't be passed off as another without failing to open. An older blob of the same thing still opens: see below.
- **Someone who copies the app's files off a device.** Without the Keychain they hold only sealed blobs.
- **Someone who copies the Keychain off a device where a passcode is set**, on a device with a Secure Enclave. The root key then sits only in records wrapped under the passcode, the Keychain secret and a Secure Enclave key, and, if Face ID unlock is on, in a copy the system releases only after a biometric match. The Secure Enclave key can't leave the chip, so every passcode guess has to run on that device, and each one costs a million rounds of PBKDF2-HMAC-SHA512, about a third of a second. Trying every 6-digit PIN takes about four days of the attacker running code on the user's own unlocked device. A password takes far longer.
- **Guesses on the unlock screen.** After four wrong passcodes, the wait grows from a minute to three hours per guess. The wait is timed with a clock that changing the date doesn't move.

## What it doesn't protect against

- **A device that is compromised while unlocked.** Malware running with the user's privileges can read the key from memory once the app has unlocked, or record the passcode.
- **The wait between wrong guesses only binds the app.** It is kept in the Keychain and enforced in code, not by hardware. Someone running their own code on the device can skip it, though not the cost of each guess.
- **A passcode record made without the Secure Enclave.** That covers the Simulator and records made before version 2 that haven't been opened since. Their Keychain secret sits beside them, so someone who copies the Keychain can try passcodes on their own hardware: every 6-digit PIN in minutes on a GPU. A record moves to the newest version the next time its passcode opens it on a real device.
- **A version 2 passcode record, against a quantum computer.** Its Secure Enclave step rests on P-256 alone. Someone with a large quantum computer and a copy of the Keychain could work that step out and try passcodes on their own hardware, as with a record made without the Secure Enclave. Version 3 records add an ML-KEM-1024 key in the Secure Enclave, and a version 2 record becomes version 3 the next time its passcode opens it, where the device can make that key.
- **No passcode, or Face ID on its own.** Without a passcode, the root key sits in the Keychain as it is, readable whenever the device is unlocked. A Face ID lock with no passcode only checks that the owner is there before the app shows anything.
- **Anyone with the 24 words or the key's QR code.** They are the root key.
- **The optional device backup of the key.** Turning it on puts the root key in the device's backups, such as iCloud Backup, so whoever can restore those backups has it.
- **Metadata.** How many blobs there are, roughly how big (text is padded to 256-byte blocks, media isn't), when they changed, and which key sealed them, are all visible to the server.
- **A forged first key, before a device settles.** Records sync in the clear. One that claims to replace a key this device holds is dropped unless it carries a proof made with that key. Nothing can prove who made a first key, though, so a forged first key dated before the real one wins `KeyRecord.current` on a device that hasn't settled yet, and stops it from opening new data until it is resolved. A device settles on its first key once it has used it for a while (Flynote waits a day), and from then on drops any other first key. That leaves a library's first day, and a device that has no key yet, such as one being set up from the recovery words, which would be told the real words are the wrong ones if a forged first key is dated before the library's own. This is denial of service, not a way to read anything: a device never seals with a key it doesn't hold.
- **An old version put back.** A blob is bound to what it belongs to, not to when it was written. Someone who controls the synced data, such as the iCloud servers, can put back an older sealed copy of a note's title, body or settings, or mix old and new ones, and the app opens it as current. They can also withhold or delete data. They can't read any of it, or make a blob of their own. The app sees nothing wrong, so an undone edit, or a lock on a note that came off again, looks like something the user did.
- **A forged key change can still be shown, but not believed.** A record that replaces a key carries a proof made with that key. A device that holds a key stays on it until a record proves, with that key, that another replaced it, whatever other records say. A device that has no key yet, or is more than one change behind, can't check every record, so it may name the wrong key as current until the user enters the real one. The key they enter checks the records of itself, so the real one is accepted. No forged change of a key refuses it.
- **A retired key, such as an old recovery phrase that leaked.** Its holder can prove a change of it at any time. A device that already moved on stays on its own key. If it still has the retired key (Flynote keeps it for up to 14 days) and the change is dated before its own, it can't tell that from the user changing the key on two devices at once, and tells the user, who only has to ignore it. A device that never moved on from the retired key has no way to know it is retired: it takes such a change for a genuine one, and stops saving until the user enters the current key. The holder of the *current* key can do anything its owner can.
- **A key changed on two devices at once.** Each device keeps its own new key, and can't open what the other seals until one of them moves over to the other's key. The one whose change came second is told, for as long as it keeps the previous key. After that nothing points it out.
- **iCloud Keychain, for a device with a passcode.** Setting a passcode turns off syncing the key and deletes the synced copy for every device. If another device turns syncing on again, iCloud Keychain brings the key to this one too, where it isn't behind the passcode. The app deletes that copy each time it opens or comes back, and that deletion reaches the user's other devices. Until the app next runs, the copy is there.
- **Who wrote to the inbox.** Anything with the inbox's public key can leave an item in it, and nothing says who sealed it. Apps treat inbox items like pasted text.

## Limits that are fine for these apps

- Random 96-bit AES-GCM nonces under one key per purpose. That stays safe for about four billion seals per key, far beyond what one person's notes reach.
- AES-GCM doesn't commit to its key. The key that opens a blob is chosen by its fingerprint, and no unlock path tries a guessed key against attacker-made blobs, so this can't be used to test passcodes.
