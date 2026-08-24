import 'dart:async';

import '../../../core/constants/transaction_labels.dart';
import '../../../domain/entities/account.dart';
import '../../../domain/entities/budget_period.dart';
import '../../../domain/entities/parsed_transaction.dart';
import '../../../domain/entities/raw_financial_message.dart';
import '../../../domain/entities/transaction.dart';
import '../../../domain/enums/account_class.dart';
import '../../../domain/enums/transaction_status.dart';
import '../../../domain/enums/transaction_type.dart';
import '../../../domain/repositories/account_repository.dart';
import '../../../domain/repositories/budget_period_repository.dart';
import '../../../domain/repositories/card_repository.dart';
import '../../../domain/repositories/transaction_repository.dart';
import '../../../domain/value_objects/entity_id.dart';
import '../budget/account_balance_sync.dart';
import '../budget/budget_cycle_service.dart';
import '../budget/envelope_spend_sync.dart';
import '../budget/transfer_linker.dart';
import '../categorization/categorization_engine.dart';
import '../parsing/bank_message_parser.dart';
import '../parsing/message_parser_registry.dart';
import 'message_source.dart';
import 'sms_inbox_reader.dart';

/// The `ParsedTransaction.metadata` key a parser puts an available credit
/// limit under.
///
/// Declared here because this is where it is *read*: the figure is the only
/// thing in an SMS body that says the message is about borrowed money rather
/// than money held, and [MessageIngestionService._impliedAccountClass] routes
/// on it. The parser writes the same string as a literal, and the two are held
/// together by `account_resolution_test.dart` rather than by the compiler -
/// the same arrangement `AccountClass.wireName` has with the v8 migration, and
/// for a weaker version of the same reason: a parser and its consumer are free
/// to be edited apart, and a silent rename here would not fail to compile. It
/// would just quietly start filing credit-card charges against current
/// accounts again.
const availableLimitMetadataKey = 'available_limit';

/// Which account an imported message belongs to, and whether that was actually
/// determined or merely defaulted.
///
/// The second half is the point. Returning a bare [Account] left the caller
/// unable to tell "this is the card the message named" from "this is the first
/// row in the list", so the pipeline stored both with the same confidence.
/// Carrying the distinction is what lets an unplaceable message be flagged
/// [TransactionStatus.needsReview] instead of posted as fact.
class _AccountResolution {
  /// Where the transaction is filed either way - an unresolved message still
  /// has to become a row, or there is nothing for the user to review.
  final Account account;

  /// Whether [account] was identified from the message, rather than defaulted.
  final bool isResolved;

  const _AccountResolution.resolved(this.account) : isResolved = true;

  const _AccountResolution.unresolved(this.account) : isResolved = false;
}

/// Service that orchestrates the message ingestion pipeline.
///
/// Flow: RawMessage → Parse → Categorize → Store
///
/// Events worth telling the user about leave through injected callbacks -
/// [onSalaryDetected] here, `EnvelopeSpendSync.onAlert` for budget thresholds -
/// so this service keeps no dependency on the notification subsystem. Whether
/// a notification is sent at all, and whether its body may name amounts (see
/// the `genericNotifications` privacy preference), is the wiring caller's
/// decision, not the pipeline's.
class MessageIngestionService {
  final MessageParserRegistry _parserRegistry;
  final CategorizationEngine _categorizationEngine;
  final TransactionRepository _transactionRepository;
  final AccountRepository _accountRepository;
  final BudgetPeriodRepository _budgetPeriodRepository;
  final CardRepository? _cardRepository;
  final EnvelopeSpendSync _envelopeSpendSync;

  /// Brings the account's balance up to date after a transaction is stored.
  ///
  /// Built here from the two repositories this service already holds rather
  /// than injected, because there is nothing about it for a caller to decide:
  /// it takes no callbacks and applies no policy, unlike [EnvelopeSpendSync],
  /// whose alert delivery the wiring caller owns.
  final AccountBalanceSync _accountBalanceSync;

  /// Keeps the budget on the user's cycle before a transaction is filed.
  ///
  /// Optional so that a caller with no cycle service still ingests - the
  /// transaction lands, categorised against whichever period is flagged current.
  /// Supplying it is what makes an import arriving *after* a cycle boundary file
  /// against the new period rather than the expired one, which matters most on
  /// the path that has no UI: the background sweep can be the first thing to run
  /// after the cycle day passes, at an hour when nothing has read a provider.
  final BudgetCycleService? _budgetCycle;

  /// Called when an ingested message is classified as salary and a new
  /// transaction was created for it.
  ///
  /// Fires after the transaction is stored, and only on the path past the
  /// duplicate check, so re-scanning an inbox does not re-announce a salary it
  /// has already ingested: the source hash covers the message body, amount,
  /// sender and date, so the second sighting of one SMS returns
  /// [IngestionDuplicate] before this is reached.
  ///
  /// That guarantee is per *message*, not per payday. A bank that sends two
  /// differently worded messages for one credit hashes them differently and
  /// fires this twice, so a caller that must announce a payday at most once
  /// still needs its own idempotency, keyed on the pay period rather than on
  /// the message.
  ///
  /// Exceptions thrown here are swallowed, matching
  /// `EnvelopeSpendSync.onAlert`: delivering a notification is a side effect of
  /// saving a transaction, never a reason to fail one.
  final Future<void> Function(ParsedTransaction parsed)? onSalaryDetected;

  /// Minimum confidence required to auto-confirm on the strength of
  /// categorization alone.
  ///
  /// Not the only thing that confirms: [_determineStatus] confirms income
  /// outright, whatever this says. Cross-referenced from
  /// `CategorizationEngine._defaultRuleConfidence`, which sits deliberately
  /// under it, so keep the two readings in step.
  static const autoConfirmThreshold = 0.90;

  MessageIngestionService({
    required MessageParserRegistry parserRegistry,
    required CategorizationEngine categorizationEngine,
    required TransactionRepository transactionRepository,
    required AccountRepository accountRepository,
    required BudgetPeriodRepository budgetPeriodRepository,
    required EnvelopeSpendSync envelopeSpendSync,
    CardRepository? cardRepository,
    BudgetCycleService? budgetCycle,
    this.onSalaryDetected,
  })  : _parserRegistry = parserRegistry,
        _categorizationEngine = categorizationEngine,
        _transactionRepository = transactionRepository,
        _accountRepository = accountRepository,
        _budgetPeriodRepository = budgetPeriodRepository,
        _cardRepository = cardRepository,
        _envelopeSpendSync = envelopeSpendSync,
        _budgetCycle = budgetCycle,
        _accountBalanceSync = AccountBalanceSync(
          accountRepository: accountRepository,
          transactionRepository: transactionRepository,
        );

  /// Processes a single raw message through the ingestion pipeline.
  ///
  /// Deliberately does **not** look for the other half of a transfer. Two banks
  /// describing one movement send two messages, and the rule that decides
  /// whether two rows are that movement can only refuse over candidates it can
  /// see - see [deriveTransferLinks] and [_linkTwoSidedTransfers]. Running it
  /// here, over the one row just written, would be running it over the smallest
  /// possible view of the ledger: every pair would look unique because the row
  /// that contests it had not been imported yet. Linking is a batch's job.
  Future<IngestionResult> processMessage(RawFinancialMessage message) async {
    final (result, _) = await _ingest(message);
    return result;
  }

  /// [processMessage], plus the row it created.
  ///
  /// The row is what [processBatch] needs and no caller outside this class has
  /// any use for, so it is carried on a private return rather than added to
  /// [IngestionSuccess] - which is a *report*, and one that already travels as
  /// far as the import screen and the background scan's notification.
  Future<(IngestionResult, Transaction?)> _ingest(
    RawFinancialMessage message,
  ) async {
    // Step 1: Parse the message
    final parseResult = _parserRegistry.parseMessage(message);

    if (parseResult is ParseSkipped) {
      return (
        IngestionSkipped(parseResult.failure.message ?? 'Message skipped'),
        null,
      );
    }

    final success = parseResult as ParseSuccess;
    final parsed = success.transaction;

    // Step 2: Check for duplicates
    final existingId = await _checkDuplicate(parsed);
    if (existingId != null) {
      return (IngestionDuplicate(existingId), null);
    }

    // Step 3: Advance the budget, then categorize the transaction against the
    // period **its own date** falls in.
    //
    // The advance is unconditional and comes first: `ensureCurrentPeriod` is the
    // only thing in the app that crosses a cycle boundary, and the background
    // sweep can be the first code to run after the cycle day passes, at an hour
    // when nothing has read a provider. It is idempotent, so ingesting a hundred
    // messages advances the budget once.
    //
    // What it does *not* decide any more is where the row is filed. This used to
    // categorize against the current period whatever date the message carried,
    // and the first sweep after install reads ninety days of SMS by default -
    // so a quarter of a year of old purchases was spent out of *this month's*
    // envelopes. See `envelope_period_scope.dart`.
    final currentPeriod = _budgetCycle != null
        ? await _budgetCycle.ensureCurrentPeriod()
        : await _budgetPeriodRepository.getCurrent();
    final period = await _periodFor(parsed.transactionDate, currentPeriod);
    final categorization = await _categorizationEngine.categorize(
      parsed.merchantRaw ?? '',
      period?.id,
    );

    // Step 4: Work out which account this touched, then what status the row
    // gets. The order is load-bearing: an account nobody could identify sends
    // the row to review whatever the categorization engine made of the
    // merchant, and whatever [_determineStatus] would otherwise say - see
    // [_AccountResolution].
    final resolution = await _resolveAccount(parsed);
    final account = resolution.account;
    final status = !resolution.isResolved
        ? TransactionStatus.needsReview
        : period == null
            ? TransactionStatus.confirmed
            : _determineStatus(categorization.confidence, parsed.type);

    // Step 5: Create and store the transaction
    final transaction = _createTransaction(
      parsed: parsed,
      accountId: account.id,
      envelopeId: categorization.envelopeId,
      merchantNormalized: categorization.merchantNormalized,
      status: status,
    );

    await _transactionRepository.create(transaction);

    // Step 6: Announce a salary credit, before the envelope sync below rather
    // than after it. The announcement has to follow the create - the habit loop
    // it drives is meaningless without a stored transaction - but it must not
    // sit behind further repository work that can throw: EnvelopeSpendSync.sync
    // lets its writes propagate, and a failure there would leave the salary
    // saved but silently never announced.
    await _notifySalaryDetected(success);

    // Step 7: Keep the envelope's spent amount in step with its transactions.
    final envelopeId = transaction.envelopeId;
    if (envelopeId != null) {
      await _envelopeSpendSync.sync(envelopeId);
    }

    // Step 8: Bring the account's balance up to date.
    await _accountBalanceSync.sync(account.id);

    return (
      IngestionSuccess(
        transactionId: transaction.id.value,
        description: _formatDescription(parsed),
        needsReview: status == TransactionStatus.needsReview,
      ),
      transaction,
    );
  }

  /// Processes multiple messages in batch.
  ///
  /// Returns statistics about the batch operation.
  ///
  /// This is also where the two halves of an inter-bank transfer are joined -
  /// once, after every message has landed, rather than message by message. See
  /// [_linkTwoSidedTransfers].
  Future<BatchIngestionResult> processBatch(
    List<RawFinancialMessage> messages, {
    void Function(int processed, int total)? onProgress,
  }) async {
    final startTime = DateTime.now();
    var successful = 0;
    var skipped = 0;
    var duplicates = 0;
    var failed = 0;
    var needsReview = 0;
    final errors = <String>[];
    final imported = <Transaction>[];

    for (var i = 0; i < messages.length; i++) {
      try {
        final (result, created) = await _ingest(messages[i]);

        switch (result) {
          case IngestionSuccess():
            successful++;
            if (result.needsReview) needsReview++;
            if (created != null) imported.add(created);
          case IngestionSkipped():
            skipped++;
          case IngestionDuplicate():
            duplicates++;
          case IngestionFailed():
            failed++;
            errors.add(result.error);
        }
      } catch (e) {
        failed++;
        errors.add(e.toString());
      }

      onProgress?.call(i + 1, messages.length);
    }

    try {
      await _linkTwoSidedTransfers(imported);
    } catch (e) {
      // Reported, not counted as a failure, and never rethrown. Every message
      // that got this far is already stored; linking only annotates rows that
      // are correct without it, and the failure mode of not running is two
      // rows the user can still see and merge by hand. Turning that into a
      // failed batch would offer a retry that would re-scan an inbox to fix
      // something no message was wrong about.
      errors.add('Transfer linking failed: $e');
    }

    final duration = DateTime.now().difference(startTime);

    return BatchIngestionResult(
      totalProcessed: messages.length,
      successful: successful,
      skipped: skipped,
      duplicates: duplicates,
      failed: failed,
      needsReview: needsReview,
      errors: errors,
      duration: duration,
    );
  }

  /// Records which of the rows just imported are the two halves of one
  /// movement, by writing a shared `transferGroupId` onto both.
  ///
  /// ## Why this is a batch's job and not a message's
  ///
  /// One transfer produces two SMS - the sending bank's and the receiving
  /// bank's - and `sourceReferenceHash` cannot dedupe them, because they are
  /// different text from different senders. [deriveTransferLinks] is what
  /// recognises the pair, and its central safeguard is that a row with more
  /// than one possible partner is left alone. That safeguard is only as good as
  /// the view it is given: over one row at a time every pair looks unique,
  /// because the row that would have contested it has not been imported yet.
  /// So this runs once, after the whole batch, over every account's rows for
  /// the period - which is what [deriveTransferLinks] asks its callers for in
  /// as many words.
  ///
  /// ## The view it is given
  ///
  /// Every row in the ledger dated within [transferMatchWindow] of the batch's
  /// own span, from *all* accounts, not just the ones this batch touched. The
  /// window is the linker's own, so widening the query by it is exactly enough
  /// to see every row a link could reach and no more; a row further away than
  /// that could not be linked, and could not contest a link either.
  ///
  /// [ownedAccountIds] comes from `getAll`, not `getActive`: an account the
  /// user has since switched off still owns the money that arrived in it, and
  /// passing only the active ones would make a transfer into it look like a
  /// payment to a stranger.
  ///
  /// ## What it writes
  ///
  /// Group ids, on both rows of a pair, and nothing else. Both messages really
  /// did arrive, so both rows stay in the ledger and the transaction list goes
  /// on showing them; `collapseTransferGroups` is for *totals*, and deciding a
  /// total is not ingestion's business. No row is deleted, merged or
  /// re-categorised here.
  ///
  /// Only links with a freshly imported row on at least one side are written.
  /// A pair that was already sitting in the ledger, both halves imported by
  /// some earlier scan, is left as it is: joining it would be an unrelated
  /// import silently rewriting history the user has already looked at. Note
  /// what this filter is *not* allowed to do - it runs after
  /// [deriveTransferLinks] has counted candidates over the full view, so it can
  /// only ever drop links, never promote a contested pair into an uncontested
  /// one.
  ///
  /// Rows that already carry a group id are skipped by the linker itself, so a
  /// batch cannot put one row in two groups.
  Future<void> _linkTwoSidedTransfers(List<Transaction> imported) async {
    if (imported.isEmpty) return;

    var earliest = imported.first.transactionDate;
    var latest = earliest;
    for (final transaction in imported) {
      final date = transaction.transactionDate;
      if (date.isBefore(earliest)) earliest = date;
      if (date.isAfter(latest)) latest = date;
    }

    // Keyed by id so the freshly written rows cannot appear twice - once as
    // returned by the query and once as held here - which would make every
    // pair look contested and quietly turn linking off altogether.
    final ledger = <TransactionId, Transaction>{
      for (final transaction in await _transactionRepository.getByDateRange(
        earliest.subtract(transferMatchWindow),
        latest.add(transferMatchWindow),
      ))
        transaction.id: transaction,
    };
    for (final transaction in imported) {
      ledger.putIfAbsent(transaction.id, () => transaction);
    }

    final accounts = await _accountRepository.getAll();
    final rows = ledger.values.toList();
    final links = deriveTransferLinks(
      transactions: rows,
      ownedAccountIds: {for (final account in accounts) account.id},
    );

    final importedIds = {for (final transaction in imported) transaction.id};
    final fresh = links
        .where((link) =>
            importedIds.contains(link.sentId) ||
            importedIds.contains(link.receivedId))
        .toList();
    if (fresh.isEmpty) return;

    final grouped = <TransactionId>{
      for (final link in fresh) ...[link.sentId, link.receivedId],
    };
    for (final transaction in applyTransferLinks(
      transactions: rows,
      links: fresh,
    )) {
      if (!grouped.contains(transaction.id)) continue;
      await _transactionRepository.update(transaction);
    }
  }

  /// Scans SMS inbox and processes bank messages.
  Future<SmsScanResult> scanSmsInbox(
    SmsInboxReader reader, {
    SmsScanConfig config = const SmsScanConfig(),
    void Function(int processed, int total)? onProgress,
  }) async {
    final startTime = DateTime.now();

    // Read messages from inbox
    final smsMessages = await reader.readBankMessages(
      senders: config.bankSenders,
      lookback: config.lookbackPeriod,
      limit: config.maxMessages,
    );

    // Convert to raw financial messages
    final rawMessages = smsMessages.map((sms) => sms.toRawMessage()).toList();

    // Process in batch
    final batchResult = await processBatch(rawMessages, onProgress: onProgress);

    final duration = DateTime.now().difference(startTime);

    return SmsScanResult(
      totalScanned: smsMessages.length,
      matched: rawMessages.length,
      processed: batchResult.successful,
      skipped: batchResult.skipped,
      duplicates: batchResult.duplicates,
      failed: batchResult.failed,
      needsReview: batchResult.needsReview,
      errors: batchResult.errors,
      duration: duration,
    );
  }

  /// Invokes [onSalaryDetected] when the parsed message was a salary credit.
  ///
  /// Reads the classification the parser already decided on rather than
  /// re-deriving it from the message body: a parser must classify a message to
  /// know how to parse it, so recomputing here would be a second source of
  /// truth for one fact, free to drift from the parser's answer.
  Future<void> _notifySalaryDetected(ParseSuccess success) async {
    final callback = onSalaryDetected;
    if (callback == null) return;
    if (success.classification != MessageClassification.salary) return;

    try {
      await callback(success.transaction);
    } catch (_) {
      // Deliberately swallowed: see [onSalaryDetected]. The transaction is
      // already stored and must still be reported as ingested; the caller owns
      // delivery and its own error reporting.
    }
  }

  /// Checks if a parsed transaction is a duplicate.
  ///
  /// Returns the existing transaction ID if duplicate, null otherwise.
  Future<String?> _checkDuplicate(ParsedTransaction parsed) async {
    final existing = await _transactionRepository.findByHash(parsed.sourceHash);

    return existing?.id.value;
  }

  /// The budget period containing [date], or null when the user has none.
  ///
  /// [currentPeriod] is passed in rather than re-read, and checked first,
  /// because it is the answer for almost every message: banks send SMS about
  /// purchases as they happen. Only a back-dated row costs the [getByDate]
  /// round-trip, which is what keeps a ninety-day batch import from adding a
  /// query per recent message.
  ///
  /// ## Null is the honest answer, and nothing is fabricated to avoid it
  ///
  /// A message dated before the user's budget history begins - which every
  /// message in the first sweep after install can be - falls in no period. The
  /// tempting repair is to create one, and it must not be taken: a period
  /// created retroactively has no allocations, because the user never set any,
  /// so every envelope in it would render as massively overspent. Inventing
  /// allocations instead would be worse still, since the app would then be
  /// asserting a budget the user never had.
  ///
  /// So the row is stored with no envelope. It still counts towards the account
  /// balance, which is correct and is where the money actually went, and the
  /// user can assign it deliberately later.
  Future<BudgetPeriod?> _periodFor(
    DateTime date,
    BudgetPeriod currentPeriod,
  ) async {
    if (currentPeriod.containsDate(date)) return currentPeriod;
    return _budgetPeriodRepository.getByDate(date);
  }

  /// Determines transaction status from categorization confidence and type.
  ///
  /// Income is confirmed regardless of confidence. `CibMessageParser`
  /// hardcodes `merchantRaw: 'Salary'`, so the engine is called with a real
  /// name rather than an empty one - and `categorize('Salary')` still matches
  /// nothing at any of its five levels (user rules, learned rules, built-in
  /// rules, the shipped merchant table, the heuristic) and falls through to
  /// confidence 0.0 with no envelope. There is no envelope a salary *should*
  /// match, so that is the right answer from the engine and the wrong one to
  /// act on here.
  ///
  /// And the flag could not be cleared. The review inbox offers exactly two
  /// actions, "Categorize" and "Ignore"; for income both are wrong, and the
  /// second is actively harmful - `deriveAccountBalance` skips ignored rows,
  /// so ignoring a salary to silence it silently drops it out of the account
  /// balance. Left as it was, the review queue gained one permanent entry
  /// every month that the user was invited to clear destructively.
  ///
  /// This also settles a disagreement between the two income paths:
  /// `TransactionActions.addIncome` has always hardcoded
  /// [TransactionStatus.confirmed], so SMS was the only income path producing
  /// review items at all.
  ///
  /// Money arriving as an incoming transfer is confirmed too, and by the same
  /// rule rather than by accident: `CibMessageParser._parseIncomingTransfer`
  /// also returns [TransactionType.income]. That was put to the user and
  /// decided, not inherited - it raises the bank balance, needs no envelope,
  /// and flows to savings while unallocated, exactly as a salary does. One
  /// rule for all money arriving.
  ///
  /// Not every inflow, though. A refund *does* want an envelope -
  /// `EnvelopeSpendSync` subtracts it to give that budget back - so an
  /// uncategorised refund is correctly flagged, and [TransactionType.refund]
  /// is deliberately not matched here even though its direction is inflow.
  /// ATM withdrawals and *outgoing* transfers keep their own types and are
  /// untouched: what review means for the cash side of a withdrawal has not
  /// been decided, and deciding it by widening this predicate would be
  /// deciding it by accident.
  /// Not consulted when the row falls in no period at all - see [_periodFor].
  /// Such a row is confirmed uncategorised instead, and the reason is volume:
  /// this would answer `needsReview` for every one of them, because a
  /// categorization that had no envelopes to choose from scores zero, and the
  /// first sweep after install would put ninety days of purchases in the review
  /// inbox at once. Review means "your decision files this correctly"; for a row
  /// predating the budget there is no correct filing to be had, so the demand is
  /// one the user cannot satisfy. A row whose period *does* exist but holds no
  /// matching envelope still lands in review, unchanged: there the user really
  /// can act.
  TransactionStatus _determineStatus(double confidence, TransactionType type) {
    if (type == TransactionType.income) return TransactionStatus.confirmed;
    if (confidence >= autoConfirmThreshold) return TransactionStatus.confirmed;
    return TransactionStatus.needsReview;
  }

  /// Resolves which account an ingested transaction belongs to.
  ///
  /// ## What was wrong with the old rule
  ///
  /// It tried the card suffix against `Account.maskedCardDigits` and then,
  /// failing that, returned *the first bank account*. With two banks and four
  /// cards that is a coin toss dressed as a decision, and it is how
  /// credit-card spending ended up draining a current account: an unmatched
  /// charge posted, with full confidence and no flag, to whichever bank
  /// account happened to sort first. The app was wrong more often than it was
  /// right and never said so.
  ///
  /// ## The rule now
  ///
  /// Five steps, tried in order, and the order is the design:
  ///
  /// 1. the card suffix, read against **both** records of which account a card
  ///    belongs to - `cards.last4` and the account's own
  ///    [Account.maskedCardDigits] - as one set of candidates;
  /// 2. failing that, an account whose institution is the message's bank *and*
  ///    whose class is the one the message implies;
  /// 3. failing that, the single active account of the implied class;
  /// 4. failing all of it, the default account with the row flagged
  ///    [TransactionStatus.needsReview].
  ///
  /// Step 4 is the substance of the change. A message nobody can place is a
  /// question, and the app now asks it instead of answering it wrongly. The
  /// row still has to be stored somewhere - it is the thing the user reviews -
  /// and the default account is where the rest of the app already puts a
  /// transaction nobody assigned (see `defaultAccountProvider`, which is the
  /// same first-in-display-order rule). What is new is that it says so.
  ///
  /// ## Why [Account.maskedCardDigits] still participates
  ///
  /// `cards` is empty on every install that exists today, so for every current
  /// user `masked_card_digits` is the *only* record of which account a card
  /// suffix belongs to. Superseding it outright would take working resolution
  /// away from exactly the people the release is meant to help, and hand them
  /// a review queue instead. It is therefore kept, and kept *beside* `cards`
  /// rather than beneath it: both are statements about **this card**, where an
  /// institution match is only a statement about the bank, so both belong in
  /// step 1 and neither may overrule the other.
  ///
  /// ## Ambiguity is never broken by picking one
  ///
  /// Neither `cards.last4` nor `masked_card_digits` is unique, and neither
  /// should be: two cards ending in the same four digits is an ordinary thing
  /// to hold, and a `UNIQUE` index would fail to build on exactly the
  /// databases that already have one - see `cardsLast4Index`. So a suffix
  /// matching two *different accounts* is treated as unresolvable and goes
  /// straight to step 4. Taking the first row, or preferring one by kind or by
  /// age, would reintroduce this method's original bug through the table added
  /// to fix it.
  ///
  /// The two stores are therefore merged into one candidate set *before* that
  /// count is taken, which is the correction this rule most recently needed.
  /// Consulting `masked_card_digits` only when `cards` came back empty left a
  /// hole that the account and card creation forms have now made reachable: a
  /// debit card registered as a `cards` row ending 1234 and a credit-card
  /// account carrying 1234 in `masked_card_digits` are two accounts answering
  /// to one suffix, and the second was never looked at. The message resolved to
  /// the debit account with full confidence - the same silent posting to the
  /// wrong account this method exists to prevent, reached this time by
  /// consulting the two records in sequence rather than together.
  ///
  /// Merging is per *account*, not per record. A card row and a
  /// `masked_card_digits` column naming the **same** account are one candidate,
  /// as are two cards on one account: the question is which account, and two
  /// records agreeing on the answer have not made it ambiguous. What is gone is
  /// the old tie-break between them, because there is no longer a tie to break
  /// - two records naming two accounts is the contradiction below, not a
  /// contest for `cards` to win.
  ///
  /// Note the asymmetry with a suffix that matches *nothing*: that is a gap
  /// the later steps may fill, because a message naming a card we have not
  /// been told about says nothing about which account it is not. Two matches
  /// is a contradiction, and a contradiction may not be filled in.
  Future<_AccountResolution> _resolveAccount(ParsedTransaction parsed) async {
    final accounts = await _accountRepository.getActive();
    final fallback = accounts.isNotEmpty
        ? accounts.first
        : await _accountRepository.getCashAccount();
    final unresolved = _AccountResolution.unresolved(fallback);

    final suffix = parsed.cardSuffix?.trim();
    if (suffix != null && suffix.isNotEmpty) {
      final named = await _accountsNamedBySuffix(suffix, accounts);
      if (named.length > 1) return unresolved;
      if (named.length == 1) return _AccountResolution.resolved(named.single);
    }

    final implied = _impliedAccountClass(parsed);

    if (implied != null) {
      final atThisBank = accounts
          .where((account) =>
              _isSameInstitution(account.institution, parsed.bankId) &&
              account.accountClass == implied)
          .toList();
      if (atThisBank.length == 1) {
        return _AccountResolution.resolved(atThisBank.single);
      }
    }

    // Unknown reads as asset, which is the only reading that leaves existing
    // behaviour alone: most banks quote a balance, but a refund notification
    // and a bare fee often quote nothing at all, and treating those as
    // unplaceable would put a large slice of an ordinary import into review.
    // The asymmetry is deliberate - a *liability* is only ever inferred from a
    // message that actually mentions a limit, so nothing is ever routed to a
    // credit card on a guess.
    final wanted = implied ?? AccountClass.asset;
    final ofThatClass =
        accounts.where((account) => account.accountClass == wanted).toList();
    if (ofThatClass.length == 1) {
      return _AccountResolution.resolved(ofThatClass.single);
    }

    return unresolved;
  }

  /// Every distinct active account that either record says a card ending in
  /// [suffix] belongs to.
  ///
  /// One set from two stores, because the count taken over it is what decides
  /// between "this is the account" and "this is a question for the user", and a
  /// count that has only seen half the evidence answers the wrong question. See
  /// [_resolveAccount] on why the two are peers.
  ///
  /// Keyed by account id throughout, so the same account arriving from both
  /// stores - or twice from `cards` - is one candidate. Order is `cards` first
  /// and then the column, which only settles which of two identical [Account]
  /// values is returned; it cannot change the count, and so cannot change any
  /// decision made from it.
  Future<List<Account>> _accountsNamedBySuffix(
    String suffix,
    List<Account> accounts,
  ) async {
    final named = <AccountId, Account>{
      for (final account in await _accountsWithCardEnding(suffix, accounts))
        account.id: account,
    };
    for (final account in accounts) {
      // Exact equality, as it has always been. [accounts] is the active list,
      // so an account matched here is active by construction - the same
      // exclusion `_accountsWithCardEnding` applies to a card's account.
      if (account.maskedCardDigits == suffix) named[account.id] = account;
    }
    return named.values.toList();
  }

  /// The distinct active accounts holding a card that ends in [suffix].
  ///
  /// Distinct *accounts*, not cards: the question is "which account did this
  /// touch?", so a user who recorded one card twice, or two cards drawing on
  /// one account, has said nothing ambiguous. Cards pointing at an account
  /// that is closed or gone are dropped, because no step here can answer with
  /// an inactive account anyway - counting them would make closing an old
  /// account stop resolution working for the card that replaced it.
  Future<List<Account>> _accountsWithCardEnding(
    String suffix,
    List<Account> accounts,
  ) async {
    final repository = _cardRepository;
    if (repository == null) return const [];

    final cards = await repository.findByLast4(suffix);
    if (cards.isEmpty) return const [];

    final byId = {for (final account in accounts) account.id: account};
    final matched = <AccountId, Account>{};
    for (final card in cards) {
      final account = byId[card.accountId];
      if (account != null) matched[account.id] = account;
    }
    return matched.values.toList();
  }

  /// Whether the message is about money held or money borrowed, or null when
  /// it does not say.
  ///
  /// Read off what the bank *quoted*, which is the only thing in an SMS body
  /// that distinguishes the two. A credit-card charge reports the remaining
  /// limit - headroom to borrow - and never a balance; a debit purchase or a
  /// transfer reports an available balance, which is money held. The parser
  /// already separates them: `CibMessageParser._parsePurchase` puts an
  /// available limit in `metadata` precisely because it is *not* a balance and
  /// must not be stored as one.
  ///
  /// Deliberately not derived from [TransactionType]. A purchase is a purchase
  /// on either kind of card, so the type answers a different question, and
  /// leaning on it would produce a rule that looked principled and routed by
  /// nothing.
  ///
  /// Null rather than a default, and the caller decides what to do with it:
  /// see [_resolveAccount], where a message that says neither is read as
  /// asset-shaped for compatibility, but never as liability-shaped.
  AccountClass? _impliedAccountClass(ParsedTransaction parsed) {
    if (parsed.metadata.containsKey(availableLimitMetadataKey)) {
      return AccountClass.liability;
    }
    if (parsed.balanceAfter != null) return AccountClass.asset;
    return null;
  }

  /// Whether an account's institution is the bank that sent the message.
  ///
  /// Whole-string equality, ignoring case and surrounding space. Substring
  /// matching is the tempting widening and is wrong here: `institution` is a
  /// free-text field the user types, so "CIB" would claim an account filed
  /// under "CIBC" or "Banque du Caire (CIB branch)". A missed match costs a
  /// review item; a wrong match costs a transaction on the wrong account,
  /// which is the failure this whole method exists to stop.
  bool _isSameInstitution(String? institution, String bankId) {
    if (institution == null) return false;
    final left = institution.trim().toLowerCase();
    if (left.isEmpty) return false;
    return left == bankId.trim().toLowerCase();
  }

  /// Creates a Transaction entity from parsed data.
  ///
  /// [merchantNormalized] is the canonical spelling the categorization engine
  /// matched on, stored alongside the raw one so lists show "Carrefour" rather
  /// than the bank's "CARREFOUR MAADI", and so merchant grouping in insights
  /// counts every branch of a shop once.
  Transaction _createTransaction({
    required ParsedTransaction parsed,
    required AccountId accountId,
    required EnvelopeId? envelopeId,
    required String? merchantNormalized,
    required TransactionStatus status,
  }) {
    final now = DateTime.now();
    return Transaction(
      id: TransactionId.generate(),
      accountId: accountId,
      envelopeId: envelopeId,
      transactionType: parsed.type,
      amount: parsed.amount,
      merchantRaw: parsed.merchantRaw,
      merchantNormalized: merchantNormalized,
      transactionDate: parsed.transactionDate,
      source: parsed.source,
      sourceReferenceHash: parsed.sourceHash,
      confidenceScore: parsed.confidence,
      status: status,
      // Every parse method extracts this and it was dropped right here, which
      // is why the parser's balance handling was invisible to the user: the
      // figure never reached the database.
      reportedBalance: parsed.balanceAfter,
      createdAt: now,
      updatedAt: now,
    );
  }

  // `_reconcileAccountBalance` lived here. It set the account's balance to the
  // balance quoted by its newest balance-bearing message, which was right as far
  // as it went and wrong in what it left out: an account whose messages quote no
  // balance never moved at all, and neither did anything the user entered by
  // hand. `AccountBalanceSync` keeps the quoted balance as the anchor and
  // applies every movement since, so both paths are covered by one derivation -
  // shared with `TransactionActions`, which had no reconciliation of any kind.

  /// Formats a description for the ingestion result.
  String _formatDescription(ParsedTransaction parsed) {
    final amount = parsed.amount.format();
    final merchant = parsed.merchantRaw ?? TransactionLabels.unknownMerchant;
    return '$amount at $merchant';
  }
}

/// Result of a batch ingestion operation.
class BatchIngestionResult {
  final int totalProcessed;
  final int successful;
  final int skipped;
  final int duplicates;
  final int failed;

  /// How many of the [successful] transactions were stored as needing review.
  ///
  /// A subset of [successful]: duplicates and skipped messages create nothing
  /// to review.
  ///
  /// This is the *delta* for one batch, and it is the right input for deciding
  /// **whether** to notify: zero new review items means say nothing, however
  /// large the standing backlog. It is usually the wrong number to put in the
  /// notification body. `TransactionRepository.getNeedsReviewCount()` owns
  /// that, because the aggregate notification uses a fixed id and therefore
  /// replaces rather than stacks: two scans each finding one item would
  /// otherwise show "1 transaction needs review" twice while the user's real
  /// queue of 13 went unmentioned. The delta also goes stale between delivery
  /// and tap, whereas a re-read backlog is self-correcting. "1 new, 13 total"
  /// needs both numbers.
  final int needsReview;

  final List<String> errors;
  final Duration duration;

  const BatchIngestionResult({
    required this.totalProcessed,
    required this.successful,
    required this.skipped,
    required this.duplicates,
    required this.failed,
    this.needsReview = 0,
    required this.errors,
    required this.duration,
  });

  /// Whether all messages were processed successfully.
  bool get isFullSuccess => failed == 0;

  /// Number of new transactions created.
  int get newTransactions => successful;

  @override
  String toString() {
    return 'BatchIngestionResult('
        'processed: $totalProcessed, '
        'new: $successful, '
        'skipped: $skipped, '
        'duplicates: $duplicates, '
        'failed: $failed, '
        'needsReview: $needsReview)';
  }
}
