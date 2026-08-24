import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:spendora/data/datasources/database_provider.dart';
import 'package:spendora/data/datasources/migrations.dart';
import 'package:spendora/domain/enums/account_type.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  /// A v7 database, closed for the test whatever the test does.
  ///
  /// `inMemoryDatabasePath` is one database per *process*, not one per open,
  /// so a test that leaves it open takes down every test after it with
  /// `table accounts already exists` - and a trailing `await db.close()` is
  /// exactly what a failing `expect` skips. Registered as a teardown instead,
  /// the close survives the throw, so one real regression reports as one
  /// failure rather than as five, and the runner is not left holding
  /// `sqlite3.dll` against the next run.
  Future<Database> v7Database() async {
    final db = await databaseFactory.openDatabase(inMemoryDatabasePath);
    addTearDown(() async {
      if (db.isOpen) await db.close();
    });
    await db.execute('''
      CREATE TABLE accounts (
        id TEXT PRIMARY KEY, name TEXT NOT NULL, type TEXT NOT NULL,
        institution TEXT, current_balance_minor INTEGER NOT NULL DEFAULT 0,
        currency TEXT NOT NULL DEFAULT 'EGP', masked_card_digits TEXT,
        is_active INTEGER NOT NULL DEFAULT 1,
        display_order INTEGER NOT NULL DEFAULT 0,
        created_at TEXT NOT NULL, updated_at TEXT NOT NULL,
        opening_balance_minor INTEGER NOT NULL DEFAULT 0
      )''');
    await db.execute('''
      CREATE TABLE transactions (
        id TEXT PRIMARY KEY, account_id TEXT NOT NULL, amount_minor INTEGER NOT NULL
      )''');
    return db;
  }

  test('a credit card becomes a liability and everything else stays an asset',
      () async {
    final db = await v7Database();
    await db.insert('accounts', {
      'id': 'a', 'name': 'CIB Current', 'type': 'bank',
      'current_balance_minor': 5500000, 'opening_balance_minor': 5500000,
      'created_at': '2026-01-01', 'updated_at': '2026-01-01',
    });
    await db.insert('accounts', {
      'id': 'b', 'name': 'CIB Credit', 'type': 'creditCard',
      'current_balance_minor': -100000, 'opening_balance_minor': 0,
      'created_at': '2026-01-01', 'updated_at': '2026-01-01',
    });

    for (final statement in migrationsV8) {
      await db.execute(statement);
    }

    final rows = await db.query('accounts', orderBy: 'id');
    expect(rows[0]['account_class'], 'asset');
    expect(rows[1]['account_class'], 'liability');

    // The migration reinterprets the balance; it must not rewrite it.
    expect(rows[1]['current_balance_minor'], -100000);
    // A limit we were never told is null, not a guess.
    expect(rows[1]['credit_limit_minor'], isNull);
    // Null date preserves the pre-v8 "apply every transaction" behaviour.
    expect(rows[0]['opening_balance_date'], isNull);

  });

  test('no account and no transaction is lost', () async {
    final db = await v7Database();
    await db.insert('accounts', {
      'id': 'a', 'name': 'CIB', 'type': 'bank',
      'current_balance_minor': 100, 'opening_balance_minor': 100,
      'created_at': '2026-01-01', 'updated_at': '2026-01-01',
    });
    await db.insert('transactions',
        {'id': 't1', 'account_id': 'a', 'amount_minor': -5000});

    for (final statement in migrationsV8) {
      await db.execute(statement);
    }

    expect((await db.query('accounts')).length, 1);
    final tx = await db.query('transactions');
    expect(tx.length, 1);
    expect(tx.single['amount_minor'], -5000);
    expect(tx.single['transfer_group_id'], isNull);
  });

  test('the cards table exists and is empty', () async {
    final db = await v7Database();
    for (final statement in migrationsV8) {
      await db.execute(statement);
    }
    expect(await db.query('cards'), isEmpty);
  });

  /// Fresh install versus upgrade, run rather than reasoned about.
  ///
  /// The whole point of declaring each column once and interpolating it into
  /// both the ALTER and the CREATE TABLE is that the two cannot drift. Nothing
  /// checked that for `accounts` or `transactions`: their DDL is inline in the
  /// private `_onCreate`, so no test has ever executed it, and a v8 column
  /// left out of it - or added anywhere but last - would give an upgraded
  /// database and a fresh one different schemas with the suite green.
  ///
  /// So the DDL is read out of the source, the shared constants are
  /// substituted into it, and the result is executed against real SQLite. The
  /// pre-v8 schema is that same DDL with the v8 columns removed.
  ///
  /// What that removal catches, precisely: it filters on the *rendered* text,
  /// after substitution, so a literal that is byte-identical to the constant
  /// is stripped exactly as the constant is and passes unremarked. A literal
  /// that has *drifted* does not match, stays in the "v7" table, and the ALTER
  /// then fails with `duplicate column name`. Drift is the failure this file
  /// exists to catch, so that is the right property - but it is a narrower one
  /// than "the DDL must interpolate the constant", which this cannot see and
  /// does not claim. `migrations_test.dart` makes that stronger, source-level
  /// assertion for `user_preferences` if it is ever wanted here.
  group('a fresh v8 database and an upgraded v7 one', () {
    const constants = <String, String>{
      'openingBalanceColumn': openingBalanceColumn,
      'reportedBalanceColumn': reportedBalanceColumn,
      'accountClassColumn': accountClassColumn,
      'creditLimitColumn': creditLimitColumn,
      'openingBalanceDateColumn': openingBalanceDateColumn,
      'transferGroupColumn': transferGroupColumn,
    };
    const v8Columns = [
      accountClassColumn,
      creditLimitColumn,
      openingBalanceDateColumn,
      transferGroupColumn,
    ];

    /// The CREATE TABLE `_onCreate` runs for [table], with every `$constant`
    /// resolved. Throws on a constant this test does not know, rather than
    /// leaving an unsubstituted token to fail obscurely inside SQLite.
    String freshDdl(String table) {
      // Newlines normalised first: the file is checked out with CRLF on
      // Windows, where a pattern ending `\n      )` matches nothing.
      final source = File('lib/data/datasources/database_provider.dart')
          .readAsStringSync()
          .replaceAll('\r\n', '\n');
      final match = RegExp('CREATE TABLE $table \\((?:.|\n)*?\n      \\)')
          .firstMatch(source);
      expect(match, isNotNull,
          reason: 'The $table CREATE TABLE has moved or been reshaped; this '
              'test reads it out of _onCreate.');
      return match![0]!.replaceAllMapped(
        RegExp(r'\$(\w+)'),
        (m) => constants[m[1]] ??
            (throw StateError('Unknown column constant ${m[1]}')),
      );
    }

    /// [freshDdl] as it stood at v7: comments dropped, v8 columns removed.
    String v7Ddl(String table) {
      final kept = freshDdl(table)
          .split('\n')
          .map((line) => line.trimRight())
          .where((line) {
            final trimmed = line.trim();
            if (trimmed.startsWith('--')) return false;
            final withoutComma = trimmed.endsWith(',')
                ? trimmed.substring(0, trimmed.length - 1)
                : trimmed;
            return !v8Columns.contains(withoutComma);
          })
          .join('\n');
      // Whatever column now ends the list must not keep its separator.
      return kept.replaceFirst(RegExp(r',(\s*)\)$'), r')');
    }

    Future<List<Map<String, Object?>>> columnsOf(
      Database db,
      String table,
    ) async =>
        (await db.rawQuery('PRAGMA table_info($table)'))
            .map((row) => {
                  'cid': row['cid'],
                  'name': row['name'],
                  'type': row['type'],
                  'notnull': row['notnull'],
                  'dflt_value': row['dflt_value'],
                })
            .toList();

    for (final table in ['accounts', 'transactions']) {
      test('describe $table identically, column for column', () async {
        // One at a time, not two connections at once: every open of
        // `inMemoryDatabasePath` here reaches the same database, so the second
        // CREATE TABLE would land on the first one's table. That also makes
        // the close between them load-bearing rather than tidy, which is why
        // each one is backed by a teardown a throwing `expect` cannot skip.
        final fresh = await databaseFactory.openDatabase(inMemoryDatabasePath);
        addTearDown(() async {
          if (fresh.isOpen) await fresh.close();
        });
        await fresh.execute(freshDdl(table));
        final freshColumns = await columnsOf(fresh, table);
        await fresh.close();

        final upgraded =
            await databaseFactory.openDatabase(inMemoryDatabasePath);
        addTearDown(() async {
          if (upgraded.isOpen) await upgraded.close();
        });
        await upgraded.execute(v7Ddl(table));
        for (final statement in migrationsV8) {
          if (statement.contains('TABLE $table ')) {
            await upgraded.execute(statement);
          }
        }
        final upgradedColumns = await columnsOf(upgraded, table);
        await upgraded.close();

        // Ordinal position included, which is why the v8 columns go last in
        // the DDL: ALTER TABLE ADD COLUMN appends, and it has no other option.
        expect(upgradedColumns, equals(freshColumns));
      });
    }

    test('create the same cards table, because both run one string', () {
      final source =
          File('lib/data/datasources/database_provider.dart').readAsStringSync();

      expect(source, contains('db.execute(cardsTable)'));
      expect(
        source,
        isNot(contains('CREATE TABLE cards')),
        reason: 'A second copy of the DDL here is exactly the drift sharing '
            'the constant prevents.',
      );
      expect(migrationsV8, contains(cardsTable));
    });
  });

  test('the backfill matches the literal an account type is stored as', () {
    // The backfill says `type = 'creditCard'` as a raw literal, because
    // migration text is frozen history and must not move when live code is
    // renamed. This is the other half of that arrangement, and the same one
    // account_class_test.dart makes for 'asset'/'liability': rename the enum
    // constant and the migration silently stops matching any row, leaving
    // every existing credit card classified as an asset - which is the whole
    // bug v8 exists to fix. Nothing else would report it.
    expect(AccountType.creditCard.name, 'creditCard');
  });

  test('v8 is reached through migrationsV8 and declared by the provider', () {
    // A column constant that _onCreate interpolates but no ALTER adds would
    // pass the parity comparisons above only because the "v7" schema is
    // derived from the same DDL. This is the half that does not fold back on
    // itself - and the version bump without which onUpgrade never runs any of
    // it.
    expect(migrationStatements(from: 7, to: 8), migrationsV8);
    expect(DatabaseProvider.databaseVersion, 8);
  });
}
