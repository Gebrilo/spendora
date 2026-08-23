/// The `user_preferences` column mapping, against real SQLite.
///
/// Everything else that touches preferences runs on a fake repository, so
/// until this file existed `_toRow`/`_fromRow` had no coverage at all — and
/// the failure mode is silent in both directions. A column `_toRow` forgets
/// is never written; a column `_fromRow` forgets is never read; either way
/// the constructor default supplies the value and every assertion elsewhere
/// still passes. `scan_lookback_days` was in exactly that state, missing from
/// both, with the suite green.
///
/// The app opens through SQLCipher, which has no `sqflite_common_ffi` build,
/// so these tests open a plain in-memory database and run the DDL that
/// `DatabaseProvider._onCreate` runs — the constant, not a retyped copy. That
/// is also the only thing in the repo that executes that DDL, so a missing
/// comma in it now fails here instead of on a user's first launch.
///
/// What this does *not* cover, so nobody reads it as more than it is:
///
///  * `user_preferences` only. The other seven tables — accounts,
///    budget_periods, envelopes, transactions, transaction_splits,
///    savings_goals, merchant_rules — are still inline in `_onCreate` and
///    still have no executable coverage at all; a missing comma in any of
///    them fails on a device, as this one used to.
///  * `_onCreate` itself is still never run. What runs here is the constant
///    lifted out of it. `migrations_test.dart` pins that `_onCreate` executes
///    that constant and holds no second copy, which is what carries the claim
///    across the gap — the indexes, the pragmas in `_onOpen` and the ordering
///    of the whole method are still unexercised.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:spendora/data/datasources/migrations.dart';
import 'package:spendora/data/repositories/user_preferences_repository_impl.dart';
import 'package:spendora/domain/entities/user_preferences.dart';
import 'package:spendora/domain/enums/currency.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// Preferences with every field moved off its default.
///
/// Anything the mapping drops therefore reads back as the *default*, which is
/// never what was written — so a single equality check covers all eighteen
/// fields rather than only the ones somebody thought to list.
UserPreferences allFieldsChanged() => UserPreferences(
      preferredCurrency: Currency.usd,
      locale: 'ar_EG',
      firstDayOfBudgetMonth: 15,
      scanLookbackDays: 30,
      sweepTargetEnvelopeId: 'envelope-rainy-day',
      biometricLockEnabled: true,
      requireAuthOnOpen: false,
      hideAmountsInAppSwitcher: false,
      genericNotifications: true,
      onboardingCompleted: true,
      themeMode: ThemeMode.dark,
      displayName: 'Nadia',
      notifyEnvelopeThreshold: false,
      notifySalary: false,
      notifySummary: false,
      notifyNeedsReview: false,
      envelopeWarnPercent: 65,
      updatedAt: DateTime.utc(2026, 3, 4, 5, 6, 7),
    );

/// A database carrying only the table under test.
///
/// The other seven tables are irrelevant here, and no foreign key crosses
/// between them and this one.
///
/// `singleInstance: false` is load-bearing, not boilerplate. sqflite keys its
/// instance cache on the path, and every caller here passes the same
/// `inMemoryDatabasePath` — so with the default `true` every test in this
/// file, and both databases inside a single test, are handed *one* database.
/// Measured: flipping it fails with `table user_preferences already exists`
/// on the second `setUp`. Leave it.
Future<Database> openBareDatabase() => databaseFactoryFfi.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(singleInstance: false),
    );

void main() {
  sqfliteFfiInit();

  late Database db;
  late UserPreferencesRepositoryImpl repository;

  setUp(() async {
    db = await openBareDatabase();
    await db.execute(userPreferencesTable);
    await db.execute(insertDefaultUserPreferences);
    repository = UserPreferencesRepositoryImpl.withDatabase(db);
  });

  tearDown(() => db.close());

  group('the DDL a fresh install runs', () {
    test('executes without a SQL error', () async {
      // The assertion nothing else in this repo makes. `_onCreate` is a
      // private method on a singleton that opens through SQLCipher, so no
      // test has ever run it: a stray comma there is not a lint, not a
      // compile error and not a test failure — it is a SQLiteException thrown
      // inside `onCreate`, which aborts the open and leaves a first launch on
      // DatabaseErrorScreen with no database at all.
      final database = await openBareDatabase();
      addTearDown(database.close);

      await expectLater(database.execute(userPreferencesTable), completes);
      await expectLater(
          database.execute(insertDefaultUserPreferences), completes);
    });

    test('seeds exactly one row, at id 1', () async {
      final rows = await db.query('user_preferences');

      expect(rows, hasLength(1));
      expect(rows.single['id'], 1);
    });

    test('the seeded row is UserPreferences.defaults()', () async {
      // Ties the SQL DEFAULT clauses to the domain defaults. They are two of
      // the copies `UserPreferences.defaults()` warns about, and nothing else
      // holds them against each other.
      final stored = await repository.get();
      final defaults = UserPreferences.defaults();

      expect(stored.scanLookbackDays, defaults.scanLookbackDays);
      expect(stored.preferredCurrency, defaults.preferredCurrency);
      expect(stored.locale, defaults.locale);
      expect(stored.firstDayOfBudgetMonth, defaults.firstDayOfBudgetMonth);
      expect(stored.sweepTargetEnvelopeId, isNull);
      expect(stored.displayName, isNull);
      expect(stored.biometricLockEnabled, defaults.biometricLockEnabled);
      expect(stored.requireAuthOnOpen, defaults.requireAuthOnOpen);
      expect(
          stored.hideAmountsInAppSwitcher, defaults.hideAmountsInAppSwitcher);
      expect(stored.genericNotifications, defaults.genericNotifications);
      expect(stored.onboardingCompleted, defaults.onboardingCompleted);
      expect(stored.themeMode, defaults.themeMode);
      expect(stored.notifyEnvelopeThreshold, defaults.notifyEnvelopeThreshold);
      expect(stored.notifySalary, defaults.notifySalary);
      expect(stored.notifySummary, defaults.notifySummary);
      expect(stored.notifyNeedsReview, defaults.notifyNeedsReview);
      expect(stored.envelopeWarnPercent, defaults.envelopeWarnPercent);
    });
  });

  group('a write survives a read', () {
    test('the scan lookback window', () async {
      // The one this file was written for. Missing from `_toRow`, the write
      // is a no-op and the read finds the DEFAULT 90 that was already there —
      // so the user sets 30 days, the setting appears to stick, and every
      // scan afterwards still reads 90 days of inbox.
      await repository.update(
        UserPreferences.defaults().copyWith(scanLookbackDays: 30),
      );

      expect((await repository.get()).scanLookbackDays, 30);
    });

    test('the scan lookback window reaches the column, not just the entity',
        () async {
      // A mapping missing the column on *both* sides could still agree with
      // itself. Read the column rather than the entity.
      await repository.update(
        UserPreferences.defaults().copyWith(scanLookbackDays: 365),
      );

      final rows = await db.query('user_preferences',
          columns: ['scan_lookback_days'], where: 'id = 1');

      expect(rows.single['scan_lookback_days'], 365);
    });

    test('a bool stored as INTEGER, turned off', () async {
      // A different storage shape, and one whose default is `true` — so a
      // dropped write reads back as `true` and looks like nothing happened.
      await repository.update(
        UserPreferences.defaults().copyWith(hideAmountsInAppSwitcher: false),
      );

      expect((await repository.get()).hideAmountsInAppSwitcher, isFalse);

      final rows = await db.query('user_preferences',
          columns: ['hide_amounts_in_app_switcher'], where: 'id = 1');
      expect(rows.single['hide_amounts_in_app_switcher'], 0);
    });

    test('a nullable TEXT, set and then cleared', () async {
      await repository.update(
        UserPreferences.defaults().copyWith(displayName: 'Nadia'),
      );
      expect((await repository.get()).displayName, 'Nadia');

      await repository.update(
        UserPreferences.defaults().copyWith(clearDisplayName: true),
      );
      expect((await repository.get()).displayName, isNull);

      final rows = await db.query('user_preferences',
          columns: ['display_name'], where: 'id = 1');
      expect(rows.single['display_name'], isNull);
    });

    test('every field at once', () async {
      // The general form, so this harness is not a special case built round
      // one column. Equality covers all eighteen fields via Equatable, and a
      // field the mapping drops reads back as its default instead.
      final written = allFieldsChanged();

      await repository.update(written);

      expect(await repository.get(), written);
    });
  });

  group('a database upgraded to v7', () {
    /// The v6 table: the real DDL with the one column v7 adds taken back off,
    /// rather than a hand-retyped older schema that could describe anything.
    Future<Database> openV6Database() async {
      final database = await openBareDatabase();
      await database.execute(userPreferencesTable);
      await database.execute(
          'ALTER TABLE user_preferences DROP COLUMN scan_lookback_days');
      await database.execute(insertDefaultUserPreferences);
      return database;
    }

    test('a pre-v7 row really is missing the column', () async {
      // Otherwise the test below would pass on a database that never needed
      // upgrading, and would prove nothing about the migration.
      final database = await openV6Database();
      addTearDown(database.close);

      final columns = await database
          .rawQuery("SELECT name FROM pragma_table_info('user_preferences')");

      expect(
          columns.map((c) => c['name']), isNot(contains('scan_lookback_days')));
    });

    test('a row written before v7 reads back as the 90 days it scanned',
        () async {
      // The upgrade must change no behaviour: 90 is the window every install
      // already scanned. A shorter default would silently stop the sweep
      // reaching messages 31-90 days old, and an empty scan is
      // indistinguishable from a scan that found nothing new.
      final database = await openV6Database();
      addTearDown(database.close);

      for (final statement in migrationStatements(from: 6, to: 7)) {
        await database.execute(statement);
      }

      final upgraded = UserPreferencesRepositoryImpl.withDatabase(database);
      expect((await upgraded.get()).scanLookbackDays, 90);
    });

    test('the upgraded column then carries what a write puts in it', () async {
      final database = await openV6Database();
      addTearDown(database.close);

      for (final statement in migrationStatements(from: 6, to: 7)) {
        await database.execute(statement);
      }

      final upgraded = UserPreferencesRepositoryImpl.withDatabase(database);
      await upgraded.update(
        UserPreferences.defaults().copyWith(scanLookbackDays: 180),
      );

      expect((await upgraded.get()).scanLookbackDays, 180);
    });
  });

  group('erasing all data', () {
    /// Runs the reset the way `DatabaseProvider.deleteAllData` runs it.
    ///
    /// In a transaction, and that is not incidental. `update` fires an
    /// unawaited `_notify` whose `get` re-inserts the singleton row if it
    /// finds none — so run bare, the DELETE and that stray read interleave
    /// and collide on `user_preferences.id`. The transaction that
    /// `deleteAllData` already holds is what serialises them in production.
    Future<void> eraseAllData() => db.transaction((txn) async {
          for (final statement in resetUserPreferences) {
            await txn.execute(statement);
          }
        });

    test('restores every column to its default', () async {
      await repository.update(allFieldsChanged());

      await eraseAllData();

      final after = await repository.get();
      final defaults = UserPreferences.defaults();

      expect(after.scanLookbackDays, defaults.scanLookbackDays);
      expect(after.preferredCurrency, defaults.preferredCurrency);
      expect(after.locale, defaults.locale);
      expect(after.firstDayOfBudgetMonth, defaults.firstDayOfBudgetMonth);
      expect(after.biometricLockEnabled, defaults.biometricLockEnabled);
      expect(after.requireAuthOnOpen, defaults.requireAuthOnOpen);
      expect(after.hideAmountsInAppSwitcher, defaults.hideAmountsInAppSwitcher);
      expect(after.genericNotifications, defaults.genericNotifications);
      expect(after.onboardingCompleted, defaults.onboardingCompleted);
      expect(after.themeMode, defaults.themeMode);
      expect(after.displayName, isNull);
      expect(after.notifyEnvelopeThreshold, defaults.notifyEnvelopeThreshold);
      expect(after.notifySalary, defaults.notifySalary);
      expect(after.notifySummary, defaults.notifySummary);
      expect(after.notifyNeedsReview, defaults.notifyNeedsReview);
      expect(after.envelopeWarnPercent, defaults.envelopeWarnPercent);
    });

    test('clears the nominated sweep target', () async {
      // A real bug, not a hypothetical: the UPDATE this replaced never
      // mentioned `sweep_target_envelope_id`, so the target outlived the
      // erase and went on pointing at an envelope that had just been deleted.
      await repository.update(
        UserPreferences.defaults()
            .copyWith(sweepTargetEnvelopeId: 'envelope-rainy-day'),
      );
      expect(
          (await repository.get()).sweepTargetEnvelopeId, 'envelope-rainy-day');

      await eraseAllData();

      expect((await repository.get()).sweepTargetEnvelopeId, isNull);
    });

    test('leaves exactly one row behind', () async {
      // The row is the schema's singleton. A DELETE that forgot to re-INSERT
      // would leave every read with nothing to find.
      await eraseAllData();

      final rows = await db.query('user_preferences');

      expect(rows, hasLength(1));
      expect(rows.single['id'], 1);
    });

    test('survives the CHECK (id = 1) the singleton row carries', () async {
      // The DELETE+INSERT pair relies on the constraint being satisfied by
      // the INSERT rather than sidestepped. An UPDATE could never trip it;
      // this can, so it is worth stating.
      await eraseAllData();
      await eraseAllData();

      expect((await repository.get()).scanLookbackDays, 90);
      expect(await db.query('user_preferences'), hasLength(1));
    });
  });
}
