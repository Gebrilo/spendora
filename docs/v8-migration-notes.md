# Schema v8 — what changes for an existing user

> Release note for the accounts, cards and transfers work. Written for whoever
> ships this and answers the support mail, not for the engineer who wrote it.

## The bug this fixes

A credit card was an account with a display name and an icon and no behaviour. It
ran through the same balance arithmetic as a current account, so a E£1,000 credit
purchase drove the card to −1,000 — and the figure on Home summed **every**
account. Credit spending silently ate the money-you-have number.

Separately, the opening balance field was labelled "(optional)". Left blank it
became zero, so a month of spending derived as `0 + (−56,000)` and Home read
**−56,000** for someone who had never been overdrawn.

## What the user sees the morning after upgrading

All of this is intended. None of it is a fault.

- **Their credit card leaves the cash figure**, and leaves the swipeable balance
  pager. It gets its own panel showing what is owed.
- **"Left to budget" jumps up** by whatever the card's balance was. That money was
  never theirs to budget; it was debt being counted as cash.
- **The card shows no available-credit figure** until they enter a credit limit.
  A limit we were never told is left blank rather than guessed at — a guessed zero
  would read as a maxed-out card.
- **Net position** appears: cash minus what is owed.
- A card carrying more than its limit says **"Over limit by …"** in place of an
  available figure, and never as a negative number inside a total.

## The one thing that needs saying out loud

**A migrated card's opening debt figure is correctable, but not from the edit
form.**

A card created **after** this release is asked "Owed today" and dated at the
moment of entry. A card that existed **before** it inherits whatever the v6
backfill left and a null date, and on a card that inherited number is the whole
basis of the reported debt — a liability is never anchored by a bank-quoted
balance, so nothing later in the sum can correct it.

The edit sheet still cannot touch it. `openingBalance` and `openingBalanceDate`
remain deliberately absent from `Account.copyWith` and from
`AccountActions.update`: those paths run on every rename and re-type, and a
figure movable from there would move *silently*, taking every balance derived
since with it.

The correction is a separate action instead — **"Correct what this card started
owing"**, at the foot of the edit sheet, worded "Correct what this account
started with" on a bank account. It opens its own sheet, asks for the figure and
the day it describes, and **shows the balance the change will produce before
committing it**. That is what makes it deliberate rather than silent, and it is
the whole reason it is allowed to exist beside a `copyWith` that refuses.

Notes for support:

- It is offered on **every** account, and **every time** — not only on cards,
  and not only while the account has never stated an opening figure. A user who
  typos their correction can correct it again; the alternative strands them back
  in delete-and-recreate, which is the trap this removes.
- On a **bank account with imported bank messages** the correction may change
  nothing on screen, and the confirmation says so: a balance the bank has quoted
  since replaces the opening figure entirely. On a **card** it always bites.
- The day is stated as a day and stored as an instant: today keeps the
  submission time, so this morning's imports are not applied on top of a figure
  that already contains them; an earlier day keeps its midnight, so that day's
  are not swallowed. `openingBalanceInstant` owns that rule for both sheets.
- **That day now governs the envelopes and the Insights screen as well as the
  balance.** A transaction dated before it is inside the figure the user typed,
  so it is not spent out of an envelope and not reported as spending. This used
  to be true of the balance only, which is why someone who typed today's figure
  and then let the scanner read ninety days of SMS saw a correct balance beside
  envelopes emptied by purchases that balance already covered. Support
  consequence: after a long backfill, envelope *Spent* and the Insights totals
  may show **less** than the raw transaction list on an account whose opening
  date is recent. That is correct, and it is what keeps *Left to budget* - the
  figure the cycle sweep banks - from moving when the scan window changes. A
  row dated exactly *on* the opening day still counts.
- **An envelope belongs to a budget period, and only that period's transactions
  spend it.** Enforced at both ends: `EnvelopeSpendSync` counts a row only if the
  row's date falls inside the period the envelope belongs to, and every path that
  hands out an envelope — SMS ingestion, the review inbox, the manual expense
  form, `assignEnvelope` — now offers the period containing the *transaction's*
  date rather than today's. Before this, ingestion categorised against
  `ensureCurrentPeriod()` whatever date the message carried, so the 90 days of SMS
  the first background sweep reads by default (`scanLookbackDays`, up to 730)
  landed in *this month's* envelopes; `_closeCycle` then banked
  `availableAmount` computed from that inflated spend, so the wrong figure was
  swept into savings as real money. Support consequences, both expected:
  - **A backfill no longer inflates this month's envelopes.** Envelope *Spent*
    for the current period may be far lower after upgrading than it was before,
    on exactly the accounts that were scanned back a long way. That is the
    double-count going away, and it needs no migration — the mis-filed rows are
    still on file, they just stop counting.
  - **Old rows may arrive uncategorised.** An imported message whose date falls
    in no budget period the user has — anything predating their budget history —
    is stored with **no envelope** and marked *confirmed*, not sent to the review
    inbox. No period is invented to hold it: a retroactive period has no
    allocations, so every envelope in it would render as massively overspent, and
    inventing allocations would assert a budget the user never set. The row still
    counts towards the account balance, which is where the money went, and the
    user can assign it deliberately. It is confirmed rather than flagged because
    a 90-day backfill would otherwise put hundreds of undecidable rows in the
    inbox at once. A row whose period *does* exist but has no matching envelope
    still goes to review, unchanged.
  - **Assigning an out-of-period envelope is refused**, with an error naming the
    period. Both pickers now list only envelopes that would be accepted, so this
    is reachable only from a stale screen. It refuses rather than warns because
    the write would rewrite a **closed** period's `spent_amount_minor` — a figure
    whose leftover the cycle sweep has already banked.
  - The period boundary is **inclusive at both ends, on the calendar day**, so a
    purchase at 23:59 on the last day of a cycle is inside it. Same convention as
    the opening date above.

## What was preserved

- Every account, transaction, envelope, category and SMS mapping. The migration is
  additive: four `ALTER TABLE ADD COLUMN`, one `CREATE TABLE`, three indexes, and
  one `UPDATE` that writes only the new `account_class` column.
- No financial figure is rewritten. The backfill *reinterprets* a card's existing
  negative balance as debt; it does not touch `current_balance_minor`,
  `opening_balance_minor`, or any transaction row.
- The whole upgrade is atomic — sqflite wraps `onUpgrade` and the version bump in
  one exclusive transaction, so a failure part-way leaves a valid v7 database that
  retries cleanly on the next launch.
- The backfill has an exact inverse:
  `UPDATE accounts SET account_class = 'asset' WHERE type = 'creditCard'`.

## Downgrade is not possible

No `onDowngrade` handler is registered, so once a database is stamped v8 an older
build refuses to open it and lands on the database-error screen — whose only
action erases everything. **Do not ship a build that reaches that screen as a
downgrade path.** Registering `onDatabaseDowngradeDelete` would be catastrophic,
and a no-op handler is also wrong: sqflite runs `setVersion` afterwards regardless,
stamping the file v7 while it still physically holds the v8 columns, so the next
upgrade dies on `duplicate column name: account_class`. A safe downgrade needs
idempotent migration statements, which is a decision above this change.

## Known gaps, deliberately left

- **`CardKind.credit` is unreachable from the UI.** The credit-card form creates an
  *account*; only debit cards create `cards` rows. The column is populated but the
  credit branch cannot be produced through any screen yet.
- **Transfer pickers do not filter by currency.** An EGP transfer naming a USD
  account leaves the source and never arrives, with no error.
- **Envelopes still carry no identity across periods.** `BudgetCycleService`
  clones them under new ids each cycle, and an `Envelope` has `id`, `name`,
  `icon`, `kind` and `budgetPeriodId` — nothing that links "Groceries in June" to
  "Groceries in July". Everything that has to follow an envelope across a
  boundary therefore matches on **name + kind** (`matchEnvelopeInPeriod`), which
  a rename breaks: a merchant rule learned before the rename stops matching and
  falls through to the heuristics. The real fix is a per-series id on the
  envelope row, which is a migration.
- **Editing a transaction's date does not move its envelope.** The row simply
  stops counting towards the envelope it names, because the summation is scoped
  (below). The figures are right; the row is left pointing at an envelope in a
  period it is no longer in.
- **The transfer linker is wired but dormant.** It joins the two SMS of one
  transfer, and CIB is the only parser shipped, so the second bank's message is
  never ingested. It starts working when a second parser exists.
