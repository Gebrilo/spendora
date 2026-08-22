# Budget Cycle & Sweep — Implementation Record

> **For Claude:** this is a record of work already done, written after the fact. It documents what was measured, what was decided and why, and what was deliberately left. Commits `7974504`, `8457e6a`, `4798dd7` on `feat/sms-transaction-direction`.

**Goal:** Put the budget on the day the user's money actually arrives, close each cycle when it ends, and bank whatever the spending envelopes did not use.

**Why it exists:** the user is paid on the 26th. A budget month starting on the 1st is not merely inconvenient for them — for the first three weeks of every cycle their envelopes describe money that has already been spent.

---

## What was found, measured before anything was written

Four defects, and only the first was asked about.

1. **The budget never advanced at all.** `BudgetPeriodRepositoryImpl.getCurrent()` returned whichever row had `is_current = 1` **with no date check**, and nothing anywhere called `createNext()` or `setCurrent()` — verified by grep across `lib/` and `test/`. So the period created on first launch stayed current forever: envelopes accumulated spending indefinitely and never reset, and every imported transaction was categorised against that one stale period. This was independent of the 26th and would have affected every user.

2. **The cycle day was ignored.** `UserPreferences.firstDayOfBudgetMonth` existed, with a `first_day_of_budget_month INTEGER NOT NULL DEFAULT 1` column and a working round-trip — and **nothing read it**. `BudgetPeriod.forMonth` accepted a `firstDayOfMonth` parameter that no caller ever passed. There was no UI to set it. The plumbing existed, disconnected at both ends.

3. **`BudgetPeriod.current()` was wrong for any day but the 1st.** It asked for the period of *today's* calendar month, so with a 26th cycle on 22 August it returned 26 Aug – 25 Sep: a period that had not begun. The correct answer was 26 Jul – 25 Aug.

4. **Insights hardcoded calendar months** — `DateTime(now.year, now.month - i, 1)` — so even with everything else fixed, the insights totals would have disagreed with the envelope totals for reasons no user could be expected to work out.

The schema had anticipated the answer and never received it: envelopes are period-scoped (`budget_period_id NOT NULL`) and carry `rollover_amount_minor`, with `availableAmount = allocated + rollover − spent`. Rollover was designed and never implemented.

---

## What the user asked for, in their words

> "I get my salary every 26 of every month so the envelop budget should be within this date from 26 to the 26 of the next month. and be rest every month and for the insight i can get every month spend and income."

And on what happens to unspent money — which was none of the three options offered:

> "if I had envelops and some how one envelops have the bugdet withou any spened on it it will drictly add the amount to a saving envelops its the only envelop that will get all the money in any envelop once we rach the beginig of the month 26 of every month."

So: a **sweep**, not a carry-over. Leftover money leaves the spending envelopes and lands in savings, which is the only envelope that accumulates. Two follow-up decisions were taken from the user directly: **every** spending envelope's leftover sweeps (not only untouched ones, and an overspend does not net against another envelope's leftover), and the receiving envelope is **nominated in Settings** rather than inferred.

---

## The design

### Periods are found, not named

`BudgetPeriod.containing(date, firstDayOfMonth:)` is the factory to use whenever the question is "which period does this date belong to" — which is almost always the question. `forMonth` names a period by the calendar month its start falls in, and those coincide only when the cycle day is 1.

A cycle day longer than a month is **clamped** to that month's last day rather than passed to `DateTime`, which would roll the 31st of February into the 3rd of March and silently shorten one period while lengthening the next. `next()` derives from `startDate` rather than `endDate + 1 day`, so a day clamped by a short month returns to its real day afterwards: a 31st cycle runs to 27 February, then 28 February – 30 March, then back to the 31st.

Verified over **120 consecutive periods across cycle days 1, 15, 26, 29 and 31**: no overlaps, no gaps, every period longer than a day.

### One service owns advancing, and it is idempotent

`BudgetCycleService.ensureCurrentPeriod()` is the only thing that crosses a cycle boundary. It is called from `currentBudgetPeriodProvider` and from `MessageIngestionService`, so *reading* the budget is what advances it. Idempotency is load-bearing rather than tidy: a sweep that ran twice would move the same money into savings twice, and the provider is watched from several screens.

It compares **boundaries**, not "does the stored period contain today". A stored calendar period does contain the 22nd of August, but on a 26th cycle it is the wrong period — comparing boundaries is what makes a change to the cycle day take effect when the user makes it.

### Ending a cycle and re-cutting one are different operations

Two situations reach the same code, and conflating them would move money wrongly:

- **The cycle ended** (`expected.startDate` is after `stored.endDate`) — carry the envelopes forward, reset each spending envelope to its allocation, and bank the leftovers. Done once per boundary crossed, so a budget left for three months banks three months of leftovers rather than one.
- **The cycle day changed mid-period** (the two overlap) — the stored period is not wrong about the past, only about its boundaries. Envelopes move across untouched, spending included, and **nothing is swept**: banking the leftovers of a month that has not finished would be theft from the user's own budget.

**A real bug was caught here by the test that failed.** The first implementation walked forward with `next()` in both cases. From a calendar period on a 26th cycle, `next()` produces 26 September — skipping 26 August entirely and spinning to the guard limit. The re-cut path now creates the target period directly.

### The sweep

At the end of a cycle, each spending envelope's `availableAmount` is summed if positive and added to the nominated savings envelope's rollover. An overspent envelope contributes nothing rather than a negative: the user asked for leftovers to be banked, not for one envelope's overspend to eat another's underspend.

A savings envelope keeps its balance. `savedAmount` is the same arithmetic as `availableAmount`, so carrying the old balance in as rollover *and* re-applying the monthly allocation is what makes savings accumulate one contribution per period instead of resetting to it.

The sweep is **skipped, never guessed**, when no target is set, when the id names an envelope since deleted or archived, or when it names something that is not a savings envelope. Moving real money into an envelope the user did not choose is worse than leaving it where it is.

---

## What was verified

18 tests across two files, all measured rather than reasoned:

- `test/unit/domain/budget_period_cycle_test.dart` — 8 tests: calendar cycles unchanged; before/on/after the cycle day; a period spanning the new year; clamping a 31st cycle in February; 120-period contiguity across five cycle days; return to the real day after a short month.
- `test/unit/application/budget_cycle_service_test.dart` — 10 tests: a live cycle is left alone; advancing resets spending envelopes; every leftover sweeps; an overspent envelope contributes nothing; savings keep balance *and* allocation; nothing is banked with no target; a non-savings target is ignored; idempotency, so a sweep cannot run twice; catching up across three missed cycles; re-cutting does not sweep a live month.
- `test/unit/application/insights_cycle_test.dart` — 5 tests asserting the *windows requested of the repository*: calendar cycles ask for calendar months, salary cycles ask for salary months, windows are contiguous with no day double-counted or missed, the latest contains today, and each ends at 23:59:59 so a charge at 20:40 on the last day is not dropped.

Suite at the end: **743 passing, 0 analyzer errors or warnings.**

---

## Deliberately left, with the evidence

1. **The sweep leaves no audit trail.** Money moves by adjusting a rollover figure, so there is no transaction the user can see and nothing in insights saying "EGP 1,350 swept to Emergency fund". The envelope totals are correct and the movement is invisible. Recording it as a pair of transactions — or as a distinct `TransactionType` — would make it auditable, and would also make it show up in the very insights totals it is derived from, which needs thought before building.

2. **A late-arriving message files against the current cycle, not its own.** Categorisation uses the *current* period, so a charge dated 24 August imported on 27 August lands in the new cycle's envelope. The transaction keeps its true date (the parsing work made sure of that), so history and insights are right; only the envelope attribution is off. Filing it correctly means resolving the period from `transactionDate` and reviving an envelope in a closed period, which changes what "closed" means.

3. **Envelope ids change at every rollover.** Cloning gives the new period's envelopes fresh ids, so transactions in a closed period still reference the old ones. History is preserved and `spent` is copied, but `EnvelopeSpendSync.sync(oldId)` would recompute against a closed envelope. Nothing does that today.

4. **No test executes a rollover against a real database.** The service is tested through fakes; the SQL that reads and writes envelopes is not exercised. Same limitation, and same fix, as the reconciliation query recorded in the parsing plan: `sqflite_common_ffi` as a dev dependency would let an in-memory database run the real statements.

5. **Catch-up stops after 120 periods.** Ten years of monthly cycles. Past that the returned period may not contain today. A database untouched for a decade has bigger problems, and sweeping a hundred imaginary months would invent history.

6. **The cycle day is offered only up to the 28th.** The arithmetic clamps a 29th, 30th or 31st correctly per month, but offering one would promise a boundary February cannot keep. Better not to offer it than to explain it.

7. **Nothing migrates the existing stale period.** On first launch after this change, the stored period is compared against the cycle day and re-cut or advanced as appropriate — which is right — but a user who has been running the app for months has one enormous period of accumulated spend, and its leftovers will be swept in one go the first time a boundary is crossed. Deleting the imported transactions and re-scanning, which the parsing work already requires, sidesteps this.
