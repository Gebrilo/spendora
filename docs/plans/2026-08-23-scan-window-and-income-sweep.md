# Scan Window & Income Sweep Implementation Plan

> **For Claude:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task.

**Goal:** Make the SMS scan window a user setting instead of a hardcoded 90 days, and make money that arrives but is never put in an envelope get banked to savings when the budget cycle closes.

**Architecture:** Two independent halves that share no code. Part A (Tasks 1–6) threads a new `UserPreferences.scanLookbackDays` through a schema migration, the repository, `SmsScanConfig`, the two scanning call sites, and the Bank Messages screen. Part B (Tasks 7–9) extracts the `unallocatedMoneyProvider` arithmetic into a pure top-level function so `BudgetCycleService._closeCycle` can bank the same figure Home displays, then stops flagging every salary for review. Tasks 1–6 and 7–9 can be done in either order; within each half the order is fixed.

**Tech Stack:** Flutter / Dart, Riverpod (`Provider`, `FutureProvider`), sqflite with SQLCipher, Equatable domain entities, `flutter_test`.

**Design doc:** `docs/plans/2026-08-23-scan-window-and-income-sweep-design.md`. Read it before starting — it records *why* each rule is what it is, and the reasoning is not repeated here.

---

## Before you start: two corrections to the design doc

The design was written from a survey; two details were wrong and this plan supersedes it. **Task 10 fixes the doc.**

1. **The background call site is `scan_job.dart:86`, not `scan_task.dart:467`.** `runScanJob` calls `ingestion.scanSmsInbox(reader)` with no config at all. `scan_task.dart:467` is `ObservedIngestionService`'s override, which only forwards whatever it is given. Good news: `runBackgroundSweep` (`scan_task.dart:343`) already receives a `UserPreferences preferences` argument, so no new plumbing is needed — see Task 5.

2. **`test/unit/application/unallocated_money_test.dart` already exists**, with 10 tests written against `unallocatedMoneyProvider`. Task 7 is therefore an *extraction* that must keep those 10 green, not a new file.

---

## Conventions this codebase holds you to

Read these once. Violating them is the most likely way a task gets rejected in review.

- **The five-places rule.** `UserPreferences.defaults()` carries a doc comment listing five places every preference default is restated: the domain constructor, the SQL `DEFAULT` in `DatabaseProvider._onCreate`, the `DEFAULT` on the `ALTER TABLE` in `migrations.dart`, the `UPDATE` in `DatabaseProvider.deleteAllData`, and the per-column fallback in `UserPreferencesRepositoryImpl._fromRow`. **Change one, change all five.** Tasks 1–3 walk all five.
- **A shared column constant beats a remembered comment.** `reportedBalanceColumn`, `sweepTargetColumn` and `openingBalanceColumn` in `migrations.dart` are `const String`s interpolated into *both* the migration and `_onCreate`, so the two cannot drift. Do the same for the new column. Do not copy the `-- v2: mirrors the ALTERs` comment pattern; that one relies on a human remembering.
- **Null is "not known" and is never coalesced to zero.** `deriveUnallocatedMoney` returns `Money?`, null when there is no active account. Every caller must decide what to show or do for null. In Task 8 this means: sweep nothing from the pool. (This rule used to be anchored to `totalAccountBalanceProvider`, which Task 7 deleted once the extraction left it with no readers.)
- **Tests state what they prove and what they do not.** Look at the header comment in `unallocated_money_test.dart` for the house style: a paragraph on what the tests establish, and a paragraph on what they deliberately leave to another file.
- **Commit messages are sentences about behaviour, in the imperative, with no `feat:`/`fix:` prefix.** Look at `git log --oneline -10`: "Let an account be deleted, and give its balance somewhere to move". Match that. Each task below gives you one.

**Commands** (run from `D:\Spendora`):

```bash
flutter test test/unit/path/to/file.dart          # one file
flutter test test/unit/path/to/file.dart --plain-name 'exact test name'
flutter test                                       # whole suite
flutter analyze                                    # must end with "No issues found!"
```

**Baseline, measured on `feat/sms-transaction-direction` at commit `2a2ffc9`:**

- **831 tests passing**, 0 failing. (An earlier draft of this plan said 743; that figure came from a design doc written weeks ago and the suite has grown since.)
- **`flutter analyze` reports 92 issues: 80 info and 12 WARNINGS, zero errors.** An earlier version of this line claimed "zero errors or warnings"; that was wrong — the grep behind it silently missed the warning lines, and two implementers caught the error independently before it was corrected here.

  The 12 warnings are 9 `unused_local_variable` (`insights_service.dart:59`, `envelope_repository_impl.dart:138`, `import_messages_screen.dart` ×4, `ios_setup_screen.dart:15`, two integration tests) and 3 `unused_import` (`transaction_providers.dart:4`, `message_source.dart:3`, and one more). The 80 info are `prefer_initializing_formals` (30), `deprecated_member_use` (25), `unnecessary_underscores` (13), `dangling_library_doc_comments` (11), plus one unnecessary import.

  Two of these sit in files this plan touches, so expect to see them and leave them alone: `message_source.dart:3` (Task 4) and `import_messages_screen.dart` ×4 (Task 6).

**So the analyzer gate is "no *new* issues", not "No issues found!".** Do not clean up pre-existing lint as part of a task — it buries the diff under unrelated churn and makes the review meaningless. If a task's own code trips a lint, fix that one. If you think the backlog is worth clearing, say so at the end and it will be scheduled separately.

Confirm the baseline before Task 1. If the tree is already red, stop and say so rather than building on it.

---

# Part A — the scan window

## Task 1: `scanLookbackDays` on the domain entity

**Files:**
- Modify: `lib/domain/entities/user_preferences.dart`
- Test: `test/unit/domain/user_preferences_test.dart`

**Step 1: Write the failing tests**

Append a new group to `test/unit/domain/user_preferences_test.dart`:

```dart
  group('UserPreferences scan lookback', () {
    test('defaults to 90 days, which is what the app scanned before it was '
        'configurable', () {
      expect(UserPreferences.defaults().scanLookbackDays, 90);
    });

    test('range constants are the documented 1 to 730', () {
      expect(UserPreferences.minScanLookbackDays, 1);
      expect(UserPreferences.maxScanLookbackDays, 730);
    });

    test('copyWith replaces the window', () {
      final updated = UserPreferences.defaults().copyWith(scanLookbackDays: 30);

      expect(updated.scanLookbackDays, 30);
    });

    test('copyWith does not clamp, so a bad stored value stays diagnosable', () {
      // Same rule envelopeWarnPercent follows: the entity reports what it was
      // given, and the clamp happens where the value is used.
      expect(
        UserPreferences.defaults().copyWith(scanLookbackDays: 5000)
            .scanLookbackDays,
        5000,
      );
    });

    test('the window takes part in equality', () {
      final at = DateTime(2026, 8, 23);

      expect(
        UserPreferences(updatedAt: at, scanLookbackDays: 30),
        isNot(UserPreferences(updatedAt: at, scanLookbackDays: 60)),
      );
    });
  });
```

**Step 2: Run them to verify they fail**

```bash
flutter test test/unit/domain/user_preferences_test.dart
```
Expected: FAIL to *compile*, with `The getter 'scanLookbackDays' isn't defined for the class 'UserPreferences'`. A compile failure is a legitimate red here — the field does not exist yet.

**Step 3: Add the field**

In `lib/domain/entities/user_preferences.dart`, five edits:

(a) The field, placed next to `firstDayOfBudgetMonth` since both describe how the app reads the calendar:

```dart
  /// How many days of SMS history a scan reads.
  ///
  /// Was a hardcoded 90 in four places (`SmsScanConfig`, `SmsInboxReader`, and
  /// the prose on the import screen). 90 remains the default so an existing
  /// install behaves exactly as it did until the user changes it.
  ///
  /// Not clamped here. A row written by an older build, or edited by hand, is
  /// read back verbatim so the bad value stays diagnosable — the same rule
  /// [envelopeWarnPercent] follows. [SmsScanConfig.fromPreferences] clamps at
  /// the point of use, which is also the only place a bad value could do harm.
  final int scanLookbackDays;
```

(b) Constructor parameter, `this.scanLookbackDays = 90,` immediately after `this.firstDayOfBudgetMonth = 1,`.

(c) The range constants, beside the existing warn-percent pair:

```dart
  /// Lowest accepted [scanLookbackDays]. Zero or negative would make
  /// `DateTime.now().subtract(...)` ask for messages from the future.
  static const int minScanLookbackDays = 1;

  /// Highest accepted [scanLookbackDays]. Two years, matching the deliberately
  /// wide window `MisparsedAmountRepair` uses for its one-off pass — there is
  /// no reason for a routine scan to reach further back than the widest repair.
  static const int maxScanLookbackDays = 730;
```

(d) `copyWith`: add `int? scanLookbackDays,` to the parameter list and
`scanLookbackDays: scanLookbackDays ?? this.scanLookbackDays,` to the returned constructor.

(e) `normalized()`: add `scanLookbackDays: scanLookbackDays,` — pass it through **unchanged**. `normalized()` exists to repair `envelopeWarnPercent` only; the lookback is clamped at the point of use instead, because unlike a warn percent an out-of-range window is harmless until something builds a query from it.

(f) `props`: add `scanLookbackDays,` after `firstDayOfBudgetMonth,`.

**Step 4: Run to verify they pass**

```bash
flutter test test/unit/domain/user_preferences_test.dart
```
Expected: PASS, including the pre-existing `copies every field through unchanged while clamping the percent` test — which asserts field-by-field, so it will catch a missed `normalized()` line.

**Step 5: Commit**

```bash
git add lib/domain/entities/user_preferences.dart test/unit/domain/user_preferences_test.dart
git commit -m "Give the scan window a home in preferences"
```

---

## Task 2: Schema v7

**Files:**
- Modify: `lib/data/datasources/migrations.dart`
- Modify: `lib/data/datasources/database_provider.dart:34` (`_databaseVersion`), the `user_preferences` `CREATE TABLE` (~line 308), and the `deleteAllData` `UPDATE` (~line 437)
- Test: `test/unit/data/migrations_test.dart`

**Step 1: Write the failing tests**

Append to `test/unit/data/migrations_test.dart`, following the shape of the existing v6 group:

```dart
  group('v7 — the scan lookback window', () {
    test('upgrading from v6 adds the scan-lookback column', () {
      final statements = migrationStatements(from: 6, to: 7);

      expect(statements, hasLength(1));
      expect(statements.single, contains('ALTER TABLE user_preferences'));
      expect(statements.single, contains('scan_lookback_days'));
    });

    test('the scan-lookback column is the one _onCreate uses', () {
      // Shared constant, not a remembered comment: a fresh install and an
      // upgraded one cannot describe the column differently.
      expect(migrationStatements(from: 6, to: 7).single,
          endsWith(scanLookbackColumn));
    });

    test('the window is NOT NULL and defaults to the 90 days the app already '
        'scanned', () {
      // There is no "unset" state to represent: every install scans some
      // window. A NULL would have to be read as 90 at every use anyway.
      expect(scanLookbackColumn, contains('NOT NULL'));
      expect(scanLookbackColumn, contains('DEFAULT 90'));
    });

    test('stopping at v6 does not apply the v7 column', () {
      expect(
        migrationStatements(from: 5, to: 6).join(' '),
        isNot(contains('scan_lookback_days')),
      );
    });

    test('a v1 database is taken all the way to v7 in one pass', () {
      final statements = migrationStatements(from: 1, to: 7);

      expect(statements.first, contains('display_name'));
      expect(statements.last, contains('scan_lookback_days'));
    });
  });
```

**Step 2: Run to verify they fail**

```bash
flutter test test/unit/data/migrations_test.dart
```
Expected: FAIL to compile — `Undefined name 'scanLookbackColumn'`.

**Step 3: Write the migration**

In `lib/data/datasources/migrations.dart`, after the v6 block:

```dart
/// The column introduced in version 7, shared with `_onCreate` as [_v4]'s is.
///
/// `NOT NULL DEFAULT 90` on purpose. Unlike the nullable columns above there is
/// no "unset" state to represent: every install scans *some* window of SMS
/// history, and 90 days is the window every install scanned before this was
/// configurable. A NULL would have to be read as 90 at every use anyway.
///
/// 90 rather than something shorter so that upgrading changes nothing the user
/// can see until they choose to change it.
const scanLookbackColumn = 'scan_lookback_days INTEGER NOT NULL DEFAULT 90';

const _v7 = <String>[
  'ALTER TABLE user_preferences ADD COLUMN $scanLookbackColumn',
];
```

And extend the dispatcher:

```dart
  if (from < 7 && to >= 7) statements.addAll(_v7);
```

**Step 4: Mirror it into the three other places**

`lib/data/datasources/database_provider.dart`:

(a) Line 34: `static const int _databaseVersion = 7;`

(b) In the `user_preferences` `CREATE TABLE`, after the `envelope_warn_percent` line — note the comma that must be added to the line above it:

```sql
        envelope_warn_percent INTEGER NOT NULL DEFAULT 80,
        -- v7
        $scanLookbackColumn
```

(c) In `deleteAllData`'s `UPDATE user_preferences SET`, after `envelope_warn_percent = 80,`:

```sql
          scan_lookback_days = 90,
```

That is places 2, 3 and 4 of the five-places rule; Task 1 did place 1 and Task 3 does place 5.

**Step 5: Run to verify they pass**

```bash
flutter test test/unit/data/migrations_test.dart
```
Expected: PASS.

**Step 6: Commit**

```bash
git add lib/data/datasources/migrations.dart lib/data/datasources/database_provider.dart test/unit/data/migrations_test.dart
git commit -m "Carry the scan window into the schema"
```

---

## Task 3: The repository round-trip, against a real database

> **Rewritten mid-execution.** The original Task 3 told the implementer to write a round-trip test *and* not to make `_fromRow` public. Both are impossible together, and measurement showed why: `preferences_actions_test.dart` uses a fake repository and never touches `_toRow`/`_fromRow`, so **the column mapping for all 17 preference columns is untested anywhere**, and both methods are private. Two reviewers independently said the round-trip is the only thing that would notice a dropped column.
>
> The user chose to resolve it by adding **`sqflite_common_ffi`** — an in-memory SQLite that runs the real SQL. This has been named as the right fix in three separate design records (`2026-08-22-budget-cycle-and-sweep.md` item 4, the reconciliation note in the parsing plan, and the header of `migrations.dart` itself) and deferred each time. It is being paid down here.
>
> The user also chose to fix, in this task, a pre-existing bug the Task 2 implementer spotted: **`deleteAllData` does not reset `sweep_target_envelope_id`**, so a nominated sweep target survives "Erase All Data". Confirmed by grep — the v5 column is absent from that `UPDATE`. Same silent-omission class the five-places rule exists to prevent.

**Files:**
- Modify: `pubspec.yaml` — add `sqflite_common_ffi` to `dev_dependencies`
- Modify: `lib/data/repositories/user_preferences_repository_impl.dart` — `_toRow` and `_fromRow`
- Modify: `lib/data/datasources/database_provider.dart` — the `deleteAllData` `UPDATE`
- Create: `test/unit/data/user_preferences_round_trip_test.dart`

**The obstacle to solve first.** `DatabaseProvider` opens through SQLCipher, which has no `sqflite_common_ffi` build — that is precisely why `migrations.dart` exists as plain testable SQL, and its library comment says so. So the test cannot call `DatabaseProvider.database`. It must stand up its own in-memory database, create the `user_preferences` table, and drive `UserPreferencesRepositoryImpl` against it. Whether that needs a seam in the repository (a injectable `Database`) is the implementer's call to investigate and propose — **do not widen the repository's API without saying why**.

**What the round-trip must prove**, at minimum:
- a non-default `scanLookbackDays` survives `update()` then `get()` — the test both reviewers said nothing else would notice
- the same for at least two other columns, so the harness is demonstrably general and not a one-field special case
- a row written before v7 (column absent, then added by `migrationStatements`) reads back as 90
- `deleteAllData` resets `scan_lookback_days` **and** `sweep_target_envelope_id`

**On the `deleteAllData` fix:** add `sweep_target_envelope_id = NULL,` to the `UPDATE`. NULL, not a string — the column is nullable precisely so "no target chosen" is representable, and that is the correct post-erase state.

**Step 1: Write the failing tests**

Read `preferences_actions_test.dart` first to match its existing harness. Add:

```dart
    test('the scan window survives a write and a read', () async {
      // ... follow the file's own setup for building a repository over a fake
      // or in-memory store, then:
      await repository.update(
        (await repository.get()).copyWith(scanLookbackDays: 30),
      );

      expect((await repository.get()).scanLookbackDays, 30);
    });

    test('a NULL column reads back as the 90-day default', () async {
      // The fallback that stands in for a row written before v7 ran, and the
      // fifth of the five places this default is restated.
      expect(
        repository.rowToPreferences({'scan_lookback_days': null}).scanLookbackDays,
        90,
      );
    });
```

If `_fromRow` is private and the file has no existing pattern for reaching it, drop the second test and instead assert the default survives `repository.get()` on a store with no row — whichever the file already does. **Do not make `_fromRow` public just to test it.**

**Step 2: Run to verify they fail**

```bash
flutter test test/unit/application/preferences_actions_test.dart
```
Expected: FAIL — the value read back is 90, not 30, because `_toRow` silently drops the field.

**Step 3: Write both halves of the mapping**

In `lib/data/repositories/user_preferences_repository_impl.dart`:

`_toRow`, after `'envelope_warn_percent': ...`:

```dart
        'scan_lookback_days': preferences.scanLookbackDays,
```

`_fromRow`, after the `envelopeWarnPercent` line:

```dart
      scanLookbackDays: (row['scan_lookback_days'] as num?)?.toInt() ?? 90,
```

`as num?` then `.toInt()`, matching `first_day_of_budget_month` directly above it: sqflite can hand back either an `int` or a `double` depending on the driver, and a bare `as int?` throws on the latter.

**Step 4: Run to verify they pass**

```bash
flutter test test/unit/application/preferences_actions_test.dart
```
Expected: PASS.

**Step 5: Commit**

```bash
git add lib/data/repositories/user_preferences_repository_impl.dart test/unit/application/preferences_actions_test.dart
git commit -m "Store and read back how far a scan reaches"
```

---

## Task 4: `SmsScanConfig.fromPreferences`, with the clamp and the scaled cap

**Files:**
- Modify: `lib/application/services/message_ingestion/message_source.dart:101-116`
- Create: `test/unit/application/sms_scan_config_test.dart`

**Step 1: Write the failing test file**

```dart
import 'package:flutter_test/flutter_test.dart';
import 'package:spendora/application/services/message_ingestion/message_source.dart';
import 'package:spendora/domain/entities/user_preferences.dart';

/// The window a scan reads, built from what the user chose.
///
/// **What these tests prove:** that the preference reaches the scan, that a
/// value outside the supported range is brought back inside it *here* rather
/// than being trusted, and that the message cap grows with the window so a
/// long scan cannot be silently truncated.
///
/// **What they do not prove:** that anything actually calls this. Task 5's
/// changes to `startScan` and `runBackgroundSweep` are what connect it, and
/// `background_scan_task_test.dart` covers the background side.
UserPreferences _prefs(int days) => UserPreferences(
      scanLookbackDays: days,
      updatedAt: DateTime(2026, 8, 23),
    );

void main() {
  group('SmsScanConfig.fromPreferences', () {
    test('reads the window the user chose', () {
      expect(
        SmsScanConfig.fromPreferences(_prefs(30)).lookbackPeriod,
        const Duration(days: 30),
      );
    });

    test('the default preference reproduces the old hardcoded 90 days', () {
      final config = SmsScanConfig.fromPreferences(UserPreferences.defaults());

      expect(config.lookbackPeriod, const Duration(days: 90));
      expect(config.maxMessages, 500);
      expect(config.bankSenders, const SmsScanConfig().bankSenders);
    });

    test('clamps a value below the minimum up to one day', () {
      // Zero or negative would make DateTime.subtract ask for messages from
      // the future. Clamped where it is read, not only where it is entered,
      // so a hand-edited or restored row cannot produce one.
      expect(
        SmsScanConfig.fromPreferences(_prefs(0)).lookbackPeriod,
        const Duration(days: 1),
      );
      expect(
        SmsScanConfig.fromPreferences(_prefs(-5)).lookbackPeriod,
        const Duration(days: 1),
      );
    });

    test('clamps a value above the maximum down to two years', () {
      expect(
        SmsScanConfig.fromPreferences(_prefs(5000)).lookbackPeriod,
        const Duration(days: 730),
      );
    });

    test('the message cap holds at 500 for any window up to about two months',
        () {
      expect(SmsScanConfig.fromPreferences(_prefs(1)).maxMessages, 500);
      expect(SmsScanConfig.fromPreferences(_prefs(60)).maxMessages, 500);
    });

    test('the message cap grows with a longer window', () {
      // The cap reaches the reader as a SQL LIMIT and a truncated read is
      // silent: at 365 days on a fixed 500 the user would simply not have
      // January, with nothing saying so.
      expect(SmsScanConfig.fromPreferences(_prefs(365)).maxMessages, 2920);
      expect(SmsScanConfig.fromPreferences(_prefs(730)).maxMessages, 5840);
    });

    test('the cap is scaled from the clamped window, not the raw one', () {
      expect(SmsScanConfig.fromPreferences(_prefs(5000)).maxMessages, 5840);
    });
  });
}
```

**Step 2: Run to verify it fails**

```bash
flutter test test/unit/application/sms_scan_config_test.dart
```
Expected: FAIL to compile — `The method 'fromPreferences' isn't defined`.

**Step 3: Write the factory**

In `lib/application/services/message_ingestion/message_source.dart`, add to `SmsScanConfig` (leave the existing `const` constructor and its defaults exactly as they are — `MisparsedAmountRepair` builds one by hand and must keep working):

```dart
  /// The scan window the user chose, with the cap sized to match it.
  ///
  /// The clamp lives here rather than only in the settings field because this
  /// is the last point before the value becomes a `DateTime` and a SQL LIMIT.
  /// A row written by an older build, restored from a backup, or edited by
  /// hand reaches this method too, and a window of zero would ask the inbox
  /// for messages from the future.
  ///
  /// [maxMessages] scales rather than being a second setting the user has to
  /// think about. It reaches `SmsInboxReader` as a SQL `LIMIT`, and a
  /// truncated read is **silent** — at a year on a fixed 500 the user would
  /// simply not have January, with nothing anywhere saying so. Eight messages
  /// a day is generous for bank SMS; the floor of 500 keeps every window
  /// shorter than two months behaving exactly as it did before.
  factory SmsScanConfig.fromPreferences(UserPreferences preferences) {
    final days = preferences.scanLookbackDays.clamp(
      UserPreferences.minScanLookbackDays,
      UserPreferences.maxScanLookbackDays,
    );

    return SmsScanConfig(
      lookbackPeriod: Duration(days: days),
      maxMessages: days * 8 < 500 ? 500 : days * 8,
    );
  }
```

Add `import '../../../domain/entities/user_preferences.dart';` at the top of the file.

**Step 4: Run to verify it passes**

```bash
flutter test test/unit/application/sms_scan_config_test.dart
```
Expected: PASS, 7 tests.

**Step 5: Commit**

```bash
git add lib/application/services/message_ingestion/message_source.dart test/unit/application/sms_scan_config_test.dart
git commit -m "Size a scan from the window the user picked"
```

---

## Task 5: Connect the two scanning call sites

**Files:**
- Modify: `lib/application/providers/message_ingestion_providers.dart:144` (`SmsScanNotifier.startScan`)
- Modify: `lib/application/services/background/scan_job.dart:86` (`runScanJob`)
- Modify: `lib/application/services/background/scan_task.dart:343-366` (`runBackgroundSweep`)
- Modify: `lib/application/services/message_ingestion/sms_inbox_reader.dart:184`
- Test: `test/unit/application/scan_job_test.dart`, `test/unit/application/background_scan_task_test.dart`

**Step 1: Write the failing test**

In `test/unit/application/scan_job_test.dart`, following its existing fakes:

```dart
    test('the sweep reads the window the user chose, not a hardcoded 90 days',
        () async {
      // The background sweep was the call site that took SmsScanConfig's
      // default, so it was the one a changed setting would silently not reach.
      await runScanJob(
        reader: reader,
        ingestion: ingestion,
        config: SmsScanConfig.fromPreferences(
          UserPreferences(scanLookbackDays: 30, updatedAt: DateTime(2026, 8, 23)),
        ),
        notifyNeedsReview: true,
        genericContent: false,
        backlogCount: 0,
      );

      expect(ingestion.lastConfig?.lookbackPeriod, const Duration(days: 30));
    });
```

If the fake ingestion in that file does not already record its config, add a `SmsScanConfig? lastConfig;` field to it and assign in its `scanSmsInbox` override.

**Step 2: Run to verify it fails**

```bash
flutter test test/unit/application/scan_job_test.dart
```
Expected: FAIL to compile — `No named parameter with the name 'config'`.

**Step 3: Thread the config through**

(a) `scan_job.dart` — `runScanJob` gains a required parameter, and passes it on:

```dart
  /// The window and cap this sweep reads with, built from the user's
  /// preferences by [runBackgroundSweep]. Required rather than defaulted: this
  /// call site took `SmsScanConfig`'s default 90 days, so a defaulted
  /// parameter here is exactly how a changed setting would silently fail to
  /// reach the background sweep.
  required SmsScanConfig config,
```

and at line 86:

```dart
    result = await ingestion.scanSmsInbox(reader, config: config);
```

Add the `message_source.dart` import if it is not already there.

(b) `scan_task.dart` — `runBackgroundSweep` already holds `preferences`, so this is one line at the `runScanJob` call:

```dart
  final AppNotification? review = await runScanJob(
    reader: reader,
    ingestion: ingestion,
    config: SmsScanConfig.fromPreferences(preferences),
    notifyNeedsReview: preferences.notifyNeedsReview,
    genericContent: preferences.genericNotifications,
    backlogCount: backlog,
  );
```

(c) `message_ingestion_providers.dart` — `startScan`'s default is the manual-import call site:

```dart
  /// Starts scanning the SMS inbox for bank messages.
  ///
  /// [config] defaults to null rather than to `const SmsScanConfig()`: the
  /// window is the user's to choose, and a const default here would quietly
  /// ignore it. Read from preferences when not supplied.
  Future<void> startScan({SmsScanConfig? config}) async {
    if (state.isScanning) return;

    state = const SmsScanState.scanning(0, 0);

    final effective = config ??
        SmsScanConfig.fromPreferences(
          await _ref.read(userPreferencesRepositoryProvider).get(),
        );

    try {
      final result = await _ingestionService.scanSmsInbox(
        _smsReader,
        config: effective,
        // ... rest unchanged
```

Read the preferences **before** the `try`, so a preferences failure surfaces as an error rather than being reported as a scan failure. Add the `preferences_providers.dart` (or `repository_providers.dart` — check which exposes `userPreferencesRepositoryProvider`) import.

(d) `sms_inbox_reader.dart:184` — remove the fourth copy of the 90:

```dart
  Future<List<SmsMessage>> readBankMessages({
    List<String> senders = defaultBankSenders,
    required Duration lookback,
    int limit = 500,
  }) async {
```

Then run `flutter analyze` and fix any call site the change breaks. There should be none in `lib/` — `MessageIngestionService` and `MisparsedAmountRepair` both pass `lookback:` explicitly — but tests may rely on the default.

**Step 4: Run the affected tests**

```bash
flutter test test/unit/application/scan_job_test.dart test/unit/application/background_scan_task_test.dart test/unit/application/misparsed_amount_repair_test.dart
flutter analyze
```
Expected: PASS, and `No issues found!`.

**Step 5: Commit**

```bash
git add lib/application/providers/message_ingestion_providers.dart lib/application/services/background/scan_job.dart lib/application/services/background/scan_task.dart lib/application/services/message_ingestion/sms_inbox_reader.dart test/
git commit -m "Let the chosen window reach both kinds of scan"
```

---

## Task 6: The setting on the Bank Messages screen

**Files:**
- Modify: `lib/presentation/screens/import/import_messages_screen.dart` (the prose at ~line 290, plus a new section)
- Test: `test/widget/` — check what exists there for this screen; add a widget test if the directory already has one for it, otherwise skip the test and say so in the commit.

**Step 1: Replace the hardcoded prose**

The screen currently states the figure to the user as a literal:

```dart
              'Scan your SMS inbox to find and import CIB bank messages from the last 90 days.',
```

Watch the preferences and interpolate. Inside the `ConsumerWidget`/`Consumer` that builds this card:

```dart
              'Scan your SMS inbox to find and import CIB bank messages from '
              'the last ${preferences?.scanLookbackDays ?? 90} days.',
```

Use whichever preferences provider the screen (or its parents) already watches — `settings_screen.dart` reads one; match it. `?? 90` covers the loading frame only.

**Step 2: Add the picker**

Above the *Start Scan* button, a `ListTile` opening a dialog — reuse the pattern `settings_screen.dart` already uses for **Cycle starts on**, which solves the same problem (a bounded integer chosen from a dialog). Read that code and follow it rather than inventing a second style.

```dart
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.history),
              title: const Text('Scan the last'),
              subtitle: Text('${preferences?.scanLookbackDays ?? 90} days'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => _pickLookback(context, ref, preferences),
            ),
```

The dialog offers 30 / 60 / 90 / 180 / 365 as a `RadioListTile` group plus a **Custom…** entry revealing a `TextField`. On save, clamp to `UserPreferences.minScanLookbackDays`–`maxScanLookbackDays` and write through the same preferences action the cycle-day picker uses.

Clamping here **as well as** in `SmsScanConfig.fromPreferences` is deliberate, not redundant: this one gives the user immediate feedback on a silly number, and that one defends against a value that never came through this field.

**Step 3: Verify by running the app**

```bash
flutter analyze
flutter test
```

Then check it by hand: Settings → Transactions → Bank Messages. Change the window to 30, reopen the screen, confirm the prose says "the last 30 days", and run a scan. Use the `run` skill if you need help launching.

**Step 4: Commit**

```bash
git add lib/presentation/screens/import/import_messages_screen.dart test/
git commit -m "Let the user say how far back to read"
```

---

# Part B — un-allocated money joins the sweep

## Task 7: Extract `deriveUnallocatedMoney`

**Files:**
- Create: `lib/application/services/budget/unallocated_money.dart`
- Modify: `lib/application/providers/budget_providers.dart:176-181` (`unallocatedMoneyProvider`)
- Test: `test/unit/application/unallocated_money_test.dart` (**exists**, 10 tests — they must all stay green)

This is a pure refactor. **No behaviour changes in this task.** The 10 existing provider-level tests are the safety net; if any of them goes red, the extraction is wrong.

**Step 1: Write the failing tests**

Add a *second* group to the existing file, above the current `unallocatedMoneyProvider` group, testing the function directly. Extend the file's header comment to say it now covers both.

```dart
  group('deriveUnallocatedMoney', () {
    test('with no account the answer is not known, and is not zero', () {
      // Load-bearing. The onboarding bank step is skippable, and a user in
      // that state holds an amount this app has no evidence about. Zero would
      // put a confident "nothing left to budget" in front of them — and in
      // Task 8 it would move real money on the strength of it.
      expect(
        deriveUnallocatedMoney(activeAccounts: const [], envelopes: const []),
        isNull,
      );
    });

    test('money in no envelope is all unallocated', () {
      expect(
        deriveUnallocatedMoney(
          activeAccounts: [_account('cib', 2000000)],
          envelopes: const [],
        ),
        Money.egp(2000000),
      );
    });

    test('a savings envelope counts as allocated, not as spare', () {
      // The one budget total that does not exclude savings: the question is
      // "how much of my money is already in an envelope", and a holiday fund
      // emphatically is. Excluding it would invite budgeting it twice.
      expect(
        deriveUnallocatedMoney(
          activeAccounts: [_account('cib', 2000000)],
          envelopes: [
            _envelope('holiday', allocatedMinor: 500000, kind: EnvelopeKind.savings),
          ],
        ),
        Money.egp(1500000),
      );
    });

    test('a foreign-currency account is skipped, not converted', () {
      // There is no exchange rate anywhere in this app, and Money's operators
      // throw on a mismatch.
      expect(
        deriveUnallocatedMoney(
          activeAccounts: [
            _account('cib', 2000000),
            _account('usd', 10000, currency: Currency.usd),
          ],
          envelopes: const [],
        ),
        Money.egp(2000000),
      );
    });

    test('over-allocating gives a negative figure', () {
      expect(
        deriveUnallocatedMoney(
          activeAccounts: [_account('cib', 1000000)],
          envelopes: [_envelope('fuel', allocatedMinor: 1500000)],
        ),
        Money.egp(-500000),
      );
    });
  });
```

The `_account` and `_envelope` helpers already exist at the top of the file. `_account` takes an `isActive` flag — note that the *function* takes already-active accounts (the provider filters), so do not add an active-filtering test here.

**Step 2: Run to verify they fail**

```bash
flutter test test/unit/application/unallocated_money_test.dart
```
Expected: the 5 new tests fail to compile (`Undefined name 'deriveUnallocatedMoney'`); the 10 existing ones are blocked by the same compile error.

**Step 3: Write the function**

`lib/application/services/budget/unallocated_money.dart`:

```dart
import '../../../domain/entities/account.dart';
import '../../../domain/entities/envelope.dart';
import '../../../domain/enums/currency.dart';
import '../../../domain/value_objects/money.dart';

/// Money the user holds that no envelope has claimed yet, or null when there is
/// no account to work it out from.
///
/// `money in accounts − money in envelopes`. Negative means over-allocated: the
/// envelopes between them promise more than there is to give.
///
/// A **top-level pure function**, for the same reason `deriveAccountBalance`
/// is one: this is not only a figure on the Home screen. `BudgetCycleService`
/// banks exactly this amount into savings when a cycle closes, so it decides
/// how much real money moves, and it must be testable without a database.
///
/// It has one implementation on purpose. `unallocatedMoneyProvider` is a
/// two-line call to it and `_closeCycle` is another, so what Home says is
/// unbudgeted and what the sweep banks cannot disagree — a drift between two
/// copies of this sentence would be invisible until money landed in the wrong
/// place.
///
/// [activeAccounts] must already be filtered to active accounts; this does not
/// filter them. [envelopes] must be a single budget period's, and **includes
/// savings**: the question is "how much of my money is already in an envelope",
/// and money set aside for a holiday is in one.
///
/// Only [Currency.egp] accounts are counted, and a foreign-currency account is
/// skipped rather than converted — there is no exchange rate in this app, and
/// `Money`'s operators throw on a mismatch. Every envelope figure is EGP by
/// construction.
///
/// ## Null is "not known", and is not zero
///
/// No active account is an ordinary state: the onboarding bank step is
/// skippable and the accounts screen starts empty. A user in it holds an amount
/// this app cannot know, and reporting that as zero would state something it
/// has no evidence for. Callers must decide what to do with null and must not
/// coalesce it — for `_closeCycle` that means sweeping nothing from the pool,
/// because here the false confidence would be expressed by moving money.
Money? deriveUnallocatedMoney({
  required List<Account> activeAccounts,
  required List<Envelope> envelopes,
}) {
  if (activeAccounts.isEmpty) return null;

  var minorUnits = 0;
  for (final account in activeAccounts) {
    if (account.currency != Currency.egp) continue;
    minorUnits += account.currentBalance.minorUnits;
  }
  for (final envelope in envelopes) {
    minorUnits -= envelope.availableAmount.minorUnits;
  }

  return Money.egp(minorUnits);
}
```

**Step 4: Re-point the provider**

In `lib/application/providers/budget_providers.dart`, replace the body of `unallocatedMoneyProvider`. **Move the long doc comment onto the function** (it is already reproduced above) and leave a short one here pointing at it — the reasoning should live with the arithmetic, not with the provider:

```dart
/// Money the user holds that no envelope has claimed yet, or null when there is
/// no account to work it out from.
///
/// The arithmetic, and the reasoning behind it, is in `deriveUnallocatedMoney`.
/// It lives there rather than here because `BudgetCycleService` banks this same
/// figure into savings when a cycle closes, and two copies of it would drift.
final unallocatedMoneyProvider = Provider<Money?>((ref) {
  final accounts = ref.watch(activeAccountsProvider).valueOrNull;
  final envelopes = ref.watch(currentEnvelopesProvider).valueOrNull;
  if (accounts == null) return null;

  return deriveUnallocatedMoney(
    activeAccounts: accounts,
    envelopes: envelopes ?? const [],
  );
});
```

Note the two behaviours this must preserve exactly, both covered by the existing 10 tests: an **empty** account list gives null (not zero), and envelopes still loading are treated as none rather than blocking the figure.

**Superseded during execution.** This originally said the two totals stay because other screens read them directly. They did not: `unallocatedMoneyProvider` was their only reader, so the extraction orphaned both and Task 7 deleted them, repointing six doc references at `deriveUnallocatedMoney`.

**Step 5: Run to verify everything passes**

```bash
flutter test test/unit/application/unallocated_money_test.dart
flutter test test/unit/application/savings_budget_totals_test.dart test/unit/application/foreign_currency_totals_test.dart
flutter analyze
```
Expected: **15 tests pass** in the first file — the 5 new and all 10 pre-existing.

**Step 6: Commit**

```bash
git add lib/application/services/budget/unallocated_money.dart lib/application/providers/budget_providers.dart test/unit/application/unallocated_money_test.dart
git commit -m "Give the unbudgeted figure one home outside the widget tree"
```

---

## Task 8: The sweep banks the pool

**Files:**
- Modify: `lib/application/services/budget/budget_cycle_service.dart:23-40` (constructor) and `_closeCycle` (~line 129-165)
- Modify: `lib/application/providers/budget_providers.dart:13-19` (`budgetCycleServiceProvider`)
- Test: `test/unit/application/budget_cycle_service_test.dart` (extend; add a `_FakeAccounts`)

**Step 1: Write the failing tests**

Add a `_FakeAccounts implements AccountRepository` beside the three existing fakes, following their style — a settable list, `getActive()` returning it, everything else `noSuchMethod` or `UnimplementedError` as the file already does. Default it to **one EGP account** in `setUp`, and give the tests a helper to set its balance.

Then a new group:

```dart
  group('the unallocated pool', () {
    test('money in no envelope is banked alongside the leftovers', () async {
      // The user's own worked example. 20,000 salary, 8,000 to Fuel and 6,000
      // to Bills, 6,800 and 5,600 spent. The account holds 7,600; the
      // envelopes hold 1,600 between them; the other 6,000 was never
      // allocated. All 7,600 should end up in savings, and nothing should be
      // left over.
      final current = julyCycle();
      periods.store(current);
      accounts.store(_bank(760000));
      envelopes.store(_spending(current.id, allocated: 800000, spent: 680000));
      envelopes.store(_spending(current.id, allocated: 600000, spent: 560000));
      final savings = _savings(current.id);
      envelopes.store(savings);
      preferences.set(sweepTargetEnvelopeId: savings.id.value);

      await service.ensureCurrentPeriod(now: DateTime(2026, 8, 26));

      final banked = envelopes.created.firstWhere((e) => e.isSavings);
      expect(banked.rolloverAmount.minorUnits, 760000);
    });

    test('an unknown pool banks the leftovers and nothing more', () async {
      // No account on file: the pool is not known, and null is not zero. The
      // envelope leftovers are a figure the app does have, so they still go.
      accounts.clear();
      // ... same setup as above, leftovers of 1,600
      expect(banked.rolloverAmount.minorUnits, 160000);
    });

    test('an over-allocated pool contributes nothing rather than a negative',
        () async {
      // Negative means the envelopes already promise more than exists. Taking
      // money back out of savings to reconcile that is a second behaviour the
      // user did not ask for — and it mirrors the rule an overspent envelope
      // already follows.
      accounts.store(_bank(100000));
      // ... envelopes allocated well past 1,000
      expect(banked.rolloverAmount.minorUnits, /* leftovers only */);
    });

    test('the pool is read before the envelopes reset', () async {
      // Order is load-bearing. Computed after the reset, the pool would be
      // accounts minus the full allocations and deeply negative, because a
      // fresh cycle promises its whole budget before any salary has arrived.
      // A single spending envelope, fully spent, with money left in the bank:
      // if the pool were read after the reset this banks 0, not 5,000.
      accounts.store(_bank(500000));
      envelopes.store(_spending(current.id, allocated: 300000, spent: 300000));
      // ...
      expect(banked.rolloverAmount.minorUnits, 500000);
    });

    test('three missed cycles bank the pool once, not three times', () async {
      // Falls out of the arithmetic rather than out of a flag: after the first
      // close, savings holds the pool, so recomputing at the second boundary
      // gives minus the spending allocations — negative, so the rule above
      // makes boundaries two and three sweep leftovers only.
      // Advance from a July cycle to a date in November and assert the savings
      // envelope holds the pool exactly once.
    });

    test('a non-EGP period skips the pool but still sweeps its leftovers',
        () async {
      // deriveUnallocatedMoney answers in EGP and Money's operators throw on a
      // mismatch — a throw here would abort the rollover halfway through.
    });
  });
```

Fill in the elided setup following the existing tests in the file. Assert on **minor units**, as the file already does.

**Step 2: Run to verify they fail**

```bash
flutter test test/unit/application/budget_cycle_service_test.dart
```
Expected: FAIL to compile — `BudgetCycleService` takes no `accountRepository`.

**Step 3: Add the dependency**

```dart
  final BudgetPeriodRepository _periodRepository;
  final EnvelopeRepository _envelopeRepository;
  final UserPreferencesRepository _preferencesRepository;

  /// Read only to work out the unallocated pool at the end of a cycle. The
  /// service's one dependency that is not about periods or envelopes, and it
  /// exists because the pool is `accounts − envelopes` and one side of that
  /// subtraction lives here.
  final AccountRepository _accountRepository;

  BudgetCycleService({
    required BudgetPeriodRepository periodRepository,
    required EnvelopeRepository envelopeRepository,
    required UserPreferencesRepository preferencesRepository,
    required AccountRepository accountRepository,
  })  : _periodRepository = periodRepository,
        _envelopeRepository = envelopeRepository,
        _preferencesRepository = preferencesRepository,
        _accountRepository = accountRepository;
```

**Required, not optional-with-a-default.** A service that silently swept nothing because a construction site forgot to pass a repository is precisely the class of bug this codebase keeps finding.

Update `budgetCycleServiceProvider`:

```dart
    accountRepository: ref.watch(accountRepositoryProvider),
```

**Step 4: Add the pool term to `_closeCycle`**

```dart
    final currency = envelopes.first.allocatedAmount.currency;
    var sweptMinor = 0;

    for (final envelope in envelopes) {
      if (envelope.isSavings) continue;
      final leftover = envelope.availableAmount;
      if (leftover.isPositive) sweptMinor += leftover.minorUnits;
    }

    // Money that was never put in an envelope at all, banked alongside the
    // leftovers so that every pound in the accounts ends a cycle claimed by
    // something.
    //
    // The two terms are disjoint, which is what makes the sum right rather
    // than doubled: the leftovers are *inside* the envelope total, and the
    // pool is by definition everything outside it. Together they come to the
    // whole account balance.
    //
    // Read from `envelopes` — the closing period's, before a single clone is
    // written. Computed after the reset it would be accounts minus the full
    // allocations, and deeply negative: a fresh cycle promises its whole
    // budget before any salary has arrived.
    //
    // Null sweeps nothing: with no account on file the pool is unknown, and
    // treating unknown as zero would be harmless on a screen but here would
    // express false confidence by moving money. Negative sweeps nothing
    // either: it means over-allocated, and pulling money back *out* of savings
    // to reconcile that is a second behaviour nobody asked for — the same rule
    // an overspent envelope already follows above.
    //
    // Skipped outright on a non-EGP period. `deriveUnallocatedMoney` answers
    // in EGP and `Money`'s operators throw on a mismatch; a throw here would
    // abort a rollover halfway through.
    //
    // `envelopes` here is the SAME list the leftover loop above iterates -
    // `getByBudgetPeriod`, which includes archived envelopes. That is not
    // incidental, it is what keeps the two terms disjoint. See the note below.
    if (currency == Currency.egp) {
      final pool = deriveUnallocatedMoney(
        activeAccounts: await _accountRepository.getActive(),
        envelopes: envelopes,
      );
      if (pool != null && pool.isPositive) sweptMinor += pool.minorUnits;
    }

    final swept = Money.fromMinor(sweptMinor, currency);
```

> ### ⚠️ Both terms must come from the same envelope list
>
> Found during Task 7's review, after an earlier version of this plan and of `deriveUnallocatedMoney`'s own doc said the opposite. Do not "fix" this by reaching for `getActiveByBudgetPeriod`.
>
> `EnvelopeRepositoryImpl.archive` only sets `is_archived = 1` — it does **not** zero allocation, rollover or spend. So an archived envelope keeps a real balance, and that money is still inside the account balance. The leftover loop above already iterates the archive-**inclusive** `getByBudgetPeriod` list, so it already sweeps archived envelopes' leftovers.
>
> Feed the pool a different list and the two terms stop being disjoint. Account 10,000; one active envelope with 2,000 available; one archived envelope with 1,000 available:
>
> | pool computed from | pool | leftovers | banked |
> |---|---|---|---|
> | `getByBudgetPeriod` (same list) | 10,000 − 3,000 = 7,000 | 3,000 | **10,000** ✓ |
> | `getActiveByBudgetPeriod` | 10,000 − 2,000 = 8,000 | 3,000 | **11,000** ✗ |
>
> The second banks 1,000 more than the account holds and opens the next cycle's pool 1,000 negative. The archived envelope's balance is counted twice — once as a leftover, once inside a pool that never subtracted it.
>
> The precondition is not "unarchived". It is **every envelope whose balance is inside the account balance for the period in question**. For `unallocatedMoneyProvider` that happens to be `getActiveByBudgetPeriod`; for the sweep it must be whatever list its own leftover loop uses.
>
> **Pin this with a test** — an archived envelope with a balance, closed across a boundary, banking exactly the account balance and no more. Nothing else will catch it.
>
> Related, and out of scope: Home already excludes archived balances from the pool, so it shows archived money as spare. That is arguably the buggy figure, not the sweep's. Do not treat Home as the reference truth here.

Add imports for `account_repository.dart`, `currency.dart` and `unallocated_money.dart`.

Note what is *not* changed: `_moveEnvelopes` — the mid-period re-cut path — must keep sweeping nothing. Banking the pool of a month that has not finished would be theft from the user's own budget, the same reason it does not bank the leftovers.

**Step 5: Run to verify they pass**

```bash
flutter test test/unit/application/budget_cycle_service_test.dart
flutter analyze
```
Expected: the 10 pre-existing tests plus 6 new ones pass. If `advances on the cycle day, resetting spending envelopes` now fails, it is because the default `_FakeAccounts` has a balance the old assertions did not expect — give that fake a **zero-balance** account by default so existing tests see a pool of zero.

**Step 6: Commit**

```bash
git add lib/application/services/budget/budget_cycle_service.dart lib/application/providers/budget_providers.dart test/unit/application/budget_cycle_service_test.dart
git commit -m "Bank the money that was never given a job"
```

---

## Task 9: Income stops needing review

**Files:**
- Modify: `lib/application/services/message_ingestion/message_ingestion_service.dart:140` and `:296-305`
- Test: `test/unit/application/message_ingestion_service_test.dart`

**Step 1: Write the failing tests**

```dart
    test('a salary is stored confirmed, not queued for review', () async {
      // A salary message carries no merchant, so categorize('') falls through
      // every rule to a low confidence and the row was stored needsReview —
      // and there is no envelope it could be filed under to clear it. The
      // review queue gained one permanent entry per month, forever.
      final result = await service.processMessage(_salaryMessage());

      final stored = transactions.created.single;
      expect(stored.transactionType, TransactionType.income);
      expect(stored.status, TransactionStatus.confirmed);
    });

    test('a refund with no envelope still needs review', () async {
      // Scoped to income alone. A refund *does* want an envelope —
      // EnvelopeSpendSync subtracts it to give that budget back — so an
      // uncategorised one is correctly flagged.
      final result = await service.processMessage(_refundMessage());

      expect(transactions.created.single.status, TransactionStatus.needsReview);
    });

    test('an uncategorised purchase still needs review', () async {
      expect(transactions.created.single.status, TransactionStatus.needsReview);
    });
```

Follow the file's existing fakes and message builders. If it has no refund fixture, build one from an existing purchase fixture with the type overridden.

**Step 2: Run to verify they fail**

```bash
flutter test test/unit/application/message_ingestion_service_test.dart
```
Expected: the salary test FAILS with `needsReview` where `confirmed` was expected. The other two pass already — they are regression guards for the narrowing.

**Step 3: Widen `_determineStatus` by exactly one type**

```dart
  /// Determines transaction status from categorization confidence and type.
  ///
  /// Income is confirmed regardless of confidence. A salary message carries no
  /// merchant, so `categorize('')` falls through user rules, learned rules,
  /// built-in rules, the shipped table and the heuristic to a low confidence —
  /// and income is not meant to have an envelope, so there is nothing the user
  /// could do to clear the flag. Left as it was, the review queue gained one
  /// permanent entry every month.
  ///
  /// Scoped to [TransactionType.income] alone, deliberately, and not to every
  /// inflow. A refund *does* want an envelope — `EnvelopeSpendSync` subtracts
  /// it to give that budget back — so an uncategorised refund is correctly
  /// flagged. Transfers and ATM withdrawals are their own question: what
  /// review means for the cash side of a withdrawal has not been decided.
  TransactionStatus _determineStatus(double confidence, TransactionType type) {
    if (type == TransactionType.income) return TransactionStatus.confirmed;
    if (confidence >= autoConfirmThreshold) return TransactionStatus.confirmed;
    return TransactionStatus.needsReview;
  }
```

Note the two low-confidence branches collapse: they always returned the same value, and the dead `needsReviewThreshold` comparison is worth removing while you are here. Check whether `needsReviewThreshold` has other readers before deleting the constant — `grep -rn needsReviewThreshold lib test`.

At the call site (line 140), pass the parsed type — check what `ParsedTransaction` exposes; it is likely `parsed.transactionType`:

```dart
    final status = _determineStatus(categorization.confidence, parsed.transactionType);
```

**Step 4: Run to verify they pass**

```bash
flutter test test/unit/application/message_ingestion_service_test.dart test/unit/application/sms_categorization_test.dart
```
Expected: PASS. Watch `background_scan_task_test.dart` too — `SmsScanResult.needsReview` drives the aggregate notification, and a fixture built from a salary message will now count one fewer.

**Step 5: Commit**

```bash
git add lib/application/services/message_ingestion/message_ingestion_service.dart test/
git commit -m "Stop asking the user to review their own salary"
```

---

## Task 10: Verify the whole thing, and correct the design doc

**Step 1: Run everything**

```bash
flutter test
flutter analyze
```
Expected: **all tests pass** (743 baseline, plus roughly 25 new) and `No issues found!`. Do not proceed on a red suite, and do not claim it is green without pasting the output — see @superpowers:verification-before-completion.

**Step 2: Check it by hand**

Install on a device with real CIB messages:

1. Settings → Transactions → Bank Messages. Set the window to **30 days**. Confirm the prose updates.
2. Run a scan. Confirm nothing older than 30 days is imported, and that the salary lands **confirmed** rather than in the review queue.
3. Home: note *Left to budget*.
4. Set the cycle day to today in Settings so the next read crosses a boundary, nominate a savings envelope as the sweep target if one is not set, and reopen Home.
5. Confirm the savings envelope grew by the leftovers **plus** the *Left to budget* figure, and that *Left to budget* is now zero.

Step 5 is the one worth being careful about — it is the whole point of Part B, and it is the only place the arithmetic meets a real database.

**Step 3: Correct the design doc**

Fix the two errors named at the top of this plan in `docs/plans/2026-08-23-scan-window-and-income-sweep-design.md`:

- The caller table under *"The 90 days are hardcoded in three places"* should name `scan_job.dart:86` (`runScanJob`, no config at all) as the background call site, not `scan_task.dart:467`. Add that `runBackgroundSweep` already holds a `UserPreferences`, so the fix was one line.
- The verification table should say `unallocated_money_test.dart` was **extended**, not created, and that its 10 existing provider tests were the safety net for the extraction.

Also move any *Deliberately left* item that turned out not to be true, and add anything new the implementation revealed.

**The list grew a great deal during execution. All of these are wrong in `…-design.md` and must be fixed:**

| # | Where | What is wrong |
|---|---|---|
| 1 | caller table | names `scan_task.dart:467`; the real background call site is `scan_job.dart:86`, which passed **no config at all**. `runBackgroundSweep` already held a `UserPreferences`, so the fix was one line |
| 2 | verification table | says `unallocated_money_test.dart` is new; it existed with 10 tests that became the extraction's safety net |
| 3 | *Deliberately left* item 2 | says the background sweep runs every **15 minutes**. It runs **hourly** — `scanFrequency = Duration(hours: 1)`. 15 minutes is WorkManager's floor and `scanInitialDelay`. This overstated the cost of a wide window by four times |
| 4 | Part A | says the cap scales to give "2,920 at a year", true, but never says the **default 90-day window's cap also moves, 500 → 720**. The floor stops binding at 62.5 days, so the default is already in scaling territory |
| 5 | Part B, function signature | shows `envelopes:`; the parameter is `periodEnvelopes:`, renamed because "active" was wrong for one of the two callers |
| 6 | Part B | says the pool is `accounts − Σ availableAmount`. It is `accounts − Σ max(0, availableAmount)` — an overspent envelope contributes zero. Without the clamp the sweep banks money the account does not hold |
| 7 | Part B, the three rules | complete but missing the fourth, discovered late: **both terms must come from the same envelope list**. Archived envelopes keep their balances, and the leftover loop is archive-inclusive |
| 8 | Part B | says `deriveUnallocatedMoney` is called with the closing period's envelopes — right, but must say **why** the archive-inclusive list specifically |
| 9 | "Income stops needing review" | says the salary path is `categorize('')`. The parser hardcodes `merchantRaw: 'Salary'`, so it is `categorize('Salary')` falling through all five levels to confidence **0.0 with a null envelope** |
| 10 | "Income stops needing review" | says transfers are untouched. `_parseIncomingTransfer` returns `TransactionType.income`, so incoming transfers **do** auto-confirm — a decision the user took, not an accident |
| 11 | *Deliberately left* item 4 | says no test runs a rollover against a real database and names `sqflite_common_ffi` as the fix. It is now a dev dependency and the first real-SQL test exists — but only for `user_preferences`; the rollover SQL is still unexercised. Rewrite, do not delete |
| 12 | throughout | `totalAccountBalanceProvider` and `totalEnvelopeBalanceProvider` are named as live (`:42`, `:179`). Both were deleted once the extraction orphaned them |

**And add these, none of which the design anticipated:**

- **The sweep target was lost at every rollover.** `_clone` generates a fresh `EnvelopeId` while `sweepTargetEnvelopeId` still named the old one, so `_resolveSweepTarget` returned null from cycle 2 onward and **nothing was banked, ever again**. Pre-existing, affecting the shipped leftover sweep as much as the new pool. Fixed in Task 8 by re-pointing the preference after cloning.
- **`_toRow` never wrote `scan_lookback_days` and `_fromRow` never read it** — the exact silent failure the round-trip test was commissioned to catch, caught on its first run.
- **`deleteAllData` never reset `sweep_target_envelope_id`**, so a nominated target survived "Erase All Data". Fixed by construction when the 17-assignment `UPDATE` became `DELETE` + `INSERT`.
- **Nothing had ever executed `_onCreate`.** A missing comma in that CREATE TABLE passed 645 unit tests and broke every fresh install. Closed for `user_preferences`; the other seven tables still have no executable coverage.

**Step 4: Commit**

```bash
git add docs/plans/2026-08-23-scan-window-and-income-sweep-design.md
git commit -m "Correct the design where the survey was wrong"
```

**Step 5: Finish the branch**

Use @superpowers:finishing-a-development-branch to decide between merging, opening a PR, or continuing.

---

## What this plan does not do

Carried from the design doc, restated so they do not get quietly picked up:

1. **No audit trail for the sweep.** Money still moves by adjusting a rollover figure. This change makes the swept figure *larger* — the whole unbudgeted balance, not just envelope remnants — so the invisibility matters more than it did, but recording it as transactions would feed those transactions back into the totals the sweep is derived from. Out of scope, and it needs its own design.
2. **Nobody measures a 365-day background sweep.** Task 4 makes a 2,920-message read possible; nothing establishes what it costs on a real phone re-reading that window every hour. (Said "every 15 minutes" until Task 6 checked: `scanFrequency` is `Duration(hours: 1)`, and its own doc explains why an hour rather than WorkManager's 15-minute floor — "a quarter-hourly sweep would spend four times the battery to find the same nothing.")
3. **The pool stays EGP-only.** A user with a USD account holds money the sweep cannot see and will not bank.
4. **No test runs a rollover against a real database.** Task 8's tests go through fakes. Adding `sqflite_common_ffi` as a dev dependency would let an in-memory database run the real statements — the same gap, and the same fix, already recorded twice in earlier plans.

---

## Found along the way, deliberately not fixed here

Recorded during execution. None are defects in this plan's work; all were surfaced by reviewers looking at adjacent code.

1. **A cluster of four dead confidence predicates, all hardcoding 0.90, none with any reader.** `ParsedTransaction.needsReview` (`parsed_transaction.dart:69`), `ParsedTransaction.isHighConfidence` (`:66`), `Transaction.isHighConfidence` (`transaction.dart:259`), `CategorizationEngine`'s `isHighConfidence` (`categorization_engine.dart:40`). Task 9 removed a fifth, `CategorizationResult.needsReview`, because the commit's whole subject was consolidating that decision.

   `ParsedTransaction.needsReview` is the one worth killing: it reads the *parser's* confidence, so `salaryParsed.needsReview` is `false` at 0.95 — precisely the misreading the `onSalaryDetected` test comment exists to warn against. Dead, so a latent trap rather than a live bug. Its own commit.

2. **The v4 and v6 migration tests carry the same false claim Task 2 fixed for v7** — that a shared constant means "a fresh install and an upgraded one cannot describe the column differently." Nothing reads `_onCreate`, so the claim is untrue for those two as well. Task 3 may retire all of them at once by executing the real DDL.

3. **`$sweepTargetColumn` sits mid-table in `_onCreate`** while the other interpolated columns are last. Harmless under named-column access, but it contradicts the "last of the columns because `ALTER TABLE ADD COLUMN` appends, so ordinal position agrees too" rationale its siblings state — and it is why that rationale cannot be hoisted into one shared comment.

4. **Twelve pre-existing analyzer warnings**, mostly `unused_local_variable` and `unused_import`. Four are in `import_messages_screen.dart`, which Task 6 edits. Left alone throughout so each task's diff stayed readable.

5. **One loose test comment** at `message_ingestion_service_test.dart:576-580`: it states the production fall-through confidence of 0.0 while the mock in that file supplies 0.20. Accurate as background, mildly confusing beside the fixture.

---

## A concurrency incident, and the rule it produced

Recorded because the fix is not obvious and the failure was silent.

Several tasks ran concurrently on one branch. Every agent was told to **stage only its own files, by name** — and that rule is not sufficient. `git add <path>` stages whatever the working tree holds at that instant, including another agent's uncommitted edits to the same file.

What happened: Task 4 had prose fixes sitting uncommitted in `user_preferences.dart` and `sms_scan_config_test.dart`. Task 5 edited both files too and ran `git add` on them. Task 4's edits were swallowed into Task 5's commit `dcff747`, and by the time Task 4 tried to stage, its diff was empty.

**Nothing was lost** — both fixes are in history, in the wrong commit, with the wrong author line. History was not rewritten to correct it: with several agents live on the branch, rewriting shared history risks far more than misattribution costs.

**Two rules, in order of preference:**

1. **The coordinator must not run two implementers against the same file.** This was the real error. File-disjointness was checked for the *planned* scope of each task, but Task 5 reached into `user_preferences.dart` to fix stale prose that had been assigned to it — a legitimate edit outside its listed files, and one nobody had scheduled against Task 4's.
2. **When a shared file cannot be avoided, stage hunks and not paths.** Build a one-hunk patch and `git apply --cached` it, rather than `git add <path>`. Task 4 did exactly this for the first file and it worked; the loss came from the second file, where it used `git add`.

6. **`UserPreferencesRepositoryImpl.get()` performs a write as a side effect, and `update()` calls it unawaited.** Found by Task 3 while building the round-trip harness. `update()` fires an unawaited `_notify()` → `get()`, and `get()` re-inserts the singleton row if it finds none. Run the reset statements outside a transaction and that stray read races the DELETE:

   ```
   UNIQUE constraint failed: user_preferences.id (code 1555)
   ```

   Production is masked because `deleteAllData` holds a transaction, which serialises the read behind the commit — and the round-trip test now matches production by doing the same. But the hazard outlives this plan: any future caller running those statements outside a transaction hits it, and a getter that writes as a side effect of a notification is surprising on its own terms. Its own task.

---

## A visible consequence the user accepted

**Home's *Left to budget* reads a large negative between a cycle close and payday.** Decided deliberately, not overlooked.

After a close, every spending envelope is refilled to its full allocation while the money has not arrived yet, so `accounts − envelopes` is `−Σ(allocations)` until the salary lands. Task 8 makes this uniform: the positive pool term is gone, because the pool was swept into savings.

```
26 Aug 00:01   envelopes refilled  14,000
               accounts             1,600
               Left to budget     −12,400

26 Aug 09:30   salary arrives
               accounts            21,600
               Left to budget       6,000
```

The user was shown this and chose to leave it, on the grounds that it is honest — they genuinely have promised more than they hold in that window. Two things make it tolerable: `_CardFigure` does **not** colour negatives red, so it reads as a figure rather than an alarm; and the gap is hours, not days.

**One knock-on was accepted with it:** the envelope form's *"Nothing left to budget"* dialog will fire for anyone creating an envelope in that window, every cycle. Offered as a thing to silence; the user declined. Revisit only if it proves annoying in practice.

7. **`source_reference_hash` has no UNIQUE constraint, and the in-flight flag only half-covers it.** Task 5's `_scanInFlight` closes the two-fast-taps race inside one notifier instance. It does **not** close the same duplicate-insert mechanism arriving from the hourly WorkManager sweep, which runs in a separate isolate with its own database connection — `_checkDuplicate` is `findByHash` → later insert, so two concurrent scans over one inbox both miss on every hash and both write.

   The flag's doc reads as though it closes that class of bug generally; it closes one instance of it. The real fix is a UNIQUE constraint on `transactions.source_reference_hash` (`database_provider.dart:235` declares it plain, with an ordinary index at `:328`). Pre-existing, narrow, and out of scope — but it is the only thing standing between a background/foreground overlap and duplicate rows in the ledger. Its own task.

---

## The stale sweep tile — attempted, reverted, still open

Found on the device pass. After a rollover, Settings shows *"Not set - spare money stays where it is"* for the rest of the session, while the stored id is correct and the money has banked correctly. A relaunch fixes it. Display only — but it tells the user the opposite of the truth on the one day they would look.

**Cause.** `userPreferencesProvider` is a `FutureProvider` republished only by an explicit `ref.invalidate` from `PreferencesActions`. `BudgetCycleService._repointSweepTarget` writes through the repository directly — it holds no `Ref` — so the provider never hears it and the tile matches a pre-close id against the new period's envelopes.

**The obvious fix does not work, and it is worth writing down why.** `UserPreferencesRepository.watch()` is a broadcast of every write that nothing reads. Wiring the provider to it looks like three lines. Two shapes were tried:

1. **Publish what the event carries** (`ref.state = AsyncData(next)` from a listener). Works, and its tests pass — but it makes correctness depend on every fake broadcasting exactly like production. Several fakes in this suite return `Stream.value(current)`, which emits on subscribe where the real repository is silent; the provider then latches that first value and stops re-reading. It also needs `FutureProviderRef`, deprecated for Riverpod 3.
2. **Watch for the rebuild and always re-read.** Immune to what the stream carries, but `notification_wiring_test.dart` **hangs** — its fake returns a fresh single-subscription `Stream.value` per `watch()` call, so each rebuild subscribes again and re-emits.

Both were reverted. 19 tests failed on the first shape and the second did not terminate; neither is a safe change to make at the end of a 36-commit branch for a cosmetic defect.

**What a real fix probably looks like:** make the fakes faithful first (broadcast controller, no initial event — `preloaded_preferences_override_test.dart`'s fake was corrected that way here and its correction is kept), *then* wire the provider. Or sidestep the stream entirely and have `currentBudgetPeriodProvider` invalidate preferences when `ensureCurrentPeriod` reports that it re-pointed — which needs `ensureCurrentPeriod` to say so, and puts the invalidation where a `Ref` already exists.

**Kept from the attempt:** the fake in `preloaded_preferences_override_test.dart` now uses a broadcast controller with no initial event, matching production. A fake that speaks when the real one is silent hides exactly this class of bug, and it is worth having fixed whether or not the provider is ever rewired.
