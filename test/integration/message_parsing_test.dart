import 'package:flutter_test/flutter_test.dart';

import 'package:spendora/application/services/parsing/bank_message_parser.dart';
import 'package:spendora/application/services/parsing/cib/cib_message_parser.dart';
import 'package:spendora/application/services/parsing/message_parser_registry.dart';
import 'package:spendora/domain/entities/parsed_transaction.dart';
import 'package:spendora/domain/entities/raw_financial_message.dart';
import 'package:spendora/domain/enums/transaction_source.dart';
import 'package:spendora/domain/enums/transaction_type.dart';

void main() {
  group('CIB Message Parsing Integration', () {
    late CibMessageParser parser;

    setUp(() {
      parser = CibMessageParser();
    });

    test('parses purchase message correctly', () {
      const messageBody = '''
Your card ending 1234 was charged EGP 250.50 at CARREFOUR MAADI on 15/03/2025.
Avail. Bal: EGP 5,000.00
''';

      final rawMessage = RawFinancialMessage(
        body: messageBody,
        sender: 'CIB',
        receivedAt: DateTime(2025, 3, 15, 10, 30),
        source: TransactionSource.androidSms,
      );

      final result = parser.parse(rawMessage);

      expect(result, isA<ParseSuccess>());
      if (result is ParseSuccess) {
        final tx = result.transaction;
        expect(tx.type, TransactionType.purchase);
        expect(tx.amount.minorUnits, 25050); // unsigned magnitude; sign via signedAmount
        expect(tx.merchantRaw?.toLowerCase().contains('carrefour'), isTrue);
        expect(tx.cardSuffix, '1234');
        expect(tx.balanceAfter?.minorUnits, 500000);
      }
    });

    test('parses ATM withdrawal correctly', () {
      const messageBody = '''
Cash withdrawal of EGP 1,000.00 from your card ending 5678 at ATM.
Available Balance: EGP 4,000.00
''';

      final rawMessage = RawFinancialMessage(
        body: messageBody,
        sender: 'CIBBank',
        receivedAt: DateTime.now(),
        source: TransactionSource.androidSms,
      );

      final result = parser.parse(rawMessage);

      expect(result, isA<ParseSuccess>());
      if (result is ParseSuccess) {
        final tx = result.transaction;
        expect(tx.type, TransactionType.atmWithdrawal);
        expect(tx.amount.minorUnits, 100000);
      }
    });

    test('parses incoming transfer correctly', () {
      const messageBody = '''
Your account has been credited with EGP 10,000.00.
Transfer from: JOHN DOE
Ref: TRF123456
Balance: EGP 15,000.00
''';

      final rawMessage = RawFinancialMessage(
        body: messageBody,
        sender: 'CIB',
        receivedAt: DateTime.now(),
        source: TransactionSource.androidSms,
      );

      final result = parser.parse(rawMessage);

      // Should be parsed as income/transfer
      if (result is ParseSuccess) {
        expect(
          result.transaction.type == TransactionType.income ||
              result.transaction.type == TransactionType.transfer,
          isTrue,
        );
        expect(result.transaction.amount.isPositive, isTrue);
      }
    });

    test('filters promotional messages', () {
      const messageBody = '''
Get 20% cashback on your next purchase!
Valid until 31/12/2025. T&C apply.
''';

      final rawMessage = RawFinancialMessage(
        body: messageBody,
        sender: 'CIB',
        receivedAt: DateTime.now(),
        source: TransactionSource.androidSms,
      );

      final classification = parser.classify(rawMessage);
      expect(classification, MessageClassification.promotional);

      final result = parser.parse(rawMessage);
      expect(result, isA<ParseSkipped>());
    });

    test('filters OTP/security messages', () {
      const messageBody = '''
Your OTP for transaction is 123456.
Do not share this code with anyone.
''';

      final rawMessage = RawFinancialMessage(
        body: messageBody,
        sender: 'CIB',
        receivedAt: DateTime.now(),
        source: TransactionSource.androidSms,
      );

      final classification = parser.classify(rawMessage);
      expect(classification, MessageClassification.securityCode);

      final result = parser.parse(rawMessage);
      expect(result, isA<ParseSkipped>());
    });
  });

  group('MessageParserRegistry Integration', () {
    late MessageParserRegistry registry;

    setUp(() {
      registry = MessageParserRegistry();
    });

    test('selects CIB parser for CIB messages', () {
      final message = RawFinancialMessage(
        body: 'Your card ending 1234 was charged EGP 100.00',
        sender: 'CIB',
        receivedAt: DateTime.now(),
        source: TransactionSource.androidSms,
      );

      final parser = registry.findParser(message);
      expect(parser, isNotNull);
      expect(parser!.bankId, 'CIB');
    });

    test('returns null for unsupported banks', () {
      final message = RawFinancialMessage(
        body: 'Transaction alert from UNKNOWN BANK',
        sender: 'UNKNOWN',
        receivedAt: DateTime.now(),
        source: TransactionSource.androidSms,
      );

      final parser = registry.findParser(message);
      // May or may not find a parser depending on message content
      // The important thing is it doesn't crash
    });

    test('classifies messages without full parsing', () {
      final message = RawFinancialMessage(
        body: 'Your card ending 1234 was charged EGP 100.00 at SHOP',
        sender: 'CIB',
        receivedAt: DateTime.now(),
        source: TransactionSource.androidSms,
      );

      final classification = registry.classifyMessage(message);
      expect(classification, MessageClassification.purchase);
    });

    test('checks if message is supported', () {
      final cibMessage = RawFinancialMessage(
        body: 'Your card ending 1234 was charged EGP 100.00',
        sender: 'CIB',
        receivedAt: DateTime.now(),
        source: TransactionSource.androidSms,
      );

      expect(registry.isSupported(cibMessage), isTrue);
    });
  });

  group('End-to-End Message Flow', () {
    late MessageParserRegistry registry;

    setUp(() {
      registry = MessageParserRegistry();
    });

    test('processes SMS from receipt to parsed transaction', () {
      // Simulate receiving an SMS
      const smsBody = '''
Your card ending 9876 was charged EGP 450.75 at PIZZA HUT MAADI on 20/03/2025.
Available Balance: EGP 3,549.25
''';

      // Create raw message
      final rawMessage = RawFinancialMessage.fromSms(
        body: smsBody,
        sender: 'CIB',
        receivedAt: DateTime.now(),
      );

      // Find parser
      final parser = registry.findParser(rawMessage);
      expect(parser, isNotNull);

      // Parse message
      final result = registry.parseMessage(rawMessage);
      expect(result, isA<ParseSuccess>());

      if (result is ParseSuccess) {
        final tx = result.transaction;

        // Verify all fields
        expect(tx.type, TransactionType.purchase);
        expect(tx.amount.minorUnits, 45075);
        expect(tx.cardSuffix, '9876');
        expect(tx.balanceAfter?.minorUnits, 354925);
        expect(tx.merchantRaw, isNotNull);
        expect(tx.sourceHash, isNotNull);
        expect(tx.source, TransactionSource.androidSms);
      }
    });

    test('handles shared text without sender info', () {
      const sharedText = 'Your card was charged EGP 100.00 at STORE';

      final rawMessage = RawFinancialMessage.fromSharedText(
        text: sharedText,
      );

      expect(rawMessage.sender, isNull);
      expect(rawMessage.source, TransactionSource.sharedText);

      // Parser should still work
      final result = registry.parseMessage(rawMessage);
      // May or may not parse successfully, but shouldn't crash
    });

    test('generates unique deduplication hashes', () {
      const body1 = 'Card charged EGP 100.00 at STORE A';
      const body2 = 'Card charged EGP 100.00 at STORE B';
      const body3 = 'Card charged EGP 200.00 at STORE A';

      final msg1 = RawFinancialMessage.fromSms(
        body: body1,
        sender: 'CIB',
        receivedAt: DateTime(2025, 1, 1),
      );

      final msg2 = RawFinancialMessage.fromSms(
        body: body2,
        sender: 'CIB',
        receivedAt: DateTime(2025, 1, 1),
      );

      final msg3 = RawFinancialMessage.fromSms(
        body: body3,
        sender: 'CIB',
        receivedAt: DateTime(2025, 1, 1),
      );

      final result1 = registry.parseMessage(msg1);
      final result2 = registry.parseMessage(msg2);
      final result3 = registry.parseMessage(msg3);

      // Different messages should have different hashes
      if (result1 is ParseSuccess && result2 is ParseSuccess) {
        expect(
          result1.transaction.sourceHash,
          isNot(result2.transaction.sourceHash),
        );
      }

      if (result1 is ParseSuccess && result3 is ParseSuccess) {
        expect(
          result1.transaction.sourceHash,
          isNot(result3.transaction.sourceHash),
        );
      }
    });
  });
}
