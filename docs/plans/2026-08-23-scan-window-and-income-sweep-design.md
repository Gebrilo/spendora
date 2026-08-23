# Scan Window & The Income Sweep — Design

> **For Claude:** this is a design agreed before implementation, not a record of work done. It states what was found in the codebase, what was decided with the user and why, and what it deliberately leaves. Branch `feat/sms-transaction-direction`.

**Goal:** let the user say how far back to read their inbox, and make money that arrives but never gets allocated end up in savings instead of sitting nowhere.

---

## What the user asked for, in their words

> "I want the fatched message to be configer I want to tell the app how many day to fatch insted of get the 90 day for example I will use the correct date on the 26 of this month so I can see how my budget gose"

> "for the incoming transaction mainly I will make this to be transfer to the saving account by defult or to have the envelop to named as incoming becuase for the salary it should reflect the bank account balance and allocated to envelop but when there is reamaing balance didnt alocate it should be added to saving envelop."

Four decisions were taken from the user directly before anything was written:

1. **A plain day count**, with presets and a custom number — not a start-date picker, and not a "since my cycle started" mode. They adjust it when they want more history.
2. **The remainder sweeps at cycle end**, with the leftovers the sweep already banks. Not on arrival, and not behind a button.
3. **"Un-allocated" means everything not in an envelope** — the existing *Left to budget* figure, swept whole — not a per-cycle tally of income minus allocations.
4. **Income stops being flagged for review.**

---

## What was found, measured before anything was written

### The 90 days are hardcoded in three places, with different intentions

`SmsScanConfig.lookbackPeriod` defaults to `Duration(days: 90)` (`message_source.dart:113`). Three call sites:

| caller | today |
|---|---|
| `MessageIngestionNotifier.startScan` (manual import) | `const SmsScanConfig()` — takes the default |
| `scan_task.dart:467` (background sweep, ~15 min) | `const SmsScanConfig()` — takes the default |
| `MisparsedAmountRepair` (`misparsed_amount_repair.dart:108`) | explicit `Duration(days: 730)` |

`SmsInboxReader.readBankMessages` carries a *fourth* copy of the 90 as its own parameter default (`sms_inbox_reader.dart:184`), reachable only if a caller omits the argument — which no caller does. And the import screen states the figure to the user as prose: *"from the last 90 days"* (`import_messages_screen.dart:290`).

The repair pass is deliberately different and stays that way: it runs once, over a wider window than a scan, to fix foreign-currency bills misread as EGP.

### The pool exists, is correct, and lives in the wrong layer for this

`unallocatedMoneyProvider` = `totalAccountBalanceProvider − totalEnvelopeBalanceProvider`. Both are Riverpod `Provider`s in the presentation-facing provider files. `BudgetCycleService`, which owns the sweep, is application-layer and holds repositories — it cannot watch a provider.

The arithmetic is the right arithmetic (see the reasoning already recorded in `2026-08-22-account-balance-and-unallocated-budget.md`); it is only in the wrong place to be reused.

### The sweep banks envelope leftovers and nothing else

`BudgetCycleService._closeCycle` sums each spending envelope's positive `availableAmount` into `sweptMinor` and adds it to the nominated savings envelope's rollover. Money that was never put into any envelope is not part of that sum, and nothing anywhere moves it.

### Every salary is permanently flagged for review

A salary message carries no merchant, so `CategorizationEngine.categorize('')` falls through user rules, learned rules, built-in rules, the shipped merchant table and the heuristic, and returns a low confidence. `MessageIngestionService._determineStatus` reads confidence alone, so the row is stored `needsReview`.

There is no envelope the user could file it under to clear it — income is not meant to have one. The review queue accumulates one permanent entry per month, forever.

---

## The design

### Part A — the scan window

**`UserPreferences.scanLookbackDays`**, an `int`, default 90 so an existing install behaves exactly as it does today until the user touches it.

**Schema v7**, one statement:

```sql
ALTER TABLE user_preferences ADD COLUMN scan_lookback_days INTEGER NOT NULL DEFAULT 90
```

`NOT NULL DEFAULT` rather than nullable, and the distinction is the same one `openingBalanceColumn` draws against `sweepTargetColumn`: there is no "unset" state to represent. Every install scans *some* window, and 90 is the window it scans now. A NULL would have to be read as 90 at every use anyway.

Mirrored into `DatabaseProvider._onCreate` via a shared `scanLookbackColumn` constant, as `reportedBalanceColumn` and `openingBalanceColumn` already are — by construction, so a fresh create and an upgraded database cannot drift.

**The two scanning callers build their config from preferences.** `SmsScanConfig` keeps its shape; what changes is that `startScan` and `scan_task` stop taking the default. `MisparsedAmountRepair` is untouched.

**`SmsInboxReader.readBankMessages`'s own `lookback` default is removed** and the argument made required. It is a fourth copy of a number that now has one home; leaving it in place lets a future caller silently re-introduce a hardcoded window.

**Bounds: 1–730 days.** Clamped where the value is read, not only where it is entered, so a hand-edited or restored preferences row cannot produce a negative `DateTime.subtract` or an unbounded read.

**The UI** goes on the existing Bank Messages screen (Settings → Transactions → Bank Messages): a radio list of 30 / 60 / 90 / 180 / 365 plus **Custom…** with a number field. The screen's prose at `import_messages_screen.dart:290` becomes the live figure rather than a literal 90.

**The message cap scales with the window.** `SmsScanConfig.maxMessages` is 500 and reaches the reader as a SQL `LIMIT`. At 90 days that is ample; at 365 it is not, and a truncated read is **silent** — the user would simply not have January, with nothing saying so.

```
maxMessages = max(500, lookbackDays * 8)
```

Eight a day is generous for bank SMS and gives 2,920 at a year. Scaling it is preferred over exposing a second knob: the cap is an implementation detail protecting against a runaway read, not a thing the user has an opinion about.

### Part B — un-allocated money joins the sweep

**Nothing changes about how a salary reaches the bank balance.** `AccountBalanceSync` already derives the account balance from the newest bank-quoted anchor plus every movement since, and an income row contributes `+amount`. Income is given no envelope, so it raises the accounts side and not the envelopes side, and therefore lands in the pool by construction. This half of what the user asked for already works; it is recorded here because they asked for it and it must not be broken.

**The arithmetic becomes a pure top-level function**, in `lib/application/services/budget/unallocated_money.dart`:

```dart
Money? deriveUnallocatedMoney({
  required List<Account> activeAccounts,
  required List<Envelope> envelopes,
});
```

Top-level and pure for the same reason `deriveAccountBalance` is: it decides how much real money moves, and it must be testable without a database.

`unallocatedMoneyProvider` becomes a call to it. That is the point of extracting it rather than duplicating it — **Home's *Left to budget* and the figure the sweep banks cannot disagree.** Two implementations of the same sentence would drift, and the drift would be invisible until money landed in the wrong place.

It keeps both existing conventions exactly: EGP accounts only (there is no exchange rate in this app), savings envelopes included (the question is "how much of my money is already in an envelope", and a holiday fund is), and **null rather than zero** when there is no active account.

`BudgetCycleService` gains an `AccountRepository`. Its one new dependency.

**`_closeCycle` adds one term** to `sweptMinor`: the pool, computed against the envelopes of the period being closed — which is already what the method holds, `getByBudgetPeriod(from.id)`, before any clone is written.

**Order is load-bearing.** Computed after the spending envelopes reset to their allocations, the pool would be `accounts − Σ(full allocations)` and deeply negative, because a fresh cycle promises its whole budget before any salary has arrived. The existing code reads the closing period's envelopes first and writes the clones afterwards, so the correct order is the natural one — but it is an ordering that a later refactor could break silently, and the test below pins it.

**The two terms are disjoint**, which is what makes the total right rather than double-counted: envelope leftovers are *inside* `totalEnvelopeBalance`, and the pool is by definition everything outside it. Their sum is the whole account balance. Walked through the user's own numbers, on a 20,000 salary with 8,000 allocated to Fuel and 6,000 to Bills, 6,800 and 5,600 spent:

| | |
|---|---|
| accounts | 20,000 − 12,400 = **7,600** |
| envelopes (Fuel 1,200 + Bills 400) | **1,600** |
| pool = 7,600 − 1,600 | **6,000** |
| swept = leftovers 1,600 + pool 6,000 | **7,600** |
| savings after | **7,600** — equal to the accounts |
| pool after | **0** |

Every pound in the accounts is claimed by an envelope. That invariant is the reason this design is worth the extra term.

**Three rules, each matching a rule that already exists:**

- **A null pool sweeps nothing.** No active account means the amount is unknown, not zero. The envelope leftovers still sweep. Same rule the balance card and the envelope form already obey, and for the same reason: reporting an unknown as zero states something the app has no evidence for — here it would state it by *moving money*.
- **A negative pool contributes nothing.** Negative means over-allocated: the envelopes already promise more than exists. Taking money back *out* of savings to reconcile that is a second behaviour the user did not ask for. Mirrors the existing "an overspent envelope contributes nothing rather than a negative".
- **No nominated savings envelope, or one since deleted, archived, or not a savings envelope → skipped, not guessed.** Unchanged.

**Catching up across missed cycles needs no special case, and the algebra was checked.** Let `A` be the accounts, `E1` the closing period's envelopes, `U1 = A − E1` the pool, `L1` the positive leftovers. The first close banks `L1 + U1` into savings, so the next period's envelopes total

```
E2 = Σ allocations(spending) + savings_old + L1 + U1
U2 = A − E2 = −Σ allocations(spending)
```

Negative, so the negative rule makes the second and third boundaries sweep leftovers only. **The pool sweeps exactly once per catch-up**, which is correct, and it falls out of the arithmetic rather than out of a flag. Pinned by a test, because it is the kind of correctness that a plausible-looking refactor can destroy.

**Currency guard.** `_closeCycle` takes its currency from `envelopes.first.allocatedAmount.currency`, and `deriveUnallocatedMoney` answers in EGP. If the closing period's currency is not EGP the pool term is skipped rather than added across currencies — `Money`'s operators throw on a mismatch, and a throw here would abort a rollover halfway.

### Rejected: an "Incoming" envelope

The user offered this as their own alternative. It is dropped, and not only on YAGNI grounds — it would actively break the figure it was meant to help.

Money in an Incoming envelope counts in `totalEnvelopeBalance`, so *Left to budget* would read **zero while the envelope held the entire salary**, and the envelope form would warn that a new envelope has nothing to fund it. The pool already *is* "money in, not yet given a job": it is on Home, it needs no id, no rollover, no clone at each period boundary, and no exclusion from `_sumOverSpending`.

### Income stops needing review

`MessageIngestionService._determineStatus` gains the transaction type as a second argument. `TransactionType.income` is stored `confirmed` when the parse succeeded; everything else is unchanged.

**Scoped to `income` alone, not to every inflow.** A refund *does* want an envelope — `EnvelopeSpendSync` already subtracts it to give that budget back — so an uncategorised refund is correctly flagged. Transfers and ATM withdrawals are left alone too: they are their own question, and widening the change to reach them would mean deciding what review means for the cash side of a withdrawal.

---

## What was verified

To be written with the implementation, all measured rather than reasoned:

| file | what it pins |
|---|---|
| `test/unit/application/unallocated_money_test.dart` (new) | null with no accounts; foreign-currency accounts skipped; savings envelopes counted; negative when over-allocated; agrees with `unallocatedMoneyProvider` on the same inputs |
| `test/unit/application/budget_cycle_service_test.dart` (extend) | the pool sweeps alongside the leftovers; a null pool sweeps leftovers only; a negative pool contributes nothing; **three missed cycles sweep the pool once**; the pool is read before the envelopes reset; a non-EGP period skips the pool term |
| `test/unit/application/sms_scan_config_test.dart` (new) | the preferences value reaches `SmsScanConfig`; the cap scales with the window; the value clamps at 1 and 730 when read, not only when entered |
| `test/unit/data/migrations_test.dart` (extend) | v6 → v7 adds the column defaulted to 90; a fresh v7 create and an upgraded v6 database have identical schemas |
| `test/unit/application/message_ingestion_service_test.dart` (extend) | an income row is stored confirmed; a refund with no envelope still needs review |

---

## Deliberately left, with the evidence

1. **The sweep still leaves no audit trail.** Money moves by adjusting a rollover figure, so nothing in insights says "E£ 7,600 banked to Savings". This was already item 1 in `2026-08-22-budget-cycle-and-sweep.md`; this change makes the swept figure *larger* — the whole unbudgeted balance rather than the envelope remnants — so the invisibility matters more than it did. Recording it as transactions is the fix and still needs thought, because those transactions would feed back into the totals the sweep is derived from.

2. **A 365-day window against the hourly background sweep is unmeasured.** (An earlier version of this line said "15-minute". Wrong: `scanFrequency` is `Duration(hours: 1)` — 15 minutes is WorkManager's floor and the initial delay. The error overstated the ongoing cost of a wide window by four times.) Scaling the cap makes a 2,920-message read *possible*; nothing establishes what it costs on a real phone, and the sweep re-reads the whole window every time with a hash lookup per message. The setting permits it; no one has watched it.

3. **The pool is EGP-only**, inherited from `totalAccountBalanceProvider`. A user with a USD account holds money the sweep cannot see and will not bank. Unchanged from today in substance — but today that limitation only affects a *displayed* figure, and after this it decides how much money *moves*.

4. **The first close on an existing install may bank a large, surprising figure.** It sweeps whatever was sitting in the bank unbudgeted since before the app was installed, which is the behaviour the user chose and is arguably correct — that money genuinely is unbudgeted savings. It is still worth knowing it will happen once, and it compounds item 7 of the cycle-and-sweep record: a long-running install has one enormous stale period whose leftovers sweep in one go.

5. **A shorter window does not delete anything already imported.** Setting the scan to 30 days stops *finding* older messages; transactions already in the database from a previous 90-day scan stay. This is right — they are real — but it means the setting cannot be used to undo an import.
