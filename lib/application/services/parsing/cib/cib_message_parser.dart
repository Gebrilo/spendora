import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../../../../core/utils/arabic_digits.dart';
import '../../../../domain/entities/parsed_transaction.dart';
import '../../../../domain/entities/raw_financial_message.dart';
import '../../../../domain/enums/currency.dart';
import '../../../../domain/enums/transaction_type.dart';
import '../../../../domain/value_objects/money.dart';
import '../bank_message_parser.dart';
import 'cib_patterns.dart';

/// Message parser for CIB (Commercial International Bank) Egypt.
class CibMessageParser implements BankMessageParser {
  @override
  String get bankId => 'CIB';

  @override
  String get bankName => 'Commercial International Bank';

  @override
  List<String> get knownSenders => ['CIB', 'CIB Bank', 'CIBBank', '19666'];

  @override
  double supports(RawFinancialMessage message) {
    // Check sender first
    if (message.sender != null) {
      final sender = message.sender!.toUpperCase();
      for (final known in knownSenders) {
        if (sender.contains(known.toUpperCase())) {
          return 0.95;
        }
      }
    }

    // Check message content for CIB-specific patterns
    final body = message.normalizedBody;
    if (body.contains('cib') ||
        body.contains('commercial international bank')) {
      return 0.85;
    }

    // Check for CIB card patterns
    if (CibPatterns.cibCardPattern.hasMatch(body)) {
      return 0.80;
    }

    return 0.0;
  }

  @override
  MessageClassification? classify(RawFinancialMessage message) {
    final body = message.normalizedBody;

    // Check for non-financial messages first
    if (_isPromotional(body)) return MessageClassification.promotional;
    if (_isSecurityCode(body)) return MessageClassification.securityCode;
    if (_isServiceNotification(body)) return MessageClassification.serviceNotification;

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
    // Outgoing before incoming: the incoming patterns match a bare "credited",
    // and a message that mentions both directions is describing money leaving.
    if (_isOutgoingTransfer(body)) return MessageClassification.outgoingTransfer;
    if (_isIncomingTransfer(body)) return MessageClassification.incomingTransfer;
    if (_isBalanceInquiry(body)) return MessageClassification.balanceInquiry;

    return MessageClassification.unknown;
  }

  @override
  ParseResult parse(RawFinancialMessage message) {
    final classification = classify(message);

    if (classification == null) {
      return ParseSkipped(const ParseFailure(
        reason: ParseFailureReason.unrecognizedFormat,
        message: 'Could not classify message',
      ));
    }

    if (!classification.isFinancial) {
      return ParseSkipped(ParseFailure(
        reason: ParseFailureReason.notFinancial,
        message: 'Message is ${classification.name}, not a financial transaction',
      ));
    }

    // Parse based on classification
    try {
      final parsed = switch (classification) {
        MessageClassification.purchase => _parsePurchase(message),
        MessageClassification.atmWithdrawal => _parseAtmWithdrawal(message),
        MessageClassification.incomingTransfer => _parseIncomingTransfer(message),
        MessageClassification.outgoingTransfer => _parseOutgoingTransfer(message),
        MessageClassification.salary => _parseSalary(message),
        MessageClassification.refund => _parseRefund(message),
        MessageClassification.fee => _parseFee(message),
        _ => null,
      };

      if (parsed == null) {
        return ParseSkipped(const ParseFailure(
          reason: ParseFailureReason.parserError,
          message: 'Parser returned null',
        ));
      }

      return ParseSuccess(parsed, classification);
    } catch (e) {
      return ParseSkipped(ParseFailure(
        reason: ParseFailureReason.parserError,
        message: 'Parse error: $e',
      ));
    }
  }

  // Classification helpers
  bool _isPromotional(String body) {
    return CibPatterns.promotionalPatterns.any((p) => p.hasMatch(body));
  }

  bool _isSecurityCode(String body) {
    return CibPatterns.otpPattern.hasMatch(body) ||
        body.contains('otp') ||
        body.contains('verification code') ||
        body.contains('security code');
  }

  bool _isServiceNotification(String body) {
    return CibPatterns.servicePatterns.any((p) => p.hasMatch(body));
  }

  bool _isPurchase(String body) {
    return CibPatterns.purchasePatterns.any((p) => p.hasMatch(body));
  }

  bool _isAtmWithdrawal(String body) {
    return CibPatterns.atmPatterns.any((p) => p.hasMatch(body));
  }

  bool _isIncomingTransfer(String body) {
    return CibPatterns.incomingTransferPatterns.any((p) => p.hasMatch(body));
  }

  bool _isOutgoingTransfer(String body) {
    return CibPatterns.outgoingTransferPatterns.any((p) => p.hasMatch(body));
  }

  bool _isSalary(String body) {
    return CibPatterns.salaryPatterns.any((p) => p.hasMatch(body));
  }

  bool _isRefund(String body) {
    return CibPatterns.refundPatterns.any((p) => p.hasMatch(body));
  }

  bool _isFee(String body) {
    return CibPatterns.feePatterns.any((p) => p.hasMatch(body));
  }

  /// A message that only reports a balance.
  ///
  /// Phrased as "names a balance and no movement" rather than the earlier
  /// "contains 'balance' but not 'debit'/'credit'". That test made this the
  /// last-resort bucket for anything the parser could not recognise - and
  /// because a balance inquiry is non-financial, those messages were skipped
  /// silently instead of surfacing as an unrecognised format. Measured on the
  /// real message set, it was swallowing the outgoing-transfer wording the user
  /// complained about, and the "you have spent EGP 300.00 at CARREFOUR"
  /// wording, neither of which mentions "debit" or "credit".
  ///
  /// A message the parser still cannot handle now reads as unknown, which is
  /// worth the change on its own: unknown is honest about the gap, where
  /// balanceInquiry claimed the message had been understood.
  bool _isBalanceInquiry(String body) {
    if (!body.contains('balance')) return false;
    return !CibPatterns.transactionVerbPattern.hasMatch(body);
  }

  // Parse implementations
  ParsedTransaction? _parsePurchase(RawFinancialMessage message) {
    final body = ArabicDigits.toAscii(message.body);
    final amount = _extractAmount(body);
    if (amount == null) return null;

    final transactionDate = _extractTransactionDate(body, message.receivedAt);

    final merchant = _extractMerchant(body);
    final cardSuffix = _extractCardSuffix(body);
    final balance = _extractBalance(body);
    final availableLimit = _extractAvailableLimit(body);

    return ParsedTransaction(
      type: TransactionType.purchase,
      amount: amount,
      merchantRaw: merchant,
      transactionDate: transactionDate,
      cardSuffix: cardSuffix,
      balanceAfter: balance,
      confidence: _calculateConfidence(amount, merchant, cardSuffix),
      source: message.source,
      sourceHash: _generateHash(message, amount, transactionDate),
      bankId: bankId,
      metadata: {
        if (availableLimit != null)
          'available_limit': availableLimit.minorUnits.toString(),
      },
    );
  }

  ParsedTransaction? _parseAtmWithdrawal(RawFinancialMessage message) {
    final body = ArabicDigits.toAscii(message.body);
    final amount = _extractAmount(body);
    if (amount == null) return null;

    final transactionDate = _extractTransactionDate(body, message.receivedAt);

    final cardSuffix = _extractCardSuffix(body);
    final balance = _extractBalance(body);

    return ParsedTransaction(
      type: TransactionType.atmWithdrawal,
      amount: amount,
      merchantRaw: 'ATM Withdrawal',
      transactionDate: transactionDate,
      cardSuffix: cardSuffix,
      balanceAfter: balance,
      confidence: 0.95,
      source: message.source,
      sourceHash: _generateHash(message, amount, transactionDate),
      bankId: bankId,
    );
  }

  ParsedTransaction? _parseIncomingTransfer(RawFinancialMessage message) {
    final body = ArabicDigits.toAscii(message.body);
    final amount = _extractAmount(body);
    if (amount == null) return null;

    final transactionDate = _extractTransactionDate(body, message.receivedAt);

    final balance = _extractBalance(body);
    final sender = _extractTransferParty(body, incoming: true);

    return ParsedTransaction(
      type: TransactionType.income,
      amount: amount,
      merchantRaw: sender ?? 'Transfer Received',
      transactionDate: transactionDate,
      balanceAfter: balance,
      confidence: 0.90,
      source: message.source,
      sourceHash: _generateHash(message, amount, transactionDate),
      bankId: bankId,
    );
  }

  ParsedTransaction? _parseOutgoingTransfer(RawFinancialMessage message) {
    final body = ArabicDigits.toAscii(message.body);
    final amount = _extractAmount(body);
    if (amount == null) return null;

    final transactionDate = _extractTransactionDate(body, message.receivedAt);

    final balance = _extractBalance(body);
    final recipient = _extractTransferParty(body, incoming: false);

    return ParsedTransaction(
      type: TransactionType.transfer,
      amount: amount,
      merchantRaw: recipient ?? 'Transfer Sent',
      transactionDate: transactionDate,
      balanceAfter: balance,
      confidence: 0.90,
      source: message.source,
      sourceHash: _generateHash(message, amount, transactionDate),
      bankId: bankId,
    );
  }

  ParsedTransaction? _parseSalary(RawFinancialMessage message) {
    final body = ArabicDigits.toAscii(message.body);
    final amount = _extractAmount(body);
    if (amount == null) return null;

    final transactionDate = _extractTransactionDate(body, message.receivedAt);

    final balance = _extractBalance(body);

    return ParsedTransaction(
      type: TransactionType.income,
      amount: amount,
      merchantRaw: 'Salary',
      transactionDate: transactionDate,
      balanceAfter: balance,
      confidence: 0.95,
      source: message.source,
      sourceHash: _generateHash(message, amount, transactionDate),
      bankId: bankId,
      metadata: {'income_type': 'salary'},
    );
  }

  ParsedTransaction? _parseRefund(RawFinancialMessage message) {
    final body = ArabicDigits.toAscii(message.body);
    final amount = _extractAmount(body);
    if (amount == null) return null;

    final transactionDate = _extractTransactionDate(body, message.receivedAt);

    final merchant = _extractMerchant(body);
    final cardSuffix = _extractCardSuffix(body);
    final balance = _extractBalance(body);

    return ParsedTransaction(
      type: TransactionType.refund,
      amount: amount,
      merchantRaw: merchant ?? 'Refund',
      transactionDate: transactionDate,
      cardSuffix: cardSuffix,
      balanceAfter: balance,
      confidence: 0.90,
      source: message.source,
      sourceHash: _generateHash(message, amount, transactionDate),
      bankId: bankId,
    );
  }

  ParsedTransaction? _parseFee(RawFinancialMessage message) {
    final body = ArabicDigits.toAscii(message.body);
    final amount = _extractAmount(body);
    if (amount == null) return null;

    final transactionDate = _extractTransactionDate(body, message.receivedAt);

    final balance = _extractBalance(body);
    final feeType = _extractFeeType(body);

    return ParsedTransaction(
      type: TransactionType.bankFee,
      amount: amount,
      merchantRaw: feeType ?? 'Bank Fee',
      transactionDate: transactionDate,
      balanceAfter: balance,
      confidence: 0.90,
      source: message.source,
      sourceHash: _generateHash(message, amount, transactionDate),
      bankId: bankId,
    );
  }

  // Extraction helpers
  Money? _extractAmount(String body) {
    // Verb-anchored patterns first, generic ones as a fallback: see
    // CibPatterns.transactionAmountPatterns for why the order matters.
    for (final pattern in CibPatterns.orderedAmountPatterns) {
      final match = pattern.firstMatch(body);
      if (match != null) {
        final amountStr = match.group(1);
        if (amountStr != null) {
          final amount = _parseAmountString(amountStr);
          if (amount != null) {
            return Money.fromMajor(amount, Currency.egp);
          }
        }
      }
    }
    return null;
  }

  double? _parseAmountString(String str) {
    // Digits arrive ASCII here: each parse method translates the body through
    // ArabicDigits.toAscii before any pattern runs, which is the only place the
    // translation can work. Every amount pattern captures with [0-9,], which is
    // ASCII-only under Dart's regex semantics, so converting *after* the match -
    // as this method used to - converted nothing: the pattern had already failed
    // to capture an Arabic-Indic amount, and a Western-digit balance elsewhere
    // in the message was taken as the transaction instead.
    final cleaned = str
        .replaceAll(RegExp(r'[EGP£LE,\s]', caseSensitive: false), '')
        .trim();

    return double.tryParse(cleaned);
  }

  /// The shape of a capture that is really the user's own account, not a payer.
  ///
  /// Two forms, and only these two: a possessive introducing the instrument
  /// ("your card", "your account ending with#1234"), or the instrument followed
  /// by its digits ("card ending 5678"). Matching on the *shape* rather than on
  /// the presence of a word is what lets a merchant be called GIFT CARD STORE,
  /// BALANCE GYM or GOURMET EGYPT LIMITED and keep its name: the first design
  /// here rejected any capture containing "card", "balance", "limit", "account"
  /// or "wallet" anywhere, which cost all three of those and five more besides,
  /// measured. "LIMITED" alone is a suffix on a large share of company legal
  /// names, which is what POS descriptors carry.
  static final _ownInstrumentPattern = RegExp(
    r'^(?:your|my|our)\s+(?:account|card|balance|limit|wallet)\b'
    r'|^(?:account|card)\b[^0-9]*\d',
    caseSensitive: false,
  );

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
  ///
  /// No leading article is stripped. An earlier version removed "the"/"a"/"our"
  /// to normalise the possessive forms, but the shape test above already rejects
  /// those, so the strip earned nothing and cost real names: THE BODY SHOP - a
  /// chain with Egyptian branches - was stored as "BODY SHOP".
  String? _cleanPartyName(String? raw) {
    if (raw == null) return null;

    final value = raw.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (value.length < 2) return null;
    if (_ownInstrumentPattern.hasMatch(value)) return null;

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

  String? _extractCardSuffix(String body) {
    final match = CibPatterns.cardSuffixPattern.firstMatch(body);
    if (match != null && match.groupCount >= 1) {
      return match.group(1);
    }
    return null;
  }

  Money? _extractBalance(String body) {
    final match = CibPatterns.balancePattern.firstMatch(body);
    if (match != null && match.groupCount >= 1) {
      final amount = _parseAmountString(match.group(1) ?? '');
      if (amount != null) {
        return Money.fromMajor(amount, Currency.egp);
      }
    }
    return null;
  }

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

  /// When the transaction happened, according to the message itself.
  ///
  /// [fallback] is the message's own timestamp, which is right for an SMS read
  /// out of the inbox but is merely "now" for text the user pasted or shared -
  /// so a body that states its own date is preferred over it. Before this, a
  /// week-old charge pasted in today was dated today and sorted to the top of
  /// the list, and every one of the sample messages reported the import date
  /// even where its body said "on 20/08/26 at 20:40".
  ///
  /// A reading is rejected, rather than trusted, when it lands more than two
  /// days after the message carrying it: a bank cannot report a transaction
  /// before it happens, so such a date is a misparse - most likely a
  /// month-first date read day-first - and the message timestamp is the safer
  /// answer. Two days rather than none because a message's own timestamp is not
  /// exact either: an SMS read out of the inbox in another timezone, or an
  /// import stamped before the row it carries, would otherwise lose a correct
  /// date. Measured: "on 20/09/26" and a promotional "on 01/01/2027" fall back
  /// here, and the boundary is exact - the 23rd is kept against a message
  /// received on the 21st, the 24th is not.
  ///
  /// The window is counted in whole days, not as an instant plus 48 hours, and
  /// that distinction is not cosmetic: a stated *time* routinely runs later in
  /// the day than the timestamp it is compared against, so an instant-based
  /// window rejected the real credit-card sample - "on 20/08/26  at 20:40",
  /// 2 days and 8 hours after a message stamped 12:00 on the 18th - and dated
  /// that charge from the import after all, which is the bug this method
  /// exists to fix. Comparing against the end of the third day keeps it.
  ///
  /// Rollover is rejected for the same reason: DateTime(2026, 2, 31) would
  /// silently become the 3rd of March, so "on 31/02/26" - and "on 32/08/26",
  /// which the pattern's one-or-two-digit day admits - would each store a real
  /// date the bank never stated. Comparing the constructed date's own month and
  /// day back against what was read is what catches both.
  ///
  /// A wrong date is worse than a coarse one: it is what the list sorts and
  /// what the month's spending is grouped by, and unlike a missing merchant it
  /// looks entirely plausible. Every guard here therefore falls back to the
  /// timestamp rather than guessing.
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

    // The first instant past the window: midnight ending the second day after
    // the message's own day. Day arithmetic through the DateTime constructor
    // rather than a Duration, so a window crossing a month or year end still
    // lands on a real date.
    final tooLate = DateTime(fallback.year, fallback.month, fallback.day + 3);
    if (!parsed.isBefore(tooLate)) return fallback;

    return parsed;
  }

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

  String? _extractFeeType(String body) {
    final lowerBody = body.toLowerCase();
    if (lowerBody.contains('annual fee')) return 'Annual Fee';
    if (lowerBody.contains('service fee')) return 'Service Fee';
    if (lowerBody.contains('transfer fee')) return 'Transfer Fee';
    if (lowerBody.contains('atm fee')) return 'ATM Fee';
    if (lowerBody.contains('sms fee')) return 'SMS Alert Fee';
    return null;
  }

  double _calculateConfidence(Money? amount, String? merchant, String? card) {
    var confidence = 0.5;
    if (amount != null) confidence += 0.25;
    if (merchant != null && merchant.isNotEmpty) confidence += 0.15;
    if (card != null) confidence += 0.10;
    return confidence.clamp(0.0, 1.0);
  }

  String _generateHash(
    RawFinancialMessage message,
    Money? amount,
    DateTime transactionDate,
  ) {
    final components = [
      bankId,
      message.sender ?? '',
      amount?.minorUnits.toString() ?? '',
      // The transaction's own date, not the message's arrival date. Those are
      // the same thing for an SMS read out of the inbox, but a pasted or shared
      // message arrives with DateTime.now(), so hashing arrival made one message
      // hash differently on Monday and Tuesday and import twice. A date belongs
      // in the hash - without one, a subscription charging the same amount at
      // the same merchant every month would collapse into a single transaction -
      // but it has to be the date the transaction happened.
      transactionDate.toIso8601String().substring(0, 10),
      // The message content itself, not merely its length: two distinct
      // transactions on the same day for the same amount routinely produce
      // equal-length bodies, and hashing the length collapsed them into one,
      // silently discarding the second as a duplicate. normalizedBody is used
      // so that case and surrounding whitespace still dedupe correctly.
      message.normalizedBody,
    ];

    final input = components.join('|');
    final bytes = utf8.encode(input);
    final digest = sha256.convert(bytes);
    return digest.toString().substring(0, 32);
  }
}
