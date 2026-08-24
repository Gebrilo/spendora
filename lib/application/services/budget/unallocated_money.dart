import '../../../domain/entities/account.dart';
import '../../../domain/entities/envelope.dart';
import '../../../domain/enums/account_class.dart';
import '../../../domain/enums/currency.dart';
import '../../../domain/value_objects/money.dart';

/// Money the user holds that no envelope has claimed yet, or null when there is
/// no account to work it out from.
///
/// `money in accounts − money in envelopes`. Negative means over-allocated: the
/// envelopes between them promise more than there is to give.
///
/// A top-level function taking plain values, so the arithmetic can be tested
/// without a database, a repository or a widget tree. That matters more here
/// than for most figures: `BudgetCycleService._closeCycle` banks exactly this
/// amount at the close of a cycle, on top of the per-envelope leftovers, so
/// this function decides how much real money moves.
///
/// `BudgetCycleService` cannot read the figure from `unallocatedMoneyProvider`,
/// because it is a plain class constructed with repositories and no `Ref`;
/// there is no container to watch a provider through. Hence a function both it
/// and the provider can call. A second implementation over there would drift
/// from this one, and the drift would stay invisible until money landed in the
/// wrong place.
///
/// One implementation, and only one: the two providers that used to hold these
/// halves separately - a total over accounts and a total over envelopes - were
/// deleted when this took over, rather than left compiled and free to diverge.
///
/// ## Why this arithmetic and not "income − allocations"
///
/// Because the account balance and the envelope balances move together, so the
/// difference between them stays right without any bookkeeping of its own. Walk
/// a salary through it, on an account opened at zero:
///
/// | event | accounts | envelopes | unallocated |
/// |---|---|---|---|
/// | salary of 20,000 arrives | 20,000 | 0 | **20,000** |
/// | allocate 10,000 to Fuel | 20,000 | 10,000 | **10,000** |
/// | allocate 10,000 to Bills | 20,000 | 20,000 | **0** |
/// | spend 3,000 of Fuel | 17,000 | 17,000 | **0** |
/// | a third envelope is opened | 17,000 | 17,000 | **0** — nothing to fund it |
///
/// Spending moves both sides by the same amount and so leaves this figure
/// alone, which is what makes it mean "unbudgeted" rather than "unspent". An
/// uncategorised purchase reduces the account balance without touching any
/// envelope, so it comes out of here — correctly: money gone from the account
/// and claimed by no envelope is no longer available to budget.
///
/// Deriving it from income instead would need a running total of every salary
/// ever received, would ignore money the user already had when they installed
/// the app, and would drift the first time a message was missed.
///
/// ## Savings envelopes count as allocated
///
/// Every envelope in [periodEnvelopes] is subtracted, savings included — the one
/// budget total that does not exclude them. The spendable totals answer "how
/// much have I got left to spend?", where a holiday fund is deliberately not
/// available. This answers "how much of my money is already in an envelope?",
/// and money put aside for a holiday is emphatically in one. Leaving savings
/// out would report the whole of every savings pot as unallocated and invite
/// the user to budget it a second time.
///
/// [Envelope.availableAmount] is allocated + rollover − spent, so a balance
/// carried over from last cycle counts too; it is real money sitting in the
/// envelope.
///
/// ## An overspent envelope contributes zero, not a negative
///
/// [Envelope.availableAmount] goes negative when an envelope is overspent, and
/// subtracting a negative *adds* to the pool. Each envelope's contribution is
/// therefore clamped at zero: `max(0, availableAmount)`.
///
/// | | accounts | Fuel: allocated 500, spent 700 | pool |
/// |---|---|---|---|
/// | unclamped | 1,000 | available −200 | **1,200** — money that is not there |
/// | clamped | 1,000 | contributes 0 | **1,000** |
///
/// The overspend has already left the account balance, so the account side is
/// down by it once. Subtracting a negative envelope balance credits it back a
/// second time, and the pool reports more than the user holds by exactly the
/// overspend.
///
/// On Home that was an over-report on a screen. For `BudgetCycleService`, which
/// banks this figure, it would be a transfer of money that does not exist into
/// a savings envelope, opening the next cycle short. It is clamped here rather
/// than at the sweep so that the two agree - Home's *Left to budget* and the
/// amount banked are meant to be the same number.
///
/// The clamp is also the rule the other half of the sweep already follows:
/// `_closeCycle`'s leftover loop banks positive leftovers only, so that one
/// envelope's overspend does not eat another's underspend. Applying it per
/// envelope rather than to the total keeps the two halves consistent.
///
/// The *total* is still allowed to go negative, as the summary above says:
/// over-allocation is a real state the user needs shown. A negative balance on
/// one envelope inside an otherwise funded budget is not the same thing.
///
/// ## Credit cards are not money you can budget
///
/// Only [AccountClass.asset] accounts are summed. A liability is skipped
/// outright - neither added nor subtracted - because neither half of it is the
/// user's money to allocate.
///
/// A card's balance is signed from the holder's point of view, so a 1,000
/// purchase on credit leaves it at −1,000. That is *debt*, not a hole in the
/// user's cash: the current account still holds every pound it held this
/// morning, and the envelopes still have every pound they were funded with.
/// Summing the card in said otherwise. The arithmetic above is exactly why that
/// went unnoticed: the account side dropped by 1,000 with no envelope moving to
/// match, so the pool absorbed the whole of it and looked like an ordinary
/// uncategorised purchase.
///
/// | | cash | card: 1,000 spent on credit | pool |
/// |---|---|---|---|
/// | card summed | 55,000 | −1,000 | **54,000** — 1,000 the user still holds |
/// | card skipped | 55,000 | −1,000 | **55,000** |
///
/// The mirror of that is the other half of the card, and it is skipped for the
/// same reason: available credit is the bank's money, lent on request and owed
/// back on the statement date, and it is never the user's to put in an
/// envelope. Adding it would invite them to budget a limit as though it were
/// income - the fastest route to the debt this app exists to keep visible.
///
/// The class decides, not the sign. A card paid off past zero holds a positive
/// balance and would sum as neatly as any current account, but getting at that
/// money means asking the bank to return it, not spending it.
///
/// Nor does the *type* decide, and that is not a distinction without a
/// difference. [AccountClass] is settable independently of [AccountType],
/// deliberately, so a `bank`-typed account can be classed a liability: an
/// overdraft. A filter written as `type != creditCard` passes every test a
/// credit card can be written for and folds an overdrawn current account's debt
/// straight back into the pool the sweep pays out. `unallocated_money_test`
/// pins an overdraft against exactly that substitution.
///
/// The test is `== AccountClass.asset` rather than "not a liability", and the
/// two differ only on the day a third class is added. `!isLiability` would
/// admit that class into the cash total by default - into a figure
/// `BudgetCycleService._closeCycle` pays out as real money - on nothing more
/// than nobody having remembered to come back here. `== asset` leaves it out
/// until somebody decides it belongs, understating the pool until then. That
/// is the direction this codebase has already chosen:
/// [AccountClass.tryFromWireName] refuses to be total precisely so that not
/// "every unreadable row would then quietly become a pool of cash".
///
/// The card is not otherwise ignored: `Account.outstandingBalance` reports what
/// is owed on it, and repaying it moves the pool the moment the payment leaves
/// the current account - which is the honest point for the money to go, because
/// that is when it does.
///
/// ## Foreign-currency accounts are skipped, not converted
///
/// Only accounts in [Currency.egp] are summed. `Money`'s operators throw on
/// mismatched currencies, so summing blind would crash the Home screen the
/// moment somebody added a USD account, and there is no exchange rate anywhere
/// in this app to convert one with. Every envelope figure is EGP by
/// construction, so EGP is the currency the two sides can be compared in. A
/// multi-currency budget needs rates and a chosen display currency, and is not
/// in scope here.
///
/// The two sides are filtered asymmetrically, and deliberately so. Accounts are
/// checked; envelopes are not - their minor units are subtracted raw, on the
/// strength of that "EGP by construction". Adding a currency check to the
/// envelope loop would silently drop a foreign envelope's balance out of the
/// subtraction and report it as spare, which is worse than the arithmetic being
/// wrong in a way a caller can see. So the result is only meaningful for an
/// all-EGP period, and it is the caller's job to know that:
/// `BudgetCycleService._closeCycle` skips the pool entirely when the period it
/// is closing is not in EGP, rather than trusting the filter here to cope.
///
/// ## Null rather than zero with no accounts
///
/// No account to sum answers null, and that is load-bearing: a user who
/// skipped the bank step holds an unknown amount, not nothing. Reporting zero
/// would put a "nothing left to budget" warning in front of every envelope they
/// created, on the strength of a figure this app has no evidence for — and
/// would tell the cycle sweep there was nothing to bank. Callers must show
/// nothing, or say the figure is unknown; never fall back to zero.
///
/// "No account to sum" means no *asset* account in EGP, and both halves of that
/// carry weight - an empty [activeAccounts] is only one of the three ways to
/// arrive here.
///
/// A user holding nothing but a credit card is in exactly the position of a
/// user holding nothing at all: the app has no evidence of what they have.
/// Answering `−outstanding` there would be the original bug at full strength,
/// and answering zero would claim knowledge of an empty wallet.
///
/// A user holding nothing but a USD account is in that position too, which is
/// why the currency filter runs *before* the emptiness test rather than inside
/// the sum. Filtering inside it answers `E£0.00 − envelopes` for a funded
/// foreign account - zero cash asserted about somebody who has told us they
/// hold money, and "nothing to bank" told to the sweep. `deriveNetPosition`
/// orders its two steps the same way, for the same reason.
///
/// ## What the caller must pass
///
/// Neither list is filtered here, so a caller that hands in the wrong rows gets
/// a wrong answer silently. Both preconditions are on the caller.
///
/// [activeAccounts] must be the accounts already filtered to active ones -
/// `AccountRepository.getActive`, which is what `activeAccountsProvider` calls.
/// An account the user has switched off is not money they are budgeting with,
/// matching every other budget figure on Home.
///
/// [periodEnvelopes] must be **every envelope whose balance is already inside
/// the account total being summed**, for the period in question. That is the
/// invariant. A particular repository method is not, which is why the parameter
/// is named for the period it covers rather than for a filter applied to it -
/// the correct list differs by caller:
///
/// * `unallocatedMoneyProvider` passes `getActiveByBudgetPeriod`, matching what
///   the rest of Home counts.
/// * A caller that *also* sums envelope balances separately must pass the same
///   list it summed them from, or the two terms stop being disjoint and the
///   same money is counted in both.
///
/// Archiving is the trap, because `EnvelopeRepository.archive` sets a flag and
/// does nothing else: an archived envelope keeps its allocation, rollover and
/// spend, so its balance is still sitting in the account balance. The cycle
/// sweep in `BudgetCycleService._closeCycle` banks each envelope's leftover
/// over the archive-inclusive `getByBudgetPeriod`, so it must subtract over
/// that same list here. With 10,000 in the account, an active envelope holding
/// 2,000 and an archived one holding 1,000, all 10,000 should reach savings:
///
/// | envelopes subtracted here | pool | leftovers swept | banked |
/// |---|---|---|---|
/// | `getByBudgetPeriod` — the list it swept | 7,000 | 3,000 | **10,000** |
/// | `getActiveByBudgetPeriod` | 8,000 | 3,000 | **11,000** |
///
/// The second banks a thousand more than the account holds, because the
/// archived envelope is counted once as a leftover and once inside a pool that
/// never subtracted it, and it opens the next cycle a thousand short.
///
/// Home, reading the active list, does therefore report an archived envelope's
/// balance as spare. That is a real inconsistency rather than a rule this
/// function is written around; it is out of scope here, and no caller should
/// treat Home's figure as the definition.
Money? deriveUnallocatedMoney({
  required List<Account> activeAccounts,
  required List<Envelope> periodEnvelopes,
}) {
  // Both filters up front, and the emptiness test after them: an account that
  // is not summed is not evidence of what the user holds either. See "Credit
  // cards are not money you can budget" and "Null rather than zero".
  final assets = activeAccounts
      .where((account) => account.accountClass == AccountClass.asset)
      .where((account) => account.currency == Currency.egp)
      .toList();
  if (assets.isEmpty) return null;

  var minorUnits = 0;
  for (final account in assets) {
    minorUnits += account.currentBalance.minorUnits;
  }
  for (final envelope in periodEnvelopes) {
    // Clamped at zero, one envelope at a time. See "An overspent envelope
    // contributes zero" above.
    final available = envelope.availableAmount.minorUnits;
    if (available > 0) minorUnits -= available;
  }
  return Money.egp(minorUnits);
}
