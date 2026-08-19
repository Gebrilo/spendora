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
- **Release permission set** (`aapt dump permissions` on an `--release` build) — the `INTERNET` check from Task 20 step 6. Debug analysis says the claim holds: `INTERNET` comes only from Flutter's `debug`/`profile` source sets, and `ACCESS_NETWORK_STATE`/`WAKE_LOCK` come from `androidx.work` and grant no network access. **Confirm on a real release build.**
- **Background scan ingesting anything.** Blocked: `com.spendora/sms` is registered in `MainActivity.configureFlutterEngine`, so it exists only on the activity engine. WorkManager's engine gets `MissingPluginException`, which maps to "permission not granted", so the sweep runs correctly over nothing. Needs the handler moved into a plugin package.
- **Notification taps.** `onDeepLink` is unset, so a tap opens the app but does not route. Payloads are correct and ready.
- Doze / OEM battery behaviour over many hours.

## Re-verification needed

This log covers `19bfb11`. The onboarding steps have pending fixes (Arabic-Indic digit handling, sub-piastre amounts, the keyboard and layout issues above). Re-run sections 2 and 5 once those land.
