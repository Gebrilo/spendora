import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path/path.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sqflite_sqlcipher/sqflite.dart';

import 'migrations.dart';

/// Thrown when an encrypted database exists on disk but its encryption key
/// cannot be retrieved from secure storage.
///
/// This is deliberately fatal rather than silently recoverable: generating a
/// replacement key would leave every existing transaction permanently
/// unreadable while the app reported an empty budget.
class DatabaseKeyUnavailableException implements Exception {
  final String message;

  const DatabaseKeyUnavailableException(this.message);

  @override
  String toString() => 'DatabaseKeyUnavailableException: $message';
}

/// Provides encrypted database access.
///
/// Uses SQLCipher for database encryption with keys stored in
/// platform secure storage (Android Keystore / iOS Keychain).
class DatabaseProvider {
  static const String _databaseName = 'spendora.db';

  /// The schema version this build expects, and the newest version
  /// `migrationStatements` knows how to reach.
  ///
  /// Public so a test can hold it against `migrations.dart` as an imported
  /// constant rather than by string-matching this file. A forgotten bump is
  /// invisible at runtime: `onUpgrade` simply never runs the new statements,
  /// every reader falls back to its default, and the app behaves correctly
  /// while the new column silently does not exist.
  static const int databaseVersion = 8;
  static const String _encryptionKeyKey = 'db_encryption_key';

  static DatabaseProvider? _instance;
  static Database? _database;
  static Future<Database>? _opening;

  final FlutterSecureStorage _secureStorage;

  DatabaseProvider._({FlutterSecureStorage? secureStorage})
      : _secureStorage = secureStorage ?? const FlutterSecureStorage(
          aOptions: AndroidOptions(
            // encryptedSharedPreferences (androidx.security) is deliberately
            // NOT used: with it enabled the key could not be read back on the
            // second launch, so a replacement was generated and the existing
            // database became undecryptable. The default path wraps the AES
            // key with an Android Keystore RSA key instead.
            //
            // resetOnError must stay false. When true, a failed read deletes
            // the stored value and returns null, which is the worst possible
            // behaviour for a database key.
            resetOnError: false,
          ),
          iOptions: IOSOptions(
            accessibility: KeychainAccessibility.first_unlock_this_device,
          ),
        );

  /// Gets the singleton instance.
  static DatabaseProvider get instance {
    _instance ??= DatabaseProvider._();
    return _instance!;
  }

  /// Gets the database instance, initializing if needed.
  Future<Database> get database async {
    final opened = _database;
    if (opened != null) return opened;

    // Memoize the in-flight future, not just the result.
    //
    // `_database ??= await _initDatabase()` is not concurrency safe: the await
    // suspends between the null check and the assignment, so the several
    // repositories that all request the database during startup each ran a
    // full initialization. On a first run that meant each one generated its
    // own encryption key and wrote it to secure storage — the last write won,
    // but the database file had been created with a different key. Everything
    // worked until the next launch, which then could not decrypt it.
    _opening ??= _initDatabase();

    try {
      final db = await _opening!;
      _database = db;
      return db;
    } catch (_) {
      // Don't cache the failure — let a later caller retry.
      _opening = null;
      rethrow;
    }
  }

  /// Initializes the encrypted database.
  Future<Database> _initDatabase() async {
    final documentsDirectory = await getApplicationDocumentsDirectory();
    final path = join(documentsDirectory.path, _databaseName);

    // Whether a database is already on disk decides whether a missing key is
    // a first run or data loss.
    final databaseExists = await File(path).exists();
    final encryptionKey = await _getOrCreateEncryptionKey(
      databaseExists: databaseExists,
    );

    return openDatabase(
      path,
      version: databaseVersion,
      password: encryptionKey,
      onCreate: _onCreate,
      onUpgrade: _onUpgrade,
      onOpen: _onOpen,
    );
  }

  /// Returns the stored key, or creates one on a genuine first run.
  ///
  /// Throws [DatabaseKeyUnavailableException] when a database file already
  /// exists but no key can be read. Minting a fresh key in that situation
  /// orphans the existing data, which previously happened on every restart
  /// and presented as an empty budget rather than an error.
  Future<String> _getOrCreateEncryptionKey({
    required bool databaseExists,
  }) async {
    final existing = await _secureStorage.read(key: _encryptionKeyKey);

    if (existing != null) {
      debugPrint('DatabaseProvider: encryption key read from secure storage');
      return existing;
    }

    if (databaseExists) {
      throw const DatabaseKeyUnavailableException(
        'An encrypted database exists but its key is missing from secure '
        'storage. Refusing to generate a replacement, which would make the '
        'existing data permanently unreadable.',
      );
    }

    debugPrint('DatabaseProvider: no key and no database — first run, '
        'generating a new encryption key');
    final key = _generateSecureKey();
    await _secureStorage.write(key: _encryptionKeyKey, value: key);
    return key;
  }

  /// Generates a 256-bit cryptographically secure key.
  String _generateSecureKey() {
    final random = Random.secure();
    final values = List<int>.generate(32, (_) => random.nextInt(256));
    return base64Url.encode(values);
  }

  /// Creates the database schema.
  Future<void> _onCreate(Database db, int version) async {
    await db.execute('''
      CREATE TABLE accounts (
        id TEXT PRIMARY KEY,
        name TEXT NOT NULL,
        type TEXT NOT NULL,
        institution TEXT,
        current_balance_minor INTEGER NOT NULL DEFAULT 0,
        currency TEXT NOT NULL DEFAULT 'EGP',
        masked_card_digits TEXT,
        is_active INTEGER NOT NULL DEFAULT 1,
        display_order INTEGER NOT NULL DEFAULT 0,
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL,
        -- v6: the same definition the ALTER in migrations.dart uses, shared as
        -- a constant so this DDL cannot drift from the migration. Last of the
        -- columns because ALTER TABLE ADD COLUMN appends, so an upgraded
        -- database and a fresh one agree on ordinal position too.
        $openingBalanceColumn,
        -- v8: the same definitions the ALTERs in migrations.dart use, shared
        -- as constants for the same reason, and last for the same reason.
        --
        -- `account_class` is what stops a credit card being derived like a
        -- current account; `credit_limit_minor` is nullable because a limit
        -- nobody told us is not a limit of zero.
        $accountClassColumn,
        $creditLimitColumn,
        $openingBalanceDateColumn
      )
    ''');

    // Held in migrations.dart and executed verbatim by the v8 migration too,
    // so the table a fresh install creates and the one an upgrade creates
    // cannot be described differently.
    await db.execute(cardsTable);

    await db.execute('''
      CREATE TABLE budget_periods (
        id TEXT PRIMARY KEY,
        start_date TEXT NOT NULL,
        end_date TEXT NOT NULL,
        name TEXT NOT NULL,
        is_current INTEGER NOT NULL DEFAULT 0,
        created_at TEXT NOT NULL
      )
    ''');

    await db.execute('''
      CREATE TABLE envelopes (
        id TEXT PRIMARY KEY,
        name TEXT NOT NULL,
        icon TEXT NOT NULL,
        color_token TEXT,
        budget_period_id TEXT NOT NULL,
        allocated_amount_minor INTEGER NOT NULL DEFAULT 0,
        spent_amount_minor INTEGER NOT NULL DEFAULT 0,
        currency TEXT NOT NULL DEFAULT 'EGP',
        rollover_mode TEXT NOT NULL DEFAULT 'positiveOnly',
        rollover_amount_minor INTEGER NOT NULL DEFAULT 0,
        is_archived INTEGER NOT NULL DEFAULT 0,
        display_order INTEGER NOT NULL DEFAULT 0,
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL,
        -- v2: mirrors the ALTER in migrations.dart. Keep in sync.
        last_alert_level INTEGER NOT NULL DEFAULT 0,
        -- v3: mirrors the ALTERs in migrations.dart. Keep in sync.
        kind TEXT NOT NULL DEFAULT 'spending',
        target_amount_minor INTEGER,
        FOREIGN KEY (budget_period_id) REFERENCES budget_periods(id)
      )
    ''');

    await db.execute('''
      CREATE TABLE transactions (
        id TEXT PRIMARY KEY,
        account_id TEXT NOT NULL,
        envelope_id TEXT,
        transaction_type TEXT NOT NULL,
        amount_minor INTEGER NOT NULL,
        currency TEXT NOT NULL DEFAULT 'EGP',
        merchant_raw TEXT,
        merchant_normalized TEXT,
        transaction_date TEXT NOT NULL,
        source TEXT NOT NULL,
        source_reference_hash TEXT,
        confidence_score REAL NOT NULL DEFAULT 1.0,
        status TEXT NOT NULL DEFAULT 'confirmed',
        notes TEXT,
        transfer_to_account_id TEXT,
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL,
        -- v4: the same definition the ALTER in migrations.dart uses, shared as
        -- a constant so this DDL cannot drift from the migration. Last of the
        -- columns because ALTER TABLE ADD COLUMN appends, so an upgraded
        -- database and a fresh one agree on ordinal position too.
        $reportedBalanceColumn,
        -- v8: mirrors the ALTER in migrations.dart, shared as a constant and
        -- last among the columns for the reason given above. Nullable: a
        -- transaction that is not one leg of a transfer belongs to no group.
        $transferGroupColumn,
        FOREIGN KEY (account_id) REFERENCES accounts(id),
        FOREIGN KEY (envelope_id) REFERENCES envelopes(id),
        FOREIGN KEY (transfer_to_account_id) REFERENCES accounts(id)
      )
    ''');

    await db.execute('''
      CREATE TABLE transaction_splits (
        id TEXT PRIMARY KEY,
        transaction_id TEXT NOT NULL,
        envelope_id TEXT NOT NULL,
        amount_minor INTEGER NOT NULL,
        currency TEXT NOT NULL DEFAULT 'EGP',
        description TEXT,
        created_at TEXT NOT NULL,
        FOREIGN KEY (transaction_id) REFERENCES transactions(id) ON DELETE CASCADE,
        FOREIGN KEY (envelope_id) REFERENCES envelopes(id)
      )
    ''');

    // SUPERSEDED by the savings envelope kind (v3).
    //
    // Savings goals are now envelopes with `kind = 'savings'` and a
    // `target_amount_minor`, which is what the user asked for: one list where
    // a goal sits alongside the budgets. `SavingsGoal`, `SavingsGoalRepository`
    // and this table were never implemented beyond the domain layer - there is
    // no model, no repository implementation, no UI and no writer - so this
    // table is empty on every install that exists.
    //
    // It is kept, rather than dropped, only because dropping it buys nothing
    // and a DROP in a migration is the kind of statement that is dangerous to
    // get wrong. Do not build on it; extend `Envelope`/`EnvelopeKind` instead.
    await db.execute('''
      CREATE TABLE savings_goals (
        id TEXT PRIMARY KEY,
        name TEXT NOT NULL,
        icon TEXT NOT NULL,
        color_token TEXT,
        target_amount_minor INTEGER NOT NULL,
        current_amount_minor INTEGER NOT NULL DEFAULT 0,
        currency TEXT NOT NULL DEFAULT 'EGP',
        target_date TEXT,
        linked_account_id TEXT,
        linked_envelope_id TEXT,
        is_achieved INTEGER NOT NULL DEFAULT 0,
        is_archived INTEGER NOT NULL DEFAULT 0,
        display_order INTEGER NOT NULL DEFAULT 0,
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL,
        FOREIGN KEY (linked_account_id) REFERENCES accounts(id),
        FOREIGN KEY (linked_envelope_id) REFERENCES envelopes(id)
      )
    ''');

    await db.execute('''
      CREATE TABLE merchant_rules (
        id TEXT PRIMARY KEY,
        merchant_pattern TEXT NOT NULL,
        envelope_id TEXT NOT NULL,
        source TEXT NOT NULL,
        confidence REAL NOT NULL DEFAULT 1.0,
        usage_count INTEGER NOT NULL DEFAULT 0,
        confirmation_count INTEGER NOT NULL DEFAULT 0,
        is_active INTEGER NOT NULL DEFAULT 1,
        created_at TEXT NOT NULL,
        last_used_at TEXT,
        FOREIGN KEY (envelope_id) REFERENCES envelopes(id)
      )
    ''');

    // Held in migrations.dart, not inline here, so a test can execute the very
    // string a fresh install runs. Nothing else in the repo ever calls
    // `_onCreate`, so a typo in this DDL is invisible to the whole suite and
    // surfaces only as a failed open on a first launch.
    await db.execute(userPreferencesTable);

    // Create indexes for common queries
    await db.execute('CREATE INDEX idx_transactions_account ON transactions(account_id)');
    await db.execute('CREATE INDEX idx_transactions_envelope ON transactions(envelope_id)');
    await db.execute('CREATE INDEX idx_transactions_date ON transactions(transaction_date)');
    await db.execute('CREATE INDEX idx_transactions_status ON transactions(status)');
    await db.execute('CREATE INDEX idx_transactions_hash ON transactions(source_reference_hash)');
    await db.execute('CREATE INDEX idx_envelopes_period ON envelopes(budget_period_id)');
    await db.execute('CREATE INDEX idx_merchant_rules_pattern ON merchant_rules(merchant_pattern)');
    // Held in migrations.dart and run by the v8 migration too, for the reason
    // `cardsTable` is: a fresh install and an upgrade must not disagree about
    // which lookups are indexed. Neither is UNIQUE - see `cardsLast4Index`.
    await db.execute(cardsAccountIndex);
    await db.execute(cardsLast4Index);
    await db.execute(transferGroupIndex);

    // Insert default preferences. Shared with `deleteAllData`, which restores
    // the row by running exactly this statement again.
    await db.execute(insertDefaultUserPreferences);

    debugPrint('Database created with version $version');
  }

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

  /// Called when database is opened.
  ///
  /// Runs per *connection*, which is what the last two pragmas are here for.
  /// [_instance] and [_database] are `static`, and statics are per-isolate, so
  /// the hourly WorkManager sweep (`background/scan_task.dart`) asks for a
  /// connection of its own while the UI isolate is holding one.
  ///
  /// It does not usually get one. sqflite's Android plugin keeps its
  /// single-instance map in static fields, which are per *process*, and the
  /// worker's engine lives in the app's process — so the sweep is handed the
  /// UI's existing connection instead (see the notes in `scan_task.dart`).
  /// These pragmas are therefore insurance rather than the fix: they cover the
  /// arrangements where that dedup does not apply — a worker in its own
  /// `android:process`, a second app process, `singleInstance: false` — and
  /// they cost one statement each at open.
  ///
  /// * `journal_mode = WAL` is a property of the database file, so setting it
  ///   on any connection is enough; it is set here because that is the one
  ///   place every connection passes through. It lets a reader carry on while a
  ///   writer works, where the default rollback journal locks the whole file.
  /// * `busy_timeout` is per-connection state and therefore has to be set on
  ///   every one of them, or the connection that missed out fails its write
  ///   immediately with "database is locked" instead of waiting the five
  ///   seconds it takes the other to finish.
  Future<void> _onOpen(Database db) async {
    // Enable foreign keys
    await db.execute('PRAGMA foreign_keys = ON');

    // rawQuery for both, not execute. These two pragmas *answer* — with the
    // journal mode that was adopted and with the timeout that was set — and
    // the Android SQLite binding refuses a returning statement on the execute
    // path with "Queries can be performed using SQLiteDatabase query or
    // rawQuery methods only". Thrown from inside `onOpen` that is not a
    // recoverable warning: it aborts the open, so every launch lands on
    // `DatabaseErrorScreen` and the app has no database at all. Learnt on
    // device; there is no unit test in this project that opens real SQLite.
    await db.rawQuery('PRAGMA journal_mode = WAL');
    await db.rawQuery('PRAGMA busy_timeout = 5000');
  }

  /// Closes the database connection.
  Future<void> close() async {
    final db = _database;
    if (db != null && db.isOpen) {
      await db.close();
      _database = null;
      _opening = null;
    }
  }

  /// Deletes all data from the database.
  /// WARNING: This is destructive and irreversible.
  Future<void> deleteAllData() async {
    final db = await database;

    await db.transaction((txn) async {
      await txn.delete('transaction_splits');
      await txn.delete('transactions');
      await txn.delete('merchant_rules');
      await txn.delete('savings_goals');
      await txn.delete('envelopes');
      await txn.delete('budget_periods');
      await txn.delete('accounts');

      // Reset preferences by re-seeding the row rather than assigning to it.
      //
      // This was a sixteen-column UPDATE, and every one of those assignments
      // restated that column's own SQL DEFAULT - so deleting the row and
      // running the same INSERT `_onCreate` runs reaches an identical result
      // while restating nothing. That removes one of the copies
      // `UserPreferences.defaults()` warns about, taking the count from five
      // to four.
      //
      // It also fixes a bug that the UPDATE had no way of not having:
      // `sweep_target_envelope_id` was missing from it, so a nominated sweep
      // target survived "Erase All Data" and went on naming an envelope that
      // had just been deleted. Nothing here has to remember the column now.
      //
      // Delegating to `UserPreferencesRepositoryImpl.reset()` instead would
      // invert the dependency - that repository is built on this datasource -
      // and could not join the transaction open here.
      for (final statement in resetUserPreferences) {
        await txn.execute(statement);
      }
    });
  }

  /// Completely destroys the database and encryption key.
  /// WARNING: This is permanent and irreversible.
  Future<void> destroyDatabase() async {
    await close();

    // Delete the database file
    final documentsDirectory = await getApplicationDocumentsDirectory();
    final path = join(documentsDirectory.path, _databaseName);
    await databaseFactory.deleteDatabase(path);

    // Delete the encryption key
    await _secureStorage.delete(key: _encryptionKeyKey);

    _database = null;
    _opening = null;
  }
}
