import '../../../domain/entities/account.dart';
import '../../../domain/entities/transaction.dart';
import '../../../domain/enums/account_class.dart';
import '../../../domain/enums/transaction_status.dart';
import '../../../domain/repositories/account_repository.dart';
import '../../../domain/repositories/transaction_repository.dart';
import '../../../domain/value_objects/entity_id.dart';
import '../../../domain/value_objects/money.dart';
import 'opening_balance_window.dart';

/// Keeps `accounts.current_balance_minor` in step with the money recorded as
/// moving in and out of each account.
///
/// ## What was wrong before this existed
///
/// An account's balance was written once, at creation, from the opening balance
/// typed into the add-account form - and then only ever overwritten wholesale by
/// `MessageIngestionService`'s reconciliation, which set it to whatever balance
/// a bank message last quoted. Nothing else moved it. So a salary entered by
/// hand, a purchase, a cash withdrawal, an imported message from a bank that
/// quotes no balance: none of them changed the figure on Home. The opening
/// balance the user entered was, in practice, the only balance they ever saw.
///
/// This is the counterpart of `EnvelopeSpendSync` for accounts: any code path
/// that changes which transactions exist should call [sync] afterwards.
///
/// ## Derived, never accumulated
///
/// [deriveAccountBalance] recomputes the whole figure from the transaction rows
/// every time rather than adding a delta as each transaction arrives. That
/// choice is load-bearing, for the reasons the reconciliation it replaces was
/// written for:
///
/// * **Messages arrive out of order.** A backfill scan reads an SMS inbox
///   oldest-first, and a pasted or shared message can be months old.
/// * **Deltas accumulate error.** One missed message, one duplicate, one
///   misparsed amount, and an incremented balance is permanently skewed. A
///   recomputed one is corrected by the next sync.
/// * **Edits and deletions.** A transaction can be edited, re-categorised,
///   ignored or deleted, and an incremented balance has no way to unwind it.
class AccountBalanceSync {
  final AccountRepository _accountRepository;
  final TransactionRepository _transactionRepository;

  AccountBalanceSync({
    required AccountRepository accountRepository,
    required TransactionRepository transactionRepository,
  })  : _accountRepository = accountRepository,
        _transactionRepository = transactionRepository;

  /// Recomputes and stores the balance for a single account.
  ///
  /// Does nothing for an id that names no account, which is the "deleted while
  /// the sync was in flight" case rather than an error.
  Future<void> sync(AccountId id) async {
    final account = await _accountRepository.getById(id);
    if (account == null) return;

    final transactions = await _transactionRepository.getAffectingAccount(id);
    final balance = deriveAccountBalance(
      account: account,
      transactions: transactions,
    );

    // Compared before writing so an unchanged balance costs no write and no
    // stream emission: `updateBalance` notifies every account listener, and
    // this runs after every transaction on every account.
    if (balance == account.currentBalance) return;

    await _accountRepository.updateBalance(id, balance);
  }

  /// Recomputes the balance for several accounts.
  Future<void> syncAll(Iterable<AccountId> ids) async {
    for (final id in ids) {
      await sync(id);
    }
  }

  /// Recomputes the balance for every account there is.
  ///
  /// The blunt option, and the right one for the manual-entry paths in
  /// `TransactionActions`. A single transaction can move two accounts at once -
  /// a transfer, or an ATM withdrawal, which is one row that leaves a bank and
  /// arrives in the cash account - so a caller passing "the account this
  /// transaction is on" would be right about one of them and silently wrong
  /// about the other. There are a handful of accounts and two queries each, on
  /// a path the user drives by hand one transaction at a time.
  ///
  /// Ingestion does not use this: `MessageIngestionService` creates single-
  /// account rows only, and it creates them in bulk.
  Future<void> syncEvery() async {
    final accounts = await _accountRepository.getAll();
    await syncAll(accounts.map((account) => account.id));
  }
}

/// The balance [account] holds, given every transaction that touches it.
///
/// A top-level function taking plain values, so the arithmetic that decides what
/// the user sees on Home can be tested without a database or a repository.
///
/// ## Where the sum starts
///
/// From the newest transaction on this account whose *message stated a balance*
/// - the anchor - if there is one, and from [Account.openingBalance] otherwise.
/// Movements are then applied only for transactions after the anchor, because
/// the bank's stated balance already accounts for everything up to it.
///
/// That keeps the bank as the authority whenever the bank has spoken, which is
/// what the reconciliation this replaces got right: a figure quoted by CIB
/// beats any sum this app can compute over messages it may have missed. What it
/// adds is everything *since* - so a hand-entered purchase, or an import from a
/// message that quoted no balance, moves the figure instead of being invisible.
///
/// **Only an asset account is anchored.** A balance quoted on a credit card is
/// refused outright and the sum runs from the opening balance instead, because
/// a liability stores its balance negated and a quoted figure does not say
/// which of a card's several "balances" it names. See
/// [_newestReportedBalance], which is where that rule and its reasoning live.
///
/// A transaction sharing the anchor's exact timestamp is treated as already
/// included rather than applied on top. Bank SMS timestamps are minute-
/// precision, so ties are real; counting one twice would overstate the balance
/// until the next quoted balance arrived, whereas skipping one understates it
/// and is corrected by that same message.
///
/// ## What the opening balance already covers
///
/// [Account.openingBalanceDate] says which day [Account.openingBalance]
/// describes, and transactions dated before it are dropped rather than applied:
/// the figure the user typed already accounts for them. Without that, a user
/// who types today's balance and then lets a backfill scan read months of old
/// SMS watches the app subtract spending they had already paid for - every old
/// purchase counted twice, once inside the typed figure and once on top of it.
///
/// Dropped *before* the anchor is chosen, which is the load-bearing part. A
/// pre-opening message that quoted a balance is a stale figure from before the
/// user told us anything; letting it anchor would replace the balance they just
/// typed with a month-old one, and the anchor overrides everything before it, so
/// nothing later in the sum could recover from that.
///
/// A transaction dated exactly on the opening date is applied, unlike the
/// anchor tie above. What settles it is [Account.openingBalanceDate]'s own
/// wording - only transactions *before* the date are inside the figure - and
/// the fact that the two dates are different kinds of thing: an anchor is an
/// event with a minute-precision timestamp, so a row sharing it may well be the
/// movement the quote already reflects, whereas an opening date is a day, and a
/// row landing on its midnight is not a second sighting of anything.
///
/// Note what is *not* a reason, because it reads like one: that a skipped row
/// is the safer error. It is not. A later quoted balance overwrites the running
/// total wholesale, so it repairs a wrongly applied row exactly as completely as
/// a wrongly skipped one, and absent a later quote both persist. Recomputing
/// from the rows on every call is what makes that true - see "derived, never
/// accumulated" above. The consideration is symmetric and decides nothing here.
///
/// A null date means "beginning of time" and applies everything, which is what
/// every account created before v8 has on record - upgrading moves no balance
/// the user already trusts.
///
/// ## Live, and reached through the add-account form
///
/// The guard above fires for real now. The add-account form offers an opening
/// day, and `openingBalanceInstant` in `accounts_screen.dart` turns it into the
/// instant this reads: submission-time `DateTime.now()` when the user picked
/// today, midnight for any earlier day. That asymmetry is the whole point, and
/// it is what a bare date picker gets wrong. A picker hands back midnight, and
/// a purchase made at noon on the opening day is after midnight - so it would
/// be applied on top of a balance the user read off their banking app that
/// afternoon, which already included it. That is precisely the double-count
/// this section exists to kill, surviving in a one-day window; the
/// submission-time instant closes it, because the figure is typed at the moment
/// it is read. Midnight stays right for an earlier day, where the user is
/// stating what the account held at the *start* of it.
///
/// Two callers still pass nothing and are still "beginning of time":
/// `demo_data_seeder` and `AccountRepositoryImpl`. So is every account created
/// before v8 - see the paragraph above on why that reading is the safe one for
/// them.
///
/// ## Which rows count, and with which sign
///
/// * Ignored transactions are excluded entirely. The user has said the row is
///   not theirs - matching `EnvelopeSpendSync`, and matching the reconciliation
///   query's own `status != 'ignored'`.
/// * Rows *needing review* are included. An imported charge is real money that
///   has already left the account whether or not it has been categorised yet;
///   only the envelope it belongs to is in question.
/// * A row whose `accountId` is this account contributes
///   [Transaction.signedAmount] - negative for a purchase, fee or withdrawal,
///   positive for income or a refund.
/// * A row that merely names this account in `transferToAccountId` contributes
///   its amount as an inflow. That is the other half of a transfer or an ATM
///   withdrawal, which exists as a single row against the account the money
///   left.
/// * A row in a currency other than the account's is excluded entirely, and so
///   is a balance it quotes. There is no exchange rate in this app - see
///   `deriveUnallocatedMoney` - so a USD 60.00 charge on an EGP account
///   can be neither converted nor added, and adding its minor units regardless
///   moved the balance by E£ 60.00. Excluding it understates the balance until
///   the bank quotes one that accounts for it, which the anchor rule above then
///   adopts; that is the same trade the anchor already makes for a message this
///   app never saw.
Money deriveAccountBalance({
  required Account account,
  required List<Transaction> transactions,
}) {
  // Transactions predating the opening balance are already inside it. Applied
  // again they would double-count - the case a user hits the moment they let a
  // backfill scan read months of SMS after typing today's balance.
  //
  // Filtered before the anchor is chosen, so a stale pre-opening quoted balance
  // cannot become the anchor and overwrite the figure the user just typed.
  final live = _countingTowards(account, transactions);

  final anchor = _newestReportedBalance(live, account);

  var minorUnits = anchor == null
      ? account.openingBalance.minorUnits
      : anchor.reportedBalance!.minorUnits;

  for (final tx in live) {
    if (anchor != null && !tx.transactionDate.isAfter(anchor.transactionDate)) {
      continue;
    }
    minorUnits += _deltaFor(tx, account.id);
  }

  return Money.fromMinor(minorUnits, account.currency);
}

/// Whether a bank-quoted balance would supersede [account]'s opening figure.
///
/// Exists so a screen can warn before it lets a user restate an opening
/// balance that will change nothing they can see. On an asset account with
/// imported bank messages - the ordinary case - [deriveAccountBalance] starts
/// from the newest quoted balance and the opening figure never enters the sum
/// at all. A user who restates it, watches the balance sit exactly where it
/// was, and restates it again with a larger number is the outcome this is here
/// to prevent; silence is worse than the extra sentence.
///
/// Ask it of the account as it *would be* after the restatement, not as it is.
/// The opening date decides which rows are dropped before the anchor is chosen
/// - see [deriveAccountBalance] - so moving the date can move the answer, and a
/// warning computed against the old date can be wrong in either direction.
///
/// Always false for a liability, and that is [_newestReportedBalance]'s rule
/// rather than a second one written here: a card is never anchored, which is
/// exactly why its opening figure is the whole basis of its debt and why
/// restating it always bites.
bool isBalanceAnchored({
  required Account account,
  required List<Transaction> transactions,
}) {
  return _newestReportedBalance(
        _countingTowards(account, transactions),
        account,
      ) !=
      null;
}

/// The rows that count towards [account]'s balance at all.
///
/// One function rather than a filter copied into each caller, because the
/// order matters and is load-bearing: the pre-opening drop happens *before* an
/// anchor is chosen, so a stale quoted balance from before the user stated
/// their opening figure cannot become the anchor and overwrite it. See
/// [deriveAccountBalance], which explains each of the three tests.
///
/// The pre-opening test is [countsAfterOpeningBalance] rather than a `where`
/// written out here, because `EnvelopeSpendSync` and `InsightsService` apply
/// the same rule and are meant to agree with this one about which rows exist -
/// `deriveUnallocatedMoney` subtracts the envelope side from the account side,
/// so a second copy drifting would move money rather than a screen. The other
/// two tests stay local: they compare against *this account's* currency and
/// status, which is not what the other two callers mean by either.
///
/// [account] is deliberately the account being derived and not `tx.accountId`.
/// A transfer *into* this account is a row belonging to another one, and it is
/// this account's opening figure that would double-count it.
List<Transaction> _countingTowards(
  Account account,
  List<Transaction> transactions,
) {
  return transactions
      .where((tx) => tx.status != TransactionStatus.ignored)
      .where((tx) => tx.amount.currency == account.currency)
      .where((tx) => countsAfterOpeningBalance(account, tx))
      .toList();
}

/// The newest transaction on [account] that quoted a balance this account can
/// be anchored on, or null.
///
/// Deliberately restricted to rows whose own `accountId` matches: a transfer
/// into this account is a row belonging to another one, and the balance its
/// message quoted is that other account's, not this one's.
///
/// Restricted to balances quoted in the account's currency for the same reason:
/// a figure in another currency is not this account's balance, and adopting it
/// as the anchor would replace the whole balance with a number in the wrong
/// unit - the worst available outcome, because the anchor overrides every
/// movement before it.
///
/// ## Only an asset account is anchored at all
///
/// The class test comes first, and it is the one this function was missing.
/// [Account.currentBalance] is signed from the holder's point of view, so on a
/// liability the stored figure is *negative*: owing E£25,000 is -2,500,000.
/// A `reportedBalance` is a figure a bank message called a balance, and it is
/// stored exactly as the message stated it - unsigned, asset-shaped. Adopting
/// one on a card writes +450,000 where -2,500,000 belonged, and because
/// `outstandingBalance` is `max(0, -balance)` the debt does not merely shrink,
/// it clamps to zero: the card reports nothing owed and its whole limit
/// available, and `deriveNetPosition` drops the debt out of `totalCreditDebt`.
/// The anchor overrides everything before it, so no later row recovers it.
///
/// ### Why the figure cannot be reinterpreted instead of refused
///
/// The tempting repair is to negate it, or to read it as
/// `limit - availableCredit`, rather than to throw it away. Neither is sound,
/// because the word the message used does not say which quantity it names.
/// `CibPatterns.balancePattern` matches "balance", "bal", "available balance".
/// On a card that phrase is at least three different figures - the outstanding
/// statement balance (debt, so `-figure`), the available balance in the sense
/// of remaining headroom (so `-(limit - figure)`, and only computable when a
/// current limit is on record), and the ordinary asset balance of a prepaid or
/// wallet product that is card-shaped but holds the user's own money (so
/// `+figure`). The three disagree by the whole size of the debt, the message
/// carries no token that separates them, and picking one silently corrupts the
/// other two. There is no reading that is safe to guess.
///
/// A card figure that *is* interpretable already arrives by another route, and
/// that is the load-bearing half of this argument rather than a consolation.
/// `CibPatterns.availableLimitPattern` is kept apart from `balancePattern`
/// precisely so "Card available limit is EGP 77276.86" is never stored as a
/// balance; it reaches ingestion as `availableLimitMetadataKey`, which
/// `MessageIngestionService._impliedAccountClass` reads as *evidence the
/// account is a liability*. That same method reads `balanceAfter != null` as
/// evidence the account is an **asset**. So ingestion has already decided that
/// a quoted balance is an asset-shaped signal, and a `reportedBalance` sitting
/// on a liability account is by construction the case nothing labelled: a
/// resolution that picked the wrong account, or a figure transplanted onto this
/// one by a reclassification. In both readings the figure describes some other
/// account, which is the case the `accountId` test above already refuses.
///
/// Refusing costs the account its anchor and nothing else. The movements still
/// apply, the sum falls back to [Account.openingBalance] plus every row after
/// it, and the figure is understated-but-derivable rather than confidently
/// wrong - the same trade this function already makes for a balance quoted in
/// a currency it cannot convert.
///
/// Written as `!= AccountClass.asset` rather than `isLiability` on purpose: a
/// third class added later is not an asset, its sign convention would be
/// whatever that class decides, and it must not inherit the asset reading by
/// default. Same rule, same direction, as the cash totals in `net_position.dart`
/// and `unallocated_money.dart`.
Transaction? _newestReportedBalance(
  List<Transaction> transactions,
  Account account,
) {
  if (account.accountClass != AccountClass.asset) return null;

  Transaction? newest;
  for (final tx in transactions) {
    if (tx.accountId != account.id) continue;
    if (tx.reportedBalance == null) continue;
    if (tx.reportedBalance!.currency != account.currency) continue;
    if (newest == null || tx.transactionDate.isAfter(newest.transactionDate)) {
      newest = tx;
    }
  }
  return newest;
}

/// What [tx] does to [accountId]'s balance, in minor units.
int _deltaFor(Transaction tx, AccountId accountId) {
  if (tx.accountId == accountId) return tx.signedAmount.minorUnits;

  // Only reachable through `transfer_to_account_id` - see
  // `TransactionRepository.getAffectingAccount` - so this is the receiving end
  // of money that left somewhere else. `signedAmount` is negative for a
  // transfer because it is written from the sending account's point of view,
  // which is the opposite of what is wanted here.
  return tx.amount.minorUnits.abs();
}
