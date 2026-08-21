# SMS Transaction Direction & Naming Implementation Plan

> **For Claude:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task.

**Goal:** Make imported CIB messages carry the right direction (spend vs income vs transfer), the right amount, and the real counterparty name, so a card charge stops being dropped and every import stops reading as a positive "Transfer Received".

**Architecture:** The bug is entirely inside the CIB parsing layer plus one display rule. `CibMessageParser.classify()` recognises only an older CIB wording, so today's "was charged for" / "was debited with" / "transferred from your account ... to X" messages fall through to `unknown` (or worse, to the `balanceInquiry` catch-all) and are skipped. Only messages containing a bare "credited" survive classification, which is why every visible import is an inflow. We widen the patterns, anchor amount extraction on the transaction verb (so a credit-card *limit* is never taken as the amount), read the card suffix / balance / date out of the current wording, reject the user's own account as a "merchant" name, and make `Transaction.signedAmount` negative for money leaving the account.

**Tech Stack:** Flutter, Dart, `flutter_test`. No new dependencies. Files: `lib/application/services/parsing/cib/cib_patterns.dart`, `lib/application/services/parsing/cib/cib_message_parser.dart`, `lib/domain/entities/transaction.dart`, `test/unit/application/cib_parser_test.dart`.

---

## Root cause (measured, not assumed)

Running the current parser over the user's real message and five realistic CIB variants produced:

| sample | classification | result |
|---|---|---|
| `credit card ending with#7956 was charged for EGP 1338.00 at Instashop` | `unknown` | **SKIPPED** — never imported |
| `account ending with#1234 was debited with EGP 250.00 at TALABAT` | `unknown` | **SKIPPED** — never imported |
| `cash withdrawal of EGP 2000.00 ... ending with#1234` | `atmWithdrawal` | parsed, but `card=null`, `balance=null`, displayed **+2,000.00** |
| `amount of EGP 5000.00 has been credited ... from AHMED ALI via InstaPay` | `incomingTransfer` | parsed, merchant `"AHMED ALI via InstaPay"` |
| `amount of EGP 1000.00 has been transferred from your account ... to MOHAMED` | `balanceInquiry` | **SKIPPED** — swallowed by the catch-all |
| `salary of EGP 20000.00 has been credited` | `salary` | parsed |

So: outflows are silently dropped, inflows survive, and the survivors are named after a fallback string or a raw sender blob. The display layer is *not* at fault — `TransactionTile` already renders `transaction.signedAmount` with `showSign: true`; the sign comes from `TransactionType.direction`, and `TransactionDirection.transfer` currently returns a positive amount.

**Anti-goal:** do not widen `promotionalPatterns`. Real transaction messages end with "For more details, please visit https://cib.eg/mb", and a bare `visit` marker there would start discarding genuine transactions.

**Out of scope:** booking credit-card charges against a credit-card account rather than the first bank account (`_resolveAccount`), and surfacing skipped/unrecognised messages in the import screen's diagnostics. Both are worth doing; neither is needed to fix direction, amount, or naming.

**Known limitations this plan does not remove.** All measured, all pre-existing rather than caused by any task here. They share one shape: `salaryPatterns`, `refundPatterns` and `feePatterns` each match a bare word, so *any* total ordering of the checks in `classify` has a loser. The durable fix is narrowing those three patterns, not reordering further — and each wants its own change with its own evidence about the wordings CIB actually sends.

1. **An incidental charge outranks the purchase.** `feePatterns` has a broad `charges?\s+(?:of|for)` and fee precedes purchase, so `...was charged for EGP 1338.00 at Instashop. Charges of EGP 5.00 apply for foreign currency.` classifies as `fee`.
2. ~~**A "salary account" debit reads as income.**~~ **Now Task 11.** `salaryPatterns` has a bare `salary`, and purchase sits below it, so `Your salary account ending with#1234 was debited with EGP 250.00 at TALABAT` classifies as `salary` — a +250 inflow for a debit. "Salary account/card" is common phrasing in Egypt; the five samples in Task 10's regression table do not use it and will not catch it.
3. ~~**An Arabic-numeral amount cannot be captured at all.**~~ **Now Task 12.** Every capture group in every amount pattern is `([0-9,]+\.?\d*)`, and `[0-9]`/`\d` are ASCII-only under Dart's regex semantics. So `_convertArabicNumerals` and the `٫` decimal replacement in `_parseAmountString` are unreachable dead code, and the comment claiming Arabic support was false until Task 2 corrected it. Measured: `debited with EGP ١٣٣٨٫٠٠ at TALABAT` yields nothing, and `...debited with EGP ١٣٣٨٫٠٠ at TALABAT. Available balance is EGP 4500.00` yields **4500.00** — the balance, booked as a purchase. Task 2 left the behaviour unchanged but made the comment honest. A real fix normalises the whole body to ASCII digits *before* the patterns run, and `AmountFormatter._asciiFor` in `lib/presentation/screens/onboarding/steps/amount_formatter.dart` already does exactly that translation — including extended Arabic-Indic digits — as a documented Egypt requirement. The parser should reuse it rather than carry a weaker private copy.
4. **A merchant or sender named in Arabic script is never captured.** Every name pattern captures `[A-Za-z0-9\s\-&'\.]`, so `Your card was charged for EGP 50.00 at كارفور on 20/08/26` yields no merchant and the transaction is listed as "Unknown merchant" — measured. Task 12 makes such a message parse its *amount* correctly, which puts the two half-steps out of step: the money is right, the name is missing. Widening the capture classes to Unicode letters is the fix; verify first whether Dart's `RegExp(..., unicode: true)` accepts `\p{L}` in this SDK before designing around it. Not urgent while CIB writes merchant names in Latin script, which every attested sample does.
5. **Three wordings book as a purchase because another pattern family does not cover them.** Found by Task 3's over-claiming probe, and *not* caused by it: the legacy `card ending 7956` spelling classifies identically under the pre-Task-3 pattern, so this is long-standing behaviour that Task 3 merely lets reach CIB's current `ending with#` spelling. All are outflows under either reading, so no direction error — only the category is wrong.
   - ~~`atmPatterns` requires `atm withdrawal`/`cash withdrawal`/`withdrawn from atm`~~ **Now Task 13**, because it is the most plausible of the three as real CIB wording and the consequence is worse than a wrong label: `card ending with#7956 was used at an ATM to withdraw EGP 2000.00` books EGP 2000 as a purchase, and a purchase affects envelope spending where an `atmWithdrawal` deliberately does not — so a cash withdrawal silently eats an envelope's budget.
   - `feePatterns` requires the noun "fee", so `card ending with#7956 was charged monthly for SMS alerts of EGP 15.00` books EGP 15 as a purchase.
   - The purchase check precedes the transfer checks, so `card ending with#7956 was debited EGP 1000.00 and transferred to MOHAMED` books a purchase rather than an outgoing transfer. The only row where the widened pattern takes a message from a *later* check rather than from `unknown`.
6. **`purchasePatterns`' card entry has no `\b` before `card`.** `Please discard charged statements from last month` classifies as a purchase — harmless today only because it carries no amount and is skipped. The same missing-boundary bug was measured in `cardSuffixPattern`, where it was worse: it read `1234` out of `please discard 1234 old statements`, which would have routed an import to a wrong account. That one is fixed in Task 3; this one is worth the same treatment.

**A note on how these were found, for whoever extends this plan.** Three levels of verification, each of which missed something the next one caught. They are cheap; use all three.

1. **Must-match / must-not-match rows against the regex.** Reports "zero wrong" while being blind to the interesting failures, which are rows where a *different* check should have won — a fee reading as a purchase, an ATM withdrawal reading as a purchase.
2. **The whole corpus through the real `classify()`, before and after, diffed.** Catches those shifts — Task 3's implementer found five this way. Still blind to rows the corpus does not contain: it reported "exactly one classification change" while `A/C 100012345678` was surrendering its leading four digits as a card suffix, and while `Your Mastercard was charged` had regressed from `purchase` to `unknown`. Neither wording was in the corpus.
3. **Adversarial rows aimed at the specific edit.** When a change widens a noun list, adds an anchor, or loosens a separator, construct rows that attack *that* edit rather than re-running the existing set.

For step 3 there is a shortcut worth knowing: the check order in `classify()` bounds the damage a widened pattern can do. The order is atm → salary → refund → fee → purchase → incoming transfer → outgoing transfer → balance inquiry, so widening the purchase check cannot steal from atm, salary, refund or fee — they win by position. It can only take from the two transfer checks, the balance-inquiry check, and `unknown`. Aim the adversarial rows there and the search is small.

And read your own probe output critically: one of mine printed nonsense because it swapped a map's keys and values, feeding the parser the row *labels* instead of the message bodies. The numbers looked plausible enough to quote.

7. **The schema mirror between `migrations.dart` and `_onCreate` is unenforced.** `migrations.dart` states that "a fresh create and an upgraded version 1 database must end up with identical schemas" and asks, in three separate comments, that every change be mirrored into `DatabaseProvider._onCreate`. No test checks it: `migrations_test.dart` inspects only the statements `migrationStatements()` returns. So a column added to one and forgotten in the other would give users a different schema depending on when they installed, and nothing would fail. Task 15 makes its own column structural by sharing the definition, but `_v2` and `_v3` remain on trust. The fix is to extract each `CREATE TABLE` into a testable constant, exactly as `migrations.dart` already does for the `ALTER`s, then assert every migration column appears in the corresponding create.
8. **An `unknown`-type row renders with a leading `+`.** Found during Task 9's render audit. `TransactionType.unknown` has `TransactionDirection.neutral`, so `signedAmount` returns it unsigned and `MoneyText(showSign: true)` prints `E£ +2,000.00` — reading as income for a transaction whose kind is precisely what we could not determine. It is not reachable through the parser, which returns `ParseSkipped` for an unclassified message rather than storing a row; the only producer is `transaction_model.dart:123`'s `orElse` when a stored type string fails to map to an enum value, i.e. a legacy or corrupted row. Low likelihood, but it is the last remaining path by which a stored row can read as income without being one, and Task 9's change does not touch it. The fix is a display one — suppress the `+` for `neutral` rather than signing it — not another `signedAmount` branch.
9. **`TransactionType.adjustment` is unreachable, so the `neutral` branch's justification is latent.** `TransactionActions._magnitude` forces every written amount positive, and the transaction form offers only expense / income / ATM / transfer, so nothing can produce a negative adjustment today. Leaving `neutral` unsigned is right in principle — an adjustment can legitimately be either sign — but if an adjustment UI is ever added it must bypass `_magnitude`, or the sign will be silently eaten before it reaches the entity.
10. **A forward-looking balance notice books a phantom refund.** `CIB: Your balance after the pending refund will be EGP 200.00` classifies as `refund` and imports EGP 200 of money arriving, because `refundPatterns` matches a bare `refund` and the refund check precedes the balance check. Same family as the bare-word `salary` problem Task 11 fixes, and the same remedy: the word alone is not the event.
11. **No test executes the reconciliation query, only its SQL text.** Task 16's ordering is verified through a mock that *models* the query; writing `ASC` instead of `DESC` in the real SQL would pick the oldest balance-bearing transaction, display a stale balance on Home, and leave every test green. Task 16 pins the SQL string against an edit, which catches that specific typo and proves nothing about behaviour. The proper fix is an in-memory database test target: `sqflite_sqlcipher` cannot open an encrypted database in the test runner — which is why `migrations.dart` keeps its statements in a pure function — but `sqflite_common_ffi` as a dev dependency could execute plain SQL against an unencrypted in-memory database, which is enough to test a query. That would also unlock repository-level testing generally, which this codebase currently has none of.
12. **`updateBalance` writes minor units without a currency.** A non-EGP account handed an EGP-denominated reported balance would store the number and read it back in the account's own currency. Unreachable today, and measured to be so: `Account.create` defaults `currency` to EGP, `AccountActions.create` never passes one, the account form has no currency picker, and the CIB parser hardcodes `Currency.egp` at all three amount sites. A one-line `if (reported.currency != account.currency) return;` closes it whenever a second currency becomes reachable.
13. **A figure printed before its currency token is outside the verb-anchored patterns.** `was charged for 1338.00 EGP` falls through to the generics, which take the first figure in the message — so on a limit-first or balance-first message it returns the limit or the balance. Pinned by a characterization test named `documents the figure-before-currency gap`, which asserts the wrong value deliberately so the cost is visible and a fix has a landing place.

**Two Minor residuals from Task 1's review, deliberately deferred to Task 10's final sweep** rather than re-opening Task 1:

- The `have\s+been` alternative in the new purchase pattern also matches the conditional perfect: `EGP 500.00 would have been charged for your card had the limit allowed` books a phantom EGP 500 purchase (`could`/`should`/`might have been` slip through identically; `will be`/`may be` correctly do not). No plausible CIB SMS uses that tense, which is why it was not held for. Cheapest close, if wanted: a lookbehind on the auxiliary group — `(?<!\b(?:would|could|should|might|must)\s)(?:was|is|has\s+been|have\s+been)`.
- The decline guard in `cib_parser_test.dart` asserts `unknown`, a fall-through value. It would go green for the wrong reason if the message stopped matching for an unrelated cause. Asserting the invariant the test's own comment states is sturdier and survives a future `declined` classification without an edit: `expect(parser.classify(msg), isNot(MessageClassification.purchase));` plus `expect(parser.parse(msg), isA<ParseSkipped>());`

**Branch:** work on `feat/sms-transaction-direction`, cut from the current branch.

**Editing tool warning, learned the hard way three times.** Do not write a Dart regex containing `\b` through a shell heredoc into an interpreter. The tool-call layer collapses `\\b` to `\b` before the interpreter sees it, and the interpreter then writes a literal **0x08 backspace byte** into the file. The result still compiles, still looks right in most diffs, and silently changes what the pattern matches. It is specifically `\b` *plus* an interpreter — `\s`, `\d` and `\.` survive only because they are invalid escapes in Python and pass through unchanged. Use the Edit tool for any pattern containing backslashes, and scan the committed blob for control bytes afterwards:

```bash
python -c "
import subprocess
b = subprocess.run(['git','show','HEAD:path/to/file.dart'],capture_output=True).stdout
print('stray control bytes:', sum(1 for c in b if c<9 or c in (11,12) or 14<=c<=31))
"
```

---

### Task 1: Classify "was charged for" / "was debited with" as a purchase

CIB's current card wording puts a preposition after the verb (`charged for`, `debited with`), which no existing purchase pattern allows. Also move the purchase check *below* the fee check, so a "a fee of EGP 20 was charged for SMS alerts" cannot be booked as a purchase.

> **Corrected after review.** This task first shipped with `_isFee` promoted to the *top* of the financial block and a bare `\b(?:charged|debited)\s+(?:for|with)\b` pattern. Both were wrong, measured: fee-first also outranked the withdrawal, salary and refund checks, so a fee-worded refund ("Reversal of the monthly service fee ... has been credited") flipped from `refund` to `fee` — an inflow booked as an outflow, the very bug class this plan exists to fix. And the bare pattern ignored negation, so a decline notice ("Your card has **not** been charged for this amount") booked a phantom EGP 500 purchase. The text below is the corrected version; move `_isPurchase` down rather than `_isFee` up, and require the auxiliary verb.

**Files:**
- Modify: `lib/application/services/parsing/cib/cib_patterns.dart` (`purchasePatterns`)
- Modify: `lib/application/services/parsing/cib/cib_message_parser.dart` (`classify`)
- Test: `test/unit/application/cib_parser_test.dart`

**Step 1: Write the failing tests**

Add this to the end of `test/unit/application/cib_parser_test.dart`, *after* the closing `});` of `group('CibMessageParser', ...)` and *before* the final `}` of `main()`. It reuses the `parser` from the existing `setUp`. The sample constants are shared by every later task.

```dart
  group('current CIB message formats', () {
    test('classifies a credit-card charge as a purchase', () {
      expect(
        parser.classify(_createMessage(_ccCharge)),
        MessageClassification.purchase,
      );
    });

    test('classifies an account debit as a purchase', () {
      expect(
        parser.classify(_createMessage(_accountDebit)),
        MessageClassification.purchase,
      );
    });

    test('still classifies a fee as a fee, not a purchase', () {
      expect(
        parser.classify(
          _createMessage('CIB: A service fee of EGP 20.00 was charged for SMS alerts'),
        ),
        MessageClassification.fee,
      );
    });
  });
```

And append these constants at the bottom of the file, after the `_createMessage` helper:

```dart
/// The user's real credit-card charge, verbatim - including the double spaces
/// the bank sends and the trailing URL.
const _ccCharge =
    'Your credit card ending with#7956 was charged for EGP 1338.00 at '
    'Instashop on 20/08/26  at 20:40. Card available limit is EGP  77276.86. '
    'For more details, please visit https://cib.eg/mb';

const _accountDebit =
    'Your account ending with#1234 was debited with EGP 250.00 at TALABAT on '
    '19/08/26 at 13:02. Your available balance is EGP 4500.00';

const _cashWithdrawal =
    'A cash withdrawal of EGP 2000.00 was made from your account ending '
    'with#1234 on 18/08/26. Available balance is EGP 2500.00';

const _incomingTransfer =
    'An amount of EGP 5000.00 has been credited to your account ending '
    'with#1234 from AHMED ALI via InstaPay on 17/08/26. Available balance is '
    'EGP 7500.00';

const _outgoingTransfer =
    'An amount of EGP 1000.00 has been transferred from your account ending '
    'with#1234 to MOHAMED on 16/08/26. Available balance is EGP 2500.00';
```

**Step 2: Run the tests to verify they fail**

Run: `flutter test test/unit/application/cib_parser_test.dart --plain-name "current CIB message formats"`
Expected: the two purchase tests FAIL (`MessageClassification.unknown` instead of `purchase`); the fee test passes already.

**Step 3: Write the implementation**

In `cib_patterns.dart`, append to the `purchasePatterns` list, after the existing `card ... charged` entry:

```dart
    // "was charged for EGP 1338.00", "was debited with EGP 250.00" - CIB's
    // current wording. No older pattern reaches it: the account form has no
    // "card" for the card pattern to anchor on, and the card form writes
    // "ending with#7956", whose separator that pattern's digit run cannot
    // cross. Matching the verb with its auxiliary and preposition sidesteps
    // both - and requiring the auxiliary is what keeps "has not been charged"
    // in a decline notice from booking a purchase.
    RegExp(r'\b(?:was|is|has\s+been|have\s+been)\s+(?:charged|debited)\s+(?:for|with)\b', caseSensitive: false),
```

The auxiliary is load-bearing, not decoration. Without it, `Your transaction of EGP 500.00 at NOON was declined. Your card has not been charged for this amount.` parses as a real EGP 500 purchase, and `The amount of EGP 250.00 debited with your card at TALABAT has been reversed` books an inflow as an outflow. Both were measured. Do not narrow it further to `was` alone: that drops "has been charged for", a wording CIB plausibly sends.

In `cib_message_parser.dart`, inside `classify`, move the *purchase* check below the fee check so the block reads:

```dart
    // Check for financial transaction types.
    // Order matters twice over. Fee precedes purchase because a fee message is
    // also phrased as a charge, and would otherwise be booked as a purchase -
    // but it must not precede the withdrawal, salary and refund checks, because
    // feePatterns matches a bare "charges of" and a fee-worded refund would
    // then be booked as an outflow. The specific credit types must come before
    // the incoming-transfer patterns, which match a bare "credited" and would
    // otherwise swallow every salary and refund message.
    if (_isAtmWithdrawal(body)) return MessageClassification.atmWithdrawal;
    if (_isSalary(body)) return MessageClassification.salary;
    if (_isRefund(body)) return MessageClassification.refund;
    if (_isFee(body)) return MessageClassification.fee;
    if (_isPurchase(body)) return MessageClassification.purchase;
    if (_isIncomingTransfer(body)) return MessageClassification.incomingTransfer;
    if (_isOutgoingTransfer(body)) return MessageClassification.outgoingTransfer;
    if (_isBalanceInquiry(body)) return MessageClassification.balanceInquiry;
```

The only invariant needed is *fee before purchase*. Task 7 later swaps the two transfer checks; that is independent of this ordering.

**Also add three precedence guards** to the same test group — the first two pin what this reorder must not change, the third pins the auxiliary. For the decline case, measure what it actually classifies as and assert that value, commenting that the invariant is "not a purchase":

```dart
    test('still classifies a reversed fee as a refund, not a fee', () { ... });   // 'Reversal of the monthly service fee of EGP 20.00 has been credited to your account'
    test('still classifies a withdrawal quoting charges as a withdrawal', () { ... }); // 'Cash withdrawal of EGP 2000.00 from ATM. Charges of EGP 15.00 applied.'
    test('does not book a declined transaction as a purchase', () { ... });       // 'Your transaction of EGP 500.00 at NOON was declined. Your card has not been charged for this amount.'
```

**Step 4: Run the tests to verify they pass**

Run: `flutter test test/unit/application/cib_parser_test.dart`
Expected: PASS, including every pre-existing test.

**Step 5: Commit**

```bash
git add lib/application/services/parsing/cib/cib_patterns.dart lib/application/services/parsing/cib/cib_message_parser.dart test/unit/application/cib_parser_test.dart
git commit -m "Recognise the charge wording CIB actually sends as a purchase"
```

---

### Task 2: Take the amount from the transaction verb, not the first number

A CIB message names two or three amounts — the transaction, the remaining balance, the available credit limit. `_extractAmount` takes whichever `EGP` figure appears first, which is only accidentally the right one.

**Files:**
- Modify: `lib/application/services/parsing/cib/cib_patterns.dart` (new `transactionAmountPatterns`)
- Modify: `lib/application/services/parsing/cib/cib_message_parser.dart` (`_extractAmount`)
- Test: `test/unit/application/cib_parser_test.dart`

**Step 1: Write the failing tests**

Add inside `group('current CIB message formats', ...)`:

```dart
    test('takes the charged amount, not the available limit', () {
      // Limit-first ordering: a guard, so the amount is chosen by what the
      // sentence says happened rather than by which number comes first.
      final result = parser.parse(_createMessage(
        'Card available limit is EGP 77276.86. Your credit card ending '
        'with#7956 was charged for EGP 1338.00 at Instashop',
      ));

      expect(result, isA<ParseSuccess>());
      expect((result as ParseSuccess).transaction.amount.majorUnits,
          closeTo(1338.00, 0.01));
    });

    test('parses the amount of the real credit-card charge', () {
      final result = parser.parse(_createMessage(_ccCharge));

      expect(result, isA<ParseSuccess>());
      final tx = (result as ParseSuccess).transaction;
      expect(tx.type, TransactionType.purchase);
      expect(tx.amount.majorUnits, closeTo(1338.00, 0.01));
    });
```

**Step 2: Run the tests to verify the first fails**

Run: `flutter test test/unit/application/cib_parser_test.dart --plain-name "takes the charged amount"`
Expected: FAIL — the amount comes back as 77276.86.

**Step 3: Write the implementation**

In `cib_patterns.dart`, add above the existing `amountPatterns`:

```dart
  /// Amounts tied to a transaction verb, tried before [amountPatterns].
  ///
  /// A CIB message routinely names two or three amounts - what moved, what is
  /// left, and how much credit limit remains - and the generic patterns below
  /// take whichever comes first in the text. Anchoring on the verb picks the
  /// amount the sentence is actually about.
  static final transactionAmountPatterns = [
    // Token, figure, then the verb - "EGP 1338.00 has been charged", "An
    // instalment of EGP 1000.00 was debited". Tried first because a message
    // whose amount precedes its verb would otherwise fall through to the
    // forward pattern below, which then anchors on a *later* verb and reports
    // that sentence's figure. The verb must follow the figure immediately, bar
    // an auxiliary, or "balance is EGP 4500.00 after your account was debited"
    // would match the balance.
    RegExp(
      r'(?:EGP|LE|E£)\s*([0-9,]+\.?\d*)\s+(?:has\s+been|have\s+been|was|were)\s+'
      r'(?:charged|debited|credited|withdrawn|transferred|deposited|refunded|reversed|settled|deducted|paid)\b',
      caseSensitive: false,
    ),
    RegExp(
      r'(?:charged|debited|credited|withdraw(?:n|al)|transferred|deposited|refunded|reversed|settled|deducted|paid|purchase|payment)'
      r'\s*(?:of|for|with|by)?\s*(?:EGP|LE|E£)\s*([0-9,]+\.?\d*)',
      caseSensitive: false,
    ),
    // "you spent EGP 300.00 at CARREFOUR" - an event, and the only form of
    // "spent" that names a transaction. The bare verb is deliberately absent
    // from the forward pattern above, because CIB also writes "you have spent
    // EGP 20000.00 of your monthly limit", a running total against the limit;
    // read as an amount it overstated a EGP 1338 charge fifteenfold. Requiring
    // the trailing "at"/"on" keeps the event and rejects the total, and mirrors
    // how purchasePatterns already distinguishes them. Ordered after the
    // forward pattern so a forward-form charge in the same message wins.
    RegExp(
      r'spent\s*(?:of|for|with|by)?\s*(?:EGP|LE|E£)\s*([0-9,]+\.?\d*)\s+(?:at|on)\b',
      caseSensitive: false,
    ),
    // "An amount of EGP 5000.00 has been credited ...": the figure precedes the
    // verb here, so the verb-first pattern above cannot reach it.
    RegExp(
      r'amount\s+of\s+(?:EGP|LE|E£)\s*([0-9,]+\.?\d*)',
      caseSensitive: false,
    ),
  ];
```

**The reverse pattern's auxiliary list is past and perfect forms only, deliberately.** `is` and `are` admit *habitual* clauses where the past and perfect forms describe events, so a standing arrangement mentioned beside a real transaction was read as the transaction. Measured, all three wrong→right: `EGP 15.00 is charged monthly for SMS alerts. Your card was charged for EGP 1338.00 at Instashop` 15.00 → **1338.00**; the same shape with `are credited yearly` 50.00 → **1338.00**; and `EGP 1000.00 is debited monthly for your instalment plan` 1000.00 → **1338.00**.

**Every verb in the forward alternation needs a forward-form test.** The `settled` and `deducted` guards print the figure *before* the verb, so they exercise the reverse pattern; reverting the six added verbs from the forward list changes no test result unless a forward-form guard exists. Use `Available balance is EGP 5000.00. Your card ending 1234 was refunded EGP 500.00 by CARREFOUR` → 500.00, which returns 5000.00 without the forward `refunded`.

> **Corrected after review — second amendment.** A two-pattern version of this task shipped first and was measurably *worse than the code it replaced* on two wordings, because anchoring on a verb only works when the amount follows the verb. `An instalment of EGP 1000.00 was debited ... for your purchase of EGP 12000.00 at B.TECH` reported **12000**, and `EGP 1338.00 has been charged ... You have spent EGP 20000.00 of your monthly limit` reported **20000** — 12x and 15x overstatements, both reaching `ParseSuccess` as purchases, both correct before Task 2 touched them. Three changes fixed it, all measured against 19 attested wordings with zero of them changing: the reverse-order pattern above; dropping `spent` from the forward verb list (in CIB credit-card wording it names a cumulative total against a limit, not a transaction — a genuine spend event is instead matched by the dedicated `spent … at|on` pattern above, added in a third pass; the claim made here first, that the generic fallback would cover it, was **wrong**: `You have spent EGP 300.00 at CARREFOUR` never reaches the extractor at all, because nothing in `purchasePatterns` classifies it — see Task 8); and adding `deposited|refunded|reversed|settled|deducted|paid`, which the *classifier* already recognises while the amount extractor could not read them. That last one mattered most: a EGP 500 refund printed after a balance was booked as a EGP 5000 inflow, both before this plan and after its first attempt.

The `amount of` pattern's currency token is **mandatory** for the same reason as the forward pattern's. With it optional, `An amount of 500 reward points has been credited to your loyalty account` invents a EGP 500 inflow from nothing — a violation of this file's own stated invariant that inventing a charge is worse than missing one.

**Build the ordered list once**, as `CibPatterns.orderedAmountPatterns` (reverse, forward, `amount of`, then the generics), and have `_extractAmount` iterate that rather than spreading two lists together on every call. It puts the ordering decision beside the patterns it orders instead of in the parser.

**The currency token is mandatory in the verb-anchored patterns, and that is load-bearing.** With it optional, the `\s*` separator lets *any* bare digit run adjacent to the verb win. Measured: `card was charged 20/08/26 with EGP 1338.00` yields **20.00** (the day), `Purchase 884321 of EGP 625.40` yields **884321.00** (the reference number), `Cash withdrawal 4471 of EGP 2000.00 from ATM MAADI` yields **4471.00** (the ATM id), and `You have spent 80% of your monthly limit. A purchase of EGP 300.00 was made` yields **80.00**. Requiring `EGP|LE|E£` fixes all four and changes nothing on any of the 17 attested wordings — the five plan samples, the six legacy test messages, the three `amount parsing` messages, and the fee/withdrawal/reversed-fee guards were all verified byte-identical before and after. The accepted consequence: a verb-adjacent figure printed with no currency token no longer matches this pattern and falls through to the generic ones. Every attested CIB message prints `EGP`, and without a currency token the parser could not know the currency anyway.

**Both patterns need a test that fails without them.** The verb pattern needs one where a bare digit run sits next to the verb (`CIB: Purchase 884321 of EGP 625.40 at CARREFOUR` → 625.40). The `amount of` pattern is redundant on every attested sample, because the amount happens to come first; it earns its place only on balance-first ordering, so pin it with `Available balance is EGP 7500.00. An amount of EGP 5000.00 has been credited to your account ending with#1234 from AHMED ALI via InstaPay` → 5000.00, which returns 7500.00 without it. An untested pattern should be deleted, not kept.

Note also that the second of the two tests above (`parses the amount of the real credit-card charge`) is a **characterization test, already green before the change** — `_ccCharge` prints the charge before the limit, so the old code got the right answer by accident. Only the limit-first test fails first. Keep both, but do not mistake the pair for proof that either ordering is covered.

In `cib_message_parser.dart`, replace the loop head of `_extractAmount`:

```dart
  Money? _extractAmount(String body) {
    // Verb-anchored patterns first, generic ones as a fallback: see
    // CibPatterns.transactionAmountPatterns.
    for (final pattern in [
      ...CibPatterns.transactionAmountPatterns,
      ...CibPatterns.amountPatterns,
    ]) {
```

(The body of the loop is unchanged.)

**Step 4: Run the tests to verify they pass**

Run: `flutter test test/unit/application/cib_parser_test.dart`
Expected: PASS.

**Step 5: Commit**

```bash
git add lib/application/services/parsing/cib/cib_patterns.dart lib/application/services/parsing/cib/cib_message_parser.dart test/unit/application/cib_parser_test.dart
git commit -m "Read the amount a CIB message is about, not its first figure"
```

---

### Task 3: Read the card suffix out of "ending with#7956"

`cardSuffixPattern` assumes the digits follow the noun directly or after `x`/`*`. CIB writes `ending with#7956`, so every current message loses its card suffix — which is also what `_resolveAccount` matches on to pick the right account.

The same separator defeats a second pattern, found during Task 1's review: the `card ... charged` entry in `purchasePatterns` has its own `ending\s*\**\s*\d{2,4}` run, so `...ending with#7956 was charged EGP 1338.00 at Instashop` — the same separator with no preposition — still classifies as `unknown` even after Task 1. Fix both here, since both are the same misreading of the same separator.

**Files:**
- Modify: `lib/application/services/parsing/cib/cib_patterns.dart` (`cardSuffixPattern`, and the `card ... charged` entry in `purchasePatterns`)
- Test: `test/unit/application/cib_parser_test.dart`

**Step 1: Write the failing tests**

Add inside `group('current CIB message formats', ...)`:

```dart
    test('reads the card suffix from "ending with#7956"', () {
      final result = parser.parse(_createMessage(_ccCharge));

      expect(result, isA<ParseSuccess>());
      expect((result as ParseSuccess).transaction.cardSuffix, '7956');
    });

    test('reads the account suffix from "account ending with#1234"', () {
      final result = parser.parse(_createMessage(_accountDebit));

      expect(result, isA<ParseSuccess>());
      expect((result as ParseSuccess).transaction.cardSuffix, '1234');
    });
```

**Step 2: Run the tests to verify they fail**

Run: `flutter test test/unit/application/cib_parser_test.dart --plain-name "suffix"`
Expected: FAIL — `cardSuffix` is `null`.

**Step 3: Write the implementation**

Add a test alongside the two above for the preposition-less variant, then fix both patterns:

```dart
    test('classifies a charge with no preposition through the same separator', () {
      expect(
        parser.classify(_createMessage(
          'Your credit card ending with#7956 was charged EGP 1338.00 at Instashop',
        )),
        MessageClassification.purchase,
      );
    });
```

In `cib_patterns.dart`, rebuild the card clause of the `card ... charged` entry in `purchasePatterns` so it mirrors `cardSuffixPattern` exactly — noun optional, separator matched as a run, digits optional:

```dart
      r'card\s*(?:ending|number|no\.?)?\s*(?:with|in)?\s*[#*x\s]*(?:\d{2,4}\s+)?'
      r'(?:was\s+|is\s+|has\s+been\s+)?(?:used|charged|debited)',
```

Mirroring it fully rather than only widening the separator also closes a second pre-existing gap in the same family: `your card xxxx1234 was debited` matches neither the old pattern nor a merely separator-widened one, because both require the literal word "ending" — while `cardSuffixPattern` has always read that form. Verified against 16 wordings with zero wrong, including eight that must *not* match: a balance-only notice, `Card available limit is EGP 77276.86`, a fee charged *to* a card, an OTP, promotional copy, an incoming transfer, a salary credit, and an ATM withdrawal.

Then replace `cardSuffixPattern`:

```dart
  /// The last four digits of the card or account a message is about.
  ///
  /// CIB writes this as "card ending with#7956", "account ending with#1234",
  /// "card ending 1234" and "card xxxx1234". The separator is therefore matched
  /// as a run of #, *, x and spaces rather than assumed to be any one of them;
  /// "account" is accepted alongside "card" because debit notifications name
  /// the account, and this suffix is what picks the account an import lands in.
  static final cardSuffixPattern = RegExp(
    r'(?:card|account)\s*(?:ending|number|no\.?)?\s*(?:with|in)?\s*[#*x\s]*(\d{4})',
    caseSensitive: false,
  );
```

**Step 4: Run the tests to verify they pass**

Run: `flutter test test/unit/application/cib_parser_test.dart`
Expected: PASS, including the pre-existing `cardSuffix` expectations for `card ending 1234` and `card ending 5678`.

**Step 5: Commit**

```bash
git add lib/application/services/parsing/cib/cib_patterns.dart test/unit/application/cib_parser_test.dart
git commit -m "Match the card suffix through CIB's ending-with-hash separator"
```

---

### Task 4: Read "balance is EGP X", and keep a credit limit out of the balance

`balancePattern` requires the number to follow the word directly (`Balance: EGP 5,000`), so "Available balance is EGP 4500.00" yields nothing. Separately, "Card available limit is EGP 77276.86" must never be stored as `balanceAfter`: it is credit headroom, not money held.

**Files:**
- Modify: `lib/application/services/parsing/cib/cib_patterns.dart` (`balancePattern`, new `availableLimitPattern`)
- Modify: `lib/application/services/parsing/cib/cib_message_parser.dart` (`_parsePurchase`, new `_extractAvailableLimit`)
- Test: `test/unit/application/cib_parser_test.dart`

**Step 1: Write the failing tests**

Add inside `group('current CIB message formats', ...)`:

```dart
    test('reads a balance written as "balance is EGP X"', () {
      final result = parser.parse(_createMessage(_accountDebit));

      expect(result, isA<ParseSuccess>());
      expect((result as ParseSuccess).transaction.balanceAfter?.majorUnits,
          closeTo(4500.00, 0.01));
    });

    test('records a credit limit as metadata, never as the balance', () {
      final result = parser.parse(_createMessage(_ccCharge));

      expect(result, isA<ParseSuccess>());
      final tx = (result as ParseSuccess).transaction;
      // The message states no balance at all - only how much limit is left.
      expect(tx.balanceAfter, isNull);
      expect(tx.metadata['available_limit'], '7727686');
    });
```

**Step 2: Run the tests to verify they fail**

Run: `flutter test test/unit/application/cib_parser_test.dart --plain-name "balance"`
Expected: FAIL — the balance is `null`, and `available_limit` is absent.

**Step 3: Write the implementation**

In `cib_patterns.dart`, replace `balancePattern` and add the limit pattern beside it:

```dart
  /// The balance the message reports after the transaction.
  ///
  /// The connector between the word and the figure is optional and varies:
  /// "Balance: EGP 8,000.00", "Avl Bal: EGP 18,450.00" and "Available balance
  /// is EGP 4500.00" all appear, and the last of those matched nothing while
  /// the connector was assumed to be punctuation.
  static final balancePattern = RegExp(
    r'(?:available\s+balance|avl\s*bal(?:ance)?|balance|bal)'
    r'\s*(?:is|of|:)?\s*(?:EGP|LE|E£)?\s*([0-9,]+\.?\d*)',
    caseSensitive: false,
  );

  /// The credit limit still available on a card.
  ///
  /// Kept apart from [balancePattern] on purpose: "Card available limit is EGP
  /// 77276.86" is not money the user holds, and storing it as the balance after
  /// the transaction would overstate every credit-card account by its whole
  /// limit.
  static final availableLimitPattern = RegExp(
    r'available\s+limit\s*(?:is|of|:)?\s*(?:EGP|LE|E£)?\s*([0-9,]+\.?\d*)',
    caseSensitive: false,
  );
```

In `cib_message_parser.dart`, add an extractor next to `_extractBalance`:

```dart
  /// The remaining credit limit, when the message states one.
  ///
  /// Returned separately from the balance so a caller can record it without it
  /// ever being mistaken for the account's money; see
  /// [CibPatterns.availableLimitPattern].
  Money? _extractAvailableLimit(String body) {
    final match = CibPatterns.availableLimitPattern.firstMatch(body);
    if (match != null && match.groupCount >= 1) {
      final amount = _parseAmountString(match.group(1) ?? '');
      if (amount != null) {
        return Money.fromMajor(amount, Currency.egp);
      }
    }
    return null;
  }
```

And in `_parsePurchase`, capture it and pass it through as metadata:

```dart
    final merchant = _extractMerchant(body);
    final cardSuffix = _extractCardSuffix(body);
    final balance = _extractBalance(body);
    final availableLimit = _extractAvailableLimit(body);

    return ParsedTransaction(
      type: TransactionType.purchase,
      amount: amount,
      merchantRaw: merchant,
      transactionDate: message.receivedAt,
      cardSuffix: cardSuffix,
      balanceAfter: balance,
      confidence: _calculateConfidence(amount, merchant, cardSuffix),
      source: message.source,
      sourceHash: _generateHash(message, amount),
      bankId: bankId,
      metadata: {
        if (availableLimit != null)
          'available_limit': availableLimit.minorUnits.toString(),
      },
    );
```

**Step 4: Run the tests to verify they pass**

Run: `flutter test test/unit/application/cib_parser_test.dart`
Expected: PASS, including the pre-existing `Avl Bal: EGP 18,450.00` and `Balance: EGP 8,000.00` expectations.

**Step 5: Commit**

```bash
git add lib/application/services/parsing/cib/cib_patterns.dart lib/application/services/parsing/cib/cib_message_parser.dart test/unit/application/cib_parser_test.dart
git commit -m "Read CIB's spelled-out balance, and keep a credit limit out of it"
```

---

### Task 5: Stop naming imports after the user's own account

The merchant and party patterns stop at the first `on`/`.`/end of line, so on a message with no counterparty they capture the clause describing the user's own side — "your card", "your account ending 5678" — and that string was stored as the merchant.

**Files:**
- Modify: `lib/application/services/parsing/cib/cib_patterns.dart` (`merchantPatterns`, `senderPatterns`, `recipientPatterns`)
- Modify: `lib/application/services/parsing/cib/cib_message_parser.dart` (`_extractMerchant`, `_extractTransferParty`, new `_cleanPartyName`)
- Test: `test/unit/application/cib_parser_test.dart`

**Step 1: Write the failing tests**

Add inside `group('current CIB message formats', ...)`:

```dart
    test('names a card charge after the merchant', () {
      final result = parser.parse(_createMessage(_ccCharge));

      expect(result, isA<ParseSuccess>());
      expect((result as ParseSuccess).transaction.merchantRaw, 'Instashop');
    });

    test('names an incoming transfer after the sender, without the channel', () {
      final result = parser.parse(_createMessage(_incomingTransfer));

      expect(result, isA<ParseSuccess>());
      expect((result as ParseSuccess).transaction.merchantRaw, 'AHMED ALI');
    });

    test('never names a transaction after the account it touched', () {
      final result = parser.parse(_createMessage(
        'CIB: Refund of EGP 500.00 has been credited to your card',
      ));

      expect(result, isA<ParseSuccess>());
      // "your card" is the user's own side of the sentence, not a payer.
      expect((result as ParseSuccess).transaction.merchantRaw, 'Refund');
    });
```

**Step 2: Run the tests to verify they fail**

Run: `flutter test test/unit/application/cib_parser_test.dart --plain-name "names"`
Expected: FAIL — the transfer comes back as `"AHMED ALI via InstaPay"` and the refund as `"your card"`.

**Step 3: Write the implementation**

In `cib_patterns.dart`, replace the three name patterns. `via` becomes a terminator (a channel is not a person), and the leading keyword gets a word boundary so it cannot match inside another word:

```dart
  // Merchant patterns
  static final merchantPatterns = [
    // At MERCHANT NAME
    RegExp(
      r"\b(?:at|from|to)\s+([A-Za-z0-9\s\-&'\.]+?)"
      r"(?:\s+on\b|\s+dated\b|\s+ref\b|\s+via\b|\.|\s*$)",
      caseSensitive: false,
    ),
    // MERCHANT NAME purchase
    RegExp(r"([A-Za-z0-9\s\-\&\'\.]+?)\s+(?:purchase|payment|transaction)", caseSensitive: false),
  ];
```

```dart
  // Sender/recipient patterns
  //
  // "via" terminates a name: "from AHMED ALI via InstaPay" names a person and
  // the rail the money travelled on, and only the person belongs in the
  // transaction's name.
  static final senderPatterns = [
    RegExp(r'\bfrom\s+([A-Za-z0-9\s\-\.]+?)(?:\s+via\b|\s+to\b|\s+on\b|\.|\s*$)', caseSensitive: false),
  ];

  static final recipientPatterns = [
    RegExp(r'\bto\s+([A-Za-z0-9\s\-\.]+?)(?:\s+via\b|\s+on\b|\s+ref\b|\.|\s*$)', caseSensitive: false),
  ];
```

In `cib_message_parser.dart`, add the filter and route both extractors through it:

```dart
  /// Words that mean a captured name is really the user's own account.
  static const _selfReferentialWords = [
    'account',
    'card',
    'balance',
    'limit',
    'wallet',
  ];

  /// Tidies a captured counterparty name, or rejects it as not being one.
  ///
  /// The name patterns end at the first "on"/"via"/full stop, so on a message
  /// that names no counterparty they capture the clause describing the user's
  /// own side instead - "your card", "your account ending 5678". Those strings
  /// were then stored as the merchant, which is how imports came to be listed
  /// under the name of the account they were paid from.
  ///
  /// Returning null rather than the raw capture lets the caller fall through to
  /// its next pattern, and finally to an honest label for the transaction kind.
  String? _cleanPartyName(String? raw) {
    if (raw == null) return null;

    var value = raw.trim().replaceAll(RegExp(r'\s+'), ' ');
    value = value.replaceFirst(
      RegExp(r'^(?:your|my|our|the|a)\s+', caseSensitive: false),
      '',
    );
    if (value.length < 2) return null;

    final lower = value.toLowerCase();
    if (_selfReferentialWords.any(lower.contains)) return null;

    return value;
  }

  String? _extractMerchant(String body) {
    for (final pattern in CibPatterns.merchantPatterns) {
      final match = pattern.firstMatch(body);
      if (match != null && match.groupCount >= 1) {
        final cleaned = _cleanPartyName(match.group(1));
        if (cleaned != null) return cleaned;
      }
    }
    return null;
  }
```

```dart
  String? _extractTransferParty(String body, {required bool incoming}) {
    final patterns = incoming
        ? CibPatterns.senderPatterns
        : CibPatterns.recipientPatterns;

    for (final pattern in patterns) {
      final match = pattern.firstMatch(body);
      if (match != null && match.groupCount >= 1) {
        final cleaned = _cleanPartyName(match.group(1));
        if (cleaned != null) return cleaned;
      }
    }
    return null;
  }
```

**Step 4: Run the tests to verify they pass**

Run: `flutter test test/unit/application/cib_parser_test.dart`
Expected: PASS. The pre-existing test asserting `merchantRaw` is merely `isNotNull` for `at CARREFOUR MAADI` still holds — "CARREFOUR MAADI" survives the filter.

**Step 5: Commit**

```bash
git add lib/application/services/parsing/cib/cib_patterns.dart lib/application/services/parsing/cib/cib_message_parser.dart test/unit/application/cib_parser_test.dart
git commit -m "Name an import after its counterparty, never the user's own account"
```

---

### Task 6: Date the transaction from the message body

Every parse method uses `message.receivedAt`. For a pasted or shared message that is `DateTime.now()`, so a week-old charge lands on today and sorts to the top of the list — even though the body says "on 20/08/26 at 20:40".

**Files:**
- Modify: `lib/application/services/parsing/cib/cib_patterns.dart` (new `transactionDatePattern`)
- Modify: `lib/application/services/parsing/cib/cib_message_parser.dart` (all seven parse methods, new `_extractTransactionDate`)
- Test: `test/unit/application/cib_parser_test.dart`

**Step 1: Write the failing tests**

Add inside `group('current CIB message formats', ...)`:

```dart
    test('dates the transaction from the message body', () {
      final result = parser.parse(_createMessage(_ccCharge));

      expect(result, isA<ParseSuccess>());
      expect((result as ParseSuccess).transaction.transactionDate,
          DateTime(2026, 8, 20, 20, 40));
    });

    test('dates a transaction with no stated time at midnight', () {
      final result = parser.parse(_createMessage(_cashWithdrawal));

      expect(result, isA<ParseSuccess>());
      expect((result as ParseSuccess).transaction.transactionDate,
          DateTime(2026, 8, 18));
    });

    test('falls back to the message timestamp when the body states no date', () {
      final result = parser.parse(_createMessage(
        'CIB: Your card ending 1234 was charged for EGP 100.00 at SHOP',
      ));

      expect(result, isA<ParseSuccess>());
      // _createMessage stamps every sample with this receivedAt.
      expect((result as ParseSuccess).transaction.transactionDate,
          DateTime(2026, 8, 18, 12, 0, 0));
    });
```

**Step 2: Run the tests to verify they fail**

Run: `flutter test test/unit/application/cib_parser_test.dart --plain-name "dates"`
Expected: the first two FAIL (both return the `receivedAt` of 2026-08-18 12:00); the fallback test passes already.

**Step 3: Write the implementation**

In `cib_patterns.dart`, add:

```dart
  /// The date - and, when present, the time - the bank says the transaction
  /// happened, e.g. "on 20/08/26  at 20:40". Day first, as CIB Egypt writes it.
  static final transactionDatePattern = RegExp(
    r'\bon\s+(\d{1,2})[/-](\d{1,2})[/-](\d{2,4})(?:\s+at\s+(\d{1,2}):(\d{2}))?',
    caseSensitive: false,
  );
```

In `cib_message_parser.dart`, add next to the other extractors:

```dart
  /// When the transaction happened, according to the message itself.
  ///
  /// [fallback] is the message's own timestamp, which is right for an SMS read
  /// out of the inbox but is merely "now" for text the user pasted or shared -
  /// so a body that states its own date is preferred over it.
  ///
  /// A reading is rejected, rather than trusted, when it lands more than two
  /// days after the message carrying it: a bank cannot report a transaction
  /// before it happens, so such a date is a misparse - most likely a
  /// month-first date read day-first - and the message timestamp is the safer
  /// answer. Rollover is rejected for the same reason: DateTime(2026, 2, 31)
  /// would silently become the 3rd of March.
  DateTime _extractTransactionDate(String body, DateTime fallback) {
    final match = CibPatterns.transactionDatePattern.firstMatch(body);
    if (match == null) return fallback;

    final day = int.tryParse(match.group(1) ?? '');
    final month = int.tryParse(match.group(2) ?? '');
    var year = int.tryParse(match.group(3) ?? '');
    if (day == null || month == null || year == null) return fallback;
    if (year < 100) year += 2000;

    final hour = int.tryParse(match.group(4) ?? '') ?? 0;
    final minute = int.tryParse(match.group(5) ?? '') ?? 0;
    if (hour > 23 || minute > 59) return fallback;

    final parsed = DateTime(year, month, day, hour, minute);
    if (parsed.month != month || parsed.day != day) return fallback;
    if (parsed.isAfter(fallback.add(const Duration(days: 2)))) return fallback;

    return parsed;
  }
```

Then point every parse method at it. All seven have `final body = message.body;` already in scope, so a mechanical replacement is safe — the assertion is what makes it safe:

```bash
python - <<'PY'
from pathlib import Path
p = Path('lib/application/services/parsing/cib/cib_message_parser.dart')
s = p.read_text(encoding='utf-8')
old = 'transactionDate: message.receivedAt,'
new = 'transactionDate: _extractTransactionDate(body, message.receivedAt),'
assert s.count(old) == 7, s.count(old)
p.write_text(s.replace(old, new), encoding='utf-8')
PY
```

**Step 4: Run the tests to verify they pass**

Run: `flutter test test/unit/application/cib_parser_test.dart test/integration/message_parsing_test.dart`
Expected: PASS.

**Step 5: Commit**

```bash
git add lib/application/services/parsing/cib/cib_patterns.dart lib/application/services/parsing/cib/cib_message_parser.dart test/unit/application/cib_parser_test.dart
git commit -m "Date an imported transaction from the message, not from the import"
```

---

### Task 7: Classify "transferred from your account ... to X" as outgoing

CIB puts the account clause between the verb and the recipient, so the `(?:sent|transferred)\s+to` patterns never match and an outgoing transfer is misread — today it lands in the `balanceInquiry` catch-all and is discarded.

**Files:**
- Modify: `lib/application/services/parsing/cib/cib_patterns.dart` (`outgoingTransferPatterns`)
- Modify: `lib/application/services/parsing/cib/cib_message_parser.dart` (`classify` order)
- Test: `test/unit/application/cib_parser_test.dart`

**Step 1: Write the failing tests**

Add inside `group('current CIB message formats', ...)`:

```dart
    test('classifies a transfer out of the account as outgoing', () {
      expect(
        parser.classify(_createMessage(_outgoingTransfer)),
        MessageClassification.outgoingTransfer,
      );
    });

    test('parses an outgoing transfer as a transfer to the recipient', () {
      final result = parser.parse(_createMessage(_outgoingTransfer));

      expect(result, isA<ParseSuccess>());
      final tx = (result as ParseSuccess).transaction;
      expect(tx.type, TransactionType.transfer);
      expect(tx.amount.majorUnits, closeTo(1000.00, 0.01));
      expect(tx.merchantRaw, 'MOHAMED');
    });

    test('still classifies money arriving as an incoming transfer', () {
      expect(
        parser.classify(_createMessage(_incomingTransfer)),
        MessageClassification.incomingTransfer,
      );
    });
```

**Step 2: Run the tests to verify they fail**

Run: `flutter test test/unit/application/cib_parser_test.dart --plain-name "transfer"`
Expected: the two outgoing tests FAIL (`balanceInquiry`, and a `ParseSkipped`).

**Step 3: Write the implementation**

In `cib_patterns.dart`, append to `outgoingTransferPatterns`:

```dart
    // "An amount of EGP 1000.00 has been transferred from your account ending
    // with#1234 to MOHAMED": the money leaves *from* the user's account, and
    // the account clause sits between the verb and the recipient, so the pair
    // cannot be matched as two adjacent words.
    RegExp(r'transferred\s+from\s+your\s+account[\s\S]*?\bto\b', caseSensitive: false),
```

In `cib_message_parser.dart`, swap the two transfer checks in `classify` so outgoing is tested first, and say why:

```dart
    // Outgoing before incoming: the incoming patterns match a bare "credited",
    // and a message that mentions both directions is describing money leaving.
    if (_isOutgoingTransfer(body)) return MessageClassification.outgoingTransfer;
    if (_isIncomingTransfer(body)) return MessageClassification.incomingTransfer;
```

> **Corrected after implementation.** Two things about this swap turned out to be wrong, both measured by the implementer.
>
> **It is not load-bearing.** The real outgoing message matches *no* incoming pattern — `transfer\s+(?:received|from)` needs "transfer from" adjacent, and "transferred from" does not satisfy it — so the new pattern alone fixes the user's complaint. The swap's only measured effect is on synthetic messages naming both directions, where neither reading is right anyway (it books the *first* amount in the body as an outflow).
>
> **And it caused a regression.** With the swap and without a guard, CIB's marketing tail flipped a real credit into a debit: `…credited to your account ending with#1234 from AHMED ALI via InstaPay on 17/08/26. You may now transfer to your beneficiaries via the CIB app` went from `incomingTransfer` (income 5,000) to `outgoingTransfer` (transfer 5,000) — a EGP 5,000 credit booked as a EGP 5,000 debit, the exact bug class this plan exists to close. The cause was the *pre-existing* loose `transfer\s+(?:to|sent)` entry matching instructional copy, which the incoming check had been shielding. Pinned by no test, because every existing test used the participle `transferred to`.
>
> **The guard is the load-bearing part**, and it must stay whether or not the swap does: anchor that entry to its clause, `(?:^|[.!?:;\n]\s*)transfer\s+(?:to|sent)`. Mid-sentence, a bare "transfer to" is a verb governed by something else — an instruction; clause-initial, the noun is the event. Anchoring on clause structure rather than blacklisting modals also holds for wordings the pattern list has never seen ("may securely transfer to", "learn how to transfer to").

**Step 4: Run the tests to verify they pass**

Run: `flutter test test/unit/application/cib_parser_test.dart test/integration/message_parsing_test.dart`
Expected: PASS.

**Step 5: Commit**

```bash
git add lib/application/services/parsing/cib/cib_patterns.dart lib/application/services/parsing/cib/cib_message_parser.dart test/unit/application/cib_parser_test.dart
git commit -m "Recognise a transfer out of the account as outgoing, not a balance"
```

---

### Task 8: Stop the balance check swallowing unrecognised messages

`_isBalanceInquiry` returns true for any message that says "balance" without the words "debit" or "credit". That made it a catch-all: anything the parser failed to recognise but which quoted a balance — as CIB messages nearly all do — was filed as a non-financial balance notification and dropped without trace.

**Files:**
- Modify: `lib/application/services/parsing/cib/cib_patterns.dart` (new `transactionVerbPattern`)
- Modify: `lib/application/services/parsing/cib/cib_message_parser.dart` (`_isBalanceInquiry`)
- Test: `test/unit/application/cib_parser_test.dart`

**Step 1: Write the failing tests**

Add inside `group('current CIB message formats', ...)`:

```dart
    test('treats a bare balance notification as a balance inquiry', () {
      expect(
        parser.classify(_createMessage(
          'CIB: Your available balance is EGP 4500.00 as of 20/08/26',
        )),
        MessageClassification.balanceInquiry,
      );
    });

    test('leaves an unrecognised money message unknown, not a balance', () {
      // A wording no pattern covers. It must surface as unrecognised rather
      // than be quietly filed as a balance notification and dropped.
      expect(
        parser.classify(_createMessage(
          'CIB: EGP 300.00 was settled against your account. Balance: EGP 200.00',
        )),
        MessageClassification.unknown,
      );
    });
```

**Step 2: Run the tests to verify they fail**

Run: `flutter test test/unit/application/cib_parser_test.dart --plain-name "balance"`
Expected: the second FAILS — it currently returns `balanceInquiry`.

**Step 3: Write the implementation**

In `cib_patterns.dart`, add:

```dart
  /// Any verb that means money actually moved.
  ///
  /// Used to keep the balance-inquiry check from acting as a catch-all: a
  /// message reporting a movement is never a balance notification, however
  /// prominently it quotes the balance afterwards.
  static final transactionVerbPattern = RegExp(
    r'\b(?:charged|debited|credited|withdrawn|withdrawal|transferred|transfer|'
    r'purchase|deposited|spent|settled|paid)\b',
    caseSensitive: false,
  );
```

**Also close a classification gap this task exposes.** `You have spent EGP 300.00 at CARREFOUR` is matched by **nothing** in `purchasePatterns` — measured — so it classifies as `unknown` and is never imported. The existing `spent\s+(?:at|on)` entry requires the two words to be adjacent, which no real wording satisfies, because the amount always sits between them. Today the message is *masked*: with a balance in the body it is swallowed as a `balanceInquiry`, and hardening the catch-all merely moves it from silently-skipped to differently-skipped. Task 2 already added an amount pattern for exactly this wording, so the extractor is ready and only the classifier is missing. Add to `purchasePatterns`:

```dart
    // "you spent EGP 300.00 at CARREFOUR". The older `spent\s+(?:at|on)` entry
    // assumes the two words are adjacent, but the amount always sits between
    // them, so it never fired on a real message. Naming the amount between the
    // verb and the place is also what separates a spend *event* from the
    // running total CIB reports against a credit limit ("you have spent EGP
    // 20000.00 of your monthly limit"), which must not become a transaction -
    // the same distinction transactionAmountPatterns draws for the amount.
    RegExp(
      r'spent\s+(?:EGP|LE|E£)\s*[0-9,]+\.?\d*\s+(?:at|on)\b',
      caseSensitive: false,
    ),
```

Verified: it matches the spend event and does **not** match the running total.

In `cib_message_parser.dart`, replace `_isBalanceInquiry`:

```dart
  /// A message that only reports a balance.
  ///
  /// Phrased as "names a balance and no movement" rather than the earlier
  /// "contains 'balance' but not 'debit'/'credit'". That test made this the
  /// last-resort bucket for anything the parser could not recognise - and
  /// because a balance inquiry is non-financial, those messages were skipped
  /// silently instead of surfacing as an unrecognised format.
  bool _isBalanceInquiry(String body) {
    if (!body.contains('balance')) return false;
    return !CibPatterns.transactionVerbPattern.hasMatch(body);
  }
```

**Step 4: Run the tests to verify they pass**

Run: `flutter test test/unit/application/cib_parser_test.dart`
Expected: PASS.

**Step 5: Commit**

```bash
git add lib/application/services/parsing/cib/cib_patterns.dart lib/application/services/parsing/cib/cib_message_parser.dart test/unit/application/cib_parser_test.dart
git commit -m "Stop the balance check silently swallowing unrecognised messages"
```

---

### Task 9: Show money leaving the account as negative

`Transaction.signedAmount` returns an unsigned amount for `TransactionDirection.transfer`, so an ATM withdrawal and an outgoing transfer both render as `+2,000.00` beside a green income row. Both are stored as a single row against the source account — the destination is at most referenced by `transferToAccountId`, with no counterpart row — so on that account the money is gone.

**Files:**
- Modify: `lib/domain/entities/transaction.dart:227-238`
- Modify: `lib/domain/value_objects/money.dart` (`formatCompact`)
- Test: `test/widget/presentation/widgets/transaction_tile_test.dart`, `test/unit/domain/money_test.dart`

**Also fix `Money.formatCompact`, which drops the sign.** Measured: `Money.egp(-200000).formatCompact()` returns `E£ 2,000` — the minus is gone — while `Money.egp(-200050).formatCompact()` returns `E£ -2,000.50` correctly, because the non-whole path delegates to `format()` and only the whole-number path calls `major.abs()`. It has no callers in `lib/` today, so nothing is currently mis-displayed; it is included here because it is a loaded gun aimed at precisely this task's subject. The first compact list or insights tile to use it would render every outflow as positive, reintroducing the reported bug in a new place, and the inconsistency between whole and fractional amounts would make it read as a rendering glitch rather than a formatting bug.

```dart
  String formatCompact({bool showSymbol = true}) {
    final isWhole = minorUnits % currency.minorUnitDivisor == 0;
    if (isWhole) {
      final major = minorUnits ~/ currency.minorUnitDivisor;
      final symbol = showSymbol ? '${currency.symbol} ' : '';
      // The sign is carried explicitly because the digits are formatted from
      // the absolute value: without it a whole negative amount printed as a
      // positive one, while a fractional negative kept its minus via format()
      // below - an inconsistency that reads as a rendering glitch.
      final sign = minorUnits < 0 ? '-' : '';
      return '$symbol$sign${_formatWithThousands(major.abs(), ',')}';
    }
    return format(showSymbol: showSymbol);
  }
```

Pin it with a test in `test/unit/domain/money_test.dart` beside the two existing `formatCompact` tests: a whole negative amount formats as `E£ -1,000`, and a fractional negative keeps `E£ -1,000.50`.

**Step 1: Write the failing test**

Read the existing tests in `test/widget/presentation/widgets/transaction_tile_test.dart` first and match how they pump a tile; reuse that surrounding pattern rather than the scaffold below if it differs. Add inside its existing top-level `group`:

```dart
    testWidgets('shows an ATM withdrawal as money leaving', (tester) async {
      final transaction = TestData.atmWithdrawal(amount: 200000);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: TransactionTile(transaction: transaction),
          ),
        ),
      );

      expect(transaction.signedAmount.isNegative, isTrue);
      expect(find.textContaining('-'), findsWidgets);
    });
```

**Step 2: Run the test to verify it fails**

Run: `flutter test test/widget/presentation/widgets/transaction_tile_test.dart --plain-name "money leaving"`
Expected: FAIL — `signedAmount.isNegative` is false.

**Step 3: Write the implementation**

In `lib/domain/entities/transaction.dart`, replace the `signedAmount` switch:

```dart
  /// Signed amount: negative for money leaving this account, positive for money
  /// arriving.
  Money get signedAmount {
    switch (transactionType.direction) {
      case TransactionDirection.outflow:
        return -amount;
      case TransactionDirection.inflow:
        return amount;
      case TransactionDirection.transfer:
        // A withdrawal or an outgoing transfer is stored as one row against the
        // account it left; any destination is only referenced by
        // transferToAccountId, and no counterpart row exists. Rendering it
        // unsigned made every withdrawal read as income in the list.
        return -amount;
      case TransactionDirection.neutral:
        return amount;
    }
  }
```

**Step 4: Run the tests to verify they pass**

Run: `flutter test test/widget/presentation/widgets/transaction_tile_test.dart test/unit/domain`
Expected: PASS.

**Step 5: Commit**

```bash
git add lib/domain/entities/transaction.dart test/widget/presentation/widgets/transaction_tile_test.dart
git commit -m "Show a withdrawal or outgoing transfer as money leaving the account"
```

---

### Task 10: Regression table over the real message set

One test that pins the whole set, so the next wording change shows up as a named failure rather than as a silently skipped message.

**Files:**
- Test: `test/unit/application/cib_parser_test.dart`

**Step 1: Write the test**

Add inside `group('current CIB message formats', ...)`:

```dart
    test('classifies every current CIB wording, skipping none', () {
      final expected = <String, TransactionType>{
        _ccCharge: TransactionType.purchase,
        _accountDebit: TransactionType.purchase,
        _cashWithdrawal: TransactionType.atmWithdrawal,
        _incomingTransfer: TransactionType.income,
        _outgoingTransfer: TransactionType.transfer,
      };

      expected.forEach((body, type) {
        final result = parser.parse(_createMessage(body));
        expect(result, isA<ParseSuccess>(), reason: body);

        final tx = (result as ParseSuccess).transaction;
        expect(tx.type, type, reason: body);
        // The parser stores an unsigned magnitude; direction carries the sign.
        expect(tx.amount.isPositive, isTrue, reason: body);
        // Every one of these names its card or account.
        expect(tx.cardSuffix, isNotNull, reason: body);
      });
    });

    test('gives a card charge an outflow direction', () {
      final tx = (parser.parse(_createMessage(_ccCharge)) as ParseSuccess)
          .transaction;

      expect(tx.type.direction, TransactionDirection.outflow);
    });
```

`TransactionDirection` is declared in `lib/domain/enums/transaction_type.dart`, which this test file already imports.

**Step 2: Run the test**

Run: `flutter test test/unit/application/cib_parser_test.dart --plain-name "every current CIB wording"`
Expected: PASS — Tasks 1-9 have made it true.

**Step 3: Run the whole suite and the analyzer**

Run: `flutter test`
Expected: all tests pass. `test/integration/message_parsing_test.dart`, `test/unit/application/sms_categorization_test.dart` and `test/unit/application/message_ingestion_service_test.dart` are the ones most exposed to these changes — read any failure before touching it, and change a test's expectation only when the new behaviour is the one this plan intends.

Run: `flutter analyze`
Expected: no new issues.

**Step 4: Commit**

```bash
git add test/unit/application/cib_parser_test.dart
git commit -m "Pin the parse of every current CIB wording"
```

**Step 5: Verify on the device**

Build and install, then re-run the SMS scan against real messages:

```bash
flutter build apk --release
```

Check in the app that a card charge now appears as a negative row named after the merchant, an ATM withdrawal as negative, and an incoming transfer as positive under the sender's name.

Already-imported rows are not rewritten by any of this: the source hash covers the message body, so a re-scan will recognise them as duplicates and skip them. Correcting them means deleting those transactions and re-scanning.

---

### Task 11: Stop a "salary account" debit reading as income

`salaryPatterns` matches a bare `salary`, and the salary check runs before the purchase check, so a message that merely *names* the account it debited is classified as income. Measured: `Your salary account ending with#1234 was debited with EGP 250.00 at TALABAT` classifies as `salary` and books **+250** instead of −250. "Salary account" and "salary card" are common phrasing in Egypt, so this is likely present in real data. Reordering cannot fix it — a real salary credit and a salary-account debit both contain the word — so the pattern has to distinguish the payment from the account.

**Files:**
- Modify: `lib/application/services/parsing/cib/cib_patterns.dart` (`salaryPatterns`)
- Test: `test/unit/application/cib_parser_test.dart`

**Step 1: Write the failing tests**

Add inside `group('current CIB message formats', ...)`:

```dart
    test('classifies a debit from a salary account as a purchase', () {
      final result = parser.parse(_createMessage(
        'Your salary account ending with#1234 was debited with EGP 250.00 at TALABAT',
      ));

      expect(result, isA<ParseSuccess>());
      final tx = (result as ParseSuccess).transaction;
      expect(tx.type, TransactionType.purchase);
      expect(tx.type.direction, TransactionDirection.outflow);
    });

    test('classifies a charge on a salary card as a purchase', () {
      expect(
        parser.classify(_createMessage(
          'Your salary card ending with#7956 was charged for EGP 1338.00 at Instashop',
        )),
        MessageClassification.purchase,
      );
    });

    test('still classifies a real salary credit as salary', () {
      // Names the account *and* the payment: the payment is what counts.
      expect(
        parser.classify(_createMessage(
          'Your salary account has been credited with your salary of EGP 20000.00',
        )),
        MessageClassification.salary,
      );
    });
```

**Step 2: Run the tests to verify they fail**

Run: `flutter test test/unit/application/cib_parser_test.dart --plain-name "salary"`
Expected: the first two FAIL, both classifying as `salary` (the first booking an inflow); the third passes already.

**Step 3: Write the implementation**

In `cib_patterns.dart`, replace the bare `salary` entry in `salaryPatterns`:

```dart
  // Salary patterns
  static final salaryPatterns = [
    // "salary" alone is not enough: it names the account as often as the
    // payment, and Egyptian banks label the account that way. Matching it
    // there classified a debit *from* a salary account as income, so a EGP 250
    // purchase was booked as +250. The lookahead only declines the reading
    // where "salary" is followed by the account noun; a message that names both
    // the account and the payment ("your salary account has been credited with
    // your salary of EGP 20000.00") still matches on the second mention.
    RegExp(r'\bsalary\b(?!\s+(?:account|acct|a/c|card))', caseSensitive: false),
    RegExp(r'payroll', caseSensitive: false),
    RegExp(r'monthly\s+(?:salary|pay)', caseSensitive: false),
  ];
```

Verified against eight wordings with zero wrong: the three tests above, plus `Salary of EGP 35,000.00 has been credited`, `Your salary of EGP 20000.00 has been credited`, `Salary transfer to your account`, `Your monthly salary has been credited`, and a withdrawal from a salary account.

**Step 4: Run the tests to verify they pass**

Run: `flutter test test/unit/application/cib_parser_test.dart` then `flutter test test/unit`
Expected: PASS, including the pre-existing salary tests.

**Step 5: Commit**

```bash
git add lib/application/services/parsing/cib/cib_patterns.dart test/unit/application/cib_parser_test.dart
git commit -m "Tell a salary payment apart from the account it names"
```

---

### Task 12: Read amounts written in Arabic numerals

Every capture group in every amount pattern is `([0-9,]+\.?\d*)`, and `[0-9]`/`\d` are ASCII-only under Dart's regex semantics, so an Arabic-Indic amount is never captured. `_parseAmountString` calls `_convertArabicNumerals` and replaces the Arabic decimal separator `٫`, but both run *after* the regex has already failed — unreachable code that has never converted anything.

Two measured consequences: `debited with EGP ١٣٣٨٫٠٠ at TALABAT` yields no transaction at all, and — worse — `...debited with EGP ١٣٣٨٫٠٠ at TALABAT. Available balance is EGP 4500.00` yields **4500.00**, booking the balance as the purchase. The fix is to normalise the body to ASCII digits *before* the patterns run, rather than after.

**Files:**
- Create: `lib/core/utils/arabic_digits.dart`
- Modify: `lib/application/services/parsing/cib/cib_message_parser.dart` (the seven parse methods, `_parseAmountString`)
- Modify: `lib/presentation/screens/onboarding/steps/amount_formatter.dart` (`_asciiFor` delegates its Arabic branches)
- Test: `test/unit/core/arabic_digits_test.dart` (new), `test/unit/application/cib_parser_test.dart`

**Do not normalise `RawFinancialMessage.normalizedBody`.** It is an input to `_generateHash`, so changing it changes the source hash of every message and every already-imported transaction stops deduplicating — a re-scan would import a second copy of everything. Normalise only in the parser's extraction path, which the hash does not read.

**Step 1: Write the failing test for the helper**

Create `test/unit/core/arabic_digits_test.dart`:

```dart
import 'package:flutter_test/flutter_test.dart';
import 'package:spendora/core/utils/arabic_digits.dart';

void main() {
  group('ArabicDigits.toAscii', () {
    test('rewrites Arabic-Indic digits', () {
      expect(ArabicDigits.toAscii('١٣٣٨'), '1338');
    });

    test('rewrites the Arabic decimal separator', () {
      expect(ArabicDigits.toAscii('١٣٣٨٫٠٠'), '1338.00');
    });

    test('rewrites extended Arabic-Indic digits', () {
      expect(ArabicDigits.toAscii('۱۳۳۸'), '1338');
    });

    test('leaves every other character exactly as it was', () {
      // Arabic *script* is not Arabic *numerals*: only digits are rewritten.
      expect(ArabicDigits.toAscii('تحويل من أحمد'), 'تحويل من أحمد');
      expect(ArabicDigits.toAscii('EGP 1338.00 at TALABAT'), 'EGP 1338.00 at TALABAT');
    });
  });
}
```

**Step 2: Run it to verify it fails**

Run: `flutter test test/unit/core/arabic_digits_test.dart`
Expected: FAIL to compile — the file does not exist yet.

**Step 3: Write the helper**

Create `lib/core/utils/arabic_digits.dart`:

```dart
/// Rewrites Arabic numerals as the ASCII digits the rest of the app parses.
///
/// Egyptian bank messages arrive in either script, and every amount, date and
/// card pattern in the parsing layer captures `[0-9]`, which is ASCII-only
/// under Dart's regex semantics. A body has to be translated *before* those
/// patterns run: converting after the fact - which is what the parser used to
/// attempt - cannot help, because the pattern never matched in the first place.
abstract class ArabicDigits {
  /// [text] with Arabic-Indic and extended Arabic-Indic digits rewritten as
  /// ASCII, and the Arabic decimal separator as '.'.
  ///
  /// Every other character is preserved exactly, Arabic *script* included: this
  /// translates numerals, not language, so a merchant or sender name written in
  /// Arabic survives untouched and can still be shown to the user as the bank
  /// wrote it.
  static String toAscii(String text) {
    final out = StringBuffer();
    for (final code in text.runes) {
      out.write(asciiFor(code) ?? String.fromCharCode(code));
    }
    return out.toString();
  }

  /// The ASCII character [code] stands for, or null if it is not an Arabic
  /// numeral or separator.
  static String? asciiFor(int code) {
    // Arabic-Indic ٠..٩
    if (code >= 0x0660 && code <= 0x0669) {
      return String.fromCharCode(code - 0x0660 + 0x30);
    }
    // Extended Arabic-Indic ۰..۹, from Persian and Urdu layouts.
    if (code >= 0x06F0 && code <= 0x06F9) {
      return String.fromCharCode(code - 0x06F0 + 0x30);
    }
    // `.` and the Arabic decimal separator ٫ are the same instruction.
    if (code == 0x066B) return '.';
    return null;
  }
}
```

**Step 4: Run the helper test**

Run: `flutter test test/unit/core/arabic_digits_test.dart`
Expected: PASS.

**Step 5: Write the failing parser tests**

Add inside `group('current CIB message formats', ...)`:

```dart
    test('reads an amount written in Arabic numerals', () {
      final result = parser.parse(_createMessage(
        'Your account ending with#1234 was debited with EGP ١٣٣٨٫٠٠ at TALABAT '
        'on 19/08/26. Available balance is EGP 4500.00',
      ));

      expect(result, isA<ParseSuccess>());
      final tx = (result as ParseSuccess).transaction;
      // Not 4500.00: the balance is the figure this used to pick, because the
      // real amount was invisible to every pattern.
      expect(tx.amount.majorUnits, closeTo(1338.00, 0.01));
      expect(tx.merchantRaw, 'TALABAT');
    });

    test('reads a date written in Arabic numerals', () {
      final result = parser.parse(_createMessage(
        'Your account ending with#1234 was debited with EGP 250.00 at TALABAT '
        'on ٢٠/٠٨/٢٦',
      ));

      expect(result, isA<ParseSuccess>());
      expect((result as ParseSuccess).transaction.transactionDate,
          DateTime(2026, 8, 20));
    });
```

Run: `flutter test test/unit/application/cib_parser_test.dart --plain-name "Arabic"`
Expected: the first FAILS with 4500.00 (the balance), the second FAILS with the message timestamp.

**Step 6: Normalise in the parser's extraction path**

In `cib_message_parser.dart`, import the helper and translate the body once per parse method. All seven read `final body = message.body;`:

```bash
python - <<'PY'
from pathlib import Path
p = Path('lib/application/services/parsing/cib/cib_message_parser.dart')
s = p.read_text(encoding='utf-8')
old = 'final body = message.body;'
new = 'final body = ArabicDigits.toAscii(message.body);'
assert s.count(old) == 7, s.count(old)
p.write_text(s.replace(old, new), encoding='utf-8')
PY
```

Add the import, and replace the now-dead conversion in `_parseAmountString` with a comment recording where the work happens instead:

```dart
  double? _parseAmountString(String str) {
    // Digits arrive ASCII here: the body is translated by ArabicDigits.toAscii
    // before any pattern runs, which is the only place it can work - a capture
    // group of `[0-9,]` never matches an Arabic numeral, so converting after
    // the match, as this used to, converted nothing.
    var cleaned = str
        .replaceAll(RegExp(r'[EGP£LE,\s]', caseSensitive: false), '')
        .trim();

    return double.tryParse(cleaned);
  }
```

Delete `_convertArabicNumerals` entirely — it has no remaining caller.

**Step 7: Have the formatter share the mapping**

In `amount_formatter.dart`, keep the drop-or-keep behaviour and delegate only the numeral mapping, so the two copies cannot drift:

```dart
  static String? _asciiFor(int code) {
    if (code >= 0x30 && code <= 0x39) return String.fromCharCode(code);
    final arabic = ArabicDigits.asciiFor(code);
    if (arabic != null) return arabic;
    if (code == 0x2E) return '.';
    return null;
  }
```

**Step 8: Run everything**

Run: `flutter test`
Expected: PASS, including `test/widget/presentation/onboarding` — the formatter's caret behaviour is covered there and must not change.

**Step 9: Commit**

```bash
git add lib/core/utils/arabic_digits.dart lib/application/services/parsing/cib/cib_message_parser.dart lib/presentation/screens/onboarding/steps/amount_formatter.dart test/unit/core/arabic_digits_test.dart test/unit/application/cib_parser_test.dart
git commit -m "Read amounts and dates written in Arabic numerals"
```

**Note on already-imported rows.** The source hash includes the parsed amount, so a message that previously imported with the *balance* as its amount hashes differently now and will not deduplicate against the corrected parse — a re-scan creates a second, correct row beside the wrong one. That is the same cleanup as Task 10's: delete the wrong rows, then re-scan.

---

### Task 17: Stop a pasted message importing twice

`_generateHash` feeds `message.receivedAt.toIso8601String().substring(0, 10)` into the dedup hash. For an SMS read out of the inbox that is the message's own timestamp and stable, so a re-scan correctly recognises a duplicate. For a **pasted or shared** message it is `DateTime.now()` — so the same message pasted on two different days hashes differently and imports twice, and the user gets a duplicate transaction with no indication why.

Found while implementing Task 6, and outside every other task.

**Now is the cheap moment to fix it.** Changing the hash inputs invalidates every stored `source_reference_hash`, so the next scan re-imports everything once, beside the existing rows. That is normally an unacceptable cost — but Tasks 4, 12 and 15 already require the user to delete their wrongly-imported rows and re-scan, because those tasks change the *amount* a message parses to and the amount is itself part of the hash. The duplicate wave is therefore already paid for. Deferring this fix means paying it a second time later.

**Files:**
- Modify: `lib/application/services/parsing/cib/cib_message_parser.dart` (`_generateHash` and its seven call sites)
- Test: `test/unit/application/cib_parser_test.dart`

**Step 1: Write the failing test**

```dart
    test('hashes a pasted message the same on any day', () {
      // The same message, shared twice - which is how a share-intent import
      // arrives: receivedAt is "now", not the bank's timestamp.
      RawFinancialMessage pastedOn(DateTime day) => RawFinancialMessage(
            body: _accountDebit,
            sender: null,
            receivedAt: day,
            source: TransactionSource.sharedText,
          );

      final first = parser.parse(pastedOn(DateTime(2026, 8, 19, 13, 2)));
      final second = parser.parse(pastedOn(DateTime(2026, 8, 25, 9, 0)));

      expect(first, isA<ParseSuccess>());
      expect(second, isA<ParseSuccess>());
      expect((second as ParseSuccess).transaction.sourceHash,
          (first as ParseSuccess).transaction.sourceHash);
    });

    test('still tells two same-day, same-amount transactions apart', () {
      // The reason a date is in the hash at all: a repeated charge must not
      // collapse into its predecessor.
      final a = parser.parse(_createMessage(
        'Your card ending with#7956 was charged for EGP 50.00 at CAFE on 19/08/26 at 09:00',
      ));
      final b = parser.parse(_createMessage(
        'Your card ending with#7956 was charged for EGP 50.00 at CAFE on 19/08/26 at 17:30',
      ));

      expect((a as ParseSuccess).transaction.sourceHash,
          isNot((b as ParseSuccess).transaction.sourceHash));
    });
```

Run: `flutter test test/unit/application/cib_parser_test.dart --plain-name "hashes a pasted"`
Expected: the first FAILS — two different hashes for one message.

**Step 2: Write the implementation**

Take the date from the transaction rather than from the delivery. `_extractTransactionDate` already gives it, and every call site has `body` in scope, so pass the resolved date in:

```dart
  String _generateHash(RawFinancialMessage message, Money? amount, DateTime transactionDate) {
    final components = [
      bankId,
      message.sender ?? '',
      amount?.minorUnits.toString() ?? '',
      // The transaction's own date, not the message's arrival date. Those are
      // the same thing for an inbox SMS, but a pasted or shared message arrives
      // with `DateTime.now()`, so hashing arrival made one message hash
      // differently on Monday and Tuesday and import twice. A date belongs in
      // the hash - without one, a subscription charging the same amount at the
      // same merchant every month collapses into a single transaction - but it
      // has to be the date the transaction happened.
      transactionDate.toIso8601String().substring(0, 10),
      // The message content itself, not merely its length: two distinct
      // transactions on the same day for the same amount routinely produce
      // equal-length bodies, and hashing the length collapsed them into one,
      // silently discarding the second as a duplicate. normalizedBody is used
      // so that case and surrounding whitespace still dedupe correctly.
      message.normalizedBody,
    ];
    ...
```

At each of the seven call sites, hoist the date so it is computed once and used for both fields:

```dart
    final transactionDate = _extractTransactionDate(body, message.receivedAt);
    ...
      transactionDate: transactionDate,
      sourceHash: _generateHash(message, amount, transactionDate),
```

That is tidier than the status quo as well: the date is currently derived twice per parse.

**Step 3: Run**

`flutter test test/unit` and `flutter test test/integration`. The integration suite has a `generates unique deduplication hashes` test — read it before assuming a failure is wrong, but it should pass: distinct messages still hash distinctly.

**Step 4: Commit**

```bash
git commit -m "Hash an import by when it happened, not when it arrived"
```

**Tell the user in the commit body that stored hashes change**, so the release notes can say re-scanning is a one-time duplicate rather than a bug.

---

### Task 15: Persist the balance the bank reports

Every task above extracts `ParsedTransaction.balanceAfter` and then throws it away. `_createTransaction` in `MessageIngestionService` copies fields one by one and never mentions it; `Transaction` has no field for it; the `transactions` table has no column. Measured: nothing in `lib/` outside the parser reads `balanceAfter` or `metadata` at all. `referenceNumber` and `bankId` are dropped at the same place.

That is why Task 4's balance work — which fixed extraction on 14 message rows across ATM, salary, refund, fee and incoming transfers — is invisible to the user today, and why its credit-limit test guards a parser contract rather than anything observable.

**Files:**
- Modify: `lib/data/datasources/migrations.dart` (new `_v4`)
- Modify: `lib/data/datasources/database_provider.dart` (`_databaseVersion`, the `transactions` DDL in `_onCreate`)
- Modify: `lib/domain/entities/transaction.dart` (new field, `copyWith`, `props`)
- Modify: `lib/data/models/transaction_model.dart` (field, `fromMap`, `toMap`, `fromEntity`, `toEntity`)
- Modify: `lib/application/services/message_ingestion/message_ingestion_service.dart` (`_createTransaction`)
- Test: `test/unit/data/migrations_test.dart`, `test/unit/application/message_ingestion_service_test.dart`

**Step 1: Write the failing test**

In `test/unit/application/message_ingestion_service_test.dart`, assert that an ingested message's reported balance survives onto the stored transaction. Follow the file's existing fake-repository setup rather than inventing one:

```dart
    test('stores the balance the message reported', () async {
      // 'Your account ending with#1234 was debited with EGP 250.00 at TALABAT
      //  on 19/08/26. Your available balance is EGP 4500.00'
      final result = await service.processMessage(_accountDebitMessage);

      expect(result, isA<IngestionSuccess>());
      final stored = transactionRepository.created.single;
      expect(stored.reportedBalance?.majorUnits, closeTo(4500.00, 0.01));
    });
```

Run it: expect a compile error, because `Transaction` has no `reportedBalance`. That is the red state for this task.

**Step 2: Migrate the schema**

Add to `migrations.dart`, following the `_v2`/`_v3` shape and its stated rule that every change here must be mirrored in `_onCreate`:

```dart
/// Columns introduced in version 4: the balance the bank reported.
///
/// Any change here must be mirrored in `DatabaseProvider._onCreate`, as with
/// [_v2] and [_v3] above.
///
/// Nullable on purpose, and it must stay nullable: NULL means "this message
/// stated no balance", which is the correct and common case - a credit-card
/// charge reports an available *limit*, not a balance, and the two must never
/// be conflated. A `NOT NULL DEFAULT 0` would be indistinguishable from a
/// genuinely empty account.
const _v4 = <String>[
  'ALTER TABLE transactions ADD COLUMN reported_balance_minor INTEGER',
];
```

Extend `migrationStatements`: `if (from < 4 && to >= 4) statements.addAll(_v4);`. Bump `_databaseVersion` from 3 to 4. Add the column to the `transactions` DDL in `_onCreate`.

**Nothing currently enforces the mirror, so make it structural rather than remembered.** `migrations.dart` opens by promising that "a fresh create and an upgraded version 1 database must end up with identical schemas", and `_v2`/`_v3` each repeat the instruction — but `test/unit/data/migrations_test.dart` only inspects the *statements* `migrationStatements()` returns (their count, nullability and defaults). It never compares them against `_onCreate`'s DDL, so the promise is a comment with no test behind it, and a fresh install could silently diverge from an upgraded one. Rather than adding a fourth reminder, share the column definition so the two cannot disagree:

```dart
// migrations.dart
/// The reported-balance column, shared with `DatabaseProvider._onCreate`.
///
/// Declared once and interpolated into both the migration and the CREATE TABLE
/// so a fresh install and an upgraded database cannot drift apart. The three
/// column sets above rely on a comment asking the next person to remember; this
/// one does not need to be remembered.
const reportedBalanceColumn = 'reported_balance_minor INTEGER';

const _v4 = <String>[
  'ALTER TABLE transactions ADD COLUMN $reportedBalanceColumn',
];
```

and in `_onCreate`'s `transactions` DDL, interpolate the same constant on its own line. Then a test asserting the migration statement contains `reportedBalanceColumn` is enough, because the DDL cannot differ from it by construction.

Fixing the general case — asserting the mirror for `_v2` and `_v3` too — would mean extracting every `CREATE TABLE` into a testable constant as `migrations.dart` already does for the ALTERs. Worth doing and out of scope here; record it as a limitation rather than expanding this task.

**Step 3: Carry it through the layers**

`Transaction` gains `final Money? reportedBalance;` — optional in the constructor, threaded through `copyWith`, and added to `props`. Document what it is and what it is not:

```dart
  /// The account balance the bank stated in the message this came from.
  ///
  /// Null whenever the message stated none, which is the common case: a
  /// credit-card charge reports the remaining *limit*, which is headroom to
  /// borrow rather than money held, and is deliberately not stored here. Only
  /// a figure the bank called a balance lands in this field.
  ///
  /// This is what the bank said at the moment the message was sent, not a
  /// derived running total, so it is only meaningful alongside
  /// [transactionDate]: an older message carries an older truth.
  final Money? reportedBalance;
```

`TransactionModel` carries `reportedBalanceMinor` as `int?` through `fromMap`/`toMap`/`fromEntity`/`toEntity`, using `Money.fromMinor` with the row's currency on the way out. Then `_createTransaction` passes `reportedBalance: parsed.balanceAfter`.

**Step 4: Run**

`flutter test test/unit/data/migrations_test.dart`, then `flutter test`. Expect green, and expect no change in behaviour anywhere else — this task stores a value and nothing reads it yet.

**Step 5: Commit**

```bash
git commit -m "Store the balance a bank message reports"
```

**Do not reconcile the account balance here.** That is Task 16, and keeping it separate is what makes this one reviewable: this task's whole claim is "the figure survives to the database", which a round-trip test proves.

---

### Task 16: Make the account balance follow the bank

`AccountRepositoryImpl.updateBalance` exists at `account_repository_impl.dart:195`, is documented "called internally when transactions change", is **not on the `AccountRepository` interface**, and has **zero callers** — measured across `lib/` and `test/`. So `current_balance_minor` is written when an account is created and never again. The balance on the Home screen does not respond to a single imported transaction.

With Task 15 storing what the bank said, the fix needs no new state and no arithmetic: for a given account, the truest balance available is the one from its most recent message that stated a balance.

**Files:**
- Modify: `lib/domain/repositories/account_repository.dart` (expose `updateBalance`)
- Modify: `lib/domain/repositories/transaction_repository.dart` + `lib/data/repositories/transaction_repository_impl.dart` (new query)
- Modify: `lib/application/services/message_ingestion/message_ingestion_service.dart` (reconcile after storing)
- Test: `test/unit/application/message_ingestion_service_test.dart`

**The rule, and why it is this rule.** After a transaction is stored, ask the repository for the newest transaction on that account which has a non-null `reportedBalance`, and set the account's balance to it. Derived rather than accumulated, which buys three properties worth having:

- **Order-independent.** Messages arrive out of order — a backfill scan reads an inbox oldest-first, a share-intent paste can be months old. Applying "the newest message's balance" gives the same answer whatever order they were ingested in, where adding and subtracting deltas would not.
- **Self-correcting.** A missed message, a duplicate, or a wrong amount cannot accumulate error. The next message that states a balance overwrites the lot.
- **Needs no new column.** No "last reconciled at" to keep in step, because `transactionDate` already carries it.

Guard it accordingly: only ingest paths reconcile, and only when the newest balance-bearing transaction is the one just stored *or* newer than it. An older message must not overwrite a newer balance.

**Step 1: Write the failing tests**

```dart
    test('sets the account balance from the message', () async {
      await service.processMessage(_accountDebitMessage); // states EGP 4500.00

      final account = await accountRepository.getById(bankAccount.id);
      expect(account!.currentBalance.majorUnits, closeTo(4500.00, 0.01));
    });

    test('an older message does not overwrite a newer balance', () async {
      await service.processMessage(_newerMessage); // 19/08, states EGP 4500.00
      await service.processMessage(_olderMessage); // 15/08, states EGP 9000.00

      final account = await accountRepository.getById(bankAccount.id);
      // The 19/08 figure is the bank's latest word, whichever order they arrived.
      expect(account!.currentBalance.majorUnits, closeTo(4500.00, 0.01));
    });

    test('a message stating no balance leaves the account alone', () async {
      await service.processMessage(_accountDebitMessage); // sets 4500.00
      await service.processMessage(_ccChargeMessage);     // states only a limit

      final account = await accountRepository.getById(bankAccount.id);
      expect(account!.currentBalance.majorUnits, closeTo(4500.00, 0.01));
    });
```

**Step 2: Implement**

Add `latestWithReportedBalance(AccountId)` to the transaction repository — `ORDER BY transaction_date DESC LIMIT 1` with `reported_balance_minor IS NOT NULL` and `status != 'ignored'`. Promote `updateBalance` onto the `AccountRepository` interface. In `processMessage`, after the envelope sync, call the query for the resolved account and update the balance when it returns a row.

**Step 3: Run**

`flutter test`. Watch `test/widget/presentation/screens/home_account_balance_test.dart` and `accounts_default_test.dart` in particular: they assert displayed balances, and this is the first change that makes a displayed balance move in response to an import.

**Step 4: Commit**

```bash
git commit -m "Let the balance on screen follow what the bank last said"
```

**Two things to decide before building this, and say which you chose in the commit message.** A credit-card account's "balance" is debt, and CIB reports a *limit* for it rather than a balance — so a card account will simply never reconcile, which is correct but means its displayed balance stays whatever onboarding set. And a user who edits an account balance by hand will have that edit overwritten by the next message that states one; if that is wrong, the manual edit needs to win until a *newer* message arrives, which means comparing against the edit's timestamp rather than blindly applying.

---

### Task 14: Let a pasted message reach the parser at all

`cibCardPattern` still carries the separator assumption Task 3 removed from its two siblings — `card\s*(?:ending\s*)?(?:in\s*)?\*{0,4}(\d{4})` — and it is the third arm of `supports()`. `MessageParserRegistry.findParser` requires a score of at least 0.5, so a message that matches nothing returns `ParseSkipped(unsupportedBank)` and never reaches any of the work in Tasks 1-13.

Measured, for a pasted message with no sender (`TransactionSource.sharedText`):

| body | `supports()` |
|---|---|
| `_accountDebit` verbatim — the plan's own sample | **0.00 → skipped** |
| `Your credit card ending with#7956 was charged for EGP 1338.00 at Instashop` (no `cib.eg` footer) | **0.00 → skipped** |
| the legacy spelling `Your card ending 1234 was charged …` | 0.80 → parsed |

An Android SMS from a CIB sender is unaffected (0.95 on the sender arm), and the real `_ccCharge` sample happens to score 0.85 because its footer contains `cib.eg`. But strip the footer, or paste the account-debit wording, and the import is dropped before parsing begins — so the paste and share-intent paths are broken for exactly the messages this plan exists to fix.

**Files:**
- Modify: `lib/application/services/parsing/cib/cib_patterns.dart` (`cibCardPattern`)
- Test: `test/unit/application/cib_parser_test.dart`

**The trade-off, stated because it is a decision and not an oversight.** This arm is a *card-shape* heuristic, not a bank identifier, and it already cannot tell CIB from anyone else: measured, `HSBC: Your card ending 1234 was charged for EGP 500.00 at Shop` scores **0.80 today** and is claimed as CIB. Widening the separator extends that to the current spelling — `HSBC: … ending with#1234 …` would also score 0.80. That is accepted here because the error it causes is cosmetic (a wrong `bankId` on a message whose amount, merchant and direction still parse correctly) while the error it fixes is a missing transaction. `HSBC: Your card was used`, with no digits, still scores 0.0 either way, and the existing test asserting that must keep passing.

**This is only true while CIB is the sole parser.** `findParser` picks the highest score, so the moment a second bank parser exists, two card-shape heuristics would both return 0.80 on the same message and the winner would be decided by list order. Whoever adds the second parser must replace this arm with something that actually identifies a bank, not a card. Say so in the comment.

**Step 1: Write the failing test**

```dart
    test('claims a pasted message that names no bank', () {
      // A share-intent paste has no sender, so the sender arm cannot help and
      // the body carries no "cib" token: the card shape is all there is to go on.
      final pasted = RawFinancialMessage(
        body: 'Your account ending with#1234 was debited with EGP 250.00 at '
            'TALABAT on 19/08/26. Your available balance is EGP 4500.00',
        sender: null,
        receivedAt: DateTime(2026, 8, 19, 13, 2),
        source: TransactionSource.sharedText,
      );

      expect(parser.supports(pasted), greaterThanOrEqualTo(0.5));
      expect(parser.parse(pasted), isA<ParseSuccess>());
    });
```

Run: `flutter test test/unit/application/cib_parser_test.dart --plain-name "pasted"`
Expected: FAIL — `supports` returns 0.0, and the parse is `ParseSkipped(unsupportedBank)`.

**Step 2: Write the implementation**

```dart
  /// A message that names a card or account number, in any of CIB's spellings.
  ///
  /// Third and weakest arm of [CibMessageParser.supports], for a pasted or
  /// shared message that carries no sender and no "cib" token: the shape of the
  /// card number is the only evidence available. It kept the pre-v3 separator
  /// assumption after [cardSuffixPattern] and the purchase patterns had moved on,
  /// so a paste of CIB's current "ending with#1234" wording scored 0.0 and was
  /// rejected as an unsupported bank - dropped before any of the parsing this
  /// class does could run.
  ///
  /// This identifies a *card*, not a bank, and it never could: measured, an HSBC
  /// message in the legacy spelling scores 0.80 here and is claimed as CIB
  /// today. Widening the separator extends that to the current spelling, which
  /// is accepted while CIB is the only registered parser - a wrong bankId is
  /// cosmetic where a dropped message is a missing transaction. It stops being
  /// acceptable the moment a second bank parser exists, because
  /// MessageParserRegistry.findParser takes the highest score and two
  /// card-shape heuristics would both answer 0.80, leaving list order to decide.
  /// Whoever adds that parser must replace this arm with something that
  /// identifies a bank.
  static final cibCardPattern = RegExp(
    r'(?:\b(?:master|visa|debit|credit)?card|\b(?:account|acct|a/c))'
    r'\s*(?:(?:ending|number|no\.?)\s*(?:with|in)?)?\s*[#*x\s]*(\d{4})(?!\d)',
    caseSensitive: false,
  );
```

Verified: the two pasted CIB wordings above go from 0.00 to a match, the legacy spelling still matches, and `HSBC: Your card was used` still does not.

**Step 3: Run**

Run: `flutter test test/unit/application/cib_parser_test.dart`, then `flutter test test/unit` and `flutter test test/integration`
Expected: PASS, including the pre-existing `returns zero for non-CIB messages` test.

**Step 4: Commit**

```bash
git add lib/application/services/parsing/cib/cib_patterns.dart test/unit/application/cib_parser_test.dart
git commit -m "Let a pasted CIB message reach the parser"
```

---

### Task 13: Recognise a withdrawal the bank describes rather than names

`atmPatterns` only matches when the message uses the words `atm withdrawal`, `cash withdrawal`, or `withdrawn from/at atm`. A message that *describes* the withdrawal instead — `Your card ending with#7956 was used at an ATM to withdraw EGP 2000.00` — matches none of them, falls through to the purchase check, and books EGP 2000 of cash as spending. Measured: three such wordings classify as `purchase` today.

This is a category error rather than a direction error — cash leaving the account is an outflow either way — but it puts withdrawals into envelope spending, where `TransactionType.atmWithdrawal` is deliberately excluded (`affectsEnvelopeSpending` covers only `purchase`, `cashExpense` and `bankFee`), so a EGP 2000 withdrawal silently consumes an envelope's budget.

**Files:**
- Modify: `lib/application/services/parsing/cib/cib_patterns.dart` (`atmPatterns`)
- Test: `test/unit/application/cib_parser_test.dart`

**Step 1: Write the failing tests**

Add inside `group('current CIB message formats', ...)`:

```dart
    test('recognises a withdrawal described rather than named', () {
      final result = parser.parse(_createMessage(
        'Your card ending with#7956 was used at an ATM to withdraw EGP 2000.00. '
        'Available balance is EGP 2500.00',
      ));

      expect(result, isA<ParseSuccess>());
      final tx = (result as ParseSuccess).transaction;
      expect(tx.type, TransactionType.atmWithdrawal);
      expect(tx.amount.majorUnits, closeTo(2000.00, 0.01));
      // Cash out of an account is not envelope spending.
      expect(tx.type.affectsEnvelopeSpending, isFalse);
    });

    test('recognises a debit at an ATM as a withdrawal', () {
      expect(
        parser.classify(_createMessage(
          'Your card was debited at an ATM for EGP 1500.00',
        )),
        MessageClassification.atmWithdrawal,
      );
    });

    test('still classifies an ATM fee as a fee, not a withdrawal', () {
      // The ATM check runs first, so a fee that merely mentions an ATM must not
      // be caught by it.
      expect(
        parser.classify(_createMessage(
          'An ATM fee of EGP 5.00 was charged to your account',
        )),
        MessageClassification.fee,
      );
    });

    test('does not treat an ATM capability notice as a withdrawal', () {
      expect(
        parser.classify(_createMessage(
          'You can withdraw up to EGP 5000 daily from any ATM',
        )),
        isNot(MessageClassification.atmWithdrawal),
      );
    });
```

**Step 2: Run the tests to verify they fail**

Run: `flutter test test/unit/application/cib_parser_test.dart --plain-name "withdrawal"`
Expected: the first two FAIL, classifying as `purchase` (the first booking EGP 2000 as envelope-affecting spending); the last two pass already.

**Step 3: Write the implementation**

Append to `atmPatterns` in `cib_patterns.dart`:

```dart
    // A withdrawal the bank describes instead of naming: "was used at an ATM to
    // withdraw EGP 2000.00", "was debited at an ATM for EGP 1500.00". The
    // entries above all require the literal phrase "ATM withdrawal" or "cash
    // withdrawal", so these fell through to the purchase check and booked cash
    // as spending - which also charged it to an envelope, because an
    // atmWithdrawal is deliberately excluded from envelope spending and a
    // purchase is not.
    //
    // An event verb is required rather than a bare mention of an ATM, and this
    // check runs before the fee check: "an ATM fee of EGP 5.00 was charged" and
    // "your ATM card was charged at CARREFOUR" must not be read as withdrawals,
    // and neither must a capability notice ("you can withdraw up to EGP 5000
    // daily from any ATM"), which names no transaction at all.
    RegExp(r'\b(?:used|debited|charged)\b[^.]{0,40}?\bat\s+(?:an?\s+)?atm\b',
        caseSensitive: false),
    RegExp(r'\batm\b[^.]{0,40}?\bto\s+withdraw\b', caseSensitive: false),
```

Verified against 15 wordings, 0 wrong, against 3 wrong for the existing list. The six that must match include all three legacy spellings; the nine that must not include an ATM fee, a monthly ATM service fee, an "ATM card" charged at a merchant, two capability notices, a salary credit, a credit-limit line, and the two attested purchase messages.

**Step 4: Run the tests to verify they pass**

Run: `flutter test test/unit/application/cib_parser_test.dart`, then `flutter test test/unit` and `flutter test test/integration`
Expected: PASS. The pre-existing ATM tests use the named spellings and must be unaffected.

**Step 5: Commit**

```bash
git add lib/application/services/parsing/cib/cib_patterns.dart test/unit/application/cib_parser_test.dart
git commit -m "Recognise a withdrawal the bank describes instead of naming"
```
