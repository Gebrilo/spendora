# Encrypted backup and restore — design

**Status:** designed and approved, **not implemented**.

An implementation was started on 2026-08-21 and discarded before it was tested or wired to anything. Nothing in the app exports or imports a backup today; the only way data leaves the device is not at all, and the only way it is lost is an uninstall. That gap is real and this document is the plan for closing it, not a description of something that exists.

The three dependencies it needed — `cryptography`, `share_plus`, `file_picker` — were removed again with the code. Re-add them when picking this up, and note that **`file_picker` declares `READ_EXTERNAL_STORAGE`**, which merges into the release manifest and will show up in the pre-release permission audit. Either accept and document it, or find a picker that does not need it; do not let it appear unexplained in a permission list the app otherwise keeps deliberately short.

Passphrase encryption was confirmed by the user on 2026-08-20.

**Goal:** let a user move their budget to a new phone, or recover it after losing one, without breaking the promise that their financial history stays theirs.

---

## Why a plain database copy cannot work

The obvious backup — copy `spendora.db` — is useless, and it is worth writing down why so nobody re-proposes it.

The database is SQLCipher-encrypted with a key held in `flutter_secure_storage`, which on Android is backed by the hardware Keystore. That key is **non-exportable by design**: it cannot leave the device, and it does not survive an uninstall. So a copied `.db` restored onto a new phone is an opaque blob with no key anywhere in the world that opens it.

A backup therefore has to be a *re-encodable dump*: the data decrypted out of SQLCipher and re-encrypted under something the user can carry to the new device. That something is a passphrase.

## Why the dump is encrypted rather than plain JSON

Plain JSON would be simpler and is what most apps ship. It is wrong here.

Spendora's entire premise is that nothing leaves the device — no network permission in the release APK, all parsing on-device, no account. A backup deliberately breaks the "stays on the device" part, because that is what a backup *is*: the user puts the file in Drive, or mails it to themselves, or drops it on a laptop. A plaintext file containing every transaction, merchant, salary figure and balance would quietly undo the app's whole reason for existing, in the one file the user is most likely to put somewhere else.

Encrypting under a passphrase means the file is inert wherever it ends up. The premise survives contact with cloud storage.

**The cost, stated plainly:** the passphrase is the only thing that opens the backup. There is no recovery, no reset, no support address. This must be said in the UI at the moment the passphrase is chosen, not buried in a help screen — and it is a real cost, not a formality, because a forgotten passphrase and a lost phone together mean the data is gone exactly as surely as no backup at all.

## Cryptography

| | |
|---|---|
| KDF | PBKDF2-HMAC-SHA256, 200,000 iterations, 256-bit output |
| Salt | 16 random bytes, per backup |
| Cipher | AES-256-GCM |
| Nonce | 12 random bytes, per backup |
| Package | `cryptography` (pure Dart — no platform channel, so it also works under test) |

PBKDF2 rather than a raw hash because the input is a human passphrase and the attacker has the file: iteration count is the only thing standing between a weak passphrase and a dictionary attack.

**Measured, not assumed.** `cryptography`'s PBKDF2 is pure Dart, with no native acceleration unless `cryptography_flutter` is added. On the desktop VM: 10k = 51 ms, 50k = 189 ms, 100k = 365 ms, 200k = 724 ms — linear, as expected. A mid-range phone runs roughly three to five times slower, so 200,000 should land near two to four seconds. That is acceptable for something done once when changing phones, and the iteration count is the only defence a weak passphrase has, so it stays. Confirm it on a device and reconsider only if it exceeds about three seconds.

**The derivation must run off the UI isolate.** Being `async` does not make pure-Dart PBKDF2 yield: it holds the isolate for its whole duration, so on the main isolate it freezes the app for those seconds — no spinner animates, because the frame never runs. Derive inside `compute()` for both export and import.

GCM rather than CBC because it authenticates. That is not only integrity for its own sake — it is what lets a **wrong passphrase be detected and reported as a wrong passphrase**, instead of producing plausible garbage that the importer then tries to parse into the user's budget. A `SecretBoxAuthenticationError` is the wrong-passphrase signal.

Salt and nonce are generated per backup and never reused.

## File format

A plaintext header wrapping an encrypted body:

```json
{
  "format": "spendora.backup",
  "version": 1,
  "createdAt": "2026-08-20T21:14:00Z",
  "kdf":    { "algorithm": "pbkdf2-hmac-sha256", "iterations": 200000, "salt": "<base64>" },
  "cipher": { "algorithm": "aes-256-gcm", "nonce": "<base64>" },
  "payload": "<base64 ciphertext, GCM tag appended>"
}
```

The header is necessarily plaintext: the parameters needed to derive the key cannot themselves be encrypted under that key. It leaks that a file is a Spendora backup and when it was made, and nothing about its contents. That is the minimum, and it is acceptable.

Naming the algorithms in the file rather than assuming them is what makes it possible to raise the iteration count, or move off PBKDF2, without orphaning every backup written before the change. An importer reads the header and does what it says.

`version` is the *format* version, not the app version. An importer must **refuse a version it does not know** rather than guessing: a newer backup restored by an older build would silently drop whatever fields that build has never heard of, and the user would never learn which.

## What is in the dump, and what is not

**In:** accounts, budget periods, envelopes, transactions, merchant rules, user preferences — the tables that hold what the user built.

**Not in, deliberately:**

- **The SQLCipher key.** It is device-bound and worthless elsewhere; including it would only be a second copy of a secret.
- **`onboardingCompleted`.** Restoring onto a fresh install should still walk the user through setup — the flow is where notification permission is requested, and skipping it would leave a restored install silently unable to notify.
- **`last_alert_level`.** Threshold bookkeeping describes a conversation already had with the user on the old device. Carrying it over would suppress the first alert on the new one; dropping it re-announces at most one crossing per envelope, which is the safer direction.

## Restore replaces; it does not merge

Import **erases the current data and replaces it**, behind an explicit confirmation naming what is about to be lost.

Merging is not a harder version of the same feature, it is a different and ill-defined one. Two budget histories that both contain "Groceries" for the same month have no correct union: same envelope or two? Same transaction seen twice, or two identical purchases at the same merchant for the same amount on the same day — which is an ordinary Tuesday? Every answer is a guess, and a wrong guess corrupts a financial record silently.

Replace is honest about what it does, and the user can tell whether it worked by looking at one screen.

The confirmation must state the current data's size ("this will erase 3 accounts and 412 transactions"), because "are you sure?" against an unnamed quantity is not consent.

## Transport

- **Export:** build the bytes, write to a temporary file, hand it to `share_plus`. The user routes it wherever they keep backups; the app has no opinion and no network permission with which to have one.
- **Import:** `file_picker` to choose the file, then read the bytes.

The temporary file is deleted after sharing. It is plaintext-adjacent only in the sense that it is the encrypted blob — safe by construction, but there is no reason to leave it lying in the cache directory.

## Failure modes the UI must handle

Each of these is a normal outcome, not a crash:

| Situation | Behaviour |
|---|---|
| Wrong passphrase | "That passphrase does not open this backup." Nothing is erased. |
| Not a Spendora backup | Rejected on the `format` field, before any decryption is attempted. |
| Truncated or corrupted file | GCM authentication fails; reported as a damaged file, distinct from a wrong passphrase where possible. |
| `version` newer than this build | "This backup was made by a newer version of Spendora." Refuse. |
| Import fails partway | The database must not be left half-replaced — the erase and the load run in one transaction. |

That last row is the one that matters most: a failed restore that has already erased the old data is strictly worse than no backup feature at all.
