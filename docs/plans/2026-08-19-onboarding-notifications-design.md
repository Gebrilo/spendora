# Onboarding, Identity, and Local Notifications — Design

**Date:** 2026-08-19
**Status:** Approved, ready for implementation planning

## Goal

Give a first-time user a short guided setup that teaches envelope budgeting while
configuring it, give the app a real identity (logo, user's name), and alert the
user to things that need attention — a transaction awaiting review, an envelope
running out of budget, salary arriving, and periodic summaries.

## Current state

Findings from surveying the codebase before designing:

- `UserPreferences.onboardingCompleted` already exists in the entity, the
  `user_preferences` table, and `UserPreferencesRepository.completeOnboarding()`.
  Nothing reads it — the gate is available but unused.
- `DefaultEnvelopes.defaults` (12 envelopes with icons) and
  `DefaultSavingsGoals.suggestions` (8) already exist in the domain layer and are
  entirely unused. They were clearly written for an onboarding flow.
- The database is at `version = 1` and `_onUpgrade` is empty. Any new column is
  the project's first real migration.
- `user_preferences` has no column for the user's name.
- No notification or launcher-icon tooling. No `assets/` directory. The Android
  launcher icon is still the Flutter template default.
- `AndroidManifest.xml` declares `READ_SMS` only — no `RECEIVE_SMS`, no
  `BroadcastReceiver`. `SmsInboxReader` is strictly on demand.
- Brand colors: primary teal `#0D9488`, accent amber `#F59E0B`.

## Decisions

| Question | Decision |
|---|---|
| Onboarding shape | Teach *while* configuring — 4 steps, user lands on a populated Home |
| Alerts wanted | All four: envelope thresholds, salary received, needs review, period summary |
| Background ingestion | Periodic background scan (WorkManager), not a real-time SMS receiver |
| Logo | User supplies the artwork; we build the plumbing with a fallback |

**These are local notifications, not push.** Push would require a server and
contradict the app's stated model (no cloud sync, no analytics, no telemetry).
Everything here is scheduled or triggered on-device.

## Part A — Onboarding and identity

### Startup gating

A new `/onboarding` route sits outside the navigation shell. Preferences load in
`main()` *before* `runApp`, and the loaded value overrides
`userPreferencesProvider` so go_router's `redirect` can decide synchronously:
`onboardingCompleted == false` → `/onboarding`. Loading synchronously avoids a
visible flash of Home before the redirect.

That startup load is also the right place to surface
`DatabaseKeyUnavailableException`. Today a database that cannot be decrypted
presents as empty screens, because every provider swallows the error in its
`error:` branch. `main()` will catch it and show an error screen offering to reset
app data. This closes the last gap left by the encryption-key defect.

### The four steps

Each step is skippable. A user who only wants to look around should not be
trapped, and the empty states already exist.

1. **Welcome** — logo, "Spendora", one line on envelope budgeting, optional name
   field.
2. **Envelopes** — the 12 `DefaultEnvelopes` as selectable tiles with roughly six
   pre-checked, each with a monthly amount field and a running total. Creates
   them through the existing `EnvelopeActions.create` so Home is populated on
   arrival.
3. **Bank messages** — explains on-device parsing, then requests SMS access via
   the existing `SmsPermissionService`.
4. **Alerts** — the four alert types as toggles, plus the generic-content privacy
   toggle, then requests `POST_NOTIFICATIONS` (Android 13+).

Completion calls the existing `completeOnboarding()`.

### Logo

`flutter_launcher_icons` as a dev dependency generates every density plus the
Android adaptive icon (the supplied mark on a teal `#0D9488` background) from
`assets/icon/spendora.png`. A `SpendoraLogo` widget renders the asset with an
icon fallback when the file is absent, so the flow can be built and tested before
the artwork arrives.

## Part B — Notifications

### Dependencies

Two only: `flutter_local_notifications` (it can request `POST_NOTIFICATIONS`
itself, so no `permission_handler`) and `workmanager`.

### Where alerts are decided

`EnvelopeSpendSync.sync()` is the single choke point every spend change flows
through — manual entry and message ingestion both call it. Threshold evaluation
lives there, giving one integration point that covers every path. The notifier is
injected as an optional callback so the sync service stays notification-free and
unit-testable.

### Threshold de-duplication

Firing on every transaction while an envelope sits above 80% would spam the user.
Instead `envelopes` gains `last_alert_level INTEGER NOT NULL DEFAULT 0`, and an
alert fires only when a level is *crossed* (0 → 80 → 100). Because envelopes are
already scoped to a budget period, this resets naturally each month — no extra
table and no cleanup job.

### Alerts

| Alert | Trigger | Channel |
|---|---|---|
| Envelope at 80% / overspent | `EnvelopeSpendSync`, on level crossing | `budget_alerts` |
| Salary received | ingestion classifies `salary`; deduped by `sourceHash` | `income` |
| Needs review | after a background scan — one aggregate notification, never one per transaction | `review` |
| Weekly summary | scheduled, Sunday 18:00, repeating | `summaries` (low) |
| Month start | scheduled, 1st at 09:00, repeating | `summaries` (low) |

Separate Android channels let the user mute individual categories in system
settings instead of the whole app.

A separate month-end notification is deliberately omitted: computing "last day of
month" for a repeating schedule is fragile, and the weekly digest already
surfaces overspending.

### Background scan

A one-hour `workmanager` periodic task calls the existing `SmsInboxReader` →
`MessageIngestionService.processBatch()` → one aggregate notification.

The callback runs in a **separate isolate**. It must re-initialize plugins
(`DartPluginRegistrant.ensureInitialized()`) and construct its own repositories;
it cannot reach the UI isolate's Riverpod container. The job body will be
extracted into a plain function with injected dependencies so it is testable
without WorkManager.

**Android only.** iOS has no SMS access and unreliable background fetch. On iOS
the share-extension path remains and alerts fire when shared text is processed.

### Privacy

The existing `genericNotifications` preference is honored by every notification
builder. It defaults to **off** (show detail), because a budget alert without the
number is much less useful. The toggle is exposed in onboarding step 4 and in
Settings.

## Data model changes — migration to version 2

```sql
ALTER TABLE user_preferences ADD COLUMN display_name TEXT;
ALTER TABLE user_preferences ADD COLUMN notify_envelope_threshold INTEGER NOT NULL DEFAULT 1;
ALTER TABLE user_preferences ADD COLUMN notify_salary            INTEGER NOT NULL DEFAULT 1;
ALTER TABLE user_preferences ADD COLUMN notify_summary           INTEGER NOT NULL DEFAULT 1;
ALTER TABLE user_preferences ADD COLUMN notify_needs_review      INTEGER NOT NULL DEFAULT 1;
ALTER TABLE user_preferences ADD COLUMN envelope_warn_percent    INTEGER NOT NULL DEFAULT 80;
ALTER TABLE envelopes        ADD COLUMN last_alert_level         INTEGER NOT NULL DEFAULT 0;
```

`display_name` feeds the Home greeting ("Good evening, Ahmed").

## Testing strategy

- **Threshold crossing** as a pure function over (previous level, new percentage,
  warn percent), covered by table-driven tests. This is where the bugs would be.
- **Migration test**: open a version 1 database, upgrade, assert the new columns
  exist with correct defaults and that existing rows survive.
- **`NotificationService` behind an interface** so tests assert which alerts would
  fire without touching the plugin.
- **Widget tests per onboarding step**: validation, skip behavior, and that step 2
  actually creates envelopes.
- **Background job body** tested as a plain function with fake repositories.

## Risks

- **Two isolates, one encrypted database.** The background isolate may open the
  DB while the UI isolate holds it, and two SQLCipher connections can contend
  ("database is locked"). Mitigation: enable WAL, set a busy timeout, and skip the
  scan while the app is foregrounded. Given the concurrency defect just fixed in
  `DatabaseProvider`, this deserves explicit verification rather than assumption.
- **OEM battery managers** (Xiaomi, Huawei) delay or kill periodic work. Alerts
  are best-effort, not guaranteed. Do not promise timeliness in the UI copy.
- **Play Store policy**: `READ_SMS` remains restricted even without
  `RECEIVE_SMS`. Fine for sideloading; a blocker for Play distribution.
- **Permission denial** must degrade silently — no broken UI, no repeated prompts.

## Out of scope

- Real push notifications (needs a server; contradicts the privacy model).
- A real-time SMS `BroadcastReceiver` (rejected in favor of periodic scan).
- Savings-goal onboarding — `DefaultSavingsGoals` stays unused for now.
- Monthly income entry and income-based allocation.
- Export/import backup, still outstanding separately.

## Open items

- The launcher artwork (`assets/icon/spendora.png`, 1024×1024) is supplied by the
  user. Implementation proceeds with the fallback until it lands.
