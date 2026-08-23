import '../../../domain/entities/account.dart';
import '../../../domain/entities/envelope.dart';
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
/// than for most figures: `BudgetCycleService` banks exactly this amount when a
/// cycle closes, so this function decides how much real money moves. It is
/// application-layer and holds repositories, so it cannot watch
/// `unallocatedMoneyProvider`; a second implementation over there would drift
/// from this one, and the drift would stay invisible until money landed in the
/// wrong place. One implementation, two callers.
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
/// Every envelope in [envelopes] is subtracted, savings included — the one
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
/// ## Null rather than zero with no accounts
///
/// An empty [activeAccounts] answers null, and that is load-bearing: a user who
/// skipped the bank step holds an unknown amount, not nothing. Reporting zero
/// would put a "nothing left to budget" warning in front of every envelope they
/// created, on the strength of a figure this app has no evidence for — and
/// would tell the cycle sweep there was nothing to bank. Callers must show
/// nothing, or say the figure is unknown; never fall back to zero.
///
/// [activeAccounts] is expected to be the accounts already filtered to active
/// ones. An account the user has switched off is not money they are budgeting
/// with, matching every other budget figure on Home, but that filtering belongs
/// to whoever fetches the accounts.
Money? deriveUnallocatedMoney({
  required List<Account> activeAccounts,
  required List<Envelope> envelopes,
}) {
  if (activeAccounts.isEmpty) return null;

  var minorUnits = 0;
  for (final account in activeAccounts) {
    if (account.currency != Currency.egp) continue;
    minorUnits += account.currentBalance.minorUnits;
  }
  for (final envelope in envelopes) {
    minorUnits -= envelope.availableAmount.minorUnits;
  }
  return Money.egp(minorUnits);
}
