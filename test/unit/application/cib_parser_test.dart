import 'package:flutter_test/flutter_test.dart';
import 'package:spendora/application/services/parsing/bank_message_parser.dart';
import 'package:spendora/application/services/parsing/cib/cib_message_parser.dart';
import 'package:spendora/domain/entities/parsed_transaction.dart';
import 'package:spendora/domain/entities/raw_financial_message.dart';
import 'package:spendora/domain/enums/transaction_source.dart';
import 'package:spendora/domain/enums/transaction_type.dart';

void main() {
  late CibMessageParser parser;

  setUp(() {
    parser = CibMessageParser();
  });

  group('CibMessageParser', () {
    group('supports', () {
      test('returns high confidence for CIB sender', () {
        final message = RawFinancialMessage(
          body: 'Your card was used for a purchase',
          sender: 'CIB',
          receivedAt: DateTime.now(),
          source: TransactionSource.androidSms,
        );

        expect(parser.supports(message), greaterThanOrEqualTo(0.9));
      });

      test('returns confidence for CIB in message body', () {
        final message = RawFinancialMessage(
          body: 'CIB: Your card was used for a purchase',
          sender: null,
          receivedAt: DateTime.now(),
          source: TransactionSource.sharedText,
        );

        expect(parser.supports(message), greaterThanOrEqualTo(0.8));
      });

      test('returns zero for non-CIB messages', () {
        final message = RawFinancialMessage(
          body: 'HSBC: Your card was used',
          sender: 'HSBC',
          receivedAt: DateTime.now(),
          source: TransactionSource.androidSms,
        );

        expect(parser.supports(message), equals(0.0));
      });
    });

    group('classify', () {
      test('classifies purchase message', () {
        final message = _createMessage(
          'CIB: Your card ending 1234 was used for a purchase of EGP 625.40 at CARREFOUR',
        );

        expect(parser.classify(message), MessageClassification.purchase);
      });

      test('classifies ATM withdrawal', () {
        final message = _createMessage(
          'CIB: ATM withdrawal of EGP 2,000.00 from your card ending 1234',
        );

        expect(parser.classify(message), MessageClassification.atmWithdrawal);
      });

      test('classifies incoming transfer', () {
        final message = _createMessage(
          'CIB: Your account has been credited with EGP 5,000.00 from AHMED MOHAMED',
        );

        expect(parser.classify(message), MessageClassification.incomingTransfer);
      });

      test('classifies salary', () {
        final message = _createMessage(
          'CIB: Salary of EGP 35,000.00 has been credited to your account',
        );

        expect(parser.classify(message), MessageClassification.salary);
      });

      test('classifies refund', () {
        final message = _createMessage(
          'CIB: Refund of EGP 500.00 has been credited to your card',
        );

        expect(parser.classify(message), MessageClassification.refund);
      });

      test('classifies fee', () {
        final message = _createMessage(
          'CIB: Annual fee of EGP 350.00 has been charged to your card',
        );

        expect(parser.classify(message), MessageClassification.fee);
      });

      test('classifies promotional message', () {
        final message = _createMessage(
          'CIB: Exclusive offer! Get 10% cashback this weekend. Limited time!',
        );

        expect(parser.classify(message), MessageClassification.promotional);
      });

      test('classifies OTP as security code', () {
        final message = _createMessage(
          'CIB: Your OTP code is 123456. Valid for 5 minutes.',
        );

        expect(parser.classify(message), MessageClassification.securityCode);
      });
    });

    group('parse', () {
      test('parses purchase transaction correctly', () {
        final message = _createMessage(
          'CIB: Your card ending 1234 was used for a purchase of EGP 625.40 at CARREFOUR MAADI. Avl Bal: EGP 18,450.00',
        );

        final result = parser.parse(message);

        expect(result, isA<ParseSuccess>());
        final success = result as ParseSuccess;
        final tx = success.transaction;

        expect(tx.type, TransactionType.purchase);
        expect(tx.amount.majorUnits, closeTo(625.40, 0.01));
        expect(tx.merchantRaw, isNotNull);
        expect(tx.cardSuffix, '1234');
        expect(tx.balanceAfter?.majorUnits, closeTo(18450.00, 0.01));
        expect(tx.bankId, 'CIB');
      });

      test('parses ATM withdrawal correctly', () {
        final message = _createMessage(
          'CIB: ATM withdrawal of EGP 2,000.00 from your card ending 5678. Balance: EGP 8,000.00',
        );

        final result = parser.parse(message);

        expect(result, isA<ParseSuccess>());
        final success = result as ParseSuccess;
        final tx = success.transaction;

        expect(tx.type, TransactionType.atmWithdrawal);
        expect(tx.amount.majorUnits, closeTo(2000.00, 0.01));
        expect(tx.cardSuffix, '5678');
      });

      test('parses salary credit correctly', () {
        final message = _createMessage(
          'CIB: Salary of EGP 35,000.00 has been credited to your account. Balance: EGP 40,000.00',
        );

        final result = parser.parse(message);

        expect(result, isA<ParseSuccess>());
        final success = result as ParseSuccess;
        final tx = success.transaction;

        expect(tx.type, TransactionType.income);
        expect(tx.amount.majorUnits, closeTo(35000.00, 0.01));
        expect(tx.merchantRaw, 'Salary');
      });

      test('skips promotional messages', () {
        final message = _createMessage(
          'CIB: Exclusive offer! Get 10% cashback this weekend!',
        );

        final result = parser.parse(message);

        expect(result, isA<ParseSkipped>());
        final skipped = result as ParseSkipped;
        expect(skipped.failure.reason, ParseFailureReason.notFinancial);
      });

      test('skips OTP messages', () {
        final message = _createMessage(
          'CIB: Your OTP code is 123456. Do not share this code.',
        );

        final result = parser.parse(message);

        expect(result, isA<ParseSkipped>());
      });

      test('generates consistent hash for same transaction', () {
        final message = _createMessage(
          'CIB: Your card ending 1234 was used for a purchase of EGP 100.00 at STORE',
        );

        final result1 = parser.parse(message);
        final result2 = parser.parse(message);

        expect(result1, isA<ParseSuccess>());
        expect(result2, isA<ParseSuccess>());

        final hash1 = (result1 as ParseSuccess).transaction.sourceHash;
        final hash2 = (result2 as ParseSuccess).transaction.sourceHash;

        expect(hash1, hash2);
      });
    });

    group('amount parsing', () {
      test('parses EGP with comma separator', () {
        final message = _createMessage(
          'CIB: Purchase of EGP 1,234.56 at STORE',
        );

        final result = parser.parse(message);
        expect(result, isA<ParseSuccess>());

        final tx = (result as ParseSuccess).transaction;
        expect(tx.amount.majorUnits, closeTo(1234.56, 0.01));
      });

      test('parses amount without decimal', () {
        final message = _createMessage(
          'CIB: Purchase of EGP 1,000 at STORE',
        );

        final result = parser.parse(message);
        expect(result, isA<ParseSuccess>());

        final tx = (result as ParseSuccess).transaction;
        expect(tx.amount.majorUnits, closeTo(1000.00, 0.01));
      });

      test('parses amount with LE prefix', () {
        final message = _createMessage(
          'CIB: Purchase of LE 500.00 at STORE',
        );

        final result = parser.parse(message);
        expect(result, isA<ParseSuccess>());

        final tx = (result as ParseSuccess).transaction;
        expect(tx.amount.majorUnits, closeTo(500.00, 0.01));
      });
    });
  });
}

RawFinancialMessage _createMessage(String body) {
  return RawFinancialMessage(
    body: body,
    sender: 'CIB',
    receivedAt: DateTime(2026, 8, 18, 12, 0, 0),
    source: TransactionSource.androidSms,
  );
}
