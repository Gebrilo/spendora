# Device verification — onboarding, notifications, persistence

**Build:** `19bfb11` (debug APK), branch `feat/onboarding-notifications`
**Device:** `emulator-5554`, Android 14, clean install (`pm clear`)
**Date:** 2026-08-19

Covers Task 20 steps 1, 3, 4, 5 and the permission half of step 6. See
"Not yet covered" for what remains.

## 1. Quality gates

- `flutter test` — 463 passing, 0 failing
- `flutter analyze lib test` — 0 errors (78 infos, all pre-existing `withOpacity`)

## 2. Clean-install onboarding

Fresh install went straight to the first-run flow. All four steps walked:

| Step | Result |
|---|---|
| Welcome | Logo, heading, optional name. Entered "Ahmed". |
| Envelopes | Six pre-checked. Funded Groceries 3000, Fuel 1200. Running total read **E£ 4,200.00** — correct, and correctly formatted. |
| Bank messages | On-device parsing copy. Grant fired the system SMS dialog; allowed. |
| Alerts | Four toggles + the privacy toggle. Copy reads "A recap on **Thursday** evening and at month start". |

Finish triggered the `POST_NOTIFICATIONS` prompt — **the gap that existed until Task 18**, since nothing in the app called `requestPermission()` before it. Both permissions confirmed granted:

```
android.permission.READ_SMS: granted=true
android.permission.POST_NOTIFICATIONS: granted=true
```

Landed on Home greeting **"Good evening, Ahmed"**, E£ 4,200.00 available, both funded envelopes present.

Database log on first run: `no key and no database — first run, generating a new encryption key`, then `Database created with version 2`. A fresh install goes straight to v2 without running the migration, which is correct.

## 3. Cold-restart persistence (the concurrency-fix regression guard)

Five force-stop/relaunch cycles:

- 5 launches, exactly **one** `encryption key read from secure storage` per launch
- **0** `not a database`, `DatabaseKeyUnavailable`, or `file is encrypted`
- Name, both envelopes, and both amounts intact afterwards

One key read per launch is the point. The original bug was `_database ??= await _initDatabase()` suspending between the null check and the assignment, so several repositories each ran a full init and each minted its own key.

## 4. Threshold alerts, end to end

Fuel budgeted at E£1,200. Three expenses, checked against `dumpsys notification`:

| Spend | % | Expected | Observed |
|---|---|---|---|
| 1,000 | 83% | warn once | `Envelope nearing its budget` / "Fuel is at 83% of its budget: E£ 1,000.00 spent of E£ 1,200.00." on `channel=budget_alerts` |
| 1,100 | 92% | **no** new alert | body unchanged at 83% |
| 1,300 | 108% | overspent | `Envelope overspent` / "Fuel is over budget: E£ 1,300.00 spent of E£ 1,200.00." |

The middle row is the one worth having. It was verified non-vacuously: the second expense was confirmed saved (Home showed Fuel at 92%, E£1,100 spent) *before* concluding that the absence of a new alert meant de-duplication rather than a failed write.

## 5. Defects found on device

1. **The numeric keyboard from step 2 stays up on step 3**, which has no text field. Focus is not dropped on page change.
2. **Welcome step content is top-weighted** — it sits in the upper half with a large gap below rather than reading as centred.

Both are queued as fixes; neither blocks.

## Not yet covered

- **v1 → v2 migration over real pre-existing data.** Verified earlier in the session on this emulator against a populated v1 database: the migration ran once cleanly, 0 `no such column`, all data intact. Not re-run against this build, because a clean install never exercises it. **Re-run before release.**
- ~~Release permission set.~~ **Done.** `aapt2 dump permissions` on the signed release APK confirms **no `INTERNET`**, so the local-only claim is now proven rather than inferred — the app cannot open a network socket at all. The set is exactly: `READ_SMS`, `RECEIVE_BOOT_COMPLETED`, `POST_NOTIFICATIONS`, `VIBRATE`, `USE_BIOMETRIC`, `USE_FINGERPRINT`, `FOREGROUND_SERVICE`, `FOREGROUND_SERVICE_SHORT_SERVICE`, `WAKE_LOCK`, `ACCESS_NETWORK_STATE`. Re-run before every release, since it holds by inheritance from transitive manifests.
- ~~**Background scan ingesting anything.**~~ **Fixed and confirmed on device.** Was blocked because `com.spendora/sms` was registered in `MainActivity.configureFlutterEngine`, so it existed only on the activity engine; WorkManager's engine got `MissingPluginException`, which maps to "permission not granted", and the sweep ran correctly over nothing. The handler now lives in `packages/spendora_sms`, a plugin the registrant installs on every engine. A sweep on emulator-5554 logs `sms channel answered, permission=granted` and ingested a message seeded while the app was backgrounded.
- **Notification taps.** `onDeepLink` is unset, so a tap opens the app but does not route. Payloads are correct and ready.
- Doze / OEM battery behaviour over many hours.

## Re-verification after the fixes — `5fd6a29`

Both defects from section 5 are fixed and confirmed on a clean install:

- **Welcome step is centred.** Content now sits balanced in the viewport instead of pinned to the top.
- **Keyboard no longer follows the user.** Typed an amount on step 2 with `mInputShown=true`, tapped Continue, and step 3 arrives with `mInputShown=false` and no keyboard on screen.

The welcome copy also works "envelopes" into the blurb, which it previously never mentioned.

- **Welcome logo is the mark, not the launcher tile.** The step drew `spendora.png`, the full-bleed alpha-free launcher source, so the flat `#04AF54` square showed as wedges around the tile's rounded corners. It now draws `spendora_mark.png` and renders with clean edges on device.

Still covered by tests only, not by this device pass:

- **Arabic-Indic digit entry.** `adb shell input text` does not reliably send non-ASCII, and a real check needs an Arabic keyboard configured on the device. Four widget tests cover it and all four fail when the mapping is removed, so the behaviour is verified — just not on hardware. Worth a manual pass on a real phone with an Arabic layout before release, since this is the input an Egyptian user is most likely to use.

## Mutation results for the fixes

The agent that wrote these fixes died before reporting, so each was mutation-tested independently. Every mutant compiled clean (0 analyzer errors), so none of these is a false kill from broken syntax:

| Mutation | Killed |
|---|---|
| Guard the double instead of the `Money` (sub-piastre bug returns) | yes |
| Drop the Arabic-Indic digit mapping | yes, 4 tests |
| Remove the selection filter in the create loop | yes |
| Make the 30-second permission timeout never fire | yes, 2 tests |
| Stop writing `notifyEnvelopeThreshold` | yes |
| Make the keyboard dismissal a no-op | yes, 2 tests |
| Remove the centring min-height constraint | yes |
| Point the in-app mark back at the launcher tile | yes |

Two earlier attempts at the timeout and keyboard mutations were **false kills**: the regexes left dangling syntax, so the tests failed to compile rather than catching anything. Both were redone as syntactically valid mutations and confirmed with a clean analyzer run.

## Release build — 1.0.0 (versionCode 1)

Signed with the project's own release keystore, not the debug key. `apksigner verify` reports `Verifies` under APK Signature Scheme v2, signer `CN=Spendora, O=Spendora, C=EG`, certificate SHA-256 `216c8e6f…af0198dc`, matching the keystore.

The signature change was demonstrated rather than assumed: installing the release APK over the previously installed debug-signed copy fails with `INSTALL_FAILED_UPDATE_INCOMPATIBLE: signatures do not match`. That is the exact failure a debug-signed install would have caused months later, and for this app it is unrecoverable — the fix is an uninstall, which erases the encrypted database and its Keystore entry.

Installed clean and launched: onboarding renders, no crash, nothing in logcat.

## SMS plugin port — reviewed

The move of `com.spendora/sms` out of `MainActivity` into `packages/spendora_sms` rewrote 446 lines of Kotlin and deleted 258. The risk in that is not a crash, which a device finds immediately, but a subtle change to what the inbox query returns — that would corrupt ingestion quietly and no test would catch it.

Compared function by function against `4539f3c^`, normalising only the receiver change:

| Function | Result |
|---|---|
| `readSmsMessages` | identical |
| `countSmsMessages` | identical |
| `buildSelection` | identical |
| `buildSelectionArgs` | identical |
| `parseSmsQuery` | identical |
| `hasSmsPermission` | identical |
| `checkSmsPermissionStatus` | **differs, correctly** |

Every function on the data path is byte-identical apart from `contentResolver` becoming `context.contentResolver`, which is the necessary adaptation — there is no Activity in the background isolate.

`checkSmsPermissionStatus` differs because `shouldShowRequestPermissionRationale` needs an Activity and there is none in the isolate; the call is now guarded. The branch that matters is unchanged and Context-only: permission granted still returns `granted` in the background, which is the whole point of the change.

The two Activity-only methods report a `NO_ACTIVITY` platform error when detached. That choice is deliberate and worth preserving: Dart maps a `PlatformException` to `denied` and a `MissingPluginException` to `unknown`, so failing as "not implemented" would have reinstated the exact ambiguity the whole change exists to remove.

The SharedPreferences keys behind `permanentlyDenied` (`spendora_prefs` / `sms_permission_denied`) are unchanged, so that state survives the upgrade rather than silently resetting.

### The first background sweep that ingested anything

The agent's own run, on the committed build, app backgrounded, one message seeded while it was away:

```
bg-scan: sweep starting
bg-scan: sms channel answered, permission=granted
bg-scan: scan done in 835ms: SmsScanResult(scanned: 8, matched: 8, processed: 1,
         skipped: 0, duplicates: 7, failed: 0, needsReview: 1)
bg-scan: announcing review alert: 1 transaction just arrived, 7 waiting in total.
```

`SMS CHANNEL UNREACHABLE` appears zero times. The `duplicates: 7` is the dedup check doing its job against the seven already ingested in the foreground, and `processed: 1` is the one that was new — so this is the first sweep in the project's history to actually ingest a transaction rather than succeed over nothing.

Foreground scanning still works and was checked in the same pass: 6 scanned, 6 found, 6 new transactions.

**Scope this claim carefully.** The last line proves the review alert was *composed and dispatched* from the background isolate, which is more than was known before. It does not prove it rendered in the notification shade — nothing read `dumpsys notification` at that moment. Channel creation and posting from the WorkManager isolate remains partly unproven; check the shade directly next time a sweep is observed.

### Maintenance note: the plugin pins its SDK levels by hand

`packages/spendora_sms/android/build.gradle.kts` hardcodes `compileSdk = 36` and `minSdk = 24`, because a plugin module cannot read `flutter.compileSdkVersion` the way `android/app` does. The app's values are dynamic and the plugin's are not, so a Flutter upgrade moves one and not the other, silently.

Not urgent — a plugin `minSdk` at or below the app's is fine, and Flutter raises these rather than lowering them. But it is drift by construction, and the place it will surface is a confusing build failure well after the upgrade that caused it.
