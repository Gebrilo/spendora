import 'package:flutter_test/flutter_test.dart';
import 'package:spendora/application/services/parsing/cib/cib_message_parser.dart';
import 'package:spendora/domain/entities/parsed_transaction.dart';
import 'package:spendora/domain/entities/raw_financial_message.dart';
import 'package:spendora/domain/enums/currency.dart';
import 'package:spendora/domain/enums/transaction_source.dart';

/// A foreign-currency charge must be read in its own currency, and must never
/// borrow a figure the message states in EGP.
///
/// The bug these pin: every amount pattern used to require an `EGP|LE|E£`
/// token, so a USD charge matched none of them and fell through to the generic
/// tier, which takes the first EGP figure *anywhere* in the body. On a credit
/// card that figure is the available limit, so a USD 60.00 charge was booked as
/// EGP 148,300.00 - the whole limit, reported as a purchase.
void main() {
  late CibMessageParser parser;

  setUp(() {
    parser = CibMessageParser();
  });

  ParsedTransaction parsed(String body) {
    final result = parser.parse(_message(body));
    expect(result, isA<ParseSuccess>(),
        reason: 'expected a parse, got $result for: $body');
    return (result as ParseSuccess).transaction;
  }

  group('foreign-currency amounts', () {
    test('reads a USD credit-card charge as USD, not as the card limit', () {
      final tx = parsed(_usdCcCharge);

      expect(tx.amount.currency, Currency.usd);
      expect(tx.amount.majorUnits, closeTo(60.00, 0.01));
    });

    test('reads a USD purchase as USD, not as the available balance', () {
      final tx = parsed(_usdPurchase);

      expect(tx.amount.currency, Currency.usd);
      expect(tx.amount.majorUnits, closeTo(60.00, 0.01));
    });

    test('reads a dollar-sign amount as USD', () {
      final tx = parsed(
        'CIB: Your card ending 1234 was used for a purchase of \$60.00 at '
        'NETFLIX.COM on 18/08/2026. Avl Bal: EGP 18,450.00',
      );

      expect(tx.amount.currency, Currency.usd);
      expect(tx.amount.majorUnits, closeTo(60.00, 0.01));
    });

    test('reads a euro amount as EUR', () {
      final tx = parsed(
        'Your credit card ending with#7956 was charged for EUR 25.50 at '
        'SPOTIFY on 20/08/26. Card available limit is EGP 148300.00',
      );

      expect(tx.amount.currency, Currency.eur);
      expect(tx.amount.majorUnits, closeTo(25.50, 0.01));
    });

    test('still keeps the balance the message states, in its own currency', () {
      final tx = parsed(_usdPurchase);

      expect(tx.balanceAfter?.currency, Currency.egp);
      expect(tx.balanceAfter?.majorUnits, closeTo(18450.00, 0.01));
    });
  });

  group('EGP is not mistaken for a foreign currency', () {
    test('reads "E£" as EGP and not as GBP', () {
      final tx = parsed(
        'Your account ending with#1234 was debited with E£ 250.00 at TALABAT '
        'on 19/08/26. Your available balance is E£ 4500.00',
      );

      expect(tx.amount.currency, Currency.egp);
      expect(tx.amount.majorUnits, closeTo(250.00, 0.01));
    });

    test('prefers the EGP amount a verb names over a bracketed USD one', () {
      // CIB settles a foreign charge in EGP and quotes the original alongside.
      // The EGP figure is what actually left the account.
      final tx = parsed(
        'Your credit card ending with#7956 was charged for EGP 2910.00 '
        '(USD 60.00) at CLAUDE.AI on 20/08/26. Card available limit is EGP '
        '148300.00',
      );

      expect(tx.amount.currency, Currency.egp);
      expect(tx.amount.majorUnits, closeTo(2910.00, 0.01));
    });
  });

  group('a stated balance or limit is never the transaction amount', () {
    test('reads the charge printed after its currency token', () {
      // Was the test 'documents the figure-before-currency gap': the limit came
      // first in the text and the generic tier took it. Now the limit figure is
      // refused outright, so the tier falls through to the figure-then-token
      // pattern that does reach the real charge.
      final tx = parsed(
        'Card available limit is EGP 77276.86. Your credit card was charged '
        'for 1338.00 EGP at Instashop',
      );

      expect(tx.amount.majorUnits, closeTo(1338.00, 0.01));
    });

    test('refuses the message rather than booking the limit as the amount', () {
      // An unsupported currency: no pattern can name the amount, and the only
      // EGP figure in the body is the limit. Reporting nothing is the honest
      // answer - surfacing as unparsed - where reporting EGP 148,300.00 is not.
      final result = parser.parse(_message(
        'Your credit card ending with#7956 was charged for CHF 60.00 at '
        'MIGROS on 20/08/26. Card available limit is EGP 148300.00',
      ));

      expect(result, isA<ParseSkipped>());
    });

    test('refuses the message rather than booking the balance as the amount',
        () {
      final result = parser.parse(_message(
        'CIB: Your card ending 1234 was used for a purchase of CHF 60.00 at '
        'MIGROS on 18/08/2026. Avl Bal: EGP 18,450.00',
      ));

      expect(result, isA<ParseSkipped>());
    });
  });
}

RawFinancialMessage _message(String body) {
  return RawFinancialMessage(
    body: body,
    sender: 'CIB',
    receivedAt: DateTime(2026, 8, 20, 21, 0, 0),
    source: TransactionSource.androidSms,
  );
}

/// The user's real credit-card wording, with the charge in USD - including the
/// double spaces the bank sends and the trailing URL.
const _usdCcCharge =
    'Your credit card ending with#7956 was charged for USD 60.00 at '
    'CLAUDE.AI on 20/08/26  at 20:40. Card available limit is EGP  148300.00. '
    'For more details, please visit https://cib.eg/mb';

const _usdPurchase =
    'CIB: Your card ending 1234 was used for a purchase of USD 60.00 at '
    'NETFLIX.COM on 18/08/2026. Avl Bal: EGP 18,450.00';
