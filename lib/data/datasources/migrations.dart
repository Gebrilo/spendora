/// Schema migrations, expressed as plain SQL so they can be unit-tested.
///
/// `sqflite_common_ffi` has no SQLCipher build, so an encrypted database cannot
/// be opened in the Flutter test runner. Keeping the statements in a pure
/// function lets the migration be verified without one.
library;

/// Columns introduced in version 2.
///
/// Any change here must be mirrored in `DatabaseProvider._onCreate`, which
/// builds a version 2 schema directly for fresh installs. A fresh create and an
/// upgraded version 1 database must end up with identical schemas.
const _v2 = <String>[
  'ALTER TABLE user_preferences ADD COLUMN display_name TEXT',
  'ALTER TABLE user_preferences ADD COLUMN notify_envelope_threshold INTEGER NOT NULL DEFAULT 1',
  'ALTER TABLE user_preferences ADD COLUMN notify_salary INTEGER NOT NULL DEFAULT 1',
  'ALTER TABLE user_preferences ADD COLUMN notify_summary INTEGER NOT NULL DEFAULT 1',
  'ALTER TABLE user_preferences ADD COLUMN notify_needs_review INTEGER NOT NULL DEFAULT 1',
  'ALTER TABLE user_preferences ADD COLUMN envelope_warn_percent INTEGER NOT NULL DEFAULT 80',
  'ALTER TABLE envelopes ADD COLUMN last_alert_level INTEGER NOT NULL DEFAULT 0',
];

/// Columns introduced in version 3: the savings/goal envelope kind.
///
/// Any change here must be mirrored in `DatabaseProvider._onCreate`, as with
/// [_v2] above.
///
/// `kind` defaults to `'spending'`, which is what makes the upgrade safe:
/// every envelope that already exists was created as a budget to spend down,
/// and must keep behaving that way. A default of `'savings'`, or a nullable
/// column read as savings, would silently reinterpret the whole of an existing
/// budget - and would stop budget alerts firing for any of it.
///
/// `target_amount_minor` is nullable on purpose: NULL means "no goal set",
/// which is the correct state for every pre-v3 row and for a spending
/// envelope. A `NOT NULL DEFAULT 0` would be indistinguishable from a goal of
/// zero.
const _v3 = <String>[
  "ALTER TABLE envelopes ADD COLUMN kind TEXT NOT NULL DEFAULT 'spending'",
  'ALTER TABLE envelopes ADD COLUMN target_amount_minor INTEGER',
];

/// The reported-balance column, shared with `DatabaseProvider._onCreate`.
///
/// Declared once and interpolated into both the migration and the CREATE TABLE
/// so a fresh install and an upgraded database cannot drift apart. The three
/// column sets above rely on a comment asking the next person to remember;
/// this one does not need to be remembered.
const reportedBalanceColumn = 'reported_balance_minor INTEGER';

/// Columns introduced in version 4: the balance the bank reported.
///
/// Mirrored into `DatabaseProvider._onCreate` by construction rather than by
/// hand - see [reportedBalanceColumn].
///
/// Nullable on purpose, and it must stay nullable: NULL means "this message
/// stated no balance", which is the correct and common case - a credit-card
/// charge reports an available *limit*, not a balance, and the two must never
/// be conflated. A `NOT NULL DEFAULT 0` would be indistinguishable from a
/// genuinely empty account.
const _v4 = <String>[
  'ALTER TABLE transactions ADD COLUMN $reportedBalanceColumn',
];

/// The column introduced in version 5, shared with `_onCreate` as [_v4]'s is.
///
/// Nullable, and it must stay nullable: NULL means "no envelope has been chosen
/// to receive the leftover money at the end of a cycle", which is the correct
/// state for every existing install and for anyone who keeps no savings
/// envelope. With no target, a rollover carries leftovers nowhere rather than
/// guessing an envelope to move real money into.
const sweepTargetColumn = 'sweep_target_envelope_id TEXT';

const _v5 = <String>[
  'ALTER TABLE user_preferences ADD COLUMN $sweepTargetColumn',
];

/// The column introduced in version 6, shared with `_onCreate` as [_v4]'s is.
///
/// `NOT NULL DEFAULT 0` on purpose, and unlike the four nullable columns above
/// there is no "unset" state to represent: every account was opened holding
/// *some* amount, and an account opened holding nothing holds zero. A NULL here
/// would have to be read as zero at every use anyway.
const openingBalanceColumn =
    'opening_balance_minor INTEGER NOT NULL DEFAULT 0';

/// Columns introduced in version 6: the balance an account was opened with.
///
/// `current_balance_minor` already existed and was already written from the
/// opening balance the user typed - but it is also the column that
/// reconciliation overwrites with whatever balance the bank last quoted, so the
/// figure the user entered survived only until the first import. Deriving a
/// balance needs a starting point that nothing overwrites, which is what this
/// column is.
///
/// The second statement is the migration's whole substance. Existing rows are
/// backfilled from `current_balance_minor`, which is the best available answer
/// and, for the common case, the exact one:
///
/// * An account that was never reconciled still holds precisely the opening
///   balance that was typed into the add-account form.
/// * An account that *was* reconciled holds a bank-reported balance. That is
///   not its opening balance - but `AccountBalanceSync` anchors on the reported
///   balance whenever one exists and never reads this column for such an
///   account, so the inherited value is unused rather than wrong.
///
/// Leaving them at the DEFAULT 0 instead would zero the balance of every
/// account on an install whose messages report no balance at all - a
/// cash-only user, or a credit card, which quotes an available limit rather
/// than a balance.
const _v6 = <String>[
  'ALTER TABLE accounts ADD COLUMN $openingBalanceColumn',
  'UPDATE accounts SET opening_balance_minor = current_balance_minor',
];

/// The column introduced in version 7, shared with `_onCreate` as [_v4]'s is.
///
/// `NOT NULL DEFAULT 90` on purpose - but not for the reason
/// [openingBalanceColumn] is. There an unset state genuinely could not exist;
/// here one can be described: NULL meaning "no limit, read the whole inbox".
/// `MisparsedAmountRepair` approximates exactly that with its deliberately wide
/// pass. It is rejected because a repair runs once and a scan runs on every
/// sweep, over an inbox that only grows, so "everything" would make the routine
/// case as expensive as the exceptional one - and it is rejected at the schema
/// rather than left to each reader, because a NULL would otherwise have to be
/// turned into some finite number of days at every use, which is the drift this
/// column exists to prevent.
///
/// 90 because that is the window every install scanned before this was
/// configurable, so the upgrade changes no behaviour. Defaulting shorter would
/// silently narrow it: the background sweep would stop reaching messages 31-90
/// days old, and a re-scan that used to backfill a gap would find nothing
/// there. Nothing would report that. An empty scan is indistinguishable from a
/// working scan that found nothing new - the same trap
/// `UserPreferences.minScanLookbackDays` documents - so the loss would surface
/// much later, as transactions that were never imported.
const scanLookbackColumn = 'scan_lookback_days INTEGER NOT NULL DEFAULT 90';

const _v7 = <String>[
  'ALTER TABLE user_preferences ADD COLUMN $scanLookbackColumn',
];

/// The columns introduced in version 8, shared with `_onCreate` as [_v4]'s are.
///
/// `account_class` is `NOT NULL DEFAULT 'asset'` for the reason [_v3]'s `kind`
/// defaults to `'spending'`: the default is what an *existing* row inherits,
/// and every account that exists today is one the app has been treating as a
/// pool of money. Asset is therefore the only safe default - but it is also
/// wrong for a credit card, which is what the backfill below is for.
///
/// `credit_limit_minor` is nullable and must stay nullable. NULL means "we
/// were never told a limit", which is the true state of every account this
/// migration touches, and the UI omits available credit rather than quoting a
/// number nobody gave it. `NOT NULL DEFAULT 0` would be indistinguishable
/// from a real limit of zero - a card reading as permanently maxed out.
///
/// `opening_balance_date` is nullable for the same kind of reason: NULL means
/// "no date was recorded", and a derivation that sees no date applies every
/// transaction, which is exactly what every pre-v8 install already did. Any
/// concrete default would silently discard the transactions before it.
///
/// `transfer_group_id` is nullable because a transaction that is not part of a
/// transfer belongs to no group, and that is nearly all of them.
const accountClassColumn = "account_class TEXT NOT NULL DEFAULT 'asset'";
const creditLimitColumn = 'credit_limit_minor INTEGER';
const openingBalanceDateColumn = 'opening_balance_date TEXT';
const transferGroupColumn = 'transfer_group_id TEXT';

/// The `cards` CREATE TABLE, executed verbatim by both the migration and
/// `_onCreate`.
///
/// A card holds no balance. It exists to answer "which account did this SMS
/// touch?" and to give that account a name on screen. A debit card's
/// [account_id] is its current account, so a debit purchase reduces the
/// account - the card is not a second pool of money.
const cardsTable = '''
  CREATE TABLE cards (
    id TEXT PRIMARY KEY,
    account_id TEXT NOT NULL,
    nickname TEXT NOT NULL,
    last4 TEXT,
    kind TEXT NOT NULL,
    created_at TEXT NOT NULL,
    FOREIGN KEY (account_id) REFERENCES accounts(id) ON DELETE CASCADE
  )
''';

/// The two lookups `cards` exists to serve, indexed like every other hot
/// column in the schema.
///
/// `last4` is the one message ingestion reads on every imported SMS - see
/// `MessageIngestionService._resolveAccount` - and `account_id` is the one an
/// account screen reads to name its cards. Both are shared with `_onCreate` for
/// the reason [cardsTable] is: a fresh install and an upgrade must not end up
/// with different indexes.
///
/// Deliberately **not** UNIQUE, and that is a rule rather than an omission. Two
/// cards can legitimately end in the same four digits - across two banks it is
/// roughly a 1-in-10,000 collision per pair, and one user holding a debit and a
/// credit card both ending 1234 is a support ticket, not a thought experiment.
/// A unique index would make that state unrepresentable, and a later
/// `CREATE UNIQUE INDEX` would fail outright on exactly the databases that
/// already hold a duplicate, bricking the upgrade for the users it was meant to
/// protect. Ambiguity is resolved where it arises - resolution refuses to guess
/// between two matches and flags the message for review - not by forbidding the
/// data.
///
/// Pinned by `migration_v8_test.dart`'s 'two cards can end in the same four
/// digits', which stores the state and reads it back. That is the test to
/// consult before tightening this, and see [transferGroupIndex] for why the
/// schema-parity comparison cannot answer the question.
const cardsAccountIndex = 'CREATE INDEX idx_cards_account ON cards(account_id)';
const cardsLast4Index = 'CREATE INDEX idx_cards_last4 ON cards(last4)';

/// The index `transactions.transfer_group_id` was added in v8 without.
///
/// The column pairs the two rows of one transfer, so it is read to find a row's
/// partner and to let analytics count a linked pair once rather than twice -
/// both lookups by group, over the largest table in the schema. Every other
/// foreign key and hot column in `_onCreate` is indexed; this one was simply
/// missed.
///
/// Declared as a constant, unlike the seven inline `CREATE INDEX` literals it
/// sits beside, and the departure is deliberate: a duplicated literal is free to
/// drift, and one string executed from both places cannot. `_onCreate` and
/// [migrationsV8] each run this same constant, so a fresh install and an
/// upgraded one describe the index identically by construction.
///
/// `migration_v8_test.dart` now checks the same property from the other side,
/// comparing `sqlite_master`'s indexes across a migrated v7 and a fresh v8 by
/// `name -> table(columns)` rather than by name alone. Belt and braces, not
/// redundancy: the constant makes drift impossible to write, and the test
/// catches an index added to one path and not the other.
///
/// That comparison does **not** pin [cardsLast4Index]'s non-uniqueness, and it
/// used to be claimed here that it did. It cannot: both of its sides execute
/// this one constant, so changing it to `CREATE UNIQUE INDEX` moves them
/// together and the comparison still passes - and the source-level index test
/// beside it matches `CREATE (?:UNIQUE )?INDEX`, which accepts UNIQUE
/// explicitly. Non-uniqueness is pinned instead by
/// `migration_v8_test.dart`'s 'two cards can end in the same four digits',
/// which stores two rows sharing a `last4` and would fail with
/// `UNIQUE constraint failed` - plus an assertion in the comparison itself
/// that `idx_cards_last4` describes as `cards(last4)` with no UNIQUE.
const transferGroupIndex =
    'CREATE INDEX idx_transactions_transfer_group ON transactions(transfer_group_id)';

/// Version 8: credit cards stop being current accounts that happen to be
/// overdrawn.
///
/// Additive only. The `UPDATE` is the substance: it reinterprets each existing
/// credit-card account's already-negative balance as debt. No balance is
/// rewritten and no row is removed, so a user who downgrades still has every
/// figure they had.
///
/// The literal `'liability'` is not interpolated from `AccountClass`, and must
/// not be. Migration text is frozen history - a statement that has already run
/// on a user's device cannot be edited afterwards - so interpolating live code
/// would let a later rename of the enum quietly make old and new installs
/// disagree about what this migration did. `AccountClass`'s wire values are
/// pinned to these same literals by `test/unit/domain/account_class_test.dart`,
/// which is where the two are held together.
///
/// `type = 'creditCard'` is a raw literal for the same reason. It is what
/// `AccountModel.fromEntity` has always written - `entity.type.name` - so it
/// is what is already in the column, and `migration_v8_test.dart` pins the
/// enum constant's name to it. A card is identified by what is stored, not by
/// anything the user is asked to confirm.
const migrationsV8 = <String>[
  'ALTER TABLE accounts ADD COLUMN $accountClassColumn',
  'ALTER TABLE accounts ADD COLUMN $creditLimitColumn',
  'ALTER TABLE accounts ADD COLUMN $openingBalanceDateColumn',
  'ALTER TABLE transactions ADD COLUMN $transferGroupColumn',
  cardsTable,
  cardsAccountIndex,
  cardsLast4Index,
  transferGroupIndex,
  "UPDATE accounts SET account_class = 'liability' WHERE type = 'creditCard'",
];

/// The `user_preferences` CREATE TABLE, executed verbatim by
/// `DatabaseProvider._onCreate`.
///
/// Lifted out of that private method for the reason this library exists: a
/// fresh install runs this DDL and nothing else, so until it lived here no
/// test could execute it. A missing comma is not a lint and not a failing
/// unit test — it is a `SQLiteException` thrown inside `onCreate`, which
/// aborts the open and lands every first launch on `DatabaseErrorScreen` with
/// no database at all. `test/unit/data/user_preferences_round_trip_test.dart`
/// now runs this string against real SQLite, so that class of typo fails a
/// test instead of a release.
///
/// The other seven tables — accounts, budget_periods, envelopes,
/// transactions, transaction_splits, savings_goals, merchant_rules — are
/// still inline in `_onCreate`, and so still have no executable coverage.
/// They are not lifted here because nothing yet drives them from a test; move
/// one when something does, not before.
///
/// Interpolates [sweepTargetColumn] and [scanLookbackColumn] rather than
/// restating them, so the fresh-install schema and the ALTER that upgrades an
/// existing database cannot describe the same column differently.
const userPreferencesTable = '''
      CREATE TABLE user_preferences (
        id INTEGER PRIMARY KEY CHECK (id = 1),
        preferred_currency TEXT NOT NULL DEFAULT 'EGP',
        locale TEXT NOT NULL DEFAULT 'en_EG',
        first_day_of_budget_month INTEGER NOT NULL DEFAULT 1,
        $sweepTargetColumn,
        biometric_lock_enabled INTEGER NOT NULL DEFAULT 0,
        require_auth_on_open INTEGER NOT NULL DEFAULT 1,
        hide_amounts_in_app_switcher INTEGER NOT NULL DEFAULT 1,
        generic_notifications INTEGER NOT NULL DEFAULT 0,
        onboarding_completed INTEGER NOT NULL DEFAULT 0,
        theme_mode TEXT NOT NULL DEFAULT 'system',
        updated_at TEXT NOT NULL,
        -- v2: mirrors the ALTERs above. Keep in sync.
        display_name TEXT,
        notify_envelope_threshold INTEGER NOT NULL DEFAULT 1,
        notify_salary INTEGER NOT NULL DEFAULT 1,
        notify_summary INTEGER NOT NULL DEFAULT 1,
        notify_needs_review INTEGER NOT NULL DEFAULT 1,
        envelope_warn_percent INTEGER NOT NULL DEFAULT 80,
        -- v7: the same definition the ALTER above uses, shared as a constant
        -- so this DDL cannot drift from the migration. Last of the columns
        -- because ALTER TABLE ADD COLUMN appends, so an upgraded database and
        -- a fresh one agree on ordinal position too.
        $scanLookbackColumn
      )
''';

/// Seeds the singleton preferences row, relying on the DDL for every value.
///
/// Every column in [userPreferencesTable] except `id` and `updated_at` carries
/// a `DEFAULT`, so this one statement restores the whole row to
/// `UserPreferences.defaults()` — which is why `DatabaseProvider.deleteAllData`
/// runs a DELETE and this INSERT rather than a sixteen-column UPDATE that had
/// to restate each default by hand.
const insertDefaultUserPreferences = '''
      INSERT INTO user_preferences (id, updated_at)
      VALUES (1, datetime('now'))
''';

/// Restores the preferences row to every default, for "Erase All Data".
///
/// A DELETE and the seeding INSERT, rather than an UPDATE assigning each
/// column. The UPDATE this replaces listed sixteen assignments and every one
/// of them restated that column's own `DEFAULT` — so the same result is
/// available by letting SQLite apply them, and the version that cannot fall
/// out of step is the one that does not restate anything.
///
/// It also fixes a bug by construction. `sweep_target_envelope_id` was absent
/// from that UPDATE, so a nominated sweep target survived "Erase All Data"
/// and pointed at an envelope that had just been deleted. Here it returns to
/// its NULL default because nothing has to remember to clear it.
///
/// Safe as a DELETE: no foreign key references `user_preferences`, and
/// `CHECK (id = 1)` is satisfied by the INSERT that follows.
///
/// **Must run inside a transaction.** This is a precondition, not a
/// description of the one caller. `UserPreferencesRepositoryImpl.get`
/// re-inserts the singleton row when it finds the table empty, and `update`
/// invokes `get` through `_notify` *without awaiting it* — so a write can
/// still be in flight when these statements run. Bare, the DELETE and that
/// defensive INSERT collide:
///
/// ```
/// SqliteException(1555): UNIQUE constraint failed: user_preferences.id
/// ```
///
/// `DatabaseProvider.deleteAllData` already holds a transaction, which
/// serialises the stray read behind the commit. Measured: with the
/// transaction removed, the erase tests in
/// `test/unit/data/user_preferences_round_trip_test.dart` fail 5 runs out of
/// 5 — and always the same one, the only one that calls `update` and then
/// erases with nothing awaited in between. So the trigger is structural
/// rather than a flake to retry: it fires exactly when a preceding `update`
/// has left an un-drained `_notify` behind.
const resetUserPreferences = <String>[
  'DELETE FROM user_preferences',
  insertDefaultUserPreferences,
];

/// The statements needed to move a database from [from] to [to].
///
/// Returns them in the order they must run. An empty list means no work.
List<String> migrationStatements({required int from, required int to}) {
  final statements = <String>[];
  if (from < 2 && to >= 2) statements.addAll(_v2);
  if (from < 3 && to >= 3) statements.addAll(_v3);
  if (from < 4 && to >= 4) statements.addAll(_v4);
  if (from < 5 && to >= 5) statements.addAll(_v5);
  if (from < 6 && to >= 6) statements.addAll(_v6);
  if (from < 7 && to >= 7) statements.addAll(_v7);
  if (from < 8 && to >= 8) statements.addAll(migrationsV8);
  return statements;
}
