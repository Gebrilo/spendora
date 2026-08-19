# Onboarding & Local Notifications Implementation Plan

> **For Claude:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task.

**Goal:** Add a 4-step first-run onboarding flow, app identity (logo + user name), and four kinds of local notification backed by an Android-only hourly background SMS scan.

**Architecture:** Alert *decisions* are a pure function (`BudgetAlertEvaluator`) so they are fully unit-testable. Alert *delivery* sits behind a `NotificationService` interface so tests assert which alerts would fire without touching the plugin. Threshold alerts hook into `EnvelopeSpendSync` — the single choke point every spend change already flows through. The background scan reuses `SmsInboxReader` + `MessageIngestionService` unchanged, in a separate isolate.

**Tech Stack:** Flutter 3.47 / Dart 3.13, Riverpod, go_router, sqflite_sqlcipher, `flutter_local_notifications`, `workmanager`, `flutter_launcher_icons`.

**Design doc:** `docs/plans/2026-08-19-onboarding-notifications-design.md`

---

## Before you start

**Baseline (must hold before Task 1):**

```bash
cd /d/Spendora
flutter test          # expect: All tests passed! (143 tests)
flutter analyze lib   # expect: 0 errors
```

**Two environment facts:**

1. **This project is not a git repository.** Every task ends with a commit step, which will fail until git exists. Either run Task 0 first, or skip every commit step. Do not silently skip them without telling the user.
2. **Migrations cannot be unit-tested against a real database.** `sqflite_common_ffi` has no SQLCipher build, so the encrypted DB cannot be opened in the Flutter test runner. The migration is therefore tested as *emitted SQL* (Task 2) and verified for real on the emulator (Task 20).

**Emulator commands used throughout.** Git Bash mangles device paths, so always prefix `adb` work with `export MSYS_NO_PATHCONV=1`.

```bash
flutter build apk --debug
adb install -r build/app/outputs/flutter-apk/app-debug.apk
adb shell am force-stop com.spendora.spendora
adb logcat -c && adb shell am start -n com.spendora.spendora/.MainActivity
```

---

## Task 0 (opt-in): Initialize git

Skip if the user declines version control. Without it, drop every commit step.

**Step 1:** Confirm there is no repo.

Run: `git -C /d/Spendora rev-parse --is-inside-work-tree`
Expected: `fatal: not a git repository`

**Step 2:** Initialize and make a baseline commit.

```bash
cd /d/Spendora
git init
git add -A
git commit -m "chore: baseline before onboarding and notifications work"
```

`.gitignore` already exists, so `build/`, `.dart_tool/` are excluded. Verify with `git status --short` — if build artifacts appear, stop and fix `.gitignore` first.

---

## Task 1: Add dependencies

**Files:** Modify `pubspec.yaml`

**Step 1:** Add the runtime and dev packages. Use `pub add` rather than hand-writing versions so the resolver picks builds compatible with Flutter 3.47.

```bash
cd /d/Spendora
flutter pub add flutter_local_notifications workmanager
flutter pub add --dev flutter_launcher_icons
```

**Step 2:** Verify resolution and that nothing broke.

Run: `flutter analyze lib`
Expected: 0 errors.

> If `flutter_local_notifications` demands a higher `compileSdk` than is installed, note that only `android-37.0` is present locally while Gradle resolves `android-37` — the same mismatch that blocked a `flutter_secure_storage` v11 upgrade earlier. Report it rather than installing SDKs unprompted.

**Step 3:** Commit.

```bash
git add pubspec.yaml pubspec.lock
git commit -m "chore: add local notifications, workmanager, launcher icons"
```

---

## Task 2: Database migration to version 2

**Files:**
- Create: `lib/data/datasources/migrations.dart`
- Create: `test/unit/data/migrations_test.dart`
- Modify: `lib/data/datasources/database_provider.dart` (`_databaseVersion`, `_onUpgrade`, `_onCreate`)

The migration SQL lives in its own file as a pure function so it can be tested without a database.

**Step 1: Write the failing test**

`test/unit/data/migrations_test.dart`:

```dart
import 'package:flutter_test/flutter_test.dart';
import 'package:spendora/data/datasources/migrations.dart';

void main() {
  group('migrationStatements', () {
    test('upgrading from v1 adds every v2 column', () {
      final statements = migrationStatements(from: 1, to: 2);

      expect(statements, hasLength(7));
      expect(
        statements.where((s) => s.contains('user_preferences')),
        hasLength(6),
      );
      expect(
        statements.where((s) => s.contains('envelopes')),
        hasLength(1),
      );
      for (final statement in statements) {
        expect(statement, startsWith('ALTER TABLE '));
        expect(statement, contains('ADD COLUMN'));
      }
    });

    test('display_name is nullable so existing rows survive', () {
      final statements = migrationStatements(from: 1, to: 2);
      final displayName =
          statements.firstWhere((s) => s.contains('display_name'));

      expect(displayName, isNot(contains('NOT NULL')));
    });

    test('notification columns default to enabled', () {
      final statements = migrationStatements(from: 1, to: 2);
      final notify = statements.where((s) => s.contains('notify_'));

      expect(notify, hasLength(4));
      for (final statement in notify) {
        expect(statement, contains('NOT NULL DEFAULT 1'));
      }
    });

    test('warn percent defaults to 80 and alert level to 0', () {
      final statements = migrationStatements(from: 1, to: 2);

      expect(
        statements.firstWhere((s) => s.contains('envelope_warn_percent')),
        contains('DEFAULT 80'),
      );
      expect(
        statements.firstWhere((s) => s.contains('last_alert_level')),
        contains('DEFAULT 0'),
      );
    });

    test('already-current database needs no work', () {
      expect(migrationStatements(from: 2, to: 2), isEmpty);
    });
  });
}
```

**Step 2: Run test to verify it fails**

Run: `flutter test test/unit/data/migrations_test.dart`
Expected: FAIL — `Error: Couldn't resolve the package 'spendora' ... migrations.dart` (file does not exist).

**Step 3: Write minimal implementation**

`lib/data/datasources/migrations.dart`:

```dart
/// Schema migrations, expressed as plain SQL so they can be unit-tested.
///
/// `sqflite_common_ffi` has no SQLCipher build, so an encrypted database cannot
/// be opened in the Flutter test runner. Keeping the statements in a pure
/// function lets the migration be verified without one.
library;

/// Columns introduced in version 2.
const _v2 = <String>[
  'ALTER TABLE user_preferences ADD COLUMN display_name TEXT',
  'ALTER TABLE user_preferences ADD COLUMN notify_envelope_threshold INTEGER NOT NULL DEFAULT 1',
  'ALTER TABLE user_preferences ADD COLUMN notify_salary INTEGER NOT NULL DEFAULT 1',
  'ALTER TABLE user_preferences ADD COLUMN notify_summary INTEGER NOT NULL DEFAULT 1',
  'ALTER TABLE user_preferences ADD COLUMN notify_needs_review INTEGER NOT NULL DEFAULT 1',
  'ALTER TABLE user_preferences ADD COLUMN envelope_warn_percent INTEGER NOT NULL DEFAULT 80',
  'ALTER TABLE envelopes ADD COLUMN last_alert_level INTEGER NOT NULL DEFAULT 0',
];

/// The statements needed to move a database from [from] to [to].
///
/// Returns them in the order they must run. An empty list means no work.
List<String> migrationStatements({required int from, required int to}) {
  final statements = <String>[];
  if (from < 2 && to >= 2) statements.addAll(_v2);
  return statements;
}
```

**Step 4: Run test to verify it passes**

Run: `flutter test test/unit/data/migrations_test.dart`
Expected: PASS (5 tests).

**Step 5: Wire it into `DatabaseProvider`**

In `lib/data/datasources/database_provider.dart`:

- Add `import 'migrations.dart';`
- Change `static const int _databaseVersion = 1;` → `= 2;`
- Replace the body of `_onUpgrade`:

```dart
  /// Handles database migrations.
  Future<void> _onUpgrade(Database db, int oldVersion, int newVersion) async {
    debugPrint('Upgrading database from $oldVersion to $newVersion');

    for (final statement in migrationStatements(
      from: oldVersion,
      to: newVersion,
    )) {
      await db.execute(statement);
    }
  }
```

- In `_onCreate`, a *fresh* v2 install must also have the new columns. Add them to the existing `CREATE TABLE` statements rather than running the ALTERs: in `user_preferences` add
  `display_name TEXT,`,
  `notify_envelope_threshold INTEGER NOT NULL DEFAULT 1,`,
  `notify_salary INTEGER NOT NULL DEFAULT 1,`,
  `notify_summary INTEGER NOT NULL DEFAULT 1,`,
  `notify_needs_review INTEGER NOT NULL DEFAULT 1,`,
  `envelope_warn_percent INTEGER NOT NULL DEFAULT 80,`
  and in `envelopes` add `last_alert_level INTEGER NOT NULL DEFAULT 0,`.

**Step 6: Verify nothing regressed**

Run: `flutter test && flutter analyze lib`
Expected: All tests passed (148 tests), 0 errors.

**Step 7: Commit**

```bash
git add lib/data/datasources/migrations.dart lib/data/datasources/database_provider.dart test/unit/data/migrations_test.dart
git commit -m "feat: migrate schema to v2 for name and notification preferences"
```

---

## Task 3: Extend UserPreferences with name and notification settings

**Files:**
- Modify: `lib/domain/entities/user_preferences.dart`
- Modify: `lib/data/repositories/user_preferences_repository_impl.dart`
- Modify: `lib/application/providers/preferences_providers.dart`
- Create: `test/unit/domain/user_preferences_test.dart`

**Step 1: Write the failing test**

```dart
import 'package:flutter_test/flutter_test.dart';
import 'package:spendora/domain/entities/user_preferences.dart';

void main() {
  group('UserPreferences', () {
    test('defaults enable every alert and warn at 80 percent', () {
      final preferences = UserPreferences.defaults();

      expect(preferences.displayName, isNull);
      expect(preferences.notifyEnvelopeThreshold, isTrue);
      expect(preferences.notifySalary, isTrue);
      expect(preferences.notifySummary, isTrue);
      expect(preferences.notifyNeedsReview, isTrue);
      expect(preferences.envelopeWarnPercent, 80);
    });

    test('copyWith sets the display name', () {
      final named = UserPreferences.defaults().copyWith(displayName: 'Ahmed');
      expect(named.displayName, 'Ahmed');
    });

    test('copyWith can disable a single alert without touching others', () {
      final updated =
          UserPreferences.defaults().copyWith(notifySalary: false);

      expect(updated.notifySalary, isFalse);
      expect(updated.notifyEnvelopeThreshold, isTrue);
    });
  });
}
```

**Step 2: Run test to verify it fails**

Run: `flutter test test/unit/domain/user_preferences_test.dart`
Expected: FAIL — `The getter 'displayName' isn't defined`.

**Step 3: Implement**

In `UserPreferences` add fields, constructor params, `copyWith` params/assignments, and `props` entries:

```dart
  /// What to call the user in greetings. Null until onboarding collects it.
  final String? displayName;

  /// Whether to warn when an envelope nears or exceeds its budget.
  final bool notifyEnvelopeThreshold;

  /// Whether to announce detected salary deposits.
  final bool notifySalary;

  /// Whether to send weekly and month-start summaries.
  final bool notifySummary;

  /// Whether to announce imported transactions awaiting review.
  final bool notifyNeedsReview;

  /// Percentage of an envelope's budget that triggers the first warning.
  final int envelopeWarnPercent;
```

Constructor defaults: `this.displayName`, and `= true` for the four flags, `this.envelopeWarnPercent = 80`.

> **Careful:** `copyWith(displayName: ...)` uses `??`, so it cannot *clear* a name. That is acceptable — nothing clears it — but do not add a clearing path without switching to a sentinel.

**Step 4: Extend the repository mapping**

In `user_preferences_repository_impl.dart`, add to `_toRow`:

```dart
        'display_name': preferences.displayName,
        'notify_envelope_threshold': preferences.notifyEnvelopeThreshold ? 1 : 0,
        'notify_salary': preferences.notifySalary ? 1 : 0,
        'notify_summary': preferences.notifySummary ? 1 : 0,
        'notify_needs_review': preferences.notifyNeedsReview ? 1 : 0,
        'envelope_warn_percent': preferences.envelopeWarnPercent,
```

and to `_fromRow`:

```dart
      displayName: row['display_name'] as String?,
      notifyEnvelopeThreshold:
          _asBool(row['notify_envelope_threshold'], fallback: true),
      notifySalary: _asBool(row['notify_salary'], fallback: true),
      notifySummary: _asBool(row['notify_summary'], fallback: true),
      notifyNeedsReview: _asBool(row['notify_needs_review'], fallback: true),
      envelopeWarnPercent:
          (row['envelope_warn_percent'] as num?)?.toInt() ?? 80,
```

**Step 5: Add setters to `PreferencesActions`**

```dart
  Future<void> setDisplayName(String? name) => _apply(
        (current) => current.copyWith(
          displayName: (name?.trim().isEmpty ?? true) ? null : name!.trim(),
        ),
      );

  Future<void> setNotifyEnvelopeThreshold({required bool enabled}) =>
      _apply((c) => c.copyWith(notifyEnvelopeThreshold: enabled));

  Future<void> setNotifySalary({required bool enabled}) =>
      _apply((c) => c.copyWith(notifySalary: enabled));

  Future<void> setNotifySummary({required bool enabled}) =>
      _apply((c) => c.copyWith(notifySummary: enabled));

  Future<void> setNotifyNeedsReview({required bool enabled}) =>
      _apply((c) => c.copyWith(notifyNeedsReview: enabled));
```

**Step 6: Run tests and analyze**

Run: `flutter test && flutter analyze lib`
Expected: All tests passed (151), 0 errors.

**Step 7: Commit**

```bash
git add lib/domain/entities/user_preferences.dart lib/data/repositories/user_preferences_repository_impl.dart lib/application/providers/preferences_providers.dart test/unit/domain/user_preferences_test.dart
git commit -m "feat: add display name and notification preferences"
```

---

## Task 4: Envelope alert-level persistence

**Files:**
- Modify: `lib/domain/repositories/envelope_repository.dart`
- Modify: `lib/data/repositories/envelope_repository_impl.dart`

`last_alert_level` is notification bookkeeping, not budget domain, so it stays **off** the `Envelope` entity and `EnvelopeModel`. Two narrow repository methods own it.

**Step 1: Add to the interface**

```dart
  /// The alert level already announced for an envelope this period.
  ///
  /// 0 = nothing announced, 80 = warned near budget, 100 = warned overspent.
  /// Stored per envelope, and envelopes are per budget period, so this resets
  /// naturally each month.
  Future<int> getAlertLevel(EnvelopeId id);

  /// Records the alert level announced for an envelope.
  Future<void> setAlertLevel(EnvelopeId id, int level);
```

**Step 2: Implement**

```dart
  @override
  Future<int> getAlertLevel(EnvelopeId id) async {
    final db = await _db;
    final rows = await db.query(
      'envelopes',
      columns: ['last_alert_level'],
      where: 'id = ?',
      whereArgs: [id.value],
      limit: 1,
    );
    if (rows.isEmpty) return 0;
    return (rows.first['last_alert_level'] as num?)?.toInt() ?? 0;
  }

  @override
  Future<void> setAlertLevel(EnvelopeId id, int level) async {
    final db = await _db;
    await db.update(
      'envelopes',
      {'last_alert_level': level},
      where: 'id = ?',
      whereArgs: [id.value],
    );
  }
```

**Step 3: Verify**

Run: `flutter analyze lib`
Expected: 0 errors. (No new test — these are thin passthroughs exercised in Task 5.)

**Step 4: Commit**

```bash
git add lib/domain/repositories/envelope_repository.dart lib/data/repositories/envelope_repository_impl.dart
git commit -m "feat: persist per-envelope alert level"
```

---

## Task 5: BudgetAlertEvaluator (pure logic)

This is the highest-value test in the plan. Getting it wrong means either notification spam or silence.

**Files:**
- Create: `lib/application/services/notifications/budget_alert_evaluator.dart`
- Create: `test/unit/application/budget_alert_evaluator_test.dart`

**Step 1: Write the failing test**

```dart
import 'package:flutter_test/flutter_test.dart';
import 'package:spendora/application/services/notifications/budget_alert_evaluator.dart';

void main() {
  group('evaluateBudgetAlert', () {
    BudgetAlertLevel? evaluate({
      required double usedPercentage,
      required int lastLevel,
      int warnPercent = 80,
    }) {
      return evaluateBudgetAlert(
        usedPercentage: usedPercentage,
        lastAnnouncedLevel: lastLevel,
        warnPercent: warnPercent,
      );
    }

    test('says nothing below the warning threshold', () {
      expect(evaluate(usedPercentage: 0, lastLevel: 0), isNull);
      expect(evaluate(usedPercentage: 79.9, lastLevel: 0), isNull);
    });

    test('warns on first crossing of the threshold', () {
      expect(evaluate(usedPercentage: 80, lastLevel: 0),
          BudgetAlertLevel.nearingBudget);
      expect(evaluate(usedPercentage: 95, lastLevel: 0),
          BudgetAlertLevel.nearingBudget);
    });

    test('does not repeat a warning already announced', () {
      expect(evaluate(usedPercentage: 85, lastLevel: 80), isNull);
      expect(evaluate(usedPercentage: 99, lastLevel: 80), isNull);
    });

    test('announces overspend even after a warning', () {
      expect(evaluate(usedPercentage: 100, lastLevel: 80),
          BudgetAlertLevel.overspent);
      expect(evaluate(usedPercentage: 140, lastLevel: 80),
          BudgetAlertLevel.overspent);
    });

    test('jumps straight to overspend when a single spend blows the budget', () {
      expect(evaluate(usedPercentage: 120, lastLevel: 0),
          BudgetAlertLevel.overspent);
    });

    test('does not repeat an overspend announcement', () {
      expect(evaluate(usedPercentage: 150, lastLevel: 100), isNull);
    });

    test('re-warns after a refund drops spending back below threshold', () {
      // Level is reset by the caller when usage falls; from 0 it warns again.
      expect(evaluate(usedPercentage: 60, lastLevel: 100), isNull);
      expect(evaluate(usedPercentage: 85, lastLevel: 0),
          BudgetAlertLevel.nearingBudget);
    });

    test('honours a custom warning percentage', () {
      expect(evaluate(usedPercentage: 55, lastLevel: 0, warnPercent: 50),
          BudgetAlertLevel.nearingBudget);
      expect(evaluate(usedPercentage: 55, lastLevel: 0, warnPercent: 90),
          isNull);
    });

    test('an unbudgeted envelope never warns', () {
      // usedPercentage is 0 when totalBudget is zero, per Envelope.usedPercentage
      expect(evaluate(usedPercentage: 0, lastLevel: 0), isNull);
    });
  });

  group('resetLevelFor', () {
    test('clears the level once usage falls back under the threshold', () {
      expect(resetLevelFor(usedPercentage: 10, warnPercent: 80), 0);
      expect(resetLevelFor(usedPercentage: 79, warnPercent: 80), 0);
    });

    test('keeps the level while usage is still high', () {
      expect(resetLevelFor(usedPercentage: 85, warnPercent: 80), isNull);
      expect(resetLevelFor(usedPercentage: 120, warnPercent: 80), isNull);
    });
  });
}
```

**Step 2: Run test to verify it fails**

Run: `flutter test test/unit/application/budget_alert_evaluator_test.dart`
Expected: FAIL — cannot resolve `budget_alert_evaluator.dart`.

**Step 3: Write minimal implementation**

```dart
/// How far past its budget an envelope has gone.
enum BudgetAlertLevel {
  /// Reached the warning threshold but still within budget.
  nearingBudget(80),

  /// Spent its whole budget or more.
  overspent(100);

  const BudgetAlertLevel(this.storedLevel);

  /// Value persisted in `envelopes.last_alert_level`.
  final int storedLevel;
}

/// Decides whether an envelope's spending warrants an alert.
///
/// Returns null when nothing should be announced — either usage is below the
/// threshold, or this level was already announced. Announcing on every spend
/// above the threshold would mean a notification per transaction.
BudgetAlertLevel? evaluateBudgetAlert({
  required double usedPercentage,
  required int lastAnnouncedLevel,
  required int warnPercent,
}) {
  if (usedPercentage >= 100) {
    return lastAnnouncedLevel >= 100 ? null : BudgetAlertLevel.overspent;
  }

  if (usedPercentage >= warnPercent) {
    return lastAnnouncedLevel >= BudgetAlertLevel.nearingBudget.storedLevel
        ? null
        : BudgetAlertLevel.nearingBudget;
  }

  return null;
}

/// The level to store when usage has fallen back below the threshold, or null
/// to leave the stored level alone.
///
/// Clearing it lets a refund followed by fresh spending warn again.
int? resetLevelFor({
  required double usedPercentage,
  required int warnPercent,
}) {
  return usedPercentage < warnPercent ? 0 : null;
}
```

**Step 4: Run test to verify it passes**

Run: `flutter test test/unit/application/budget_alert_evaluator_test.dart`
Expected: PASS (12 tests).

**Step 5: Commit**

```bash
git add lib/application/services/notifications/budget_alert_evaluator.dart test/unit/application/budget_alert_evaluator_test.dart
git commit -m "feat: add pure budget alert threshold evaluator"
```

---

## Task 6: NotificationService interface and fake

**Files:**
- Create: `lib/application/services/notifications/app_notification.dart`
- Create: `lib/application/services/notifications/notification_service.dart`
- Create: `lib/application/services/notifications/fake_notification_service.dart`

**Step 1:** Define the message value type.

`app_notification.dart`:

```dart
/// Android channel an alert belongs to.
///
/// Separate channels let the user mute one category in system settings
/// instead of silencing the whole app.
enum NotificationChannelId {
  budgetAlerts('budget_alerts', 'Budget alerts',
      'Envelopes nearing or exceeding their budget'),
  income('income', 'Income', 'Salary and other deposits'),
  review('review', 'Needs review', 'Imported transactions to categorize'),
  summaries('summaries', 'Summaries', 'Weekly and monthly recaps');

  const NotificationChannelId(this.id, this.title, this.description);

  final String id;
  final String title;
  final String description;
}

/// One alert to deliver.
class AppNotification {
  final int id;
  final NotificationChannelId channel;
  final String title;
  final String body;

  /// Route to open when tapped, e.g. `/transactions/review`.
  final String? deepLink;

  const AppNotification({
    required this.id,
    required this.channel,
    required this.title,
    required this.body,
    this.deepLink,
  });
}
```

**Step 2:** Define the interface.

`notification_service.dart`:

```dart
import 'app_notification.dart';

/// Delivers local notifications.
///
/// An interface so tests can assert which alerts would fire without the
/// platform plugin.
abstract class NotificationService {
  /// Creates channels and initializes the plugin. Safe to call repeatedly.
  Future<void> init();

  /// Asks for notification permission. Returns false if denied.
  Future<bool> requestPermission();

  /// Shows an alert now.
  Future<void> show(AppNotification notification);

  /// Schedules a repeating weekly alert.
  Future<void> scheduleWeekly(
    AppNotification notification, {
    required int weekday,
    required int hour,
  });

  /// Schedules a repeating monthly alert on a given day of the month.
  Future<void> scheduleMonthly(
    AppNotification notification, {
    required int dayOfMonth,
    required int hour,
  });

  /// Cancels a scheduled or shown alert by id.
  Future<void> cancel(int id);
}
```

**Step 3:** Add the fake used by tests.

`fake_notification_service.dart`:

```dart
import 'app_notification.dart';
import 'notification_service.dart';

/// Records alerts instead of delivering them.
class FakeNotificationService implements NotificationService {
  final List<AppNotification> shown = [];
  final List<AppNotification> scheduled = [];
  final List<int> cancelled = [];
  bool permissionGranted = true;
  bool initialized = false;

  @override
  Future<void> init() async => initialized = true;

  @override
  Future<bool> requestPermission() async => permissionGranted;

  @override
  Future<void> show(AppNotification notification) async =>
      shown.add(notification);

  @override
  Future<void> scheduleWeekly(
    AppNotification notification, {
    required int weekday,
    required int hour,
  }) async =>
      scheduled.add(notification);

  @override
  Future<void> scheduleMonthly(
    AppNotification notification, {
    required int dayOfMonth,
    required int hour,
  }) async =>
      scheduled.add(notification);

  @override
  Future<void> cancel(int id) async => cancelled.add(id);
}
```

**Step 4:** Verify and commit.

Run: `flutter analyze lib`
Expected: 0 errors.

```bash
git add lib/application/services/notifications/
git commit -m "feat: add notification service interface and fake"
```

---

## Task 7: Real notification service

**Files:** Create `lib/application/services/notifications/local_notification_service.dart`

Implement `NotificationService` with `flutter_local_notifications`:

- `init()`: `AndroidInitializationSettings('@mipmap/ic_launcher')`, initialize the plugin, then create one `AndroidNotificationChannel` per `NotificationChannelId` value (importance `defaultImportance`, except `summaries` which uses `low`). Call `tz.initializeTimeZones()` and set the local location before any scheduling.
- `requestPermission()`: on Android, `resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()?.requestNotificationsPermission()`; treat null as false.
- `show()`: `plugin.show(id, title, body, details, payload: deepLink)`.
- `scheduleWeekly` / `scheduleMonthly`: `zonedSchedule` with `matchDateTimeComponents: DateTimeComponents.dayOfWeekAndTime` and `DateTimeComponents.dayOfMonthAndTime` respectively, `androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle` (exact alarms need a special permission and are not warranted here).

> Consult the resolved package version's API before writing this — `flutter_local_notifications` renamed permission and schedule-mode parameters across majors. If a symbol does not exist, check the installed package source under `~/AppData/Local/Pub/Cache/hosted/pub.dev/flutter_local_notifications-*/` rather than guessing.

**Verify:** `flutter analyze lib` → 0 errors. Then commit.

---

## Task 8: Threshold alerts in EnvelopeSpendSync

**Files:**
- Modify: `lib/application/services/budget/envelope_spend_sync.dart`
- Modify: `lib/application/providers/repository_providers.dart`
- Create: `test/unit/application/envelope_spend_sync_alerts_test.dart`

`EnvelopeSpendSync.sync()` already recomputes an envelope's spend after every change, from both manual entry and ingestion. Alerts hook in there so one integration point covers every path.

**Step 1: Write the failing test** using `FakeNotificationService` plus in-memory fake repositories. Assert:

- crossing 80% produces exactly one `budgetAlerts` notification naming the envelope
- a second sync at 85% produces no further notification
- crossing 100% produces an overspent notification
- with `notifyEnvelopeThreshold: false`, nothing is shown

**Step 2:** Run it; expect failure (`onAlert` parameter missing).

**Step 3: Implement.** Add an optional injected callback so the sync service keeps no notification dependency:

```dart
  /// Called when a spend change warrants an alert. Optional so tests and the
  /// background isolate can opt out.
  final Future<void> Function(Envelope envelope, BudgetAlertLevel level)?
      onAlert;
```

At the end of `sync()`, after `updateSpentAmount`:

```dart
    final notifier = onAlert;
    if (notifier == null) return;

    final updated = await _envelopeRepository.getById(envelopeId);
    if (updated == null) return;

    final lastLevel = await _envelopeRepository.getAlertLevel(envelopeId);
    final warnPercent = warnPercentProvider?.call() ?? 80;

    final level = evaluateBudgetAlert(
      usedPercentage: updated.usedPercentage,
      lastAnnouncedLevel: lastLevel,
      warnPercent: warnPercent,
    );

    if (level != null) {
      await _envelopeRepository.setAlertLevel(envelopeId, level.storedLevel);
      await notifier(updated, level);
      return;
    }

    // Spending fell back under the threshold — allow a future warning.
    final reset = resetLevelFor(
      usedPercentage: updated.usedPercentage,
      warnPercent: warnPercent,
    );
    if (reset != null && reset != lastLevel) {
      await _envelopeRepository.setAlertLevel(envelopeId, reset);
    }
```

**Step 4:** Run tests; expect PASS. **Step 5:** Wire the real callback in `envelopeSpendSyncProvider`, reading `notifyEnvelopeThreshold` and `envelopeWarnPercent` from preferences and `genericNotifications` for the body text. **Step 6:** `flutter test && flutter analyze lib`. **Step 7:** Commit.

---

## Task 9: needsReview count in batch results

**Files:**
- Modify: `lib/application/services/message_ingestion/message_ingestion_service.dart`
- Create: `test/unit/application/batch_ingestion_result_test.dart`

`BatchIngestionResult` currently exposes `successful/skipped/duplicates/failed` but **not** how many landed in review, which the background scan needs for its aggregate alert.

**Step 1:** Test that a batch containing two low-confidence messages reports `needsReview == 2`.
**Step 2:** Run; expect failure.
**Step 3:** Add `final int needsReview;` to `BatchIngestionResult` (constructor + default 0), and in `processBatch` increment it inside the `case IngestionSuccess()` branch when `result.needsReview` is true.
**Step 4:** Run; expect PASS. **Step 5:** Commit.

---

## Task 10: Salary alert on ingestion

**Files:** Modify `lib/application/providers/message_ingestion_providers.dart`, `lib/application/services/message_ingestion/message_ingestion_service.dart`

Salary is already classified correctly (that was a real bug fixed earlier — `_isSalary` sat behind the generic `credited` pattern). `_parseSalary` sets `merchantRaw: 'Salary'` and `metadata: {'income_type': 'salary'}`.

Add an optional `onSalaryDetected` callback to `MessageIngestionService`, invoked in `processMessage` when `classification == MessageClassification.salary` and the transaction was created (not a duplicate). Wire it in the provider to show:

- title: `Salary received`
- body (detail): `E£35,000.00 received — tap to fund your envelopes.`
- body (generic): `A deposit was recorded — tap to allocate it.`
- deepLink: `/envelopes`

Dedup is inherent: a re-scanned message is caught by `_checkDuplicate` on `sourceHash`.

**Verify** with a unit test asserting the callback fires once for a salary message and not for a purchase. Commit.

---

## Task 11: Scheduled summaries

**Files:** Create `lib/application/services/notifications/summary_scheduler.dart`

A `SummaryScheduler` with `Future<void> reschedule()` that cancels and re-registers:

- **Weekly** — id 1001, `summaries`, Sunday 18:00: `"E£1,240 spent this week"` built from `InsightsService.getSpendingSummary(startDate: …, endDate: …)`. Because the body must be computed *at fire time* and `zonedSchedule` needs static text, schedule generic copy (`"Your weekly summary is ready"`, deepLink `/insights`) rather than embedding stale figures. Note this in a comment.
- **Month start** — id 1002, `summaries`, day 1 at 09:00: `"New budget month — allocate your envelopes"`, deepLink `/envelopes`.

Call `reschedule()` after onboarding completes and on app start when `notifySummary` is true; cancel both ids when it is false.

**Verify** with a test using `FakeNotificationService` asserting two scheduled entries when enabled and two cancels when disabled. Commit.

---

## Task 12: Background scan job

**Files:**
- Create: `lib/application/services/background/scan_job.dart`
- Create: `test/unit/application/scan_job_test.dart`

**Step 1:** Write the job body as a plain testable function, independent of WorkManager:

```dart
/// Runs one background ingestion sweep and returns the alert to show, if any.
///
/// Pure orchestration with injected dependencies so it can be tested without
/// WorkManager or a real isolate.
Future<AppNotification?> runScanJob({
  required SmsInboxReader reader,
  required MessageIngestionService ingestion,
  required bool notifyNeedsReview,
  required bool genericContent,
}) async { … }
```

Behaviour to test:
- returns null when the scan finds nothing
- returns null when `notifyNeedsReview` is false, even with results
- returns **one** notification reading `3 transactions need review` when three land in review — never one per transaction
- generic content omits amounts and merchant names
- an `SmsReadException` (permission revoked) returns null rather than throwing

**Step 2:** Run; expect failure. **Step 3:** Implement. **Step 4:** Run; expect PASS. **Step 5:** Commit.

---

## Task 13: WorkManager registration

**Files:** Create `lib/application/services/background/background_scan.dart`; modify `lib/main.dart`

- `@pragma('vm:entry-point')` top-level `callbackDispatcher` that calls `Workmanager().executeTask`.
- Inside the task: `DartPluginRegistrant.ensureInitialized()`, then build a fresh `DatabaseProvider`, repositories, and `LocalNotificationService` — **the UI isolate's Riverpod container is unreachable here.**
- Register from `main()` **only on Android** (`Platform.isAndroid`): `Workmanager().registerPeriodicTask('spendora-scan', 'scan', frequency: Duration(hours: 1), existingWorkPolicy: ExistingWorkPolicy.keep)`.

**Two-isolate database risk — address explicitly, do not assume it works:**

1. In `DatabaseProvider._onOpen`, add `PRAGMA journal_mode = WAL` and `PRAGMA busy_timeout = 5000` so concurrent connections queue instead of failing.
2. Skip the sweep when the app is foregrounded. Simplest reliable signal: have the UI write a `last_foreground_at` timestamp and have the job bail if it is under a minute old.

**Verification is mandatory here.** Force a run and confirm no lock errors:

```bash
export MSYS_NO_PATHCONV=1
adb logcat -c
# with the app open, then backgrounded
adb logcat -d | grep -iE "database is locked|SQLiteDatabase|not a database"
```
Expected: no matches.

Commit.

---

## Task 14: Logo plumbing

**Files:**
- Create: `lib/presentation/widgets/spendora_logo.dart`
- Create: `assets/icon/.gitkeep`
- Modify: `pubspec.yaml` (assets + `flutter_launcher_icons` config)

`SpendoraLogo` renders `assets/icon/spendora.png` at a given size with `errorBuilder` falling back to `Icon(Icons.account_balance_wallet, color: AppColors.primary)`, so the flow builds and tests before the artwork exists.

`pubspec.yaml`:

```yaml
flutter:
  uses-material-design: true
  assets:
    - assets/icon/

flutter_launcher_icons:
  image_path: "assets/icon/spendora.png"
  android: true
  ios: true
  adaptive_icon_background: "#0D9488"
  adaptive_icon_foreground: "assets/icon/spendora.png"
  remove_alpha_ios: true
```

Once the user supplies `assets/icon/spendora.png` (1024×1024): `dart run flutter_launcher_icons`. **Do not run it before the file exists** — it fails on a missing image. Note in the commit message that icon generation is pending the asset.

---

## Task 15: Startup gate and database error screen

**Files:** Modify `lib/main.dart`, `lib/presentation/navigation/app_router.dart`; create `lib/presentation/screens/onboarding/onboarding_screen.dart`, `lib/presentation/screens/error/database_error_screen.dart`

- `main()` becomes: `ensureInitialized` → orientations → **load preferences** → `runApp` with `userPreferencesProvider` overridden by the loaded value.
- Wrap the load in `try/catch`. On `DatabaseKeyUnavailableException` (or any open failure) run `DatabaseErrorScreen`, which explains that data cannot be decrypted and offers **Reset app data** → `DatabaseProvider.instance.destroyDatabase()` then restart. This finally surfaces the failure the encryption bug used to hide behind empty screens.
- Router: add `/onboarding` outside the shell, plus a `redirect` sending everything to `/onboarding` while `onboardingCompleted` is false, and away from it once true.

**Verify on emulator:** `adb shell pm clear com.spendora.spendora` then launch → onboarding appears, not Home. Commit.

---

## Task 16: Onboarding step 1 — Welcome

**Files:** Create `lib/presentation/screens/onboarding/steps/welcome_step.dart`; test `test/widget/presentation/onboarding/welcome_step_test.dart`

A shared `OnboardingScaffold` (page indicator, Back/Next, Skip) hosts all four steps in a `PageView`. Step 1: `SpendoraLogo`, "Spendora", one line on envelope budgeting, optional name `TextFormField`.

Widget test: entering "Ahmed" and tapping Next calls `setDisplayName('Ahmed')`; leaving it empty stores null and still advances.

Commit.

---

## Task 17: Onboarding step 2 — Envelopes

**Files:** Create `lib/presentation/screens/onboarding/steps/envelopes_step.dart`; test alongside

Renders `DefaultEnvelopes.defaults` (already in the domain layer, currently unused) as selectable tiles using `envelopeIconData` for icons. Pre-check Groceries, Fuel, Dining, Bills, Home, Medical. Each checked row reveals an amount field; show a running total.

On Next, create each via `EnvelopeActions.create` so the user lands on a populated Home.

Widget test: two selected envelopes with amounts produce exactly two `create` calls with the right names and minor-unit amounts; selecting none skips cleanly.

Commit.

---

## Task 18: Onboarding steps 3 and 4 — SMS and alerts

**Files:** Create `steps/messages_step.dart`, `steps/alerts_step.dart`

- **Step 3:** explains on-device parsing, "Grant SMS access" via the existing `SmsPermissionService`, and a Skip. Show the granted state if already allowed. On iOS, replace with the share-extension explanation — there is no SMS access on iOS.
- **Step 4:** four alert toggles bound to the new preferences, plus the `genericNotifications` privacy toggle, then `requestPermission()`. Denial must degrade silently — record the preferences and continue.

Finishing calls `completeOnboarding()`, `SummaryScheduler.reschedule()`, and navigates to `/`.

Commit.

---

## Task 19: Home greeting with the user's name

**Files:** Modify `lib/presentation/screens/home/home_screen.dart`

`_getGreeting()` becomes name-aware: `"Good evening, Ahmed"` when `displayName` is set, unchanged otherwise. Read via `ref.watch(userPreferencesProvider).valueOrNull`.

Also add a **Name** row to Settings so it can be changed later. Commit.

---

## Task 20: Full verification

**Step 1: Quality gates**

```bash
cd /d/Spendora
flutter test          # expect: All tests passed (~175)
flutter analyze lib   # expect: 0 errors
```

**Step 2: Migration on a real upgrade — the important one.** Install the *previous* build first so a v1 database exists with data, then install the new build over it and confirm the data survives.

```bash
export MSYS_NO_PATHCONV=1
# with the pre-migration APK installed and demo data loaded:
adb install -r build/app/outputs/flutter-apk/app-debug.apk
adb logcat -c && adb shell am start -n com.spendora.spendora/.MainActivity
adb logcat -d | grep -iE "Upgrading database|not a database|no such column"
```
Expected: `Upgrading database from 1 to 2`, and **no** `no such column` or `not a database`. Confirm envelopes and transactions still show their previous figures.

**Step 3: Onboarding on a clean install**

```bash
adb shell pm clear com.spendora.spendora
adb shell am start -n com.spendora.spendora/.MainActivity
```
Walk all four steps; confirm Home is populated and greets by name.

**Step 4: Cold-restart persistence** — force-stop and relaunch five times; expect 0 `not a database` and intact data. This is the regression guard for the concurrency fix.

**Step 5: Threshold alert end to end** — add an expense pushing an envelope past 80%; confirm exactly one notification, and that a second expense produces none until 100% is crossed.

**Step 6: Notification permission and the release permission set**

The `POST_NOTIFICATIONS` prompt must actually appear during onboarding step 4. Until Task 18 it appeared nowhere, and on Android 13+ that meant every notification the subsystem produced was dropped with no exception and nothing in a log. Verify the grant, then verify a denial still lands the user on Home.

```bash
adb shell dumpsys package com.spendora.spendora | grep -A2 POST_NOTIFICATIONS
```

Then confirm the release APK's permission set against the privacy claim:

```bash
flutter build apk --release
aapt dump permissions build/app/outputs/flutter-apk/app-release.apk
```

Expected, and **no `INTERNET`**: `READ_SMS`, `RECEIVE_BOOT_COMPLETED`, `POST_NOTIFICATIONS`, `VIBRATE`, `USE_BIOMETRIC`, `FOREGROUND_SERVICE`, `FOREGROUND_SERVICE_SHORT_SERVICE`, `WAKE_LOCK`, `ACCESS_NETWORK_STATE`.

A debug merged manifest *does* contain `INTERNET`, which looks alarming and is not: Flutter's tooling injects it through `android/app/src/debug/AndroidManifest.xml` and `src/profile/` so the tool can attach for hot reload. Neither source set is part of a release build. `ACCESS_NETWORK_STATE` and `WAKE_LOCK` come from `androidx.work` by way of `workmanager_android`; the first only reads connectivity state and grants no network access, and without `INTERNET` the app cannot open a socket regardless. So the local-only claim holds in release — but it holds by inheritance from three transitive manifests, which is exactly the kind of thing that changes under you when a dependency is bumped. Re-run this check before every release.

**Step 7: Commit**

```bash
git add -A
git commit -m "test: verify onboarding, migration, and alerts on device"
```

---

## Risks to watch while implementing

- **Two isolates, one encrypted DB** (Task 13) — the biggest one. Verify, do not assume.
- **`flutter_local_notifications` API drift** (Task 7) — read the installed package source rather than recalling parameter names.
- **OEM battery managers** delay or kill periodic work; alerts are best-effort. Do not write UI copy promising timeliness.
- **compileSdk mismatch** — `android-37.0` is installed but Gradle resolves `android-37`; a package demanding SDK 37 will fail the build. Report rather than installing SDKs unprompted.
- **`copyWith` cannot clear `displayName`** (Task 3) — fine today; revisit if a "remove name" affordance is ever added.
