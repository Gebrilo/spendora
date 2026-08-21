import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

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
    if (_isIncomingTransfer(body)) return MessageClassification.incomingTransfer;
    if (_isOutgoingTransfer(body)) return MessageClassification.outgoingTransfer;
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

  bool _isBalanceInquiry(String body) {
    return body.contains('balance') &&
        !body.contains('debit') &&
        !body.contains('credit');
  }

  // Parse implementations
  ParsedTransaction? _parsePurchase(RawFinancialMessage message) {
    final body = message.body;
    final amount = _extractAmount(body);
    if (amount == null) return null;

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
  }

  ParsedTransaction? _parseAtmWithdrawal(RawFinancialMessage message) {
    final body = message.body;
    final amount = _extractAmount(body);
    if (amount == null) return null;

    final cardSuffix = _extractCardSuffix(body);
    final balance = _extractBalance(body);

    return ParsedTransaction(
      type: TransactionType.atmWithdrawal,
      amount: amount,
      merchantRaw: 'ATM Withdrawal',
      transactionDate: message.receivedAt,
      cardSuffix: cardSuffix,
      balanceAfter: balance,
      confidence: 0.95,
      source: message.source,
      sourceHash: _generateHash(message, amount),
      bankId: bankId,
    );
  }

  ParsedTransaction? _parseIncomingTransfer(RawFinancialMessage message) {
    final body = message.body;
    final amount = _extractAmount(body);
    if (amount == null) return null;

    final balance = _extractBalance(body);
    final sender = _extractTransferParty(body, incoming: true);

    return ParsedTransaction(
      type: TransactionType.income,
      amount: amount,
      merchantRaw: sender ?? 'Transfer Received',
      transactionDate: message.receivedAt,
      balanceAfter: balance,
      confidence: 0.90,
      source: message.source,
      sourceHash: _generateHash(message, amount),
      bankId: bankId,
    );
  }

  ParsedTransaction? _parseOutgoingTransfer(RawFinancialMessage message) {
    final body = message.body;
    final amount = _extractAmount(body);
    if (amount == null) return null;

    final balance = _extractBalance(body);
    final recipient = _extractTransferParty(body, incoming: false);

    return ParsedTransaction(
      type: TransactionType.transfer,
      amount: amount,
      merchantRaw: recipient ?? 'Transfer Sent',
      transactionDate: message.receivedAt,
      balanceAfter: balance,
      confidence: 0.90,
      source: message.source,
      sourceHash: _generateHash(message, amount),
      bankId: bankId,
    );
  }

  ParsedTransaction? _parseSalary(RawFinancialMessage message) {
    final body = message.body;
    final amount = _extractAmount(body);
    if (amount == null) return null;

    final balance = _extractBalance(body);

    return ParsedTransaction(
      type: TransactionType.income,
      amount: amount,
      merchantRaw: 'Salary',
      transactionDate: message.receivedAt,
      balanceAfter: balance,
      confidence: 0.95,
      source: message.source,
      sourceHash: _generateHash(message, amount),
      bankId: bankId,
      metadata: {'income_type': 'salary'},
    );
  }

  ParsedTransaction? _parseRefund(RawFinancialMessage message) {
    final body = message.body;
    final amount = _extractAmount(body);
    if (amount == null) return null;

    final merchant = _extractMerchant(body);
    final cardSuffix = _extractCardSuffix(body);
    final balance = _extractBalance(body);

    return ParsedTransaction(
      type: TransactionType.refund,
      amount: amount,
      merchantRaw: merchant ?? 'Refund',
      transactionDate: message.receivedAt,
      cardSuffix: cardSuffix,
      balanceAfter: balance,
      confidence: 0.90,
      source: message.source,
      sourceHash: _generateHash(message, amount),
      bankId: bankId,
    );
  }

  ParsedTransaction? _parseFee(RawFinancialMessage message) {
    final body = message.body;
    final amount = _extractAmount(body);
    if (amount == null) return null;

    final balance = _extractBalance(body);
    final feeType = _extractFeeType(body);

    return ParsedTransaction(
      type: TransactionType.bankFee,
      amount: amount,
      merchantRaw: feeType ?? 'Bank Fee',
      transactionDate: message.receivedAt,
      balanceAfter: balance,
      confidence: 0.90,
      source: message.source,
      sourceHash: _generateHash(message, amount),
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
    // Remove currency symbols, commas, spaces
    var cleaned = str
        .replaceAll(RegExp(r'[EGP£LE,\s]', caseSensitive: false), '')
        .replaceAll('٫', '.')  // Arabic decimal separator - unreachable, see below
        .trim();

    // Arabic-Indic digits are NOT supported, despite this conversion. Every
    // amount pattern in CibPatterns captures with [0-9,], which is ASCII-only,
    // so an Arabic-digit amount is never captured in the first place and
    // neither this call nor the '٫' replacement above can ever fire. Widening
    // the capture classes is what a real fix needs; the digit mapping itself
    // already exists, done correctly, in AmountFormatter._asciiFor.
    cleaned = _convertArabicNumerals(cleaned);

    return double.tryParse(cleaned);
  }

  String _convertArabicNumerals(String str) {
    const arabicNumerals = '٠١٢٣٤٥٦٧٨٩';
    const westernNumerals = '0123456789';

    var result = str;
    for (var i = 0; i < arabicNumerals.length; i++) {
      result = result.replaceAll(arabicNumerals[i], westernNumerals[i]);
    }
    return result;
  }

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
  /// its next pattern, and finally to an honest label for the transaction kind:
  /// "Refund" and "Transfer Received" say what happened, where "your card"
  /// claims a payer that the message never named.
  ///
  /// The rejection is by substring, not whole word, because the clause is
  /// rarely just the noun - "card ending 5678", "account ending with#1234".
  /// The measured cost is that a merchant whose own name contains one of these
  /// words loses it and reads as its transaction kind instead: "GOURMET EGYPT
  /// LIMITED", "CARDIO GYM", "BALANCE GYM", "GIFT CARD STORE" and "NILE
  /// ACCOUNTANTS" all come back null. No message from the corpus this was
  /// built against pays that cost, and the trade was taken deliberately -
  /// saying nothing beats asserting a payer the message never named - but a
  /// real merchant of that shape is the case that should force the list to be
  /// narrowed to whole words.
  ///
  /// The leading article is stripped so that "your card" reduces to the noun
  /// the list can judge. It costs merchants whose names open with one:
  /// measured, "THE BODY SHOP" stores as "BODY SHOP", "A MART" as "MART".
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

  String _generateHash(RawFinancialMessage message, Money? amount) {
    final components = [
      bankId,
      message.sender ?? '',
      amount?.minorUnits.toString() ?? '',
      message.receivedAt.toIso8601String().substring(0, 10), // Date only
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
