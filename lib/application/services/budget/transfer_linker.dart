import 'package:equatable/equatable.dart';

import '../../../domain/entities/transaction.dart';
import '../../../domain/enums/transaction_status.dart';
import '../../../domain/enums/transaction_type.dart';
import '../../../domain/value_objects/entity_id.dart';

/// How far apart two messages describing one movement are allowed to be.
///
/// A constant rather than a parameter, so there is one window and no caller can
/// widen it for a screen. Every rule this file applies is a defence against a
/// wrong link, and a caller-supplied window is the one that would be reached
/// for first when the linker "misses too many".
///
/// 72 hours because an inter-bank transfer in Egypt clears over a weekend: sent
/// Thursday evening, credited Sunday morning is routine, and a 24-hour window
/// would miss it entirely. Beyond three days the two messages stop being
/// evidence of each other and start being two things that happened in the same
/// week.
const transferMatchWindow = Duration(hours: 72);

/// Two rows that describe one movement of money, and the group id that says so.
///
/// [sentId] is the row on the account the money left; [receivedId] the row on
/// the account it reached. Which is which matters downstream:
/// [collapseTransferGroups] keeps the sending row, because that is the one the
/// single-row transfer model is written from - it names both ends.
class TransferLink extends Equatable {
  /// The value both rows' `transferGroupId` should be set to.
  final String groupId;

  /// The row on the account the money left.
  final TransactionId sentId;

  /// The row on the account the money arrived at.
  final TransactionId receivedId;

  const TransferLink({
    required this.groupId,
    required this.sentId,
    required this.receivedId,
  });

  @override
  List<Object?> get props => [groupId, sentId, receivedId];

  @override
  String toString() => 'TransferLink($groupId: $sentId -> $receivedId)';
}

/// The pairs of rows among [transactions] that are one movement described
/// twice, given the accounts the user owns.
///
/// A top-level function taking plain values, matching `deriveAccountBalance`,
/// `deriveUnallocatedMoney` and `deriveNetPosition`: no database, no
/// repository, so the judgement that decides whether two of the user's
/// transactions get merged can be tested on its own.
///
/// ## The problem
///
/// One transfer produces two SMS. CIB says E£5,000 left; QNB says E£5,000
/// arrived. Ingestion dedupes on `Transaction.sourceReferenceHash`, which
/// catches the same message read twice and cannot possibly catch these: they
/// are different text from different senders. So one movement lands as an
/// outflow and an unrelated inflow, and if the outgoing row names QNB as its
/// destination, QNB is credited twice - once by the transfer row that
/// `TransactionRepository.getAffectingAccount` returns for it, and once by its
/// own arrival row.
///
/// | rows | CIB | QNB |
/// |---|---|---|
/// | the movement | −5,000 | +5,000 |
/// | what two unlinked SMS produce | −5,000 | +10,000 |
/// | linked, and counted once | −5,000 | +5,000 |
///
/// ## The rule, and why every clause is a refusal
///
/// A pair is a candidate only if **all** of these hold:
///
/// 1. **One is a departure and the other an arrival.** A departure is a row
///    whose type's direction is [TransactionDirection.transfer] - money the app
///    already records as moving between the user's own accounts. An arrival is
///    a row whose direction is [TransactionDirection.inflow].
/// 2. **Equal amount and equal currency**, compared as minor units and currency
///    separately rather than through `Money ==`, so the currency clause is
///    stated rather than inherited. There is no exchange rate anywhere in this
///    app, so E£5,000.00 and $5,000.00 are not comparable amounts - they are
///    two numbers that happen to share a digit string.
/// 3. **Both accounts owned by the user, and different from each other.** A
///    transfer needs somewhere of the user's to go; a departure and an arrival
///    on one account are two movements, not one.
/// 4. **Dated within [transferMatchWindow] of each other**, in either
///    direction. Bank clocks disagree and SMS timestamps are minute-precision,
///    so the credit is regularly stamped before the debit.
///
/// ### Stricter than "one outflow, one inflow", on purpose
///
/// Clause 1 refuses an ordinary `purchase` as the departure, even though a
/// purchase is an outflow. A purchase is money paid to somebody else, and money
/// paid to somebody else has no second half among the user's accounts. Without
/// that refusal, a E£5,000 purchase on CIB and a E£5,000 salary into QNB two
/// days apart satisfy every other clause, and linking them would delete the
/// salary.
///
/// The mirror of it: the *arrival* side cannot be narrowed the same way. The
/// receiving bank says money arrived and says nothing about where from, so
/// ingestion has no type for it but `income`. A salary and a transfer-in are
/// the same row shape, which is exactly why the departure has to carry the
/// discrimination.
///
/// It is also why direction is read off [TransactionType.direction] rather than
/// off the sign of [Transaction.signedAmount]. `signedAmount` returns a neutral
/// row - an `adjustment`, or an `unknown` the parser could not read - unsigned
/// and therefore positive, so a sign test quietly treats both as arrivals.
///
/// ### A named destination is evidence, and must agree
///
/// When the departing row names a `transferToAccountId`, the arrival must be on
/// that very account. The sending bank told us where the money went; an arrival
/// somewhere else is not that money, however alike the two rows look.
///
/// That also settles ownership of the destination without a separate check: an
/// arrival is only ever on an owned account, so a departure naming an account
/// the user does not own can match nothing. Money sent to a person has no
/// second half here - see the `purchase` rule above, which is how such a
/// payment should have been typed in the first place.
///
/// A departure naming *nothing* is still eligible, and deliberately so. Most
/// outgoing SMS quote an account number this app cannot resolve to an
/// [AccountId], so requiring a destination would make the whole rule fire
/// almost never.
///
/// ### Rows that are out of the running before any of that
///
/// * **Already grouped.** A row whose `transferGroupId` is set has a partner.
///   Re-linking it would put one row in two groups, and every count that
///   collapses on the group would then disagree with every other.
/// * **Ignored.** The user has said the row is not theirs.
///   `deriveAccountBalance` drops ignored rows for the same reason, and folding
///   one into a transfer would bring it back through the other half.
///
/// Rows *needing review* are kept. Money that has moved has moved whether or
/// not it has been categorised, and the review inbox is the only place
/// two-sided transfers ever come from - a linker restricted to `confirmed`
/// rows would never see one.
///
/// ## Three candidates: refuse, do not choose
///
/// If a row could be paired with more than one other row, **every** pair
/// touching it is dropped and nothing is linked.
///
/// The alternative - pick the nearest in time - is a coin toss dressed as a
/// heuristic. SMS timestamps are minute-precision and the two banks' clocks are
/// not synchronised, so "nearest" can be decided by a difference of seconds
/// that means nothing, and the losing side of that toss is a real transaction
/// silently folded into another. The two failures are not comparable: a missed
/// link leaves two rows in the list that the user can merge by hand, and they
/// can see that they are there. A wrong link leaves nothing to see.
///
/// The refusal is scoped to the rows actually in contention, not to the whole
/// list. An unambiguous pair still links beside an ambiguous one; a linker that
/// gave up on everything the moment anything was contested would be useless on
/// a real inbox.
///
/// ## The group id is derived, not generated
///
/// It is built from the two transaction ids rather than from `Uuid.v4()`. So
/// this function is genuinely pure - the same rows give the same answer, in
/// tests and in production - running it twice over rows that were never
/// persisted cannot invent a second group for the same pair, and two different
/// pairs cannot land in one group.
///
/// ## What the caller must pass
///
/// [ownedAccountIds] must be every account the user has, including inactive
/// ones and credit cards. Passing only the active accounts would make a
/// transfer into an account the user has since switched off look like a payment
/// to a stranger, and the rows would be left unlinked - the safe direction, but
/// wrong.
///
/// [transactions] is not filtered for date or account here beyond the clauses
/// above, so a caller may pass whatever window of the ledger it likes. Passing
/// *fewer* rows than exist is the risk to understand: the ambiguity rule can
/// only refuse over candidates it can see, so a caller that hands in one
/// account's rows at a time would link pairs that a whole-ledger view would
/// have found contested. Pass every account's rows for the period.
List<TransferLink> deriveTransferLinks({
  required List<Transaction> transactions,
  required Set<AccountId> ownedAccountIds,
}) {
  final departures = <Transaction>[];
  final arrivals = <Transaction>[];

  for (final tx in transactions) {
    // A row with a partner is not looking for one. See "already grouped".
    if (tx.transferGroupId != null) continue;
    if (tx.status == TransactionStatus.ignored) continue;
    if (!ownedAccountIds.contains(tx.accountId)) continue;

    if (_isDeparture(tx)) {
      departures.add(tx);
    } else if (_isArrival(tx)) {
      arrivals.add(tx);
    }
  }

  final candidates = <TransferLink>[];
  for (final sent in departures) {
    for (final received in arrivals) {
      if (!_couldBeOneMovement(sent, received)) continue;
      candidates.add(TransferLink(
        groupId: _groupIdFor(sent.id, received.id),
        sentId: sent.id,
        receivedId: received.id,
      ));
    }
  }

  // Contested rows take every pair they appear in down with them, so a link
  // survives only where each of its two rows had exactly one way to be read.
  final appearances = <TransactionId, int>{};
  for (final candidate in candidates) {
    appearances.update(candidate.sentId, (n) => n + 1, ifAbsent: () => 1);
    appearances.update(candidate.receivedId, (n) => n + 1, ifAbsent: () => 1);
  }

  return candidates
      .where((candidate) =>
          appearances[candidate.sentId] == 1 &&
          appearances[candidate.receivedId] == 1)
      .toList();
}

/// [transactions] with the group id from each of [links] written onto both of
/// its rows.
///
/// Separate from [deriveTransferLinks] so that deciding and applying are two
/// steps: a caller can show the user what is about to be merged, or persist the
/// links, without this function having an opinion about either.
///
/// Order is preserved and no row is dropped - grouping a pair does not remove
/// it from the ledger, it only says the two rows are one movement. Dropping is
/// [collapseTransferGroups]'s job, and it is a separate decision because the
/// transaction *list* should still show both halves.
List<Transaction> applyTransferLinks({
  required List<Transaction> transactions,
  required List<TransferLink> links,
}) {
  final groupById = <TransactionId, String>{};
  for (final link in links) {
    groupById[link.sentId] = link.groupId;
    groupById[link.receivedId] = link.groupId;
  }

  return transactions.map((tx) {
    final groupId = groupById[tx.id];
    if (groupId == null) return tx;
    return tx.copyWith(transferGroupId: groupId);
  }).toList();
}

/// [transactions] with each transfer group reduced to the one row that stands
/// for it, so a total sums the movement once.
///
/// The survivor is the **departure**: the row on the account the money left. It
/// is the single-row transfer this app is built around - it names both ends, so
/// `deriveAccountBalance` still debits the source and credits the destination
/// through `TransactionRepository.getAffectingAccount`. The arrival row is the
/// second description of that same money, and it is the one that has to go.
///
/// A group with no departure among [transactions] keeps every row it has. That
/// happens when the departure was filtered out upstream, or deleted, and the
/// alternative - dropping the only row left - loses money silently. Counting
/// something twice is a visible error; losing it is not.
///
/// This is for *totals*. A transaction list should keep showing both halves,
/// because both messages really did arrive and a user looking for one of them
/// will look for it where their bank put it.
List<Transaction> collapseTransferGroups(List<Transaction> transactions) {
  final survivors = <String, TransactionId>{};
  for (final tx in transactions) {
    final groupId = tx.transferGroupId;
    if (groupId == null) continue;
    if (!_isDeparture(tx)) continue;
    // First rather than last, so the answer does not depend on input order if
    // a group ever holds two departures.
    survivors.putIfAbsent(groupId, () => tx.id);
  }

  return transactions.where((tx) {
    final groupId = tx.transferGroupId;
    if (groupId == null) return true;
    final survivor = survivors[groupId];
    if (survivor == null) return true;
    return tx.id == survivor;
  }).toList();
}

/// Whether [tx] is the row on the account money left.
///
/// [TransactionDirection.transfer] covers `transfer` and `atmWithdrawal`, the
/// two types this app writes from the sending account's point of view. Read off
/// the declared direction rather than off `signedAmount`, which reports neutral
/// types as positive, or off `isExpense`, which is *false* for `transfer`.
bool _isDeparture(Transaction tx) =>
    tx.transactionType.direction == TransactionDirection.transfer;

/// Whether [tx] is the row on the account money arrived at.
///
/// `income` and `refund`. Not a neutral `adjustment` or `unknown`: a row whose
/// direction the app could not determine is the last one that should be
/// silently merged into another.
bool _isArrival(Transaction tx) =>
    tx.transactionType.direction == TransactionDirection.inflow;

/// Whether [sent] and [received] can be the two halves of one movement.
///
/// Every clause is a reason to refuse. See the rule on [deriveTransferLinks].
bool _couldBeOneMovement(Transaction sent, Transaction received) {
  // A departure and an arrival on one account are two movements.
  if (sent.accountId == received.accountId) return false;

  // Currency first and separately from the amount, so "equal amount" cannot
  // quietly come to mean "equal minor units". Nothing here converts.
  if (sent.amount.currency != received.amount.currency) return false;
  if (sent.amount.minorUnits != received.amount.minorUnits) return false;

  // The sending bank named a destination: the arrival must be on it. Null names
  // nothing and rules nothing out.
  final destination = sent.transferToAccountId;
  if (destination != null && destination != received.accountId) return false;

  final gap = sent.transactionDate.difference(received.transactionDate).abs();
  return gap <= transferMatchWindow;
}

/// A group id for a pair, derived from the pair itself.
///
/// Departure first, arrival second - fixed by role, not by sorting the two
/// strings, because the roles are already decided by the time this is called
/// and an id that reads `left+arrived` is one a person can debug.
///
/// Derived rather than generated so that the same pair always gets the same
/// id: re-running the derivation over rows that were never persisted cannot
/// invent a second group for a pair it has already seen, and two different
/// pairs cannot collide.
String _groupIdFor(TransactionId departure, TransactionId arrival) =>
    '${departure.value}+${arrival.value}';
