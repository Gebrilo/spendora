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

  test('two cards can end in the same four digits', () async {
    // The non-uniqueness of `idx_cards_last4`, pinned by storing the state a
    // unique index would forbid.
    //
    // Nothing else in this file can see it. The parity comparison below runs
    // `cardsLast4Index` on *both* of its sides, so changing the constant to
    // `CREATE UNIQUE INDEX` moves fresh and upgraded together and it still
    // passes; the follow-up source-level test matches
    // `CREATE (?:UNIQUE )?INDEX` and so accepts UNIQUE by construction. Four
    // files defer to this guarantee - `card.dart`, `card_repository.dart`,
    // `message_ingestion_service.dart` and `account_resolution_test.dart` -
    // and until this test existed all four deferred to nothing.
    //
    // Shared endings are legitimate: one user holding a debit and a credit
    // card both ending 1234 is a support ticket, not a thought experiment. The
    // ambiguity is resolved where it arises - resolution refuses to guess
    // between two matches and sends the message to review - and tightening the
    // index instead would make the state unrepresentable *and* fail the
    // upgrade outright on exactly the databases already holding a duplicate.
    final db = await v7Database();
    await db.insert('accounts', {
      'id': 'a', 'name': 'CIB Current', 'type': 'bank',
      'current_balance_minor': 0, 'opening_balance_minor': 0,
      'created_at': '2026-01-01', 'updated_at': '2026-01-01',
    });
    await db.insert('accounts', {
      'id': 'b', 'name': 'CIB Credit', 'type': 'creditCard',
      'current_balance_minor': 0, 'opening_balance_minor': 0,
      'created_at': '2026-01-01', 'updated_at': '2026-01-01',
    });

    for (final statement in migrationsV8) {
      await db.execute(statement);
    }

    await db.insert('cards', {
      'id': 'card-debit', 'account_id': 'a', 'nickname': 'CIB debit',
      'last4': '1234', 'kind': 'debit', 'created_at': '2026-01-01',
    });
    // Under `CREATE UNIQUE INDEX idx_cards_last4` this throws
    // `UNIQUE constraint failed: cards.last4`.
    await db.insert('cards', {
      'id': 'card-credit', 'account_id': 'b', 'nickname': 'CIB credit',
      'last4': '1234', 'kind': 'credit', 'created_at': '2026-01-01',
    });

    final stored = await db.query('cards', orderBy: 'id');
    expect(stored, hasLength(2));
    expect(stored.map((row) => row['last4']), ['1234', '1234']);

    // And on one account, not only across two: a user with two cards on the
    // same current account is the likelier of the two collisions.
    await db.insert('cards', {
      'id': 'card-second-debit', 'account_id': 'a', 'nickname': 'CIB spare',
      'last4': '1234', 'kind': 'debit', 'created_at': '2026-01-01',
    });
    expect(await db.query('cards'), hasLength(3));
  });

  // ---------------------------------------------------------------------
  // Reading the schema a fresh install creates.
  //
  // `_onCreate` is private and most of its DDL is inline, so the only way to
  // execute what a first launch executes is to read it out of the source and
  // resolve the constants it interpolates. Hoisted out of the group below
  // because the index comparison needs the whole schema, not one table.
  // ---------------------------------------------------------------------

  /// Every constant from migrations.dart that `_onCreate` names.
  ///
  /// Doubles as the substitution table for a `$column` inside a CREATE TABLE
  /// and as the lookup for `db.execute(someConstant)`. An identifier missing
  /// from here throws, rather than rendering as nothing and failing obscurely
  /// inside SQLite.
  const constants = <String, String>{
    'openingBalanceColumn': openingBalanceColumn,
    'reportedBalanceColumn': reportedBalanceColumn,
    'accountClassColumn': accountClassColumn,
    'creditLimitColumn': creditLimitColumn,
    'openingBalanceDateColumn': openingBalanceDateColumn,
    'transferGroupColumn': transferGroupColumn,
    'cardsTable': cardsTable,
    'userPreferencesTable': userPreferencesTable,
    'cardsAccountIndex': cardsAccountIndex,
    'cardsLast4Index': cardsLast4Index,
    'transferGroupIndex': transferGroupIndex,
    'insertDefaultUserPreferences': insertDefaultUserPreferences,
  };

  const v8Columns = [
    accountClassColumn,
    creditLimitColumn,
    openingBalanceDateColumn,
    transferGroupColumn,
  ];

  /// What `_onCreate` runs by name that did not exist before v8.
  ///
  /// Frozen on purpose, and deliberately not derived from `migrationsV8`:
  /// deriving it would make "new in v8" mean "named in the migration", so a
  /// statement added to `_onCreate` and forgotten in the migration would be
  /// excluded from the synthesised v7 schema as well, and the two sides would
  /// then agree about a table or an index that a real upgrade never gets. A
  /// v8 statement missing from this list fails loudly rather than quietly: it
  /// stays in the v7 schema, and the migration re-running it is an error.
  const v8Statements = <String>[
    'cardsTable',
    'cardsAccountIndex',
    'cardsLast4Index',
    'transferGroupIndex',
  ];

  /// The indexes v7 shipped with, frozen for the same reason.
  const v7Indexes = <String>[
    'idx_transactions_account',
    'idx_transactions_envelope',
    'idx_transactions_date',
    'idx_transactions_status',
    'idx_transactions_hash',
    'idx_envelopes_period',
    'idx_merchant_rules_pattern',
  ];

  /// The provider source, newlines normalised: the file is checked out with
  /// CRLF on Windows, where a pattern ending in a newline and `)` matches
  /// nothing.
  String providerSource() => File('lib/data/datasources/database_provider.dart')
      .readAsStringSync()
      .replaceAll('\r\n', '\n');

  String resolve(String text) => text.replaceAllMapped(
        RegExp(r'\$(\w+)'),
        (m) =>
            constants[m[1]] ?? (throw StateError('Unknown constant ${m[1]}')),
      );

  /// [ddl] as it stood at v7: comments dropped, v8 columns removed.
  String withoutV8Columns(String ddl) {
    final kept = ddl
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
    //
    // Matched through any trailing whitespace, not just up to the paren: a
    // statement lifted whole out of a triple-quoted literal carries the
    // newline and indent that closed it, and an end-anchored pattern without
    // that allowance silently declines to strip the comma - which SQLite then
    // rejects with a bare `near ")": syntax error`.
    return kept.replaceFirstMapped(
        RegExp(r',(\s*\)\s*)$'), (match) => match[1]!);
  }

  /// Every CREATE statement `_onCreate` executes, in order, each paired with
  /// the constant it came from where it came from one.
  ///
  /// Bounded to `_onCreate`'s body: `_onOpen` executes pragmas through the
  /// same call shape, and a pragma is not schema.
  List<({String? name, String sql})> onCreateStatements() {
    final source = providerSource();
    final from = source.indexOf('Future<void> _onCreate(');
    final to = source.indexOf('Future<void> _onUpgrade(');
    expect(from, greaterThan(-1));
    expect(to, greaterThan(from),
        reason: '_onCreate/_onUpgrade have moved; this test reads the schema '
            'out of the source between them.');

    final call = RegExp(
      r"""db\.execute\(\s*(?:'''([\s\S]*?)'''|'([^']*)'|(\w+))\s*\)""",
    );

    // Dart line comments dropped first. A commented-out `db.execute` still
    // matches the call pattern, so without this the synthesised fresh schema
    // would include a statement no fresh install runs - and would go on
    // agreeing with the upgraded one about it.
    final body = source
        .substring(from, to)
        .split('\n')
        .where((line) => !line.trimLeft().startsWith('//'))
        .join('\n');

    return call
        .allMatches(body)
        .map((m) {
          final name = m.group(3);
          final sql = name != null
              ? (constants[name] ??
                  (throw StateError('Unknown constant $name')))
              : resolve(m.group(1) ?? m.group(2)!);
          return (name: name, sql: sql);
        })
        .where((s) => s.sql.trimLeft().toUpperCase().startsWith('CREATE'))
        .toList();
  }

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
    /// The CREATE TABLE `_onCreate` runs for [table], constants resolved.
    String freshDdl(String table) {
      final match = RegExp('CREATE TABLE $table \\((?:.|\n)*?\n      \\)')
          .firstMatch(providerSource());
      expect(match, isNotNull,
          reason: 'The $table CREATE TABLE has moved or been reshaped; this '
              'test reads it out of _onCreate.');
      return resolve(match![0]!);
    }

    String v7Ddl(String table) => withoutV8Columns(freshDdl(table));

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

    /// Every index in [db], described by what it actually indexes.
    ///
    /// `sqlite_autoindex_*` is filtered out, deliberately. Neither path
    /// declares those - SQLite creates one per PRIMARY KEY or UNIQUE column -
    /// so they are a consequence of the column definitions the comparison
    /// above already covers, and their names are positional
    /// (`sqlite_autoindex_accounts_1`), which would report a column
    /// difference a second time under a name that identifies nothing.
    ///
    /// The description, rather than the bare name, is what makes a rename the
    /// least of what this catches: an index quietly moved to another column
    /// keeps its name and still fails.
    Future<Map<String, String>> indexesOf(Database db) async {
      final rows = await db.rawQuery(
        "SELECT name, tbl_name, sql FROM sqlite_master WHERE type = 'index' "
        "AND name NOT LIKE 'sqlite_autoindex_%' ORDER BY name",
      );

      final described = <String, String>{};
      for (final row in rows) {
        final name = row['name']! as String;
        final columns = (await db.rawQuery('PRAGMA index_info($name)'))
            .map((column) => column['name'])
            .join(', ');
        final unique = (row['sql']! as String).contains('CREATE UNIQUE');
        described[name] =
            '${row['tbl_name']}($columns)${unique ? ' UNIQUE' : ''}';
      }
      return described;
    }

    test('carry the same indexes, not only the same columns', () async {
      // Nothing above can see this. `PRAGMA table_info` does not report
      // indexes, and the seven pre-v8 CREATE INDEX calls are raw inline
      // literals rather than shared constants - so a drifted index would
      // leave a fresh install and an upgraded one differently indexed with
      // the rest of this file green. Same drift, in the dimension the column
      // comparison does not look at.
      //
      // Whole schema this time rather than one table: an index needs the
      // table it is on, and they span four of them.
      final statements = onCreateStatements();

      final fresh = await databaseFactory.openDatabase(inMemoryDatabasePath);
      addTearDown(() async {
        if (fresh.isOpen) await fresh.close();
      });
      for (final statement in statements) {
        await fresh.execute(statement.sql);
      }
      final freshIndexes = await indexesOf(fresh);
      await fresh.close();

      final upgraded =
          await databaseFactory.openDatabase(inMemoryDatabasePath);
      addTearDown(() async {
        if (upgraded.isOpen) await upgraded.close();
      });
      for (final statement in statements) {
        if (v8Statements.contains(statement.name)) continue;
        await upgraded.execute(withoutV8Columns(statement.sql));
      }
      for (final statement in migrationsV8) {
        await upgraded.execute(statement);
      }
      final upgradedIndexes = await indexesOf(upgraded);
      await upgraded.close();

      expect(upgradedIndexes, equals(freshIndexes));

      // Not vacuous: two empty maps are equal, and the three indexes v8 adds
      // are the ones this was written for.
      expect(
        freshIndexes.keys,
        containsAll(<String>[
          'idx_cards_account',
          'idx_cards_last4',
          'idx_transactions_transfer_group',
        ]),
      );

      // Described, not merely named. `indexesOf` appends ' UNIQUE' when the
      // declaration carries it, so this says what the index is on *and* that
      // it constrains nothing - which the equality above cannot say, because
      // both sides run the one `cardsLast4Index` constant and would move
      // together. Behavioural proof is in 'two cards can end in the same four
      // digits'; this is the cheap half that names the index.
      expect(freshIndexes['idx_cards_last4'], 'cards(last4)');
      expect(freshIndexes['idx_cards_account'], 'cards(account_id)');
    });
  });

  test('no index reaches a fresh install without also reaching an upgrade',
      () {
    // The executable comparison above synthesises the v7 schema from today's
    // `_onCreate` minus a frozen list of what v8 added, so an index added to
    // `_onCreate` alone - never listed there, never added to `migrationsV8` -
    // would appear on both of its sides and pass. This is the half that
    // catches that, and it is source-level rather than executed: every index
    // a fresh install creates is either one v7 already shipped or one the
    // migration creates too.
    final declaration = RegExp(r'CREATE (?:UNIQUE )?INDEX (\w+)');

    for (final statement in onCreateStatements()) {
      final name = declaration.firstMatch(statement.sql)?.group(1);
      if (name == null || v7Indexes.contains(name)) continue;

      expect(
        migrationsV8.any((migration) => migration.contains('INDEX $name ')),
        isTrue,
        reason: '$name is created on a fresh install but by no migration, so '
            'an upgraded database never gets it. Add it to migrationsV8 - or '
            'to this test\'s v7Indexes if it predates v8.',
      );
    }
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
