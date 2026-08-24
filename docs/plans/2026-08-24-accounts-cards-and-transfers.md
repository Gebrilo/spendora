# Accounts, Cards and Transfers Implementation Plan

> **For Claude:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task.

**Goal:** Model where the money actually is and where the debt actually is — so a credit-card purchase becomes debt rather than a hole in the current account, and paying that card moves money instead of counting as a second expense.

**Architecture:** The existing balance engine is already derived-not-accumulated and is kept. Credit cards become a *liability account class* on the existing `accounts` table, so one derivation serves both kinds and the app never grows a second balance system. Outstanding debt and available credit are read-side projections of the same derived balance, never stored. Transfers already work as a single row with `transfer_to_account_id`; a credit-card payment is exactly that row and needs no new arithmetic.

**Tech Stack:** Flutter 3.x, Dart, Riverpod, SQLite (SQLCipher) at schema v7 → v8, `Money` integer minor units, `flutter_test`.

---

## Deliverable 1 — Current architecture findings

Measured on branch `feat/sms-transaction-direction` (note: `main` is 144 commits behind and has none of this).

| Area | File | State |
|---|---|---|
| Money | `lib/domain/value_objects/money.dart` | Integer minor units throughout. **No float problem.** |
| Balance derivation | `lib/application/services/budget/account_balance_sync.dart:118` | `deriveAccountBalance` = anchor-or-opening + Σ movements since. Recomputed, never accumulated. **Sound.** |
| Opening balance | `accounts.opening_balance_minor` (v6) | Amount only. **No date.** |
| Envelope spend | `lib/application/services/budget/envelope_spend_sync.dart` | Recomputed. `affectsEnvelopeSpending` = purchase\|cashExpense\|bankFee. **Transfers already excluded.** |
| Analytics | `lib/application/services/insights/insights_service.dart:60-86` | Transfers and ATM already excluded from expenses. |
| Unallocated pool | `lib/application/services/budget/unallocated_money.dart:170` | Sums **every** active account. |
| Transfers | `Transaction.transfer` + `transfer_to_account_id` | One row, two accounts. No linking id. |
| SMS resolution | `message_ingestion_service.dart:351` | Card suffix, else **first bank account**. No bank matching. |
| Dedup | `sourceReferenceHash` | Same SMS twice = caught. Two SMS, one transfer = **not** caught. |
| Migrations | `lib/data/datasources/migrations.dart` | Strictly additive `ALTER TABLE ADD COLUMN`, DDL constants shared with `_onCreate`. Follow this pattern exactly. |

**Baseline: 910 tests passing.**

## Deliverable 2 — Root cause

The reported `-56,000` has **two independent causes**, and the second is the real one.

**Cause A — opening balance is optional and defaults to zero.**
`accounts_screen.dart:257` labels the field `'Opening balance (optional)'`; empty text → `null` → `Money.zero`. The derivation then computes `0 + (−56,000) = −56,000`. This is a defaulting bug, not an accounting-model bug — the engine did exactly what it was told.

**Cause B — credit cards are a label, nothing more.**
`AccountType.creditCard` carries a display name and an icon and *no behaviour*. A credit-card account runs through the identical asset derivation, so:

- a 1,000 credit purchase drives that account's balance to **−1,000**;
- there is no `creditLimit`, no `outstandingBalance`, no `availableCredit` anywhere in `lib/`;
- and `deriveUnallocatedMoney:178` adds that **−1,000 straight into the money-you-have pool**, because it sums every active account without asking what kind it is.

So credit spending silently eats the cash figure. That is the accounting error the spec is describing, and it is the one worth fixing at the root.

**What is *not* the cause:** balances are not computed as `income − expenses`. That mechanism does not exist in this codebase.

## Deliverable 3 — Proposed domain model

**Decision: extend `Account` with a class discriminator. Do not add a parallel `CreditCard` entity.**

A separate entity would fork every repository, provider, screen and sync path in the app — two competing balance systems, which the brief explicitly forbids. One table with a discriminator keeps one derivation.

```
accounts
  id, name, type, institution
  account_class      TEXT NOT NULL DEFAULT 'asset'   -- 'asset' | 'liability'   NEW v8
  credit_limit_minor INTEGER                          -- liability only, NULL   NEW v8
  opening_balance_minor INTEGER                       -- exists (v6)
  opening_balance_date  TEXT                          -- NULL = beginning of time NEW v8
  current_balance_minor INTEGER                       -- derived cache, signed
```

**Sign convention — one rule, applied everywhere:** `current_balance_minor` is always *signed from the account holder's perspective*. An asset account holds positive money. A liability account holds negative money: owing 1,000 stores `−1000`.

Everything else is a projection:

```
outstandingBalance = max(0, −currentBalance)      // liability only
availableCredit    = creditLimit − outstandingBalance
totalCash          = Σ balance  where class = asset
totalCreditDebt    = Σ outstandingBalance where class = liability
netPosition        = totalCash − totalCreditDebt
```

`availableCredit` is **derived, never persisted** — as the brief asks.

**Why this makes the acceptance scenario fall out for free.** A credit-card payment is a `transfer` from the current account to the card account. The existing `_deltaFor` already credits `+amount` to an account named by `transfer_to_account_id`. So the card's balance moves `−1000 → 0`, outstanding `1000 → 0`, available `49,000 → 50,000`, and `insights_service` already excludes transfers from expenses. **The engine needs no new arithmetic.**

**Cards.** A debit card must not be its own pool of money. New table, used for SMS matching and display only — it holds no balance:

```
cards
  id, account_id (FK accounts, ON DELETE CASCADE)
  nickname, last4, kind TEXT ('debit'|'credit'), created_at
```

A debit card's `account_id` points at its current account, so a debit purchase resolves to — and reduces — the account. A credit card's `account_id` points at the liability account. One resolution path, no special-casing.

**Bank — deliberate YAGNI.** `institution` is already a free-text column on `accounts` and is already displayed. A `banks` table would add a join and a management screen to buy grouping we can get from the existing string. Deferred; revisit if per-bank settings are ever needed.

## Deliverable 4 — Balance rules

`account` = the account the row is on. `dest` = `transfer_to_account_id`.

| Event | Type | account balance | outstanding | available | income | expense | envelope | net position |
|---|---|---|---|---|---|---|---|---|
| Debit purchase | `purchase` on asset | −amt | — | — | — | +amt | −amt | −amt |
| Credit purchase | `purchase` on liability | −amt | +amt | −amt | — | +amt | −amt | −amt |
| Cash withdrawal | `atmWithdrawal` | −amt, cash +amt | — | — | — | — | — | 0 |
| Salary / income | `income` on asset | +amt | — | — | +amt | — | — | +amt |
| Refund (debit) | `refund` on asset | +amt | — | — | — | −amt | +amt | +amt |
| Refund (credit) | `refund` on liability | +amt | −amt | +amt | — | −amt | +amt | +amt |
| Account → account | `transfer` | −amt, dest +amt | — | — | — | — | — | 0 |
| Account → credit card | `transfer` to liability | −amt, card +amt | −amt | +amt | — | — | — | 0 |
| Credit-card payment | same row as above | as above | as above | as above | — | — | — | 0 |
| Card opening debt | `opening_balance_minor` = −debt | seeds outstanding | — | — | — | — | — | −debt |
| Bank opening balance | `opening_balance_minor` | seeds balance | — | — | — | — | — | +bal |
| Manual adjustment | `adjustment` | ±amt | ±amt | ∓amt | — | — | — | ±amt |
| Send money to a person | `purchase` (**not** transfer) | −amt | — | — | — | +amt | −amt | −amt |

The last row is the Account → External distinction: a transfer requires a destination account *the user owns*. The UI only offers owned accounts, so paying a person stays an expense by construction.

## Deliverable 5 — Migration strategy (v7 → v8)

Additive only. Four `ALTER TABLE ADD COLUMN` + one `CREATE TABLE` + one backfill `UPDATE`. **No row is deleted and no history is rewritten.**

```sql
ALTER TABLE accounts ADD COLUMN account_class TEXT NOT NULL DEFAULT 'asset';
ALTER TABLE accounts ADD COLUMN credit_limit_minor INTEGER;
ALTER TABLE accounts ADD COLUMN opening_balance_date TEXT;
ALTER TABLE transactions ADD COLUMN transfer_group_id TEXT;
CREATE TABLE cards (...);
UPDATE accounts SET account_class = 'liability' WHERE type = 'creditCard';
```

The backfill is the substance: every existing `creditCard` account becomes a liability, so its already-negative derived balance is reinterpreted — correctly — as debt rather than as a hole in the user's cash. **`credit_limit_minor` stays NULL**, which means "limit unknown": available credit is then not displayed rather than shown as a wrong number. The user sets it when ready.

`opening_balance_date` NULL means "beginning of time", which is exactly today's behaviour — so existing users see no change to any figure they already trust.

Existing transactions keep their types; nothing needs reclassifying, because a credit purchase was already a `purchase` on the card account.

## Deliverable 6 — Transfer model

**Keep the single-row model.** Two ledger entries would double every row in the list and in every count, and the derivation already reads both ends via `getAffectingAccount`.

Add `transactions.transfer_group_id TEXT NULL`. When two SMS describe one movement (out of CIB, into QNB), both rows carry the same group id; analytics count the group once. The single-row manual transfer leaves it NULL and is unaffected.

Matching rule for two-sided SMS — all four must hold: opposite direction, equal amount and currency, both accounts owned by the user, timestamps within 72 hours. Conservative on purpose: a missed link shows two rows the user can merge, whereas a wrong link silently destroys a real transaction.

## Deliverable 7 — Credit-card model

Covered in Deliverable 3. Liability class, `credit_limit_minor`, outstanding and available both derived. Opening outstanding debt is supported via `opening_balance_minor` stored negative — **yes**, as the brief prefers.

## Deliverable 8 — SMS/import implications

`_resolveAccount` (`message_ingestion_service.dart:351`) currently falls back to **the first bank account** for any unmatched message. With two banks and four cards that is wrong most of the time, and it is how credit-card spending ends up draining a current account. New resolution order:

1. `cards.last4` matches `parsed.cardSuffix` → that card's account.
2. `parsed.bankId` matches `accounts.institution` **and** the message implies the card kind → that account.
3. Single active asset account → it.
4. Otherwise → default account, status `needsReview`.

Step 4 is the important change: an *unresolved* message is flagged rather than silently posted to a guessed account.

## Deliverable 9 — Database migration strategy

See Deliverable 5. Follow the existing convention exactly: declare each column as a `const` string in `migrations.dart` and interpolate it into **both** the `ALTER` and `_onCreate`, so a fresh install and an upgraded one cannot drift.

## Deliverable 10 — UI changes

- **Account creation** (`accounts_screen.dart`): asset/liability toggle; opening balance **no longer labelled optional** for assets; opening balance date (defaults today); credit limit + opening outstanding for liabilities.
- **Review inbox** (`review_inbox_screen.dart`): Expense / Income / **Transfer** selector; Transfer reveals From and To pickers listing owned accounts and credit cards, with the selected source excluded from the destination list.
- **Home**: Total cash, credit debt, net position — credit cards no longer folded into the cash figure.

## Deliverable 11 — Analytics / envelope impact

Envelope logic needs **no change**: `affectsEnvelopeSpending` already excludes transfers, and a credit purchase is a `purchase`, so it hits its envelope exactly once — at purchase time — and the later payment does not touch it. Analytics change only in that `deriveUnallocatedMoney` and the cash total must filter to asset accounts.

## Deliverable 12 — Test strategy

Pure derivation functions take plain values, so all 28 required cases are unit-testable with no database. The acceptance scenario gets its own end-to-end test. Migration is tested by opening a v7 database, upgrading, and asserting rows survive.

## Deliverable 13 — Implementation phases

Tasks 1–4 domain and derivation; 5–7 projections and analytics; 8–9 ingestion; 10–12 UI; 13–14 acceptance and migration.

## Deliverable 14 — Risks

| Risk | Mitigation |
|---|---|
| Sign convention confusion on liabilities | One rule, stated once, projections in one file; tested both directions |
| Backfill mislabels a non-card account | Keyed on `type = 'creditCard'` only; reversible by editing the account |
| Unknown credit limit shows wrong available | NULL limit hides the figure rather than guessing |
| Two-sided linking merges unrelated rows | Conservative 4-condition rule; user can unmerge |
| Cash figure changes for existing users | Intended — it was wrong; release note explains |

---

## Task 1: Add the `AccountClass` enum

**Files:**
- Create: `lib/domain/enums/account_class.dart`
- Modify: `lib/domain/enums/enums.dart`
- Test: `test/unit/domain/account_class_test.dart`

**Step 1: Write the failing test**

```dart
import 'package:flutter_test/flutter_test.dart';
import 'package:spendora/domain/enums/account_class.dart';
import 'package:spendora/domain/enums/account_type.dart';

void main() {
  group('AccountClass', () {
    test('stores and restores by wire name', () {
      for (final value in AccountClass.values) {
        expect(AccountClass.fromName(value.wireName), value);
      }
    });

    test('an unknown name falls back to asset rather than throwing', () {
      // A database written by a newer build must not crash an older one.
      expect(AccountClass.fromName('something-else'), AccountClass.asset);
    });

    test('a credit card is the only type that defaults to liability', () {
      for (final type in AccountType.values) {
        expect(
          AccountClass.defaultFor(type),
          type == AccountType.creditCard
              ? AccountClass.liability
              : AccountClass.asset,
          reason: 'wrong default for $type',
        );
      }
    });
  });
}
```

**Step 2: Run test to verify it fails**

Run: `flutter test test/unit/domain/account_class_test.dart`
Expected: FAIL — `Target of URI doesn't exist: account_class.dart`

**Step 3: Write minimal implementation**

```dart
import 'account_type.dart';

/// Whether an account holds the user's money or records money they owe.
///
/// The distinction the app was missing: a credit card ran through the same
/// arithmetic as a current account, so spending on it read as a hole in the
/// user's cash instead of as debt.
///
/// ## Sign convention
///
/// `Account.currentBalance` is always signed from the holder's point of view.
/// An asset account holds positive money. A liability account holds negative
/// money — owing E£1,000 stores −1000. Outstanding debt and available credit
/// are projections of that one figure and are never stored; see
/// `Account.outstandingBalance`.
enum AccountClass {
  /// Money the user has. Balance is normally positive.
  asset('asset'),

  /// Money the user owes. Balance is normally negative.
  liability('liability');

  const AccountClass(this.wireName);

  /// Stored in `accounts.account_class`. Kept separate from [name] so renaming
  /// the Dart constant cannot silently orphan every existing row.
  final String wireName;

  /// The class stored under [wireName], or [asset] if it names none.
  ///
  /// Falls back rather than throwing: a database written by a newer build,
  /// then opened by an older one, must degrade rather than fail to open.
  static AccountClass fromName(String? wireName) {
    for (final value in values) {
      if (value.wireName == wireName) return value;
    }
    return asset;
  }

  /// The class an account of [type] gets when nothing else says otherwise.
  ///
  /// Used both by `Account.create` and by the v8 backfill, so a card created
  /// before the migration and one created after it land in the same class.
  static AccountClass defaultFor(AccountType type) {
    return type == AccountType.creditCard ? liability : asset;
  }

  bool get isLiability => this == AccountClass.liability;
}
```

Then add `export 'account_class.dart';` to `lib/domain/enums/enums.dart`.

**Step 4: Run test to verify it passes**

Run: `flutter test test/unit/domain/account_class_test.dart`
Expected: PASS (3 tests)

**Step 5: Commit**

```bash
git add lib/domain/enums/account_class.dart lib/domain/enums/enums.dart test/unit/domain/account_class_test.dart
git commit -m "Name the difference between money held and money owed"
```

---

## Task 2: Give `Account` a class, a credit limit and an opening date

**Files:**
- Modify: `lib/domain/entities/account.dart`
- Test: `test/unit/domain/account_credit_test.dart`

**Step 1: Write the failing test**

```dart
import 'package:flutter_test/flutter_test.dart';
import 'package:spendora/domain/entities/account.dart';
import 'package:spendora/domain/enums/account_class.dart';
import 'package:spendora/domain/enums/account_type.dart';
import 'package:spendora/domain/value_objects/money.dart';

Account card({int balanceMinor = 0, int? limitMinor = 5000000}) {
  final base = Account.create(
    name: 'CIB Credit',
    type: AccountType.creditCard,
    creditLimit: limitMinor == null ? null : Money.egp(limitMinor),
  );
  return base.copyWith(currentBalance: Money.egp(balanceMinor));
}

void main() {
  group('a liability account', () {
    test('is what a credit card is created as', () {
      expect(card().accountClass, AccountClass.liability);
      expect(
        Account.create(name: 'CIB', type: AccountType.bank).accountClass,
        AccountClass.asset,
      );
    });

    test('reports a negative balance as debt owed', () {
      expect(card(balanceMinor: -100000).outstandingBalance, Money.egp(100000));
    });

    test('reports available credit as limit minus debt', () {
      expect(card(balanceMinor: -100000).availableCredit, Money.egp(4900000));
    });

    test('with no debt has its whole limit available', () {
      expect(card().outstandingBalance, Money.egp(0));
      expect(card().availableCredit, Money.egp(5000000));
    });

    test('overpaid reports no debt, not negative debt', () {
      // Paying more than is owed leaves a positive balance on the card. That
      // is credit in hand, not debt owed below zero.
      final overpaid = card(balanceMinor: 20000);
      expect(overpaid.outstandingBalance, Money.egp(0));
      expect(overpaid.availableCredit, Money.egp(5000000));
    });

    test('hides available credit when the limit is unknown', () {
      // NULL limit means "not told yet". Guessing would show a wrong number
      // on the user's card screen; null lets the UI omit the row.
      expect(card(balanceMinor: -100000, limitMinor: null).availableCredit,
          isNull);
    });
  });

  group('an asset account', () {
    test('has no debt and no available credit', () {
      final bank = Account.create(name: 'CIB', type: AccountType.bank)
          .copyWith(currentBalance: Money.egp(-5000));
      expect(bank.outstandingBalance, isNull);
      expect(bank.availableCredit, isNull);
    });
  });
}
```

**Step 2: Run test to verify it fails**

Run: `flutter test test/unit/domain/account_credit_test.dart`
Expected: FAIL — no named parameter `creditLimit`, no getter `accountClass`

**Step 3: Write minimal implementation**

Add three fields to `Account` (alongside the existing ones), threading them through the constructor, `create`, `copyWith` and `props`:

```dart
  /// Whether this account holds the user's money or records money they owe.
  ///
  /// See [AccountClass] for the sign convention this implies.
  final AccountClass accountClass;

  /// The card's credit limit, or null for an asset account — and also null for
  /// a credit card whose limit the user has not told us.
  ///
  /// Null is deliberately not zero: zero is a real limit, and a card migrated
  /// from before v8 has no limit on record. [availableCredit] returns null
  /// rather than a guess so the UI can omit the figure instead of showing a
  /// wrong one.
  final Money? creditLimit;

  /// The date [openingBalance] describes, or null for "beginning of time".
  ///
  /// Transactions dated before this are not applied to the balance: the
  /// opening figure already accounts for them. Null preserves the pre-v8
  /// behaviour of applying every transaction, so upgrading changes no figure
  /// the user already trusts.
  final DateTime? openingBalanceDate;
```

`Account.create` gains `AccountClass? accountClass`, `Money? creditLimit`, `DateTime? openingBalanceDate`, defaulting the class to `AccountClass.defaultFor(type)`.

**Important:** unlike `openingBalance`, `creditLimit` and `accountClass` **must** be settable through `copyWith` — a limit changes in real life and a mis-typed account must be correctable. `openingBalanceDate` follows `openingBalance` and stays out of `copyWith`.

Then the projections:

```dart
  /// Money owed on this account, or null if it is not a liability.
  ///
  /// Clamped at zero: a positive balance on a credit card is an overpayment —
  /// credit sitting in hand — not debt below zero.
  Money? get outstandingBalance {
    if (!accountClass.isLiability) return null;
    final owed = -currentBalance.minorUnits;
    return Money.fromMinor(owed > 0 ? owed : 0, currency);
  }

  /// Credit still available to spend, or null when there is no limit on record.
  Money? get availableCredit {
    final limit = creditLimit;
    final owed = outstandingBalance;
    if (limit == null || owed == null) return null;
    return limit - owed;
  }
```

**Step 4: Run test to verify it passes**

Run: `flutter test test/unit/domain/account_credit_test.dart`
Expected: PASS (7 tests)

**Step 5: Check nothing else broke**

Run: `flutter test`
Expected: 910 + 10 passing. Fix any constructor call sites the new required threading breaks.

**Step 6: Commit**

```bash
git add lib/domain/entities/account.dart test/unit/domain/account_credit_test.dart
git commit -m "Let an account owe money instead of merely holding less of it"
```

---

## Task 3: Schema v8 — columns, cards table and the backfill

**Files:**
- Modify: `lib/data/datasources/migrations.dart`
- Modify: `lib/data/datasources/database_provider.dart`
- Test: `test/unit/data/migration_v8_test.dart`

**Step 1: Write the failing test**

```dart
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:spendora/data/datasources/migrations.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  Future<Database> v7Database() async {
    final db = await databaseFactory.openDatabase(inMemoryDatabasePath);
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

    await db.close();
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
    await db.close();
  });

  test('the cards table exists and is empty', () async {
    final db = await v7Database();
    for (final statement in migrationsV8) {
      await db.execute(statement);
    }
    expect(await db.query('cards'), isEmpty);
    await db.close();
  });
}
```

**Step 2: Run test to verify it fails**

Run: `flutter test test/unit/data/migration_v8_test.dart`
Expected: FAIL — `Undefined name 'migrationsV8'`

**Step 3: Write minimal implementation**

In `migrations.dart`, following the existing shared-constant convention exactly:

```dart
/// The columns introduced in version 8, shared with `_onCreate` as [_v4]'s are.
const accountClassColumn =
    "account_class TEXT NOT NULL DEFAULT 'asset'";
const creditLimitColumn = 'credit_limit_minor INTEGER';
const openingBalanceDateColumn = 'opening_balance_date TEXT';
const transferGroupColumn = 'transfer_group_id TEXT';

/// The `cards` CREATE TABLE, executed verbatim by both the migration and
/// `_onCreate`.
///
/// A card holds no balance. It exists to answer "which account did this SMS
/// touch?" and to give that account a name on screen. A debit card's
/// [account_id] is its current account, so a debit purchase reduces the
/// account — the card is not a second pool of money.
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

/// Version 8: credit cards stop being current accounts that happen to be
/// overdrawn.
///
/// Additive only. The `UPDATE` is the substance: it reinterprets each existing
/// credit-card account's already-negative balance as debt. No balance is
/// rewritten and no row is removed, so a user who downgrades still has every
/// figure they had.
const migrationsV8 = <String>[
  'ALTER TABLE accounts ADD COLUMN $accountClassColumn',
  'ALTER TABLE accounts ADD COLUMN $creditLimitColumn',
  'ALTER TABLE accounts ADD COLUMN $openingBalanceDateColumn',
  'ALTER TABLE transactions ADD COLUMN $transferGroupColumn',
  cardsTable,
  "UPDATE accounts SET account_class = 'liability' WHERE type = 'creditCard'",
];
```

Wire `migrationsV8` into the upgrade switch, interpolate the four column constants into `_onCreate`'s `accounts`/`transactions` DDL **as the last columns** (the existing comments explain why ordinal position must match), add `cardsTable` to `_onCreate`, and bump `databaseVersion` to 8.

**Step 4: Run test to verify it passes**

Run: `flutter test test/unit/data/migration_v8_test.dart`
Expected: PASS (3 tests)

**Step 5: Commit**

```bash
git add lib/data/datasources/ test/unit/data/migration_v8_test.dart
git commit -m "Reinterpret an overdrawn card as a card that is owed money"
```

---

## Task 4: Map the new columns in `AccountModel`

**Files:**
- Modify: `lib/data/models/account_model.dart`
- Modify: `lib/domain/entities/account.dart` — make `accountClass` **required**
- Modify: `lib/domain/enums/account_class.dart` — convert `fromWireName` → `tryFromWireName`
- Test: `test/unit/data/account_model_v8_test.dart`

**Two hard acceptance criteria (from the Task 1 and Task 2 code reviews):**

**1. `accountClass` must become `required` on the `Account` constructor.** Task 2 gave it a
default of `asset` so that ~11 existing call sites kept compiling. The consequence is live
right now: `account_model.dart:97` constructs `Account(...)` without it, so **every account
read from SQLite — credit cards included — is currently an `asset`**. That is precisely the
bug this plan exists to fix, and the only thing preventing it is that this task remembers.
Making the field required converts a runtime silent-wrong-answer back into a compile error,
which is the forcing function the enum's own doc block argues for. Expect to touch ~11 files,
most of them test fixtures; a fixture that builds an `AccountType.creditCard` must now say so
explicitly. `misparsed_amount_repair_test.dart:112` is one such fixture.

**2. Convert `fromWireName` into a nullable `tryFromWireName`; do not add one alongside.**
The boundary then reads `tryFromWireName(stored) ?? defaultFor(typeEnum)`, and `type` must be
hoisted to a local first — it is currently resolved inline inside the `Account(...)` call at
`account_model.dart:100`, whereas `currencyEnum` is already hoisted at `:96`. Converting rather
than adding matters: once the boundary uses the nullable form, `fromWireName` would have zero
production callers, so keeping it would preserve a total function with a known-unsafe fallback
purely so tests can call it. The composition is the point — a stored value that parses must win
(the class is settable independently of type), and only a null-or-unreadable column falls back
to `defaultFor`. Reaching straight for `defaultFor(type)` and ignoring the column is the
mirror-image bug: it passes the obvious credit-card test while silently overwriting every
class the user deliberately set.

**Step 1: Write the failing test**

```dart
// Round-trip every new field, and prove a pre-v8 row still reads.
test('a row written before v8 reads back as an asset with no limit', () {
  final account = AccountModel.fromMap({
    'id': 'a', 'name': 'CIB', 'type': 'bank', 'currency': 'EGP',
    'current_balance_minor': 100, 'opening_balance_minor': 100,
    'is_active': 1, 'display_order': 0,
    'created_at': '2026-01-01T00:00:00.000',
    'updated_at': '2026-01-01T00:00:00.000',
    // account_class, credit_limit_minor, opening_balance_date all absent
  }).toEntity();

  expect(account.accountClass, AccountClass.asset);
  expect(account.creditLimit, isNull);
  expect(account.openingBalanceDate, isNull);
});

test('a credit card round-trips its class, limit and opening date', () {
  final original = Account.create(
    name: 'CIB Credit',
    type: AccountType.creditCard,
    creditLimit: Money.egp(5000000),
    openingBalanceDate: DateTime(2026, 8, 24),
    initialBalance: Money.egp(-2500000),
  );
  final restored =
      AccountModel.fromMap(AccountModel.fromEntity(original).toMap()).toEntity();

  expect(restored.accountClass, AccountClass.liability);
  expect(restored.creditLimit, Money.egp(5000000));
  expect(restored.openingBalanceDate, DateTime(2026, 8, 24));
  expect(restored.outstandingBalance, Money.egp(2500000));
  expect(restored.availableCredit, Money.egp(2500000));
});
```

**Step 2: Run to verify it fails.** Run: `flutter test test/unit/data/account_model_v8_test.dart` — FAIL.

**Step 3: Implement.** Read `account_class` through `AccountClass.fromName` (which already tolerates null), `credit_limit_minor` as a nullable int → `Money`, `opening_balance_date` as a nullable ISO string. Write all three in `toMap`.

**Step 4: Run to verify it passes** — PASS (2 tests), then `flutter test` for the whole suite.

**Step 5: Commit**

```bash
git commit -am "Persist what a card is owed and when its balance started"
```

---

## Task 5: Honour the opening balance date in the derivation

**Files:**
- Modify: `lib/application/services/budget/account_balance_sync.dart`
- Test: `test/unit/application/account_balance_sync_test.dart` (extend)

**Step 1: Write the failing test**

```dart
group('opening balance date', () {
  test('a transaction before the opening date is not applied', () {
    // The user typed what the account held on 24 August. A purchase from
    // July is already inside that figure; applying it would double-count.
    final account = Account.create(
      name: 'CIB', type: AccountType.bank,
      initialBalance: Money.egp(1850000),
      openingBalanceDate: DateTime(2026, 8, 24),
    );
    final balance = deriveAccountBalance(
      account: account,
      transactions: [
        purchase(account.id, Money.egp(50000), DateTime(2026, 7, 10)),
      ],
    );
    expect(balance, Money.egp(1850000));
  });

  test('a transaction after the opening date is applied', () {
    final account = Account.create(
      name: 'CIB', type: AccountType.bank,
      initialBalance: Money.egp(1850000),
      openingBalanceDate: DateTime(2026, 8, 24),
    );
    final balance = deriveAccountBalance(
      account: account,
      transactions: [
        purchase(account.id, Money.egp(50000), DateTime(2026, 8, 25)),
      ],
    );
    expect(balance, Money.egp(1800000));
  });

  test('a null opening date applies everything, as it did before v8', () {
    final account = Account.create(
      name: 'CIB', type: AccountType.bank,
      initialBalance: Money.egp(1850000),
    );
    final balance = deriveAccountBalance(
      account: account,
      transactions: [
        purchase(account.id, Money.egp(50000), DateTime(2020, 1, 1)),
      ],
    );
    expect(balance, Money.egp(1800000));
  });

  test('an anchor still overrides the opening date', () {
    // A balance the bank actually quoted beats the user's typed figure, and
    // beats the date guard with it: the quote is authoritative as of its own
    // timestamp regardless of when the account was opened in the app.
    final account = Account.create(
      name: 'CIB', type: AccountType.bank,
      initialBalance: Money.egp(1850000),
      openingBalanceDate: DateTime(2026, 8, 24),
    );
    final balance = deriveAccountBalance(
      account: account,
      transactions: [
        purchaseWithBalance(account.id, Money.egp(10000),
            DateTime(2026, 8, 26), Money.egp(900000)),
      ],
    );
    expect(balance, Money.egp(900000));
  });
});
```

**Step 2: Run to verify it fails** — FAIL, the July purchase is applied.

**Step 3: Implement.** In `deriveAccountBalance`, after the currency filter and **before** choosing the anchor, drop rows dated before `openingBalanceDate` when it is non-null:

```dart
  // Transactions predating the opening balance are already inside it. Applied
  // again they would double-count — the case a user hits the moment they let a
  // backfill scan read months of SMS after typing today's balance.
  //
  // Filtered before the anchor is chosen, so a stale pre-opening quoted balance
  // cannot become the anchor and overwrite the figure the user just typed.
  final opening = account.openingBalanceDate;
  final live = /* existing filters */ .where((tx) =>
      opening == null || !tx.transactionDate.isBefore(opening)).toList();
```

**Step 4: Run to verify it passes** — PASS, and `flutter test` clean.

**Step 5: Commit**

```bash
git commit -am "Stop counting a purchase that the opening balance already includes"
```

---

## Task 6: Keep credit-card debt out of the cash pool

**Files:**
- Modify: `lib/application/services/budget/unallocated_money.dart`
- Test: `test/unit/application/unallocated_money_test.dart` (extend)

**Step 1: Write the failing test**

```dart
test('a credit card does not reduce the money available to budget', () {
  // The bug: a 1,000 credit purchase left the card at −1,000 and this sum
  // added it straight into "money you have", so credit spending silently ate
  // the cash figure.
  final pool = deriveUnallocatedMoney(
    activeAccounts: [
      account(AccountClass.asset, Money.egp(5500000)),
      account(AccountClass.liability, Money.egp(-100000)),
    ],
    periodEnvelopes: const [],
  );
  expect(pool, Money.egp(5500000));
});

test('with only a credit card there is no pool at all', () {
  // Not zero: null means "no account to work it out from", and a liability
  // is not an account money can be budgeted from.
  final pool = deriveUnallocatedMoney(
    activeAccounts: [account(AccountClass.liability, Money.egp(-100000))],
    periodEnvelopes: const [],
  );
  expect(pool, isNull);
});
```

**Step 2: Run to verify it fails** — FAIL, pool is 5,400,000.

**Step 3: Implement.** Skip liabilities in the sum, and treat "no asset accounts" as the empty case:

```dart
  final assets = activeAccounts
      .where((a) => !a.accountClass.isLiability)
      .where((a) => a.currency == Currency.egp)
      .toList();
  if (assets.isEmpty) return null;
```

Extend the doc comment with a "Credit cards are not money you can budget" section explaining that available credit is the bank's money, never the user's.

**Step 4: Run to verify it passes** — PASS, then `flutter test`.

**Step 5: Commit**

```bash
git commit -am "Stop letting a credit card eat the money left to budget"
```

---

## Task 7: Cash, debt and net position

**Files:**
- Create: `lib/application/services/budget/net_position.dart`
- Modify: `lib/application/providers/budget_providers.dart`
- Test: `test/unit/application/net_position_test.dart`

**Step 1: Write the failing test**

Cover the brief's figures exactly: CIB 15,000 + QNB 20,000 = **35,000 cash**; CIB 12,000 + QNB 6,000 = **18,000 debt**; **17,000 net**. Plus: a card with a null limit contributes to debt but not to available credit; available credit is never added to cash.

**Step 2: Run to verify it fails** — FAIL, file does not exist.

**Step 3: Implement** `deriveNetPosition` as a top-level pure function returning a small `NetPosition` record (`totalCash`, `totalCreditDebt`, `totalAvailableCredit`, `netPosition`), matching the existing convention of testable top-level derivations. Expose providers.

**Step 4: Run to verify it passes.** **Step 5: Commit**

```bash
git commit -m "Separate the money owned from the money owed"
```

---

## Task 8: Resolve an imported message to the right account

**Files:**
- Create: `lib/domain/entities/card.dart`, `lib/data/repositories/card_repository_impl.dart`
- Modify: `lib/application/services/message_ingestion/message_ingestion_service.dart:351`
- Test: `test/unit/application/account_resolution_test.dart`

**Step 1: Write the failing test**

```dart
test('a card suffix wins over every other signal', ...);
test('a credit-card SMS lands on the card, not the current account', () {
  // The old fallback returned the first *bank* account for anything it could
  // not match, so credit spending drained the current account.
});
test('the bank name disambiguates two accounts of the same type', ...);
test('an unresolvable message is flagged for review, not guessed onto an account', ...);
```

**Step 2–4:** Fail, implement the four-step order from Deliverable 8, pass.

**Step 5: Commit**

```bash
git commit -m "Post a card charge to the card that made it"
```

---

## Task 9: Link the two sides of one transfer

**Files:**
- Modify: `lib/domain/entities/transaction.dart` — add `final String? transferGroupId`
- Modify: `lib/data/models/transaction_model.dart` — map `transfer_group_id` both ways
- Create: `lib/application/services/budget/transfer_linker.dart`
- Test: `test/unit/application/transfer_linker_test.dart`

**Gap closed here (found during execution):** Task 3 adds the `transfer_group_id`
*column*, but nothing carried it into the entity or the model. Without those two
edits the column is write-only and the linker has nothing to read. `TransactionModel`
already maps `transfer_to_account_id` at lines 74/99/122/154 — follow that exact
shape, including the nullable `AccountId` wrapping pattern.

**Step 1: Write the failing test**

```dart
test('an outgoing and an incoming SMS for one movement share a group', ...);
test('a linked pair counts once, not twice, in analytics', ...);
test('equal amounts on the same day in the same direction are not linked', ...);
test('equal amounts more than 72 hours apart are not linked', ...);
test('a transfer to an account the user does not own is left alone', ...);
```

**Step 2–4:** Fail, implement the conservative 4-condition rule from Deliverable 6, pass.

**Step 5: Commit**

```bash
git commit -m "Recognise one transfer described by two banks"
```

---

## Task 10: Account and card creation UI

**Files:**
- Modify: `lib/application/providers/account_actions.dart` — **do this first**
- Modify: `lib/presentation/screens/settings/accounts_screen.dart`
- Test: `test/widget/presentation/screens/accounts_credit_test.dart`

**Gap closed here (found during execution):** `AccountActions.create` currently
takes only `name`, `type`, `institution`, `maskedCardDigits`, `openingBalance`.
The screen cannot pass a credit limit, an account class or an opening-balance
date through a signature that has no parameters for them, so the actions layer
must widen *before* the form is touched. `update` needs `creditLimit` and
`accountClass` too — both are correctable — but must continue to leave
`openingBalance` and `openingBalanceDate` alone, matching the existing
deliberate omission documented on `Account.openingBalance`.

Asset/liability toggle; credit limit and opening outstanding shown only for liabilities; opening balance date defaulting to today; **the opening-balance field stops saying "(optional)"** — Cause A of the original bug.

**Step 5: Commit**

```bash
git commit -m "Ask for the limit and the date the balance was true"
```

---

## Task 11: Transfer From/To in the review inbox

**Files:**
- Modify: `lib/presentation/screens/transactions/review_inbox_screen.dart`
- Test: `test/widget/presentation/screens/review_inbox_transfer_test.dart`

Expense / Income / Transfer selector; Transfer reveals From and To; the chosen source is excluded from the destination list so the same account cannot be both.

**Step 5: Commit**

```bash
git commit -m "Let a categorised transfer say where the money went"
```

---

## Task 12: Home shows cash, debt and available credit apart

**Files:**
- Modify: `lib/presentation/screens/home/home_screen.dart`
- Test: `test/widget/presentation/screens/home_credit_test.dart`

Credit cards leave the cash card and get their own tile: outstanding, limit, available. Available credit is never added to any total the user could read as their own money.

**Step 5: Commit**

```bash
git commit -m "Show the debt beside the money instead of inside it"
```

---

## Task 13: The acceptance scenario, end to end

**Files:**
- Test: `test/integration/acceptance_scenario_test.dart`

**Step 1: Write the failing test**

```dart
test('the credit-card payment does not become a fifty-seventh thousand', () async {
  // CIB Current opens at 55,000; CIB Credit has a 50,000 limit and no debt.
  // Two debit purchases empty the account, a credit purchase creates debt,
  // salary refills the account, and paying the card clears the debt.
  //
  // The figure under test is the last one: spending must stay 56,000. The
  // payment moved money that was already spent; counting it again would
  // report a month's spending that never happened.

  // ... 20,000 debit → current 35,000
  // ... 35,000 debit → current 0
  // ... 1,000 credit → current 0, outstanding 1,000, available 49,000
  expect(spendingSoFar, Money.egp(5600000));
  // ... salary 55,000 → current 55,000
  // ... pay card 1,000 → current 54,000, outstanding 0, available 50,000
  expect(spendingSoFar, Money.egp(5600000)); // not 57,000
});
```

Also assert here: the credit purchase deducted its envelope **once**, and the payment deducted nothing.

**Step 2–4:** Fail, then pass against the work already done — no new production code should be needed, which is the point of the design.

**Step 5: Commit**

```bash
git commit -m "Prove that paying a card is not spending again"
```

---

## Findings carried forward (raised by code review during execution)

Open items that belong to a later task. Each was found by a reviewer, verified, and
deliberately deferred rather than dropped.

| # | Finding | Owner |
|---|---|---|
| F1 | An **over-limit** card (`owed > limit`) yields a negative `availableCredit`, which drags `totalAvailableCredit` down and can make it negative. Spec-faithful reading of `Σ availableCredit where limit is known`, but untested and arguably should clamp. | Task 14 |
| F2 | The **FX-only** account list now returns `null` from `deriveUnallocatedMoney` (currency filter moved before the emptiness test). Deliberate and correct, but **no test pins it** — a future restructure could silently revert it. | Task 14 |
| F3 | `outstandingBalance` sits beside `openingBalance`/`currentBalance` with the same suffix but an **inverted sign**. Risk #1 in this plan is sign confusion. Rename deferred (churns committed code); the non-null-iff-liability invariant must be documented instead. Note that Task 7 independently named its aggregate `totalCreditDebt` — "balance" did not survive contact. | deferred |
| F4 | `AccountActions.update` exposes no `accountClass` parameter, so there is **no production path to correct an account's class** — contradicting the rationale written into `copyWith`'s own doc. | Task 10 |
| F5 | `dart format` is **unsafe in this repo**: it reformats ~160 lines of pre-existing code because the checked-in style predates the current SDK. Do not run it. | all |
| F6 | **The opening-balance date must be a timestamp, not a truncated date.** A date picker supplying midnight leaves a one-day hole: a purchase made earlier on the opening day is still applied, even though the balance the user typed that afternoon already includes it — the exact double-count Task 5 exists to kill. Capture `DateTime.now()` at form submission, or accept the residual knowingly. | Task 10 |
| F7 | **Test-count expectations in task briefs are unreliable while agents share the worktree.** A red run is more often a peer's half-saved file than a real regression; one reviewer's stray probe file caused a phantom failure in a full-suite run. Verify at wave boundaries only, with a clean tree. | all |

### Task 6 rework, blocked on Task 4 (which is editing the same test file)

Found by quality review, each proven by mutation against a green 21-test suite.

**R1 (blocking) — nothing pins that the *class* decides rather than the *type*.**
Substituting `.where((a) => a.type != AccountType.creditCard)` for the class filter leaves
**all 21 tests passing**, because `_account` (`unallocated_money_test.dart:64`) hardwires
`type` from `accountClass`, making a disagreeing pair unconstructible. This is not academic:
`AccountClass.tryFromWireName`'s doc insists the class is settable *independently* of type,
so a `bank`-typed account classed `liability` — an overdraft — is a state the domain
explicitly supports. Filtering on type folds its debt back into the pool that
`BudgetCycleService._closeCycle` **banks as real money**. The original bug, reachable by one
plausible refactor, with a fully green suite.
Fix: give `_account` an independent optional `type` parameter (leaves all current call sites
unchanged), then add `a liability is skipped whatever its type says`.

**R2 (blocking) — the foreign-currency ordering is unpinned, and the unpinned answer is the
one the doc forbids.** Restoring the old ordering also leaves all 21 tests green, returning
`E£ 0.00` for a funded USD-only account — the exact answer `unallocated_money.dart:154-167`
spends fourteen lines forbidding. That zero flows into `_closeCycle` as "nothing to bank".
`net_position.dart` made the identical decision and *does* pin it
(`net_position_test.dart:284`). Mirror that test here. Supersedes F2.

**R3 — `!isLiability` and the doc disagree, and the code's version is the unsafe one.**
`unallocated_money.dart:100` says "Only `AccountClass.asset` accounts are summed"; the code
says `!isLiability`. Identical with two enum values, opposite with three: `!isLiability`
silently *admits* a new class into the cash total that gets banked. This codebase has already
ruled on that trade twice — `account_class.dart:49-52` and `unallocated_money_test.dart:174`
("understating the pool is the safer half of that trade"). Make the code match its own doc.

**R4 — the unsound argument survives in the test file.** Task 5's doc fix (`d311b4f`) removed
the bad reasoning from `account_balance_sync.dart`, but the same argument is still in the
comment on `a transaction exactly on the opening date is applied` in
`account_balance_sync_test.dart` ("nothing ever revisits the opening balance, so a wrongly
skipped row here would be wrong for the life of the account"). The assertion is correct; only
its stated reasoning is wrong. Task 5's implementer was scoped out of that file for Task 4's
concurrent work. Fix it when Task 4 releases the file.

### F1 decided: clamp `availableCredit` per account — and it needs a coordinated change

**Decision: yes, clamp, inside `availableCredit`, per account, not at the total.**

Task 14 proved the bug: one card E£10,000 over its limit silently eats E£10,000 of genuine
headroom on a *different* card, and can drag `totalAvailableCredit` negative outright. The
codebase already decided this exact question in the other direction for `outstandingBalance`,
and wrote down why — so that "a 500 overpayment on one card would not subtract from another
card's real debt". `totalAvailableCredit` is the same shape of bug, unfixed. Clamping per
account keeps the two projections symmetric: both per-account, both floor at zero, neither can
poison a total.

**The collision neither agent could see.** Task 12's Home uses a *negative* `availableCredit`
as the signal to render "Over limit by E£10,000" instead of "Available E£38,000". Clamping
removes that signal. So the change is not one-line:

1. `Account.availableCredit` clamps at zero (`lib/domain/entities/account.dart`)
2. `home_screen.dart` switches its over-limit test to `outstandingBalance > creditLimit`, which
   is the honest predicate and stays available after the clamp
3. `balance_rules_test.dart`'s three F1 tests flip from `CURRENT BEHAVIOUR` to the new
   behaviour — they were deliberately labelled so this change cannot happen silently

The over-limit fact must stay visible on the card next to its limit. It must not be smuggled
into a total as a negative.

### Two latent bugs found by Task 14, not fixed

**L1 — a card payment is "not spending" only by accident.** `InsightsService` gives
`TransactionType.transfer` no effect at all, and the branch carries a live TODO: *"For now,
count outgoing transfers as potential savings."* Whoever acts on that TODO will sweep card
payments in with savings transfers, because **nothing on a transfer row marks it as a card
payment** — the only signal is the destination account's class, and `InsightsService` never
loads accounts. Task 14's test pins the figure so the change fails loudly, but it cannot make
the distinction *available*. Marking card payments distinctly is real future work.

**L2 — `Transaction.amount`'s doc and its only usable encoding disagree.** The field is
documented "always positive, direction determined by type", but `adjustment` is
`TransactionDirection.neutral` and `signedAmount` returns `amount` unsigned — so a downward
adjustment can only be expressed as a negative amount. The arithmetic is right and both
directions are pinned; the doc is wrong about the encoding.

### A note on specifying tests

Task 5's brief prescribed four tests and called the filter-before-anchor ordering
"load-bearing". A reviewer proved by reproduction that **all four pass against the wrong
ordering** — none combines a pre-opening date with a `reportedBalance`, so the anchor path
is never exercised on a dropped row. Only the implementer's self-added seventh test pinned it.

The lesson for the remaining tasks: when a brief calls something load-bearing, it must also
specify the test that fails when it breaks. Naming the property is not protecting it.

---

## Task 14: The remaining required cases

**Files:**
- Test: `test/unit/application/balance_rules_test.dart`

One test per Deliverable 4 row not already covered: cash withdrawal, other income, debit refund, credit refund, same-bank and cross-bank transfer, cross-bank card payment, partial payment, overpayment, manual adjustment, multiple banks at once, several debit cards on one account, several credit cards under one bank, and edit/delete recalculation.

**Step 5: Commit**

```bash
git commit -m "Cover the rest of the ledger rules"
```

---

## Final verification

```bash
flutter analyze
flutter test
```

Expected: no analyzer issues; all tests pass, baseline 910 plus roughly 60 added.

Then: **REQUIRED SUB-SKILL:** superpowers:finishing-a-development-branch.
