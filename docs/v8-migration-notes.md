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
- **Envelope spend is not scoped to the budget period.** Bigger than it looks,
  and reachable on the default settings. `EnvelopeSpendSync` sums
  `getByEnvelope`, which is *every* transaction ever assigned to that envelope,
  and nothing compares the row's date against the period the envelope belongs
  to. Ingestion categorises against `ensureCurrentPeriod()` — today's period —
  whatever date the message carries, and the first background sweep after
  install reads 90 days of SMS by default (`scanLookbackDays`, up to 730). So a
  quarter of old purchases lands in *this month's* envelopes. The review inbox
  and the manual form do the same thing by hand: both offer
  `currentEnvelopesProvider`, and the form's date picker goes back five years.
  Rollover does not correct it — `_closeCycle` banks `availableAmount`, which is
  computed from that inflated spend — and the two screens disagree, because
  Insights *is* date-filtered while envelope *Spent* is not. Fixing it means
  deciding which period an old transaction belongs to, which is a behavioural
  change well beyond the opening-date rule and is deliberately not made here.
- **The transfer linker is wired but dormant.** It joins the two SMS of one
  transfer, and CIB is the only parser shipped, so the second bank's message is
  never ingested. It starts working when a second parser exists.
