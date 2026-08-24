import 'package:equatable/equatable.dart';

import '../../../domain/entities/account.dart';
import '../../../domain/enums/account_class.dart';
import '../../../domain/enums/currency.dart';
import '../../../domain/value_objects/money.dart';

/// The top-level figures the dashboard reports: money held, money owed, credit
/// still offered, and what is left when the first two are set against each
/// other.
///
/// Four figures rather than one, and kept rigorously apart. The bug this exists
/// to close was a single number doing three jobs: `AccountType.creditCard`
/// carried no behaviour, so a card ran through the same arithmetic as a current
/// account and its negative balance was folded into the user's cash. Spending
/// on credit read as cash disappearing out of the bank.
///
/// [netPosition] is a getter rather than a stored field, so no constructor can
/// hand back four figures that disagree with each other. There is one
/// definition of the subtraction and it lives here.
class NetPosition extends Equatable {
  /// Money the user holds: the balances of their asset accounts.
  ///
  /// Never includes a credit limit, an overpayment sitting on a card, or
  /// anything else a bank is holding rather than the user. This is the figure
  /// the rest of the app means by "your money".
  final Money totalCash;

  /// Money the user owes across their credit cards, as a positive amount.
  ///
  /// Positive because it is a debt, not a negative balance: the sign convention
  /// on `Account.currentBalance` is an implementation detail of storage, and
  /// "you owe E£18,000" is what the user is being told. Each card contributes
  /// `Account.outstandingBalance`, which is clamped at zero, so an overpaid card
  /// contributes nothing rather than cancelling out another card's real debt.
  final Money totalCreditDebt;

  /// Credit the banks are still willing to extend, summed over the cards whose
  /// limit is on record.
  ///
  /// Reported on its own and folded into nothing. See the class-level note on
  /// why a limit is not an asset.
  ///
  /// Never negative. Each card contributes `Account.availableCredit`, which is
  /// clamped at zero per account, so a card spent past its limit contributes
  /// nothing rather than subtracting from another card's genuine headroom -
  /// the same rule, and the same reason, as [totalCreditDebt] above. How far
  /// over a card is does not survive into this figure; it is read off that
  /// card as `outstandingBalance > creditLimit`.
  final Money totalAvailableCredit;

  const NetPosition({
    required this.totalCash,
    required this.totalCreditDebt,
    required this.totalAvailableCredit,
  });

  /// What the user is worth on the accounts the app knows about:
  /// [totalCash] − [totalCreditDebt].
  ///
  /// Deliberately not clamped at zero. Owing more than one holds is a real
  /// state and the one a user most needs shown; a floor here would report
  /// somebody 20,000 underwater as level.
  ///
  /// [totalAvailableCredit] is not a term in it. Adding headroom would make the
  /// figure grow every time a bank raised a limit, which is the opposite of
  /// what "net" means.
  Money get netPosition => totalCash - totalCreditDebt;

  @override
  List<Object?> get props => [totalCash, totalCreditDebt, totalAvailableCredit];

  @override
  String toString() =>
      'NetPosition(cash: $totalCash, debt: $totalCreditDebt, '
      'availableCredit: $totalAvailableCredit, net: $netPosition)';
}

/// The dashboard's headline figures over [activeAccounts], or null when there
/// is no account to work them out from.
///
/// ```
/// totalCash            = Σ currentBalance      where class = asset
/// totalCreditDebt      = Σ outstandingBalance  where class = liability
/// totalAvailableCredit = Σ availableCredit     where the limit is known
/// netPosition          = totalCash − totalCreditDebt
/// ```
///
/// A top-level function taking plain values, matching `deriveAccountBalance`
/// and `deriveUnallocatedMoney`, so the arithmetic can be tested without a
/// database, a repository or a widget tree. [netPositionProvider] is a wrapper
/// over this and holds no arithmetic of its own; a second implementation behind
/// the provider would drift from this one, and the drift would be invisible
/// until the two screens reading it disagreed.
///
/// ## Why a credit limit is not an asset
///
/// Because it is the bank's money, offered - not the user's, held. A limit is
/// a standing permission to borrow, and exercising it creates a debt of exactly
/// the amount borrowed. It changes what the user *can* do, never what they
/// *have*.
///
/// Walk a card with a 50,000 limit through a purchase, against 1,000 in the
/// current account:
///
/// | event | cash | debt | headroom | net |
/// |---|---|---|---|---|
/// | card added, nothing spent | 1,000 | 0 | 50,000 | **1,000** |
/// | 2,000 goes on the card | 1,000 | 2,000 | 48,000 | **−1,000** |
/// | the card is paid off from the bank | −1,000 | 0 | 50,000 | **−1,000** |
///
/// Cash does not move on the middle row, because nothing left the bank. Net
/// falls by the 2,000, because the user now owes it. And paying the card off
/// moves money between the first two columns without changing the net at all,
/// which is the property that makes the figure worth reporting: settling a debt
/// is not getting poorer.
///
/// Had headroom been counted as cash, the first row would read 51,000 - and the
/// user would be invited to budget 50,000 of the bank's money. The second would
/// then read 49,000, so borrowing 2,000 would look like *losing* 2,000, and the
/// debt would be counted twice over.
///
/// ## Why the figures are kept apart rather than netted early
///
/// Each answers a different question, and only one of them is the answer to
/// "can I afford this?":
///
/// * [NetPosition.totalCash] is what can be spent today without borrowing. It
///   is the figure budgeting works from.
/// * [NetPosition.totalCreditDebt] is what is owed, and is the figure a
///   repayment reduces.
/// * [NetPosition.totalAvailableCredit] is what could still be borrowed. It
///   belongs on the card, next to its limit, and in no total the user could
///   read as their own money.
/// * [NetPosition.netPosition] is the long-run one - the only place the first
///   two are allowed to meet.
///
/// Collapsing any pair of them loses information nothing downstream can
/// recover. A user with 35,000 in the bank and 18,000 on cards is in a
/// materially different position from one with 17,000 and no cards, even though
/// the net is the same for both, and the difference is exactly the 18,000
/// falling due next month.
///
/// ## An overpaid card contributes zero debt, not negative debt
///
/// `Account.outstandingBalance` is clamped at zero, so a card in credit adds
/// nothing here. Unclamped, a 500 overpayment on one card would subtract from
/// another card's real debt and report the user as owing less than they do -
/// and the 500 is not cash either, since getting at it means asking the bank
/// for it back. The account's *class* decides which total a balance joins, not
/// its sign; `deriveUnallocatedMoney` applies the same rule for the same
/// reason.
///
/// ## An over-limit card contributes zero headroom, not negative headroom
///
/// The same shape of bug on the other projection, and closed the same way.
/// `Account.availableCredit` is clamped at zero per account, so a card 10,000
/// past its limit adds nothing to [NetPosition.totalAvailableCredit] instead of
/// taking 10,000 out of a different card's genuine room - or dragging the total
/// below zero outright, which "available credit: -E£10,000" then invited the
/// user to act on.
///
/// The clamp is on the account rather than on this sum on purpose. A floor
/// applied here would keep the total non-negative while still letting one
/// card's overage cancel another's headroom on the way in, so the total would
/// be wrong about a card that is perfectly fine and no caller reading a single
/// card would see the same arithmetic. Clamping per account is the only
/// version where the parts and the total agree.
///
/// What the clamp discards is the overage itself: no figure here says how far
/// past its limit a card is. That is `outstandingBalance > creditLimit` on the
/// card, and it belongs on the card next to its limit - `home_screen.dart`
/// renders it as its own labelled figure. It must not come back as a negative
/// term in a total.
///
/// ## A card with no limit on record still owes what it owes
///
/// `Account.creditLimit` is null both for asset accounts and for a card whose
/// limit the user never told us - including every card migrated from before the
/// column existed. Such a card contributes its full outstanding balance to the
/// debt total and nothing at all to the headroom total.
///
/// Nothing is substituted for the missing limit, in either direction: zero
/// would report a maxed-out card, and anything else invents a credit agreement.
/// A caller showing headroom must therefore treat it as "across the cards we
/// know the limit of", which is why it is reported separately from the figures
/// that are complete.
///
/// ## Foreign-currency accounts are skipped, not converted
///
/// Only accounts in [Currency.egp] are summed - the same rule, and the same
/// reason, as `deriveUnallocatedMoney`. `Money`'s operators throw on mismatched
/// currencies, so summing blind would crash the dashboard the moment somebody
/// added a USD account, and there is no exchange rate anywhere in this app to
/// convert one with.
///
/// Both sides are skipped alike. A USD card's debt is dropped along with a USD
/// account's balance, because dropping one and keeping the other would report a
/// net position wrong by the whole of the other - and understating both is the
/// only version of this that never overstates what the user has.
///
/// ## Null rather than zeros with nothing to sum
///
/// Following `deriveUnallocatedMoney`: a user who skipped the bank step during
/// onboarding holds an unknown amount, not nothing. "Net position E£0.00" is a
/// statement of fact about an empty wallet this app has never seen, and callers
/// must show nothing, or say the figures are unknown, rather than falling back
/// to zero.
///
/// "Nothing to sum" means no EGP account at all, of either class - so an empty
/// [activeAccounts] answers null, and so does a user whose only account is in
/// USD. An account that cannot be summed is not evidence of what its owner
/// holds.
///
/// ### Where this parts company with `deriveUnallocatedMoney`
///
/// That function answers null for a user whose only account is a credit card.
/// This one does not: it reports the debt, zero cash, and a negative net.
///
/// The two are answering different questions and carry different risks. The
/// pool is spent from - `BudgetCycleService._closeCycle` banks it, and the
/// envelope form warns against it - so it must refuse to guess at a cash figure
/// it has no evidence for. These figures only report, and a card *is* evidence:
/// the user told us about it. Suppressing the whole panel would hide the one
/// thing on file, which is the debt.
///
/// The zero cash on that panel is a real limitation rather than a claim, and
/// the same limitation every figure in this app has: it reports the accounts
/// the user has entered. Adding a bank account fixes it.
///
/// ## What the caller must pass
///
/// [activeAccounts] is not filtered for activity here, so a caller handing in
/// the wrong rows gets a wrong answer silently. It must already be filtered to
/// active accounts - `AccountRepository.getActive`, which is what
/// `activeAccountsProvider` calls. A closed card is not debt the user is
/// carrying, and a switched-off account is not money they are spending from.
NetPosition? deriveNetPosition({
  required List<Account> activeAccounts,
}) {
  // The currency filter runs before the emptiness test, so "no account to sum"
  // covers an all-foreign list as well as an empty one. See "Null rather than
  // zeros" above.
  final summable = activeAccounts
      .where((account) => account.currency == Currency.egp)
      .toList();
  if (summable.isEmpty) return null;

  var cashMinor = 0;
  var debtMinor = 0;
  var headroomMinor = 0;

  for (final account in summable) {
    // `== asset`, not `!isLiability`. The two agree on every value the enum
    // has today and part company on the next one: `!isLiability` *admits* an
    // unclassified third class into `totalCash`, which is the figure the user
    // reads as money they have and the cycle sweep pays real money out of.
    // Stated positively, a new class contributes to nothing until somebody
    // decides where it belongs. Same rule, same wording, as
    // `unallocated_money.dart` and the cash pager in `home_screen.dart` - and
    // it is what the doc block above has said all along: `totalCash` is the sum
    // over `class = asset`.
    if (account.accountClass == AccountClass.asset) {
      cashMinor += account.currentBalance.minorUnits;
      continue;
    }
    // Non-null for a liability, and already clamped at zero, so an overpaid
    // card adds nothing here and never joins the cash total above.
    debtMinor += account.outstandingBalance!.minorUnits;
    // Null when no limit is on record. Nothing is substituted for it.
    final available = account.availableCredit;
    if (available != null) headroomMinor += available.minorUnits;
  }

  return NetPosition(
    totalCash: Money.egp(cashMinor),
    totalCreditDebt: Money.egp(debtMinor),
    totalAvailableCredit: Money.egp(headroomMinor),
  );
}
