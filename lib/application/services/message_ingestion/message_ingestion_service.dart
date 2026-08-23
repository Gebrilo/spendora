import 'dart:async';

import '../../../core/constants/transaction_labels.dart';
import '../../../domain/entities/account.dart';
import '../../../domain/entities/parsed_transaction.dart';
import '../../../domain/entities/raw_financial_message.dart';
import '../../../domain/entities/transaction.dart';
import '../../../domain/enums/account_type.dart';
import '../../../domain/enums/transaction_status.dart';
import '../../../domain/enums/transaction_type.dart';
import '../../../domain/repositories/account_repository.dart';
import '../../../domain/repositories/budget_period_repository.dart';
import '../../../domain/repositories/transaction_repository.dart';
import '../../../domain/value_objects/entity_id.dart';
import '../budget/account_balance_sync.dart';
import '../budget/budget_cycle_service.dart';
import '../budget/envelope_spend_sync.dart';
import '../categorization/categorization_engine.dart';
import '../parsing/bank_message_parser.dart';
import '../parsing/message_parser_registry.dart';
import 'message_source.dart';
import 'sms_inbox_reader.dart';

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
    BudgetCycleService? budgetCycle,
    this.onSalaryDetected,
  })  : _parserRegistry = parserRegistry,
        _categorizationEngine = categorizationEngine,
        _transactionRepository = transactionRepository,
        _accountRepository = accountRepository,
        _budgetPeriodRepository = budgetPeriodRepository,
        _envelopeSpendSync = envelopeSpendSync,
        _budgetCycle = budgetCycle,
        _accountBalanceSync = AccountBalanceSync(
          accountRepository: accountRepository,
          transactionRepository: transactionRepository,
        );

  /// Processes a single raw message through the ingestion pipeline.
  Future<IngestionResult> processMessage(RawFinancialMessage message) async {
    // Step 1: Parse the message
    final parseResult = _parserRegistry.parseMessage(message);

    if (parseResult is ParseSkipped) {
      return IngestionSkipped(parseResult.failure.message ?? 'Message skipped');
    }

    final success = parseResult as ParseSuccess;
    final parsed = success.transaction;

    // Step 2: Check for duplicates
    final existingId = await _checkDuplicate(parsed);
    if (existingId != null) {
      return IngestionDuplicate(existingId);
    }

    // Step 3: Categorize the transaction against the *current* period.
    // A freshly generated BudgetPeriodId was used here previously, which
    // matched no envelopes, so auto-categorization could never succeed.
    // Through the cycle service where one was supplied, so a message ingested
    // after the cycle day is filed against the period that now holds it. The
    // call is idempotent, so ingesting a hundred messages advances the budget
    // once.
    final currentPeriod = _budgetCycle != null
        ? await _budgetCycle.ensureCurrentPeriod()
        : await _budgetPeriodRepository.getCurrent();
    final categorization = await _categorizationEngine.categorize(
      parsed.merchantRaw ?? '',
      currentPeriod.id,
    );

    // Step 4: Determine status
    final status = _determineStatus(categorization.confidence, parsed.type);

    // Step 5: Create and store the transaction
    final account = await _resolveAccount(parsed);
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

    return IngestionSuccess(
      transactionId: transaction.id.value,
      description: _formatDescription(parsed),
      needsReview: status == TransactionStatus.needsReview,
    );
  }

  /// Processes multiple messages in batch.
  ///
  /// Returns statistics about the batch operation.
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

    for (var i = 0; i < messages.length; i++) {
      try {
        final result = await processMessage(messages[i]);

        switch (result) {
          case IngestionSuccess():
            successful++;
            if (result.needsReview) needsReview++;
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
  TransactionStatus _determineStatus(double confidence, TransactionType type) {
    if (type == TransactionType.income) return TransactionStatus.confirmed;
    if (confidence >= autoConfirmThreshold) return TransactionStatus.confirmed;
    return TransactionStatus.needsReview;
  }

  /// Resolves which account an ingested transaction belongs to.
  ///
  /// Prefers an account whose masked card digits match the card suffix in the
  /// message, then any bank account, then any active account, and finally the
  /// auto-created cash account. This previously generated a fresh random
  /// AccountId, which violated the transactions -> accounts foreign key and
  /// made every single import fail to insert.
  Future<Account> _resolveAccount(ParsedTransaction parsed) async {
    final accounts = await _accountRepository.getActive();

    final suffix = parsed.cardSuffix;
    if (suffix != null) {
      for (final account in accounts) {
        if (account.maskedCardDigits == suffix) return account;
      }
    }

    for (final account in accounts) {
      if (account.type == AccountType.bank) return account;
    }

    if (accounts.isNotEmpty) return accounts.first;

    return _accountRepository.getCashAccount();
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
