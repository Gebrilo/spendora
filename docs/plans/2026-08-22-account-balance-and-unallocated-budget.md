# Account Balance & The Unallocated Pool — Implementation Record

> **For Claude:** this is a record of work already done, written after the fact. It documents what was measured, what was decided and why, and what was deliberately left. Branch `feat/sms-transaction-direction`.

**Goal:** make deleting a bank account possible at all, and make the opening balance a real starting balance — one that income adds to, that spending comes off, and that decides whether a new envelope has anything to fund it.

---

## What the user asked for, in their words

> "first I found that when i create a Bank accounts I and try to delete it it fail and show message that say database exaption."

> "after i add the it suppos to get the opening balance that i enter in the adding bank acount so i can subtrac from it when aplie the envelops … if i get 20000 salarey I create envelop for fule by 10000 and another envelop for bill 10000 so the if i create another one it will say that you create a new budget that have no balance, and when ever trancsation added to any enevelop the total of the main balance subtract and if there is income it add on the balnce."

Three decisions were taken from the user directly before anything was written:

1. **Over-allocating warns, and can be confirmed.** Not blocked. They know about salaries landing tomorrow and cash in a drawer; this app does not.
2. **All active accounts fund the envelopes**, combined. Envelopes stay global and are not tied to an account.
3. **Deleting an account asks, naming the count** of transactions that will go with it. No transactions → straight through.

---

## What was found, measured before anything was written

### Task 1 — the delete could never have worked

`DatabaseProvider._onOpen` sets `PRAGMA foreign_keys = ON`. `transactions.account_id` is `TEXT NOT NULL` and references `accounts(id)` **with no `ON DELETE` clause**, so it defaults to `NO ACTION`. `AccountRepositoryImpl.delete` defaulted to `deleteTransactions: false`, and the only caller — the accounts screen — never passed `true`. So `DELETE FROM accounts` raised `FOREIGN KEY constraint failed` on any account with a single transaction against it, and `MessageIngestionService._resolveAccount` *prefers a bank account* for every import, so the user's newly created bank account was exactly the one collecting them.

The confirmation dialog said, in so many words:

> "The account is removed. Transactions recorded against it are kept."

Which that schema cannot deliver. `account_id` is NOT NULL, so there is nowhere for a kept transaction's account to point.

A second, quieter case: `transfer_to_account_id` also references `accounts(id)`. An ATM withdrawal is **one row** against the account the money left, naming the cash account as its destination. Deleting the cash account failed on a row belonging to the bank account.

### Task 2 — the opening balance survived until the first import, and nothing else moved

- `Account.create` wrote the typed opening balance into `current_balance_minor`. That was the only write.
- `MessageIngestionService._reconcileAccountBalance` then **overwrote** it with whatever balance the newest balance-bearing message quoted — losing the opening balance permanently, with no other column holding it.
- `TransactionActions` — every manual expense, income, transfer and withdrawal — re-synced envelope spend and **never touched an account balance**. Verified by grep: `updateBalance` had exactly one caller, in ingestion.
- So: an account whose bank quotes no balance (a credit card quotes an available *limit*; a cash account quotes nothing) never moved at all, however much was spent from it.
- **Nothing anywhere computed "money not yet in an envelope."** There was no figure to warn against, so the third-envelope warning the user asked for had nothing to be built on.

---

## The design

### One derivation, anchored on the bank, extended to everything since

`AccountBalanceSync` (`lib/application/services/budget/account_balance_sync.dart`) replaces `_reconcileAccountBalance` and is shared by ingestion and `TransactionActions`. `deriveAccountBalance` is a **top-level pure function** — the arithmetic behind the biggest number on the user's screen, testable without a database.

```
anchor  = newest row on this account that quoted a balance
start   = anchor?.reportedBalance ?? account.openingBalance
balance = start + Σ movements dated after the anchor
```

Recomputed, never accumulated, for the three reasons the reconciliation it replaces was written for — messages arrive out of order, deltas compound every missed or duplicated message forever, and an edited or deleted transaction cannot be unwound from a running total.

What it *adds* is the second half. Anchoring alone was the bug: the quoted balance is authoritative up to the moment it was quoted, and everything after it — a hand-typed purchase, an import quoting no balance — still has to be applied.

**Sign rules, and the transfer case that needs a wider query.** A row on this account contributes `Transaction.signedAmount`. A row that merely names it in `transfer_to_account_id` contributes `+amount`: that is the receiving end of a single row written from the sending account's point of view. `TransactionRepository.getAffectingAccount` exists for exactly this — `getByAccount` alone would show cash withdrawn from a bank as having vanished. Ignored rows are excluded (the user said the row is not theirs); rows *needing review* are included (the money has already left the account; only its envelope is in question).

**A tie on the anchor's timestamp is treated as already counted.** Bank SMS timestamps are minute-precision, so ties are real. Counting one on top of the quoted figure overstates the balance until the next quote arrives; skipping it understates it and is corrected by that same next quote.

### `opening_balance_minor` — schema v6

`current_balance_minor` is the column reconciliation overwrites, so deriving from it would compound each import into the next. The new column is written once, at creation, and never again; `AccountActions.update` deliberately leaves it alone, because it is a fact about the past.

The migration is **two statements**, and the second is its substance: `UPDATE accounts SET opening_balance_minor = current_balance_minor`. For an account never reconciled that is the exact figure the user typed. For a reconciled one it is a bank-quoted balance — not an opening balance, but the anchor takes precedence for such an account and this column is never read. Left at `DEFAULT 0`, every account on a cash-only or credit-card install would derive a balance of zero.

### The pool: money in accounts − money in envelopes

`unallocatedMoneyProvider` = `totalAccountBalanceProvider − totalEnvelopeBalanceProvider`.

The arithmetic is chosen so that it needs no bookkeeping of its own — both sides move together:

| event | accounts | envelopes | unallocated |
|---|---|---|---|
| salary of 20,000 arrives | 20,000 | 0 | **20,000** |
| allocate 10,000 to Fuel | 20,000 | 10,000 | **10,000** |
| allocate 10,000 to Bills | 20,000 | 20,000 | **0** |
| spend 3,000 of Fuel | 17,000 | 17,000 | **0** |
| a third envelope is opened | 17,000 | 17,000 | **0** — nothing to fund it |

Spending moves both sides equally and so leaves the figure alone, which is what makes it mean *unbudgeted* rather than *unspent*. An uncategorised purchase reduces the account balance and no envelope, so it comes out of the pool — correctly: money gone and claimed by nothing is not available to budget.

Deriving it from income instead would need a running total of every salary ever received, would ignore money the user already held at install, and would drift the first time a message was missed.

**`totalEnvelopeBalanceProvider` is the one budget total that does not exclude savings.** The other three answer "how much have I left to spend?", where a holiday fund deliberately is not available. This one answers "how much of my money is already in an envelope?", and a holiday fund emphatically is. Excluding it would report the whole savings pot as spare and invite the user to budget it twice.

### Null is "not known", and is not zero

Both providers return `Money?`, null when there is no active account. The onboarding bank step is skippable and the accounts screen starts empty, so this is an ordinary state — and a user in it holds an amount this app cannot know. Reporting zero would put a confident *"Nothing left to budget"* in front of every envelope they created, on the strength of a figure with no evidence behind it. Home omits the *Left to budget* figure entirely; the envelope form shows no helper line and raises no dialog.

This decision was **forced by a failing test**: two existing envelope-form tests, which pump the form with no accounts, began failing the moment the warning was added. They were right to.

### Deleting an account is one coherent operation

`AccountRepository.delete(AccountId)` — the `deleteTransactions` flag is gone, because with these foreign keys `false` is not a state that can succeed. Four ordered statements in one transaction: splits, then clear `transfer_to_account_id` on **other** accounts' rows (not delete them — they belong to an account that still exists), then this account's transactions, then the account.

`AccountActions.delete` reads the affected envelope ids **before** the rows go, then re-syncs those envelopes' spend and every account balance. Skipping that would leave an envelope showing as spent down by money that no longer exists anywhere.

### `TransactionActions` syncs *every* account

Not the one the transaction names. A transfer or an ATM withdrawal moves two accounts from a single row, so a caller passing "this transaction's account" would be right about one and silently wrong about the other. A handful of accounts, two queries each, on a path the user drives by hand one transaction at a time. Ingestion keeps `sync(account.id)`: it writes single-account rows only, and writes them in bulk.

`AccountBalanceSync` is built inside `MessageIngestionService`'s constructor from the two repositories it already holds, rather than injected — it takes no callbacks and applies no policy, so there is nothing for a wiring caller to decide. No construction site changed, including the background sweep's `ObservedIngestionService`.

---

## What the user now sees

- **Home**, on the balance card: *Left to budget*, beside *Spent this month*. Negative when over-allocated, and `Money.format` carries the minus.
- **The envelope form**, under the amount field, live as it is typed: "E£ 10,000.00 not in an envelope yet" → "Leaves E£ 5,000.00 unallocated" → "Over-allocates your budget by E£ 5,000.00" in the error colour.
- **On Create**, when it over-allocates: a dialog titled *Nothing left to budget* (or *More than you have left* when the pool still holds something), showing Unallocated / This envelope / Over-allocated, with **Cancel** and **Create anyway**.
- **On deleting an account**: "This also deletes the 43 transactions recorded against it, and takes their spending back out of the envelopes they were budgeted to. This cannot be undone." — or, with none, "Nothing has been recorded against it yet, so nothing else changes."

---

## What was verified

**805 passing, 0 analyzer errors, 0 new warnings** (the 13 remaining warnings are all pre-existing, in files this work did not touch). Up from 743.

- `test/unit/application/account_balance_sync_test.dart` — 18 tests. Opening balance with no rows; a purchase coming off it; income adding; a salary and a month of spending netting out; ignored excluded and needs-review included; a quoted balance beating the opening balance and everything before it; movements after the quote applied on top; the newest quote winning in either arrival order; an ignored row not being an anchor; a timestamp tie treated as counted; another account's quote not being this account's anchor; both ends of an ATM withdrawal; the service storing the figure, skipping an unchanged write, tolerating an unknown id, and `syncEvery` moving both ends of a transfer.
- `test/unit/application/unallocated_money_test.dart` — 10 tests, including the user's own worked example end to end, spending leaving the figure alone, an uncategorised purchase coming out of it, savings and rollover counting as allocated, going negative, null with no account, and a foreign-currency account skipped rather than crashing `Money`'s operators.
- `test/widget/.../envelope_over_allocation_test.dart` — 13 tests: the three helper wordings and silence with no account; no dialog inside budget; the third-envelope case with all three figures; the two dialog titles; cancel creates nothing; confirm creates it; editing without raising the allocation is not warned about; raising past the pool is, and says "Save anyway"; lowering is not.
- `test/widget/.../accounts_delete_test.dart` — 8 tests: the wording for none / one ("1 transaction", not "1 transactions") / many, a negative count treated as none, and the dialog naming the count, cancelling deleting nothing, confirming deleting.
- `test/unit/data/migrations_test.dart` — 6 new tests on v6: two statements, the shared column constant, `NOT NULL DEFAULT 0`, the exact backfill statement, the ALTER ordered before the UPDATE, and v5 not applying it.
- `test/unit/data/transaction_repository_sql_test.dart` — 6 new tests pinning `affectingAccountSql`, above all the `OR transfer_to_account_id = ?` and the absence of a `LIMIT`.

**One existing test asserted the old, incomplete behaviour and was rewritten**, not deleted: *"a first-ever message that states no balance changes nothing"* is now *"…still spends the money"* — EGP 40,000 opening less an EGP 1,338 card charge = 38,662. That test was the bug, written down.

---

## Deliberately left, with the evidence

1. **No test executes any of this against a real database.** Same limitation, and same fix, as every other data-layer note in this repo: `sqflite_sqlcipher` cannot open an encrypted database in the Flutter test runner. So the v6 migration, the four ordered delete statements, and `affectingAccountSql` are all verified as *text* and never *run*. The delete ordering in particular is the fix for a foreign-key failure and is checked by no test at all — `sqflite_common_ffi` as a dev dependency and an in-memory target would close this.

2. **A new cycle starts over-allocated until the salary lands.** `BudgetCycleService._closeCycle` resets every spending envelope to its full allocation on the cycle boundary, while the account balance is whatever is actually left. So on the 26th, before payday clears, *Left to budget* is legitimately negative. The figure is correct; whether Home should say something kinder about it on that one day is a question this did not answer.

3. **The opening balance cannot be edited.** It is offered only when creating an account (unchanged), and `copyWith` deliberately omits it. Someone who typos it has no way to correct it short of deleting the account — which now takes its transactions with it. A separate "adjust balance" action recording a `TransactionType.adjustment` row would be the honest fix, and would leave an audit trail an editable column would not.

4. **The pool is one number across every account.** Per the user's decision. An envelope funded from a specific bank would need a column on `envelopes` and a picker in the form; until then *Left to budget* is the same figure on every page of the account pager, as *Spent this month* already was.

5. **Foreign-currency accounts are excluded from the pool, silently.** `Money`'s operators throw across currencies and there is no exchange rate anywhere in this app, so the alternative to skipping is a crash on the screen the user opens first. Nothing tells them an account was left out. Every envelope figure is EGP by construction, so a genuine multi-currency budget needs rates and a chosen display currency first.

6. **The onboarding envelopes step raises no warning.** It creates several envelopes in one go, before the bank step's accounts are necessarily readable, and nagging a first-run user about a pool the app has barely learned would be noise. The standalone form is where the warning belongs.

7. **A same-minute tie with the anchor is dropped, not counted.** Documented in `deriveAccountBalance` and tested. Self-correcting on the next quoted balance, but until then the balance is understated by that one transaction. Second-precision timestamps from the SMS source, or an insertion-order tiebreak, would close it.

8. **`AccountActions.delete` loads every transaction on the account** to collect the envelope ids before deleting. Fine for a delete of a few thousand rows; a `SELECT DISTINCT envelope_id` would be the cheap version if it ever matters.
