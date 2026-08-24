# Scan Window & The Income Sweep — Design

> **For Claude:** this is a design agreed before implementation, not a record of work done. It states what was found in the codebase, what was decided with the user and why, and what it deliberately leaves. Branch `feat/sms-transaction-direction`.
>
> **Corrected after execution, in place.** The survey this was written from got a good deal wrong, and the corrections are marked where the wrong claim was rather than collected at the end — so a reader meets the error and its correction together. The document is still a design record: it has not been rewritten into a report of what was built, and where a decision was taken before the work it still reads that way. Everything added afterwards says so.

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
| `runScanJob` (`scan_job.dart:86`, background sweep, hourly) | **no config at all** — `scanSmsInbox(reader)` falls back to the parameter default |
| `MisparsedAmountRepair` (`misparsed_amount_repair.dart:108`) | explicit `Duration(days: 730)` |

> **Corrected during execution.** The survey named `scan_task.dart:467` as the background call site and put the sweep at "~15 min". Both were wrong. `scan_task.dart:467` is `ObservedIngestionService`'s override, which only forwards whatever it is handed; the site that actually chooses is `runScanJob`, and it chose nothing — it passed no config, so the 90 arrived as `scanSmsInbox`'s own parameter default, a *fifth* copy the survey did not count. The fix turned out to be one line, because `runBackgroundSweep` (`scan_task.dart:343`) already receives a `UserPreferences`. And `scanFrequency` is `Duration(hours: 1)`; 15 minutes is WorkManager's floor and `scanInitialDelay`, not the period. The error overstated the cost of a wide window by four times.

`SmsInboxReader.readBankMessages` carries a *fourth* copy of the 90 as its own parameter default (`sms_inbox_reader.dart:184`), reachable only if a caller omits the argument — which no caller does. And the import screen states the figure to the user as prose: *"from the last 90 days"* (`import_messages_screen.dart:290`).

The repair pass is deliberately different and stays that way: it runs once, over a wider window than a scan, to fix foreign-currency bills misread as EGP.

### The pool exists, is correct, and lives in the wrong layer for this

`unallocatedMoneyProvider` = `totalAccountBalanceProvider − totalEnvelopeBalanceProvider`. Both are Riverpod `Provider`s in the presentation-facing provider files. `BudgetCycleService`, which owns the sweep, is application-layer and holds repositories — it cannot watch a provider.

The arithmetic is the right arithmetic (see the reasoning already recorded in `2026-08-22-account-balance-and-unallocated-budget.md`); it is only in the wrong place to be reused.

> **Both of those providers are gone.** Named here as live because they were, at survey time. The extraction below left them with a single caller each, and they were deleted rather than kept compiled and free to diverge from the function that replaced them. Every reference to either in this document describes the state before the work, not the state now.

### The sweep banks envelope leftovers and nothing else

`BudgetCycleService._closeCycle` sums each spending envelope's positive `availableAmount` into `sweptMinor` and adds it to the nominated savings envelope's rollover. Money that was never put into any envelope is not part of that sum, and nothing anywhere moves it.

### Every salary is permanently flagged for review

A salary message reaches `CategorizationEngine` with a merchant name, not without one: `CibMessageParser` hardcodes `merchantRaw: 'Salary'` (`cib_message_parser.dart:302`). So the call is `categorize('Salary')`, not `categorize('')` — and it still matches nothing at any of the five levels (user rules, learned rules, built-in rules, the shipped merchant table, the heuristic) and falls through to **confidence 0.0 with a null envelope**. `MessageIngestionService._determineStatus` reads confidence alone, so the row is stored `needsReview`.

> **Corrected during execution.** The survey said the merchant was empty. It is the literal `'Salary'`, and the distinction matters: an empty string is a missing input, whereas `'Salary'` is a real name that the engine correctly declines to file — the fall-through is the engine being right, and the bug is in acting on its answer. Traced to the parser rather than read off the survey.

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

Mirrored into `DatabaseProvider._onCreate` via a shared `scanLookbackColumn` constant, as `reportedBalanceColumn` and `openingBalanceColumn` already are — so a fresh create and an upgraded database cannot describe *this column* differently.

> **That sentence originally read "by construction, so a fresh create and an upgraded database cannot drift", and it was too strong.** A shared constant guarantees the two agree on the column's *text*. It guarantees nothing about the rest of the statement, and nothing had ever executed `_onCreate` — a missing comma elsewhere in that `CREATE TABLE` passed the whole suite and would have broken every fresh install. The guarantee is now real for `user_preferences` because a test runs the statement; for the other seven tables the claim is still just a claim.

**The two scanning callers build their config from preferences.** `SmsScanConfig` keeps its shape; what changes is that `MessageIngestionNotifier.startScan` and `runScanJob` stop taking the default. `MisparsedAmountRepair` is untouched.

**`SmsInboxReader.readBankMessages`'s own `lookback` default is removed** and the argument made required. It is a fourth copy of a number that now has one home; leaving it in place lets a future caller silently re-introduce a hardcoded window.

**Bounds: 1–730 days.** Clamped where the value is read, not only where it is entered, so a hand-edited or restored preferences row cannot produce a negative `DateTime.subtract` or an unbounded read.

**The UI** goes on the existing Bank Messages screen (Settings → Transactions → Bank Messages): a radio list of 30 / 60 / 90 / 180 / 365 plus **Custom…** with a number field. The screen's prose at `import_messages_screen.dart:290` becomes the live figure rather than a literal 90.

**The message cap scales with the window.** `SmsScanConfig.maxMessages` is 500 and reaches the reader as a SQL `LIMIT`. At 90 days that is ample; at 365 it is not, and a truncated read is **silent** — the user would simply not have January, with nothing saying so.

```
maxMessages = max(500, lookbackDays * 8)
```

Eight a day is generous for bank SMS and gives 2,920 at a year. Scaling it is preferred over exposing a second knob: the cap is an implementation detail protecting against a runaway read, not a thing the user has an opinion about.

**The 500 stops being a floor at 62.5 days**, which this section originally missed by talking only about the year-long case. `500 / 8` is 62.5, so every window from 63 days up is in scaling territory — including the default. **An install that never touches the setting has its cap move 500 → 720 on upgrade.** That is the safe direction (a wider cap can only find more of the same 90 days, never fewer), but it is a behaviour change on the default path and the design should have said so rather than implying the default was untouched. Pinned by a test at 62 and 63 days, because "the floor stops binding here" is exactly the boundary a later tweak to either constant would move silently.

### Part B — un-allocated money joins the sweep

**Nothing changes about how a salary reaches the bank balance.** `AccountBalanceSync` already derives the account balance from the newest bank-quoted anchor plus every movement since, and an income row contributes `+amount`. Income is given no envelope, so it raises the accounts side and not the envelopes side, and therefore lands in the pool by construction. This half of what the user asked for already works; it is recorded here because they asked for it and it must not be broken.

**The arithmetic becomes a pure top-level function**, in `lib/application/services/budget/unallocated_money.dart`:

```dart
Money? deriveUnallocatedMoney({
  required List<Account> activeAccounts,
  required List<Envelope> periodEnvelopes,
});
```

The second parameter was written here as `envelopes` and shipped as **`periodEnvelopes`**. Renamed on purpose, not for taste: the obvious alternative name was `activeEnvelopes`, and "active" is wrong for one of the two callers. Home passes the active list; the sweep must pass the archive-inclusive one (see below). A parameter named for a filter that only half its callers apply is an invitation to pass the wrong list, and passing the wrong list here moves money. `periodEnvelopes` names what the argument *is* — every envelope of one budget period — and leaves the filtering question where it belongs, with the caller.

Top-level and pure for the same reason `deriveAccountBalance` is: it decides how much real money moves, and it must be testable without a database.

`unallocatedMoneyProvider` becomes a call to it. That is the point of extracting it rather than duplicating it — **Home's *Left to budget* and the figure the sweep banks cannot disagree.** Two implementations of the same sentence would drift, and the drift would be invisible until money landed in the wrong place.

It keeps both existing conventions exactly: EGP accounts only (there is no exchange rate in this app), savings envelopes included (the question is "how much of my money is already in an envelope", and a holiday fund is), and **null rather than zero** when there is no active account.

**Corrected during execution: the envelope term is clamped per envelope.** This document said the pool was `accounts − Σ availableAmount`. It ships as

```
pool = accounts − Σ max(0, availableAmount)
```

and the difference is money. `availableAmount` goes negative when an envelope is overspent, and subtracting a negative *adds* to the pool:

| | accounts | Fuel: allocated 500, spent 700 | pool |
|---|---|---|---|
| unclamped | 1,000 | available −200 | **1,200** — money that is not there |
| clamped | 1,000 | contributes 0 | **1,000** |

The overspend has already left the account balance, so the account side is down by it once; subtracting the negative envelope balance credits it back a second time. On Home that was an over-report on a screen. Here the figure is *banked*, so it would move money the account does not hold into savings and open the next cycle short by exactly the overspend.

The clamp goes in the function rather than at the sweep, so Home and the sweep stay the same number, and it is per envelope rather than on the total — which is the rule the leftover loop already follows, so that one envelope's overspend does not eat another's underspend. The *total* is still allowed to go negative: over-allocation across the whole budget is a real state the user needs shown, and it is not the same thing as one envelope being in the red inside an otherwise funded budget.

`BudgetCycleService` gains an `AccountRepository`. Its one new dependency.

**`_closeCycle` adds one term** to `sweptMinor`: the pool, computed against the envelopes of the period being closed — which is already what the method holds, `getByBudgetPeriod(from.id)`, before any clone is written.

**And it has to be *that* list, which this document did not say.** It named the right list without naming the constraint, and the constraint is the interesting part: `getByBudgetPeriod` is **archive-inclusive**, `getActiveByBudgetPeriod` is not, and the two produce different amounts of banked money. `EnvelopeRepository.archive` sets `is_archived` and nothing else, so an archived envelope keeps its allocation, rollover and spend, and that balance is still sitting inside the account balance. The leftover loop above already iterates the archive-inclusive list and already sweeps archived envelopes' leftovers. If the pool subtracts over the *active* list instead, the two terms stop being disjoint and the archived balance is banked twice:

| pool computed from | pool | leftovers | banked |
|---|---|---|---|
| `getByBudgetPeriod` | 7,000 | 3,000 | **10,000** |
| `getActiveByBudgetPeriod` | 8,000 | 3,000 | **11,000** |

(10,000 in the account, an active envelope holding 2,000, an archived one holding 1,000.) The second banks a thousand the account does not have. Discovered late, during review of Task 8, and it is the reason the parameter is called `periodEnvelopes` rather than `activeEnvelopes`.

Home is the other caller and it passes the active list, so Home does report an archived envelope's balance as spare. That is a known inconsistency on the display side; it is not the reference for what gets banked, and it is left as its own question below.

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

**Four rules — three written here in advance, each matching a rule that already exists, and one found only in review:**

- **A null pool sweeps nothing.** No active account means the amount is unknown, not zero. The envelope leftovers still sweep. Same rule the balance card and the envelope form already obey, and for the same reason: reporting an unknown as zero states something the app has no evidence for — here it would state it by *moving money*.
- **A negative pool contributes nothing.** Negative means over-allocated: the envelopes already promise more than exists. Taking money back *out* of savings to reconcile that is a second behaviour the user did not ask for. Mirrors the existing "an overspent envelope contributes nothing rather than a negative".
- **No nominated savings envelope, or one since deleted, archived, or not a savings envelope → skipped, not guessed.** Unchanged.

- **Both terms come from the same envelope list.** The fourth, added in review rather than designed. Not a refusal like the other three but a precondition: the pool subtracts over exactly the archive-inclusive list the leftover loop iterates, or the two terms overlap and the archived balances are banked twice. Worked through above.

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

**Scoped to `income` alone, not to every inflow.** A refund *does* want an envelope — `EnvelopeSpendSync` already subtracts it to give that budget back — so an uncategorised refund is correctly flagged, and `TransactionType.refund` is deliberately not matched even though its direction is inflow.

**Incoming transfers auto-confirm too, and this document was wrong to say otherwise.** It said transfers were left alone. `CibMessageParser._parseIncomingTransfer` (`cib_message_parser.dart:244`) returns `TransactionType.income`, so money arriving as a transfer takes the same branch as a salary. Found while tracing the type rather than reading the parser's name, and **put to the user, who decided to keep it** — an incoming transfer raises the bank balance, needs no envelope, and flows to savings while unallocated, exactly as a salary does. One rule for all money arriving. Recorded as a decision, because a reader coming to this later would otherwise take it for an oversight and "fix" it.

*Outgoing* transfers and ATM withdrawals keep their own types and genuinely are untouched: what review means for the cash side of a withdrawal has not been decided, and deciding it by widening this predicate would be deciding it by accident.

One thing the survey did not weigh, and which turned out to matter more than the noise: **the flag could not be cleared.** The review inbox offers "Categorize" and "Ignore"; for income both are wrong, and the second is destructive — `deriveAccountBalance` skips ignored rows, so ignoring a salary to silence it drops it out of the account balance. The queue was not just accumulating, it was inviting a fix that loses money. This also settles a disagreement between the two income paths: `TransactionActions.addIncome` has always hardcoded `confirmed`, so SMS was the only income path producing review items at all.

---

## What was verified

To be written with the implementation, all measured rather than reasoned:

| file | what it pins |
|---|---|
| `test/unit/application/unallocated_money_test.dart` (**extend, not new**) | null with no accounts; foreign-currency accounts skipped; savings envelopes counted; negative when over-allocated; an overspent envelope contributes zero; agrees with `unallocatedMoneyProvider` on the same inputs |
| `test/unit/application/budget_cycle_service_test.dart` (extend) | the pool sweeps alongside the leftovers; a null pool sweeps leftovers only; a negative pool contributes nothing; **three missed cycles sweep the pool once**; the pool is read before the envelopes reset; a non-EGP period skips the pool term; **the nomination follows its envelope across a close** |
| `test/unit/application/sms_scan_config_test.dart` (new) | the preferences value reaches `SmsScanConfig`; the cap scales with the window, and the floor stops binding between day 62 and day 63; the value clamps at 1 and 730 when read, not only when entered |
| `test/unit/data/migrations_test.dart` (extend) | v6 → v7 adds the column defaulted to 90; a fresh v7 create and an upgraded v6 database have identical schemas |
| `test/unit/data/user_preferences_round_trip_test.dart` (**new, and not foreseen here**) | the real DDL and the real mapping, against an in-memory SQLite database |
| `test/unit/application/message_ingestion_service_test.dart` (extend) | an income row is stored confirmed; an incoming transfer is stored confirmed; a refund with no envelope still needs review |

**`unallocated_money_test.dart` already existed**, with 10 tests written against `unallocatedMoneyProvider`. That changed the shape of the work: Task 7 was an *extraction* under an existing safety net rather than a new file, and those 10 tests are the reason the extraction can be believed — they were written against the provider, kept green against the function, and so pin that the move changed no arithmetic. This document called it new because the survey looked for a file named after the function rather than after the figure.

**Written, not just planned**, plus what the plan did not foresee: `user_preferences_round_trip_test.dart` (the first test in this codebase to execute real SQL — see the rewritten *Deliberately left* item 4), `sms_scan_notifier_test.dart`, `import_scan_window_test.dart`, and extensions to `scan_job_test.dart`, `background_scan_task_test.dart` and `user_preferences_test.dart`. **The suite went from 831 to 910 tests, all passing.** Analyzer issues went from 92 (80 info, 12 warnings) to **87 (76 info, 11 warnings, 0 errors)** — down 5, none of them introduced here; the remainder are the pre-existing `unused_local_variable` / `unnecessary_underscores` set noted below.

---

## What execution found that this design did not anticipate

Five things, none of them predicted here. Recorded because the convention in this repo is that a document holds what was measured, including where the measurement contradicted the plan.

1. **The sweep target was lost at every rollover, so the whole feature banked once and then silently never again.** Envelopes are period-scoped, so `_clone` gives the carried savings envelope a fresh `EnvelopeId`, while `UserPreferences.sweepTargetEnvelopeId` went on naming the old one. `_resolveSweepTarget` matches on the stored id, and nothing updated it. The sweep therefore worked at the first boundary after the user nominated a target and was dead from the second on.

   **Pre-existing, and it affected the shipped leftover sweep exactly as much as the new pool** — this design's Part B was being built on top of a mechanism that did not run. Invisible by construction: a close with no resolved target skips quietly, which is the *correct* behaviour when the user genuinely has not chosen one, so nothing distinguishes "not nominated" from "nomination lost". Fixed in Task 8 by having `_closeCycle` return the id the nominated envelope now has and persisting it after the clone. Only a *resolved* target is written back; a null one is left alone rather than cleared, because a close that could not find the envelope is not evidence about what the user wants.

   Measured while fixing it, and worth keeping: once a close has cloned without resolving, the stored id can never match again — nominate, archive, close, un-archive, close again gives `[0, 0]`. The one exception is the empty-period early return, which clones nothing.

2. **`UserPreferencesModel._toRow` never wrote `scan_lookback_days` and `_fromRow` never read it.** The column was added to the schema, the entity carried the field, every unit test passed, and the value was dropped on the floor at the repository boundary. This is the exact silent failure the round-trip test was commissioned to catch, and it caught it on its first run — the setting would have appeared to save and reverted to 90 on the next app launch.

3. **`deleteAllData` never reset `sweep_target_envelope_id`**, so a nominated target survived "Erase All Data" and pointed into a database that no longer had the envelope. Fixed by construction rather than by adding a 18th assignment: the reset stopped being a 17-column `UPDATE` restating every default and became `DELETE` + `INSERT`, so a new column cannot be forgotten by omission.

4. **Nothing in this codebase had ever executed `_onCreate`.** A missing comma in that `CREATE TABLE` passed 645 unit tests and would have broken every fresh install. The migration tests asserted over *emitted SQL strings*, which is not the same thing as SQL that parses. Now closed for `user_preferences`; the other seven tables still have no executable coverage (see *Deliberately left* item 6).

5. **The Settings copy described only half the sweep.** The `_SweepTargetTile` promised to bank what a spending envelope did not use. Once the pool joined, the tile was moving the larger half — six thousand against sixteen hundred on this document's own worked example — with no confirmation and no undo, and never saying so. Corrected to "Sweep spare money into", with "spare money" rather than "leftovers" precisely because the sweep stopped being about leftovers alone. Cheap to fix; easy to miss, because no test can fail for copy that is merely incomplete.

---

## A visible consequence the user accepted

**Home's *Left to budget* reads a large negative between a cycle close and payday.** A consequence of Part B, decided deliberately rather than overlooked.

After a close, every spending envelope is refilled to its full allocation while the money has not arrived yet, so `accounts − envelopes` is `−Σ(spending allocations)` until the salary lands. Part B makes this *uniform*: previously the positive pool term partly masked it; now the pool has been swept into savings, so the figure is the bare negative.

```
26 Aug 00:01   envelopes refilled  14,000
               accounts             1,600
               Left to budget     −12,400

26 Aug 09:30   salary arrives
               accounts            21,600
               Left to budget       6,000
```

The user was shown this and chose to leave it, on the grounds that it is honest — in that window they genuinely have promised more than they hold. Two things make it tolerable: `_CardFigure` does **not** colour negatives red, so it reads as a figure rather than an alarm, and the gap is hours rather than days.

**One knock-on was accepted with it:** the envelope form's *"Nothing left to budget"* dialog will fire for anyone creating an envelope in that window, every cycle. Offered as a thing to silence; the user declined. Revisit only if it proves annoying in practice.

---

## A confident comment is load-bearing

Six times on this branch a doc comment claimed something the code did not enforce: `_onCreate`'s "a fresh create and an upgraded database cannot drift" (nothing executed `_onCreate`); the salary path as `categorize('')` (the parser hardcodes `'Salary'`); `@visibleForTesting` described as making a call from `lib/` "an analyzer error" (`invalid_use_of_visible_for_testing_member` is a **warning**, and `analysis_options.yaml` has no `errors:` section promoting it — it does still take `flutter analyze` to exit 1, so a check gating on the exit code catches it, but nothing makes the code fail to compile and a reader skimming warnings can miss it); the background sweep as every 15 minutes (`scanFrequency` is an hour); "both figures are derived, so they cannot drift" on the scan-window tile, where the cap is derived and the interval is the word "hourly" typed into a string; and `_scanInFlight`'s doc, which reads as though it closes the duplicate-insert race generally when it closes one instance of it inside a single notifier.

**Every one was found by mutation or by tracing to the mechanism. Not one was found by reading.** Changing `scanFrequency` to 15 minutes left the screen still saying "hourly" with every test green; the comma in `_onCreate` was only ever going to surface on a device.

The conclusion is not that the doc standard is wrong. These comments are the most valuable prose in the repo — several of them caught real bugs, and each carries reasoning that nothing else in the codebase records. It is the opposite: **precisely because a confident comment is trusted and reused, an unenforced claim is expensive.** The claims that survived this branch were the ones a test could kill. A comment that asserts a mechanism holds should be followed by the test that would fail if it stopped holding, or written as the weaker thing that is actually true.

---

## Deliberately left, with the evidence

1. **The sweep still leaves no audit trail.** Money moves by adjusting a rollover figure, so nothing in insights says "E£ 7,600 banked to Savings". This was already item 1 in `2026-08-22-budget-cycle-and-sweep.md`; this change makes the swept figure *larger* — the whole unbudgeted balance rather than the envelope remnants — so the invisibility matters more than it did. Recording it as transactions is the fix and still needs thought, because those transactions would feed back into the totals the sweep is derived from.

2. **A 365-day window against the hourly background sweep is unmeasured.** (An earlier version of this line said "15-minute". Wrong: `scanFrequency` is `Duration(hours: 1)` — 15 minutes is WorkManager's floor and the initial delay. The error overstated the ongoing cost of a wide window by four times.) Scaling the cap makes a 2,920-message read *possible*; nothing establishes what it costs on a real phone, and the sweep re-reads the whole window every time with a hash lookup per message. The setting permits it; no one has watched it.

3. **The pool is EGP-only**, inherited from the account total `deriveUnallocatedMoney` replaced. A user with a USD account holds money the sweep cannot see and will not bank. Unchanged from today in substance — but today that limitation only affects a *displayed* figure, and after this it decides how much money *moves*. The two sides are filtered asymmetrically and deliberately: accounts are checked for EGP, envelopes are subtracted raw on the strength of "EGP by construction", because a currency check on the envelope loop would silently drop a foreign envelope's balance out of the subtraction and report it as spare. So the result is meaningful only for an all-EGP period, and `_closeCycle` knows that and skips the pool rather than trusting the filter to cope.

4. **The first close on an existing install may bank a large, surprising figure.** It sweeps whatever was sitting in the bank unbudgeted since before the app was installed, which is the behaviour the user chose and is arguably correct — that money genuinely is unbudgeted savings. It is still worth knowing it will happen once, and it compounds item 7 of the cycle-and-sweep record: a long-running install has one enormous stale period whose leftovers sweep in one go.

5. **A shorter window does not delete anything already imported.** Setting the scan to 30 days stops *finding* older messages; transactions already in the database from a previous 90-day scan stay. This is right — they are real — but it means the setting cannot be used to undo an import.

6. **The rollover still runs against fakes. One table's SQL is now executed; seven are not.** This item said, in every earlier draft and twice in earlier plans before that, "no test in this codebase runs against a real database, and adding `sqflite_common_ffi` as a dev dependency would fix it." Half of that is now done and it should not be read as still outstanding in the form it was written.

   `sqflite_common_ffi` **is** a dev dependency, and `user_preferences_round_trip_test.dart` opens an in-memory SQLite database and runs the real `CREATE TABLE`, the real `ALTER TABLE`, and the real `_toRow`/`_fromRow` mapping through `UserPreferencesRepositoryImpl.withDatabase`. It paid for itself immediately: it is what caught the dropped `scan_lookback_days` column, and it is what first executed `_onCreate` at all.

   What is left is narrower and worth stating precisely rather than as a slogan:

   - **`user_preferences` is the only one of eight tables whose DDL any test executes.** A missing comma in the other seven would still pass the whole suite and break every fresh install, which is exactly the failure mode already demonstrated once.
   - **No test executes a rollover.** Every `BudgetCycleService` test in Task 8 goes through fake repositories. The arithmetic is pinned hard; the SQL that persists a clone, an archive flag and a rollover figure is not run once. Since the sweep now moves the *whole* unbudgeted balance rather than envelope remnants, this is the gap with money behind it.
   - **The v4 and v6 migration tests still carry the claim Task 2 removed from v7** — that a shared column constant means a fresh install and an upgraded one cannot describe the column differently. Nothing reads `_onCreate` on those paths either, so the claim is as unenforced there as it was for v7. Retiring all three at once by executing the real DDL is the obvious follow-up.

7. **`UserPreferencesRepositoryImpl.get()` performs a write as a side effect, and `update()` calls it unawaited with no error handler.** Found while building the round-trip harness. `update()` fires an unawaited `_notify()` → `get()`, and `get()` re-inserts the singleton row if it finds none. Run the reset statements outside a transaction and that stray read races the `DELETE`: `UNIQUE constraint failed: user_preferences.id (code 1555)`. Production is masked because `deleteAllData` holds a transaction, which serialises the read behind the commit, and the round-trip test matches production by doing the same — but the hazard outlives this work. Any future caller running those statements outside a transaction hits it, an unawaited future with no handler drops its error silently, and a getter that writes as a side effect of a notification is surprising on its own terms. Its own task.

8. **`transactions.source_reference_hash` has no UNIQUE constraint, and the in-flight flag only half-covers it.** `_scanInFlight` closes the two-fast-taps race inside one notifier instance. It does not close the same duplicate-insert mechanism arriving from the hourly WorkManager sweep, which runs in a **separate isolate with its own database connection**: `_checkDuplicate` is `findByHash` then a later insert, so two concurrent scans over one inbox both miss on every hash and both write. The real fix is a UNIQUE constraint — `database_provider.dart:235` declares the column plain, with an ordinary index at `:328`. Pre-existing and narrow, but it is the only thing standing between a background/foreground overlap and duplicate rows in the ledger. Its own task.

9. **Four dead confidence predicates, all hardcoding 0.90, none with a reader.** `ParsedTransaction.needsReview` (`parsed_transaction.dart:69`), `ParsedTransaction.isHighConfidence` (`:66`), `Transaction.isHighConfidence` (`transaction.dart:259`), `CategorizationEngine.isHighConfidence` (`categorization_engine.dart:40`). A fifth, `CategorizationResult.needsReview`, was removed with the income change, because that commit's whole subject was consolidating where the review decision is made. `ParsedTransaction.needsReview` is the one worth killing next: it reads the *parser's* confidence, so `salaryParsed.needsReview` is `false` at 0.95 — precisely the misreading the `onSalaryDetected` test comment exists to warn against. Dead code, so a latent trap rather than a live bug.

10. **Home reads the active envelope list where the sweep reads the archive-inclusive one.** Established above as the rule that keeps the two swept terms disjoint; the consequence is that Home reports an archived envelope's balance as spare while the close does not bank it. The banked figure is the one that is right. Reconciling the display side means deciding whether an archived envelope's money is still budgeted at all, which is a question about archiving rather than about the sweep.

11. **Both halves have now run on an emulator, but four of the sweep's rules were never exercised there** — the per-envelope clamp, the same-list rule, the null pool and the non-EGP skip all remain pinned by unit tests alone, and no salary landed mid-cycle during the check. See *The manual pass* below for exactly what was watched and what was not.

12. **Twelve pre-existing analyzer warnings** — now eleven — mostly `unused_local_variable` and `unused_import`, plus a set of `unnecessary_underscores` infos. Left alone throughout so each task's diff stayed readable. Also one loose test comment at `message_ingestion_service_test.dart:576-580`, which states the production fall-through confidence of 0.0 while the mock in that file supplies 0.20: accurate as background, mildly confusing beside the fixture.

---

## A process note: two agents, one file, one lost commit

Not about the feature, but it changed how the branch was worked and belongs with the record.

Several tasks ran concurrently. Every agent was told to stage only its own files, by name — **and that rule is not sufficient.** `git add <path>` stages whatever the working tree holds at that instant, including another agent's uncommitted edits to the same file. Task 4 had prose fixes sitting uncommitted in `user_preferences.dart` and `sms_scan_config_test.dart`; Task 5 edited both, ran `git add` on them, and swallowed Task 4's edits into commit `dcff747`. Nothing was lost from history — both fixes are in it, in the wrong commit under the wrong author line — and history was **not** rewritten to correct that, because with several agents live on a branch, rewriting shared history risks far more than misattribution costs.

Two rules came out of it, in order of preference: **the coordinator must not run two implementers against the same file** (the real error here — file-disjointness was checked against each task's *planned* scope, and Task 5 made a legitimate edit outside its listed files); and where a shared file is unavoidable, **stage hunks, not paths** — build a one-hunk patch and `git apply --cached` it. Task 4 did exactly that for its first file and it worked; the loss came from the second, where it used `git add`.

---

## The manual pass

Both halves were run on an emulator. Recorded separately because they were done by different people at different times, and because the second one found something the suite does not cover.

### Part A — the scan window. Done by Task 6.

Pixel 7, API 34 emulator. Stored window 180, set to 30: the tile, the message cap and the screen's prose all updated together, so the live figure really is one value read in three places rather than three literals. Ran a scan, 8 messages. Typed 5000 into the custom field: clamped to 730 with the snackbar. Restored to 90: cap 720 — which is the 500 → 720 default-path change recorded above, seen on a device.

### Part B — the sweep. Done in Task 10, on `emulator-5554`, Android 14 (API 34).

**The boundary was crossed by moving the device clock, not by waiting.** `settings put global auto_time 0`, then `date`, then force-stop and relaunch so `ensureCurrentPeriod` runs on open. Worth stating: it exercises the rollover path, not the passage of time, and nothing here says what a device that was asleep across midnight does.

Starting state: an existing install holding E£ 15,000 in one EGP account, no envelopes, cycle starting on the 1st, clock at 24 August. Then a spending envelope **Fuel** at 5,000 allocated and nothing spent, and a savings envelope **Savings** at 0 saved against a 100,000 goal. Home read accounts 15,000, envelopes 5,000, *Left to budget* **10,000**. Savings nominated as the sweep target — and the picker sheet carried the corrected copy: *"whatever is left in your spending envelopes moves here - and so does any money you never put in an envelope."*

**First boundary, clock to 2 September:**

| | before | after |
|---|---|---|
| Cash | 15,000 | 15,000 |
| Fuel | 5,000 available | refilled to 5,000 |
| Savings | 0 | **15,000** |
| *Left to budget* | 10,000 | **−5,000** |

Savings grew by 15,000 — the 5,000 of leftovers **plus** the 10,000 that was *Left to budget*, which is the one thing this whole design exists to do and the only place the arithmetic had ever met a real database. *Left to budget* then read exactly `−Σ(spending allocations)`. The negative rendered in the card's ordinary white rather than red, as the accepted-consequence note above says it should.

**Second boundary, clock to 2 October:** Savings 15,000 → **20,000**, *Left to budget* −10,000. Leftovers only: the pool was −5,000 going in and the negative rule kept it out. **The pool swept exactly once across two boundaries**, off the arithmetic and not off a flag, on a real database — and this is also the direct device proof of the rollover fix, because before it the second close would have resolved no target and banked nothing at all.

### Found during the pass, not fixed here

**The Settings sweep-target tile reads "Not set - spare money stays where it is" for the rest of the session in which a rollover happens.** Seen immediately after the second close; a restart of the app restored "Spare money goes to Savings", and both closes had plainly resolved the target, so the *stored* value was correct throughout. `userPreferencesProvider` is a `FutureProvider` refreshed only by an explicit `ref.invalidate` from `PreferencesActions`, and `_repointSweepTarget` writes through the repository directly, bypassing it. So the provider serves the snapshot taken before the close while the envelope list has already moved to the new period's ids, and the tile matches a stale id against fresh envelopes and finds nothing.

Display only — no money is misplaced, and it clears on next launch. But it is the exact string a worried user would go and check after a rollover, and it tells them the opposite of the truth on the one day it matters. Its own task; not fixed here because this task is documentation.

### What is still unverified

- **A salary landing mid-cycle.** The account balance came from an opening figure, not from an income message arriving after a close, so the second half of the accepted-negative record — *Left to budget* going from −12,400 back to positive when payday lands — was reasoned, never watched.
- **The per-envelope clamp on a device.** No envelope was overspent in the scenario, so `max(0, availableAmount)` was never the deciding term outside a unit test. This is the correction with the most money behind it and it has the least device evidence.
- **The same-list rule on a device.** No envelope was archived, so the double-count this design nearly shipped was never reproduced against real SQL.
- **The null pool and the non-EGP skip.** Both need an account state the scenario did not have.
- **A 365-day window against the hourly background sweep**, unchanged from item 2 — the setting permits a 2,920-message read and nobody has watched what it costs.
- **Everything about a real inbox.** Part A's scan ran over 8 seeded messages on an emulator. Nothing here has met a year of real CIB traffic.
