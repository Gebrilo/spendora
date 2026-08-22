import '../../../core/utils/arabic_digits.dart';
import '../../../domain/entities/parsed_transaction.dart';
import '../../../domain/entities/raw_financial_message.dart';
import '../../../domain/entities/transaction.dart';
import '../../../domain/enums/currency.dart';
import '../../../domain/repositories/account_repository.dart';
import '../../../domain/repositories/transaction_repository.dart';
import '../../../domain/value_objects/entity_id.dart';
import '../../../domain/value_objects/money.dart';
import '../budget/account_balance_sync.dart';
import '../budget/envelope_spend_sync.dart';
import '../parsing/bank_message_parser.dart';
import '../parsing/message_parser_registry.dart';
import 'message_source.dart';
import 'message_source_hash.dart';
import 'sms_inbox_reader.dart';

/// Corrects transactions that were imported with the wrong amount, by reading
/// their original messages again with the parser as it is now.
///
/// ## The rows this exists for
///
/// Until the currency fix, every amount pattern required an `EGP` token, so a
/// charge in another currency matched none of them and fell through to a generic
/// pattern that takes the first EGP figure *anywhere* in the message. On a
/// credit-card message that figure is the available limit: a USD 60.00 charge
/// was stored as EGP 148,300.00. Fixing the parser fixes every future import and
/// nothing already in the database, because no message body is kept - the
/// `transactions` table stores a hash of it, not the text.
///
/// The inbox still has the text, though, so the repair reads it again.
///
/// ## How a stored row is tied back to its message
///
/// By its hash, and exactly - not by matching on merchant and date, which two
/// genuine charges at one shop on one day would defeat.
///
/// `source_reference_hash` covers the bank, the sender, the date, the whole
/// message body **and the amount**. Every part but the amount is the same before
/// and after the fix, so for a given message the only unknown is which figure
/// the old parser took. That is enumerable: it took some number printed in the
/// body. So the repair tries each number the body contains as a candidate
/// amount, hashes the message as if that figure had been read, and looks the
/// hash up. A hit is proof, since only a row created from this very message with
/// that very amount can produce it.
///
/// The amount being inside the hash is what caused the duplicate-on-rescan
/// problem this repair also settles; it is also the thing that makes the repair
/// exact rather than a guess.
///
/// ## What it will not touch
///
/// * **A row whose amount is no longer the one it was imported with.** The hash
///   is not recomputed when a transaction is edited, so a row the user has
///   already corrected by hand still carries its original hash and would be
///   found here. Comparing the stored amount against the candidate that matched
///   tells the two apart, and a hand-corrected row is left exactly as the user
///   left it.
/// * **A message the parser now declines.** The candidate hashes need the
///   transaction date, which comes from the parse, so a message that no longer
///   yields one cannot be located at all. Reported as
///   [AmountRepairResult.declined] rather than passed over in silence.
/// * **Anything, on a platform with no SMS inbox.** There is nothing to read the
///   originals from, and [run] reports zero messages read.
/// * **A transaction imported from a pasted or shared message.** Those are not
///   in the inbox either, so their originals are gone. They have to be corrected
///   by hand, or the message shared in again - which, because the hash covers
///   the amount, imports a correct row rather than recognising the wrong one.
///
/// Amounts are corrected in place: the envelope, notes, status and category the
/// user chose are all kept, and only the figure that was wrong changes. The
/// hash is rewritten to the correct one at the same time, which is what stops
/// the next scan importing the message a second time.
class MisparsedAmountRepair {
  final MessageParserRegistry _parserRegistry;
  final TransactionRepository _transactionRepository;
  final EnvelopeSpendSync _envelopeSpendSync;
  final AccountBalanceSync _accountBalanceSync;

  MisparsedAmountRepair({
    required MessageParserRegistry parserRegistry,
    required TransactionRepository transactionRepository,
    required AccountRepository accountRepository,
    required EnvelopeSpendSync envelopeSpendSync,
  })  : _parserRegistry = parserRegistry,
        _transactionRepository = transactionRepository,
        _envelopeSpendSync = envelopeSpendSync,
        _accountBalanceSync = AccountBalanceSync(
          accountRepository: accountRepository,
          transactionRepository: transactionRepository,
        );

  /// How many candidate figures one message is worth trying.
  ///
  /// A bank message names a handful of numbers; a cap this far above that costs
  /// nothing on real messages and bounds the repository lookups for anything
  /// unexpected.
  static const _maxCandidatesPerMessage = 40;

  /// Reads the inbox and corrects every amount it can prove is wrong.
  ///
  /// The lookback deliberately defaults wider than a scan's: this runs once,
  /// by hand, to undo a bug that has been storing wrong figures for as long as
  /// the app has been importing them, so the window that matters is "how long
  /// has the user had this app" rather than "what is new".
  Future<AmountRepairResult> run(
    SmsInboxReader reader, {
    SmsScanConfig config = const SmsScanConfig(
      lookbackPeriod: Duration(days: 730),
      maxMessages: 2000,
    ),
    void Function(int examined, int total)? onProgress,
  }) async {
    final messages = (await reader.readBankMessages(
      senders: config.bankSenders,
      lookback: config.lookbackPeriod,
      limit: config.maxMessages,
    ))
        .map((sms) => sms.toRawMessage())
        .toList();

    return repairMessages(messages, onProgress: onProgress);
  }

  /// The repair itself, over messages a caller has already gathered.
  ///
  /// Split from [run] the same way `MessageIngestionService.processBatch` is
  /// split from `scanSmsInbox`, and for the same reason: everything here is
  /// decided by the message text and the stored rows, so it should be provable
  /// without an SMS inbox to read from.
  Future<AmountRepairResult> repairMessages(
    List<RawFinancialMessage> messages, {
    void Function(int examined, int total)? onProgress,
  }) async {
    var repaired = 0;
    var alreadyCorrect = 0;
    var declined = 0;
    var editedByHand = 0;
    var unimported = 0;

    // Collected and synced once at the end rather than per row: several repairs
    // routinely land on one account, and both syncs recompute a whole figure
    // from scratch, so repeating them per transaction would be the same answer
    // computed again.
    final accounts = <AccountId>{};
    final envelopes = <EnvelopeId>{};

    for (var i = 0; i < messages.length; i++) {
      onProgress?.call(i, messages.length);
      final message = messages[i];

      final parser = _parserRegistry.findParser(message);
      if (parser == null) continue;

      final result = parser.parse(message);
      if (result is! ParseSuccess) {
        declined++;
        continue;
      }
      final correct = result.transaction;

      if (await _transactionRepository.findByHash(correct.sourceHash) != null) {
        alreadyCorrect++;
        continue;
      }

      final stale = await _findStaleRow(parser, message, correct);
      if (stale == null) {
        // No stored row under any reading of this message's amount, so it was
        // never imported. A scan will bring it in, correctly.
        unimported++;
        continue;
      }

      if (stale.row.amount != stale.importedAs) {
        editedByHand++;
        continue;
      }

      await _transactionRepository.update(stale.row.copyWith(
        amount: correct.amount,
        // Only when the message states one: `copyWith` cannot write a null, so
        // a row that has a stored balance and a re-read that finds none keeps
        // the old figure. It is the same message, so the two disagree only if
        // the balance pattern changed too, and `AccountBalanceSync` ignores a
        // balance in the wrong currency either way.
        reportedBalance: correct.balanceAfter,
        // The point of the whole pass: with the correct hash stored, the next
        // scan recognises this message as already imported instead of adding a
        // second, correct row beside this one.
        sourceReferenceHash: correct.sourceHash,
      ));

      repaired++;

      // Both ends of the row, not just the account it belongs to. A transfer or
      // an ATM withdrawal is a single row that moves two balances, so syncing
      // only `accountId` would leave the other one carrying the wrong figure -
      // the trap `AccountBalanceSync.syncEvery` exists to warn about.
      accounts.add(stale.row.accountId);
      final transferTo = stale.row.transferToAccountId;
      if (transferTo != null) accounts.add(transferTo);

      final envelopeId = stale.row.envelopeId;
      if (envelopeId != null) envelopes.add(envelopeId);
    }

    // Envelopes before accounts, matching the order ingestion writes them in.
    await _envelopeSpendSync.syncAll(envelopes);
    await _accountBalanceSync.syncAll(accounts);

    onProgress?.call(messages.length, messages.length);

    return AmountRepairResult(
      messagesRead: messages.length,
      repaired: repaired,
      alreadyCorrect: alreadyCorrect,
      unimported: unimported,
      editedByHand: editedByHand,
      declined: declined,
    );
  }

  /// The row [message] was imported as, when that is not what it should be.
  Future<_StaleRow?> _findStaleRow(
    BankMessageParser parser,
    RawFinancialMessage message,
    ParsedTransaction correct,
  ) async {
    for (final candidate in _candidateAmounts(message, correct.amount)) {
      final hash = MessageSourceHash.of(
        bankId: parser.bankId,
        message: message,
        amount: candidate,
        transactionDate: correct.transactionDate,
      );

      final row = await _transactionRepository.findByHash(hash);
      if (row != null) return _StaleRow(row: row, importedAs: candidate);
    }
    return null;
  }

  /// Every figure printed in [message], as an EGP amount, except [correct].
  ///
  /// EGP and nothing else, because the parser this repairs hardcoded EGP for
  /// whichever pattern matched - that being the bug. A candidate is a guess
  /// about what the old parser read; the hash lookup is what turns a guess into
  /// a fact, so an over-wide list costs lookups and cannot cause a wrong repair.
  ///
  /// Digits are translated out of Arabic-Indic first, exactly as the parser does
  /// before its own patterns run: a message whose figures the old parser read
  /// through that translation must have its candidates read the same way.
  static Iterable<Money> _candidateAmounts(
    RawFinancialMessage message,
    Money correct,
  ) {
    final body = ArabicDigits.toAscii(message.body);
    final seen = <int>{correct.minorUnits};
    final candidates = <Money>[];

    for (final match in _figurePattern.allMatches(body)) {
      if (candidates.length >= _maxCandidatesPerMessage) break;

      final value = double.tryParse(match.group(0)!.replaceAll(',', ''));
      if (value == null) continue;

      final amount = Money.fromMajor(value, Currency.egp);
      if (seen.add(amount.minorUnits)) candidates.add(amount);
    }

    return candidates;
  }

  /// A run of digits, with optional thousands separators and decimals - the
  /// shape every amount pattern in `CibPatterns` captures.
  static final _figurePattern = RegExp(r'\d[\d,]*(?:\.\d+)?');
}

/// A stored row, and the amount it was imported holding.
class _StaleRow {
  const _StaleRow({required this.row, required this.importedAs});

  final Transaction row;

  /// The figure whose hash matched, i.e. what the old parser read as the amount.
  final Money importedAs;
}

/// What a repair pass did.
class AmountRepairResult {
  const AmountRepairResult({
    required this.messagesRead,
    required this.repaired,
    required this.alreadyCorrect,
    required this.unimported,
    required this.editedByHand,
    required this.declined,
  });

  /// Messages read out of the inbox, whether or not any parser claimed them.
  final int messagesRead;

  /// Rows whose amount was corrected.
  final int repaired;

  /// Messages already stored with the amount the parser reads today.
  final int alreadyCorrect;

  /// Messages with no stored row at all. A scan will import them.
  final int unimported;

  /// Rows found, but holding an amount nobody imported - so someone changed it
  /// by hand, and it is theirs to keep.
  final int editedByHand;

  /// Messages the parser no longer reads as a transaction, and which therefore
  /// cannot be located. See the class dartdoc.
  final int declined;

  /// Whether anything changed.
  bool get changedAnything => repaired > 0;

  @override
  String toString() =>
      'AmountRepairResult(read: $messagesRead, repaired: $repaired, '
      'alreadyCorrect: $alreadyCorrect, unimported: $unimported, '
      'editedByHand: $editedByHand, declined: $declined)';
}
