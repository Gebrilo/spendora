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

  group('current CIB message formats', () {
    test('classifies a credit-card charge as a purchase', () {
      expect(
        parser.classify(_createMessage(_ccCharge)),
        MessageClassification.purchase,
      );
    });

    test('classifies an account debit as a purchase', () {
      expect(
        parser.classify(_createMessage(_accountDebit)),
        MessageClassification.purchase,
      );
    });

    // The auxiliary-verb pattern carries the charge wording only when it keeps
    // its preposition. Drop the "for"/"with" and the card pattern is the only
    // one left that can reach the message - and it could not cross the "with#"
    // separator, so this classified as unknown.
    test('classifies a charge with no preposition through the same separator',
        () {
      expect(
        parser.classify(_createMessage(
          'Your credit card ending with#7956 was charged EGP 1338.00 at Instashop',
        )),
        MessageClassification.purchase,
      );
    });

    // The suffix is what picks the account an import lands in, so losing it
    // sends every current-format import to whichever bank account comes first.
    test('reads the card suffix from "ending with#7956"', () {
      final result = parser.parse(_createMessage(_ccCharge));

      expect(result, isA<ParseSuccess>());
      expect((result as ParseSuccess).transaction.cardSuffix, '7956');
    });

    test('reads the account suffix from "account ending with#1234"', () {
      final result = parser.parse(_createMessage(_accountDebit));

      expect(result, isA<ParseSuccess>());
      expect((result as ParseSuccess).transaction.cardSuffix, '1234');
    });

    // A debit notification names the account, and abbreviates it - so "a/c"
    // and "acct" are nouns in their own right, not spellings of "account" a
    // reader can leave out.
    test('reads the suffix from an abbreviated "a/c xxxx1234"', () {
      final result = parser.parse(_createMessage(
        'Your a/c xxxx1234 was debited with EGP 250.00 at TALABAT',
      ));

      expect(result, isA<ParseSuccess>());
      expect((result as ParseSuccess).transaction.cardSuffix, '1234');
    });

    // The word boundaries on the suffix nouns. Unanchored, "card" matched
    // inside "discard" and "ending" inside "pending" and "Spending", so each of
    // these took the decoy's digits instead of the card's and routed the import
    // into whichever account really ends in them - a real but wrong account,
    // which is worse than no suffix at all.
    test('does not take a suffix from the digits inside another word', () {
      const decoys = [
        'Please discard 1234 old statements.',
        'Your request is pending 1234 approval.',
        'Spending 4500 EGP this month.',
      ];

      for (final decoy in decoys) {
        final result = parser.parse(_createMessage(
          '$decoy Your credit card ending with#7956 was charged for EGP '
          '1338.00 at Instashop',
        ));

        expect(result, isA<ParseSuccess>(), reason: decoy);
        expect((result as ParseSuccess).transaction.cardSuffix, '7956',
            reason: decoy);
      }
    });

    // A whole account number is not a suffix. The account nouns made this
    // reachable: "a/c 100012345678" took its first four digits, 1000, and sent
    // the import to whatever account really ends 1000. Reading nothing is the
    // correct answer, and the parse must still succeed - the transaction is
    // real, only its account is unknown.
    test('takes no suffix from a full account number', () {
      final result = parser.parse(_createMessage(
        'Your A/C 100012345678 was debited with EGP 250.00 at TALABAT',
      ));

      expect(result, isA<ParseSuccess>());
      expect((result as ParseSuccess).transaction.cardSuffix, isNull);
    });

    // The word boundary that fixed "discard" cut off the compound card nouns
    // with it, and "Mastercard" is ordinary CIB wording - so this wording, a
    // purchase before the boundary existed, silently became unknown.
    test('classifies a charge to a branded compound card noun', () {
      expect(
        parser.classify(_createMessage(
          'Your Mastercard was charged EGP 1338.00 at Instashop',
        )),
        MessageClassification.purchase,
      );
    });

    // The two patterns must agree about one message: this classified as a
    // purchase through the brand list while yielding no suffix at all, because
    // only the purchase pattern knew the brands. Asserting both together is what
    // pins the agreement.
    test('classifies a branded card debit and reads its suffix', () {
      final result = parser.parse(_createMessage(
        'Your mastercard xxxx1234 was debited EGP 100.00 at Shop',
      ));

      expect(result, isA<ParseSuccess>());
      final tx = (result as ParseSuccess).transaction;
      expect(tx.type, TransactionType.purchase);
      expect(tx.cardSuffix, '1234');
    });

    // The preposition-less "xxxx" spelling reaches no other pattern: without a
    // "for"/"with" the auxiliary-verb rule cannot carry it, so the card entry is
    // the only thing standing between this and unknown.
    test('classifies a preposition-less xxxx debit as a purchase', () {
      expect(
        parser.classify(_createMessage(
          'Your card xxxx1234 was debited EGP 100.00 at Shop',
        )),
        MessageClassification.purchase,
      );
    });

    // Pins the word boundary on the purchase entry. The invariant that matters
    // is that it is not a purchase - unanchored, "card" matched inside
    // "discard" and booked a statement notice as a charge.
    test('does not book a statement notice mentioning "discard"', () {
      expect(
        parser.classify(_createMessage(
          'Please discard charged statements from last month',
        )),
        isNot(MessageClassification.purchase),
      );
    });

    test('still classifies a fee as a fee, not a purchase', () {
      expect(
        parser.classify(
          _createMessage('CIB: A service fee of EGP 20.00 was charged for SMS alerts'),
        ),
        MessageClassification.fee,
      );
    });

    // The fee check sits between the refund and purchase checks, not at the
    // head of the block: feePatterns matches a bare "charges of", so a fee
    // promoted above these two would book a refund and a withdrawal as fees -
    // turning an inflow into an outflow in the refund case.
    test('still classifies a reversed fee as a refund, not a fee', () {
      expect(
        parser.classify(
          _createMessage(
            'Reversal of the monthly service fee of EGP 20.00 has been '
            'credited to your account',
          ),
        ),
        MessageClassification.refund,
      );
    });

    test('still classifies a withdrawal quoting charges as a withdrawal', () {
      expect(
        parser.classify(
          _createMessage(
            'Cash withdrawal of EGP 2000.00 from ATM. Charges of EGP 15.00 '
            'applied.',
          ),
        ),
        MessageClassification.atmWithdrawal,
      );
    });

    // A decline says the money did not move. The invariant that matters is
    // that it is not a purchase - inventing a charge is worse than missing
    // one, because an invented EGP 500 spend is indistinguishable from a real
    // import afterwards. It currently falls through to unknown, which is
    // asserted only to pin the behaviour, not because unknown is the goal.
    test('does not book a declined transaction as a purchase', () {
      expect(
        parser.classify(
          _createMessage(
            'Your transaction of EGP 500.00 at NOON was declined. Your card '
            'has not been charged for this amount.',
          ),
        ),
        MessageClassification.unknown,
      );
    });

    test('takes the charged amount, not the available limit', () {
      // Limit-first ordering: a guard, so the amount is chosen by what the
      // sentence says happened rather than by which number comes first.
      final result = parser.parse(_createMessage(
        'Card available limit is EGP 77276.86. Your credit card ending '
        'with#7956 was charged for EGP 1338.00 at Instashop',
      ));

      expect(result, isA<ParseSuccess>());
      expect((result as ParseSuccess).transaction.amount.majorUnits,
          closeTo(1338.00, 0.01));
    });

    // The verb-anchored pattern requires the EGP token precisely so a bare
    // digit run next to the verb - a reference number here, but a date, a time
    // or a percentage elsewhere - cannot be read as the amount.
    test('does not read a reference number as the amount', () {
      final result =
          parser.parse(_createMessage('CIB: Purchase 884321 of EGP 625.40 at CARREFOUR'));

      expect(result, isA<ParseSuccess>());
      expect((result as ParseSuccess).transaction.amount.majorUnits,
          closeTo(625.40, 0.01));
    });

    // Balance-first ordering is what the second verb-anchored pattern is for:
    // the figure precedes its verb, so nothing anchored on the verb can reach
    // it, and the generic patterns would take the balance printed first.
    test('takes the transferred amount, not a balance printed before it', () {
      final result = parser.parse(_createMessage(
        'Available balance is EGP 7500.00. An amount of EGP 5000.00 has been '
        'credited to your account ending with#1234 from AHMED ALI via InstaPay',
      ));

      expect(result, isA<ParseSuccess>());
      expect((result as ParseSuccess).transaction.amount.majorUnits,
          closeTo(5000.00, 0.01));
    });

    // A message may print its amount before its verb, and the forward-looking
    // pattern cannot reach backwards - so it anchors on the next verb that does
    // have a figure beside it, in a different sentence, and reports that. Here
    // that turned a EGP 1000 instalment into the EGP 12000 purchase it was
    // taken against.
    test('takes the instalment amount, not the purchase behind it', () {
      final result = parser.parse(_createMessage(
        'An instalment of EGP 1000.00 was debited with your account ending '
        'with#1234 for your purchase of EGP 12000.00 at B.TECH. Available '
        'balance is EGP 5000.00',
      ));

      expect(result, isA<ParseSuccess>());
      expect((result as ParseSuccess).transaction.amount.majorUnits,
          closeTo(1000.00, 0.01));
    });

    // "You have spent X of your monthly limit" is a running total, not a
    // transaction, which is why "spent" is not one of the anchoring verbs.
    test('takes the charged amount, not a cumulative spend against a limit',
        () {
      final result = parser.parse(_createMessage(
        'EGP 1338.00 has been charged for your credit card ending with#7956 '
        'at Instashop. You have spent EGP 20000.00 of your monthly limit.',
      ));

      expect(result, isA<ParseSuccess>());
      expect((result as ParseSuccess).transaction.amount.majorUnits,
          closeTo(1338.00, 0.01));
    });

    // The classifier already recognised these wordings while the extractor
    // could not read their figures, so the amount fell through to the generic
    // patterns and became whichever number came first - the balance.
    test('reads a fee settled after the balance is printed', () {
      final result = parser.parse(_createMessage(
        'Your available balance is EGP 200.00. A service fee of EGP 300.00 '
        'was settled from your account ending with#1234',
      ));

      expect(result, isA<ParseSuccess>());
      expect((result as ParseSuccess).transaction.amount.majorUnits,
          closeTo(300.00, 0.01));
    });

    test('reads a fee deducted after the balance is printed', () {
      final result = parser.parse(_createMessage(
        'Your available balance is EGP 4150.00. An annual fee of EGP 350.00 '
        'was deducted from your account ending with#1234',
      ));

      expect(result, isA<ParseSuccess>());
      expect((result as ParseSuccess).transaction.amount.majorUnits,
          closeTo(350.00, 0.01));
    });

    // Reward points are not money. Requiring the currency token after
    // "amount of" is what keeps this from booking a phantom EGP 500 inflow -
    // the same invariant as the declined-transaction guard above: inventing an
    // amount is worse than extracting none.
    test('does not read reward points as an amount', () {
      final result = parser.parse(_createMessage(
        'An amount of 500 reward points has been credited to your loyalty '
        'account',
      ));

      expect(result, isA<ParseSkipped>());
    });

    // "is"/"are" describe a standing arrangement rather than an event, which is
    // why the reverse pattern admits only past and perfect auxiliaries. This
    // booked the recurring EGP 15.00 SMS fee as the purchase.
    test('reads the charge, not a fee charged habitually beside it', () {
      final result = parser.parse(_createMessage(
        'EGP 15.00 is charged monthly for SMS alerts. Your card was charged '
        'for EGP 1338.00 at Instashop',
      ));

      expect(result, isA<ParseSuccess>());
      expect((result as ParseSuccess).transaction.amount.majorUnits,
          closeTo(1338.00, 0.01));
    });

    // "spent EGP X at MERCHANT" is an event - the one "spent" wording that
    // names a transaction - so it gets a pattern of its own, and needs one:
    // the figure trails the credit limit, so the generic patterns take the
    // limit.
    test('reads a spend event printed after the credit limit', () {
      final result = parser.parse(_createMessage(
        'Card available limit is EGP 77276.86. Your credit card was used, you '
        'spent EGP 1338.00 at Instashop',
      ));

      expect(result, isA<ParseSuccess>());
      expect((result as ParseSuccess).transaction.amount.majorUnits,
          closeTo(1338.00, 0.01));
    });

    // The running total is quoted ahead of the real charge here, so a pattern
    // matching bare "spent" reports EGP 20000.00 instead of what happened.
    // Two things prevent that - the spend-event rule requires a trailing
    // "at"/"on", and it sits below the forward pattern - and measured, either
    // alone is enough for this message: it only misreads if both are dropped.
    // The pair is pinned here because the cheap-looking simplification is to
    // drop one.
    test('ignores a spend-to-date quoted before the charge', () {
      final result = parser.parse(_createMessage(
        'You have spent EGP 20000.00 of your monthly limit. Your credit card '
        'ending with#7956 was charged for EGP 1338.00 at Instashop',
      ));

      expect(result, isA<ParseSuccess>());
      expect((result as ParseSuccess).transaction.amount.majorUnits,
          closeTo(1338.00, 0.01));
    });

    // Guard for the verbs the forward pattern gained - deposited, refunded,
    // reversed, settled, deducted, paid. This wording puts the verb ahead of
    // its figure, so only the forward pattern reaches it; drop "refunded" from
    // that alternation and the amount becomes the balance, EGP 5000.00.
    test('reads a refund whose verb precedes its figure', () {
      final result = parser.parse(_createMessage(
        'Available balance is EGP 5000.00. Your card ending 1234 was refunded '
        'EGP 500.00 by CARREFOUR',
      ));

      expect(result, isA<ParseSuccess>());
      expect((result as ParseSuccess).transaction.amount.majorUnits,
          closeTo(500.00, 0.01));
    });

    // CHARACTERIZATION, NOT A GUARD. The asserted value is the bug: none of the
    // verb-anchored patterns can read a figure printed before its currency
    // token ("charged for 1338.00 EGP"), so this falls through to the generic
    // patterns and returns the credit limit - the exact failure the first test
    // in this group prevents for the token-first spelling. Asserted so the
    // remaining cost is visible in the suite and a future fix has somewhere to
    // land; when that fix arrives, change this to expect 1338.00.
    // Was 'documents the figure-before-currency gap', which asserted the limit.
    // A figure printed before its token still reaches no verb-anchored pattern,
    // but the generic tier no longer takes the limit on the way past: see
    // `CibMessageParser._extractAmount`, and cib_parser_currency_test.dart for
    // the rest of that behaviour.
    test('closes the figure-before-currency gap', () {
      final result = parser.parse(_createMessage(
        'Card available limit is EGP 77276.86. Your credit card was charged '
        'for 1338.00 EGP at Instashop',
      ));

      expect(result, isA<ParseSuccess>());
      expect((result as ParseSuccess).transaction.amount.majorUnits,
          closeTo(1338.00, 0.01));
    });

    // Pins the user's verbatim message. Not the guard for verb anchoring: this
    // was already green beforehand, because the charge happens to be the first
    // figure in the text.
    test('parses the amount of the real credit-card charge', () {
      final result = parser.parse(_createMessage(_ccCharge));

      expect(result, isA<ParseSuccess>());
      final tx = (result as ParseSuccess).transaction;
      expect(tx.type, TransactionType.purchase);
      expect(tx.amount.majorUnits, closeTo(1338.00, 0.01));
    });

    test('reads a balance written as "balance is EGP X"', () {
      final result = parser.parse(_createMessage(_accountDebit));

      expect(result, isA<ParseSuccess>());
      expect((result as ParseSuccess).transaction.balanceAfter?.majorUnits,
          closeTo(4500.00, 0.01));
    });

    test('records a credit limit as metadata, never as the balance', () {
      final result = parser.parse(_createMessage(_ccCharge));

      expect(result, isA<ParseSuccess>());
      final tx = (result as ParseSuccess).transaction;
      // The message states no balance at all - only how much limit is left.
      expect(tx.balanceAfter, isNull);
      expect(tx.metadata['available_limit'], '7727686');
    });

    test('names a card charge after the merchant', () {
      final result = parser.parse(_createMessage(_ccCharge));

      expect(result, isA<ParseSuccess>());
      expect((result as ParseSuccess).transaction.merchantRaw, 'Instashop');
    });

    test('names an incoming transfer after the sender, without the channel', () {
      final result = parser.parse(_createMessage(_incomingTransfer));

      expect(result, isA<ParseSuccess>());
      expect((result as ParseSuccess).transaction.merchantRaw, 'AHMED ALI');
    });

    test('never names a transaction after the account it touched', () {
      final result = parser.parse(_createMessage(
        'CIB: Refund of EGP 500.00 has been credited to your card',
      ));

      expect(result, isA<ParseSuccess>());
      // "your card" is the user's own side of the sentence, not a payer.
      expect((result as ParseSuccess).transaction.merchantRaw, 'Refund');
    });

    // The two rows that prove the filter discriminates by the *shape* of a
    // self-referential clause rather than by vocabulary. An earlier version
    // rejected any capture containing "card"/"balance"/"limit"/"account"/
    // "wallet" anywhere, and stripped a leading article; between them they
    // cost these two names and nine more, measured.
    test('keeps a merchant name that contains an instrument word', () {
      final result = parser.parse(_createMessage(
        'CIB: Your card was charged for EGP 100.00 at GIFT CARD STORE',
      ));

      expect(result, isA<ParseSuccess>());
      expect((result as ParseSuccess).transaction.merchantRaw,
          'GIFT CARD STORE');
    });

    test('keeps a merchant name that opens with an article', () {
      final result = parser.parse(_createMessage(
        'CIB: Your card was charged for EGP 100.00 at THE BODY SHOP',
      ));

      expect(result, isA<ParseSuccess>());
      expect((result as ParseSuccess).transaction.merchantRaw,
          'THE BODY SHOP');
    });

    // The three self-referential shapes, one test each: possessive plus
    // instrument, possessive plus instrument plus digits, and a bare
    // instrument named with its digits. Each must fall through to the label
    // for the transaction kind rather than name the user's own account.
    test('never names a refund after the card it was credited to', () {
      final result = parser.parse(_createMessage(
        'CIB: A refund of EGP 500.00 was credited to your card ending 1234',
      ));

      expect(result, isA<ParseSuccess>());
      expect((result as ParseSuccess).transaction.merchantRaw, 'Refund');
    });

    test('never names a transfer between the user\'s own accounts', () {
      final result = parser.parse(_createMessage(
        'CIB: EGP 1000.00 was transferred to your account ending with#1234 '
        'on 16/08/26',
      ));

      expect(result, isA<ParseSuccess>());
      expect((result as ParseSuccess).transaction.merchantRaw,
          'Transfer Sent');
    });

    test('never names a transfer after a bare instrument and its digits', () {
      final result = parser.parse(_createMessage(
        'CIB: EGP 100.00 was transferred to card ending 5678 on 16/08/26',
      ));

      expect(result, isA<ParseSuccess>());
      expect((result as ParseSuccess).transaction.merchantRaw,
          'Transfer Sent');
    });

    // The merchant clause is not always followed by a date or a full stop.
    // Without "was" as a terminator the lazy capture ran through the passive
    // clause to end-of-string and stored "CARREFOUR was paid by your card
    // ending 1234" as the merchant name. It was masked while _cleanPartyName
    // rejected any capture containing "card", which turned it into a missing
    // merchant rather than a wrong one.
    test('stops a merchant name at the passive clause that follows it', () {
      final result = parser.parse(_createMessage(
        'CIB: A purchase of EGP 100.00 at CARREFOUR was paid by your card '
        'ending 1234',
      ));

      expect(result, isA<ParseSuccess>());
      expect((result as ParseSuccess).transaction.merchantRaw, 'CARREFOUR');
    });

    test('leaves a merchant followed by a date untouched', () {
      final result = parser.parse(_createMessage(_accountDebit));

      expect(result, isA<ParseSuccess>());
      expect((result as ParseSuccess).transaction.merchantRaw, 'TALABAT');
    });

    test('does not read a merchant name as the balance', () {
      final result = parser.parse(_createMessage(
        'Your card was charged for EGP 100.00 at GLOBAL 500 STORE',
      ));

      expect(result, isA<ParseSuccess>());
      final tx = (result as ParseSuccess).transaction;
      expect(tx.merchantRaw, 'GLOBAL 500 STORE');
      // "GLOBAL" ends in the letters "bal", so an unanchored balance pattern
      // read the 500 out of the merchant's own name. The message states no
      // balance at all.
      expect(tx.balanceAfter, isNull);
    });

    test('dates the transaction from the message body', () {
      final result = parser.parse(_createMessage(_ccCharge));

      expect(result, isA<ParseSuccess>());
      expect((result as ParseSuccess).transaction.transactionDate,
          DateTime(2026, 8, 20, 20, 40));
    });

    test('dates a transaction with no stated time at midnight', () {
      final result = parser.parse(_createMessage(_cashWithdrawal));

      expect(result, isA<ParseSuccess>());
      expect((result as ParseSuccess).transaction.transactionDate,
          DateTime(2026, 8, 18));
    });

    test('falls back to the message timestamp when the body states no date', () {
      final result = parser.parse(_createMessage(
        'CIB: Your card ending 1234 was charged for EGP 100.00 at SHOP',
      ));

      expect(result, isA<ParseSuccess>());
      // _createMessage stamps every sample with this receivedAt.
      expect((result as ParseSuccess).transaction.transactionDate,
          DateTime(2026, 8, 18, 12, 0, 0));
    });

    // The two guards, one test each. Neither is exercised by the three tests
    // above: delete the plausibility window or the rollover check and they all
    // still pass, while a month-first "on 03/15/2025" or a due date the message
    // states for next week silently becomes the transaction's own date.
    test('rejects a date the message cannot yet know about', () {
      final result = parser.parse(_createMessage(
        'CIB: Your card ending 1234 was charged for EGP 100.00 at SHOP on '
        '25/08/26',
      ));

      expect(result, isA<ParseSuccess>());
      expect((result as ParseSuccess).transaction.transactionDate,
          DateTime(2026, 8, 18, 12, 0, 0));
    });

    test('rejects a date that only exists by rolling over into next month', () {
      final result = parser.parse(_createMessage(
        'CIB: Your card ending 1234 was charged for EGP 100.00 at SHOP on '
        '31/02/26',
      ));

      expect(result, isA<ParseSuccess>());
      // DateTime(2026, 2, 31) is the 3rd of March, a real date the bank never
      // stated, so the timestamp is the safer answer.
      expect((result as ParseSuccess).transaction.transactionDate,
          DateTime(2026, 8, 18, 12, 0, 0));
    });

    test('classifies a transfer out of the account as outgoing', () {
      expect(
        parser.classify(_createMessage(_outgoingTransfer)),
        MessageClassification.outgoingTransfer,
      );
    });

    test('parses an outgoing transfer as a transfer to the recipient', () {
      final result = parser.parse(_createMessage(_outgoingTransfer));

      expect(result, isA<ParseSuccess>());
      final tx = (result as ParseSuccess).transaction;
      expect(tx.type, TransactionType.transfer);
      expect(tx.amount.majorUnits, closeTo(1000.00, 0.01));
      expect(tx.merchantRaw, 'MOHAMED');
    });

    test('still classifies money arriving as an incoming transfer', () {
      expect(
        parser.classify(_createMessage(_incomingTransfer)),
        MessageClassification.incomingTransfer,
      );
    });

    // Testing outgoing before incoming exposed CIB's marketing tail: a bare
    // "transfer to" mid-sentence is an instruction, not an event, and it is
    // appended to messages about money *arriving*. Measured before the
    // clause-initial anchor in outgoingTransferPatterns, this row classified as
    // outgoingTransfer and booked a EGP 5000 credit as a EGP 5000 debit.
    test('keeps money arriving incoming despite a transfer instruction', () {
      expect(
        parser.classify(_createMessage(
          'CIB: An amount of EGP 5000.00 has been credited to your account '
          'ending with#1234 from AHMED ALI via InstaPay on 17/08/26. You may '
          'now transfer to your beneficiaries via the CIB app',
        )),
        MessageClassification.incomingTransfer,
      );
    });

    // The mirror of the outgoing pattern. CIB writes an arriving transfer with
    // the same verb and the possessive on the other side, and the incoming
    // patterns need "transfer from" as two adjacent words - so this wording
    // matched neither, and real money arriving was never imported.
    test('classifies money arriving as an incoming transfer', () {
      final message = _createMessage(
        'CIB: EGP 2000.00 was transferred from AHMED ALI to your account '
        'ending with#1234 on 17/08/26. Available balance is EGP 9000.00',
      );

      expect(parser.classify(message), MessageClassification.incomingTransfer);

      final result = parser.parse(message);
      expect(result, isA<ParseSuccess>());
      final tx = (result as ParseSuccess).transaction;
      expect(tx.type, TransactionType.income);
      expect(tx.amount.majorUnits, closeTo(2000.00, 0.01));
      expect(tx.merchantRaw, 'AHMED ALI');
    });

    // A transfer between two of the user's own accounts matches both patterns,
    // and outgoing is checked first on purpose: the row is booked against the
    // account the money left. Before the qualifier was allowed in the account
    // noun it matched neither pattern, because the outgoing one required "from
    // your account" as adjacent words.
    test('books a transfer between own accounts against the source', () {
      expect(
        parser.classify(_createMessage(
          'CIB: EGP 1000.00 was transferred from your current account to your '
          'savings account on 17/08/26',
        )),
        MessageClassification.outgoingTransfer,
      );
    });

    // The incoming pattern's left half - "transferred from anyone" - settles no
    // direction on its own, so its right half must be about the same transfer.
    // Measured before the span was bounded to one sentence: the "to your
    // account" of the fee sentence paired with the "transferred from" of the
    // transfer sentence and booked EGP 1000 leaving as EGP 1000 arriving.
    test('never reads a transfer out as arriving via a later clause', () {
      expect(
        parser.classify(_createMessage(
          'CIB: EGP 1000.00 was transferred from your wallet to MOHAMED. A fee '
          'of EGP 10.00 was charged to your account',
        )),
        isNot(MessageClassification.incomingTransfer),
      );
    });

    test('treats a bare balance notification as a balance inquiry', () {
      expect(
        parser.classify(_createMessage(
          'CIB: Your available balance is EGP 4500.00 as of 20/08/26',
        )),
        MessageClassification.balanceInquiry,
      );
    });

    test('leaves an unrecognised money message unknown, not a balance', () {
      // A wording no pattern covers. It must surface as unrecognised rather
      // than be quietly filed as a balance notification and dropped.
      expect(
        parser.classify(_createMessage(
          'CIB: EGP 300.00 was settled against your account. Balance: EGP 200.00',
        )),
        MessageClassification.unknown,
      );
    });

    // "deducted" and "reversed" are movement verbs transactionAmountPatterns
    // already parses an amount out of, and both were measured missing from
    // transactionVerbPattern - so this message was still being filed as a
    // balance notification and dropped, which is the catch-all reappearing one
    // verb along.
    test('surfaces a deducted amount as unrecognised, not a balance', () {
      expect(
        parser.classify(_createMessage(
          'CIB: EGP 50.00 has been deducted. Your balance is EGP 200.00',
        )),
        MessageClassification.unknown,
      );
    });

    // The wording Task 2 built an amount pattern for, which no purchase pattern
    // matched: the older "spent at/on" entry assumes the two words are
    // adjacent, so with a balance in the body the message was swallowed as a
    // balance inquiry and never imported.
    test('imports a spend the bank describes rather than names', () {
      final result = parser.parse(_createMessage(
        'CIB: You have spent EGP 300.00 at CARREFOUR. Available balance is EGP '
        '4500.00',
      ));

      expect(result, isA<ParseSuccess>());
      final tx = (result as ParseSuccess).transaction;
      expect(tx.type, TransactionType.purchase);
      expect(tx.amount.majorUnits, closeTo(300.00, 0.01));
      expect(tx.merchantRaw, 'CARREFOUR');
    });

    // The other half of that pattern: CIB reports spending against a credit
    // limit with the same verb, and a running total is not a transaction.
    // Asserted as "not a purchase" rather than as unknown so the guard survives
    // a future classification for summary messages.
    test('never books a running total against the limit as a purchase', () {
      final message = _createMessage(
        'CIB: You have spent EGP 20000.00 of your monthly limit. Available '
        'balance is EGP 4500.00',
      );

      expect(parser.classify(message), isNot(MessageClassification.purchase));
      expect(parser.parse(message), isA<ParseSkipped>());
    });

    // The same guard against the preposition the bank actually varies. CIB
    // sends monthly spending summaries, and while the entry accepted "on" as
    // well as "at" this row booked a EGP 5000 purchase that never happened -
    // as did "spent EGP 20000.00 on your monthly limit", the same running total
    // one preposition away from the row above.
    test('never books a monthly spending summary as a purchase', () {
      final message = _createMessage(
        'CIB: You have spent EGP 5000.00 on shopping this month. Available '
        'balance is EGP 4500.00',
      );

      expect(parser.classify(message), isNot(MessageClassification.purchase));
      expect(parser.parse(message), isA<ParseSkipped>());
    });

    test('classifies a debit from a salary account as a purchase', () {
      final result = parser.parse(_createMessage(
        'Your salary account ending with#1234 was debited with EGP 250.00 at '
        'TALABAT on 19/08/26',
      ));

      expect(result, isA<ParseSuccess>());
      final tx = (result as ParseSuccess).transaction;
      // Named the account, not the payment: EGP 250 leaving, not arriving.
      expect(tx.type, TransactionType.purchase);
      expect(tx.type.direction, TransactionDirection.outflow);
    });

    test('still classifies a credit naming both account and payment as salary', () {
      expect(
        parser.classify(_createMessage(
          'Your salary account has been credited with your salary of EGP 20000.00',
        )),
        MessageClassification.salary,
      );
    });

    test('recognises a withdrawal the bank describes rather than names', () {
      final result = parser.parse(_createMessage(
        'Your card ending with#7956 was used at an ATM to withdraw EGP 2000.00. '
        'Available balance is EGP 2500.00',
      ));

      expect(result, isA<ParseSuccess>());
      final tx = (result as ParseSuccess).transaction;
      expect(tx.type, TransactionType.atmWithdrawal);
      expect(tx.amount.majorUnits, closeTo(2000.00, 0.01));
      // Cash out of an account is not envelope spending; a purchase would be,
      // so misclassifying this silently consumed a budget.
      expect(tx.type.affectsEnvelopeSpending, isFalse);
    });

    test('still classifies an ATM fee as a fee, not a withdrawal', () {
      // The ATM check runs first, so a fee that merely mentions an ATM must not
      // be caught by it.
      expect(
        parser.classify(_createMessage(
          'An ATM fee of EGP 5.00 was charged to your account',
        )),
        MessageClassification.fee,
      );
    });

    test('does not treat an ATM capability notice as a withdrawal', () {
      expect(
        parser.classify(_createMessage(
          'You can withdraw up to EGP 5000 daily from any ATM',
        )),
        isNot(MessageClassification.atmWithdrawal),
      );
    });

    test('claims a pasted message that names no bank', () {
      // A share-intent paste has no sender, and this body carries no "cib"
      // token, so the card shape is the only evidence supports() can use. It
      // scored 0.0 and was rejected as an unsupported bank, dropping the
      // message before any parsing ran.
      final pasted = RawFinancialMessage(
        body: _accountDebit,
        sender: null,
        receivedAt: DateTime(2026, 8, 19, 13, 2),
        source: TransactionSource.sharedText,
      );

      expect(parser.supports(pasted), greaterThanOrEqualTo(0.5));
      expect(parser.parse(pasted), isA<ParseSuccess>());
    });

    test('reads an amount written in Arabic numerals', () {
      final result = parser.parse(_createMessage(
        'Your account ending with#1234 was debited with EGP ١٣٣٨٫٠٠ at TALABAT '
        'on 19/08/26. Available balance is EGP 4500.00',
      ));

      expect(result, isA<ParseSuccess>());
      final tx = (result as ParseSuccess).transaction;
      // Not 4500.00: the balance is the figure this used to pick, because the
      // real amount was invisible to every ASCII-only capture class.
      expect(tx.amount.majorUnits, closeTo(1338.00, 0.01));
      expect(tx.merchantRaw, 'TALABAT');
    });

    test('reads a date written in Arabic numerals', () {
      final result = parser.parse(_createMessage(
        'Your account ending with#1234 was debited with EGP 250.00 at TALABAT '
        'on ٢٠/٠٨/٢٦',
      ));

      expect(result, isA<ParseSuccess>());
      expect((result as ParseSuccess).transaction.transactionDate,
          DateTime(2026, 8, 20));
    });

    test('hashes a pasted message the same on any day', () {
      // A share-intent paste carries receivedAt = now, not the bank's timestamp,
      // so hashing arrival imported the same message twice on two days.
      RawFinancialMessage pastedOn(DateTime day) => RawFinancialMessage(
            body: _accountDebit,
            sender: null,
            receivedAt: day,
            source: TransactionSource.sharedText,
          );

      final first = parser.parse(pastedOn(DateTime(2026, 8, 19, 13, 2)));
      final second = parser.parse(pastedOn(DateTime(2026, 8, 25, 9, 0)));

      expect(first, isA<ParseSuccess>());
      expect(second, isA<ParseSuccess>());
      expect((second as ParseSuccess).transaction.sourceHash,
          (first as ParseSuccess).transaction.sourceHash);
    });

    test('still tells two same-day, same-amount transactions apart', () {
      // Why a date belongs in the hash at all: a repeated charge must not
      // collapse into its predecessor.
      final a = parser.parse(_createMessage(
        'Your card ending with#7956 was charged for EGP 50.00 at CAFE on '
        '19/08/26 at 09:00',
      ));
      final b = parser.parse(_createMessage(
        'Your card ending with#7956 was charged for EGP 50.00 at CAFE on '
        '19/08/26 at 17:30',
      ));

      expect((a as ParseSuccess).transaction.sourceHash,
          isNot((b as ParseSuccess).transaction.sourceHash));
    });

    test('parses every current CIB wording, skipping none', () {
      // The whole point of this plan in one assertion: each of these was either
      // dropped, mis-signed or misnamed before it. If a future pattern change
      // breaks one, this fails by name rather than by a silent skip.
      final expected = <String, ({TransactionType type, double amount, String? merchant})>{
        _ccCharge: (type: TransactionType.purchase, amount: 1338.00, merchant: 'Instashop'),
        _accountDebit: (type: TransactionType.purchase, amount: 250.00, merchant: 'TALABAT'),
        _cashWithdrawal: (type: TransactionType.atmWithdrawal, amount: 2000.00, merchant: 'ATM Withdrawal'),
        _incomingTransfer: (type: TransactionType.income, amount: 5000.00, merchant: 'AHMED ALI'),
        _outgoingTransfer: (type: TransactionType.transfer, amount: 1000.00, merchant: 'MOHAMED'),
      };

      expected.forEach((body, want) {
        final result = parser.parse(_createMessage(body));
        expect(result, isA<ParseSuccess>(), reason: body);

        final tx = (result as ParseSuccess).transaction;
        expect(tx.type, want.type, reason: body);
        expect(tx.amount.majorUnits, closeTo(want.amount, 0.01), reason: body);
        expect(tx.merchantRaw, want.merchant, reason: body);
        // Stored unsigned; the direction carries the sign.
        expect(tx.amount.isPositive, isTrue, reason: body);
      });
    });

    test('signs every current CIB wording by its direction', () {
      // The user's original complaint was that everything read as positive.
      final expected = <String, TransactionDirection>{
        _ccCharge: TransactionDirection.outflow,
        _accountDebit: TransactionDirection.outflow,
        _cashWithdrawal: TransactionDirection.transfer,
        _incomingTransfer: TransactionDirection.inflow,
        _outgoingTransfer: TransactionDirection.transfer,
      };

      expected.forEach((body, direction) {
        final tx = (parser.parse(_createMessage(body)) as ParseSuccess).transaction;
        expect(tx.type.direction, direction, reason: body);
      });
    });

    test('reads the card or account a message names', () {
      // cardSuffix is what _resolveAccount matches on, so a missing one sends
      // the import to the fallback account rather than the right one.
      for (final body in [_ccCharge, _accountDebit, _cashWithdrawal]) {
        final tx = (parser.parse(_createMessage(body)) as ParseSuccess).transaction;
        expect(tx.cardSuffix, isNotNull, reason: body);
      }
    });

    test('dates every current CIB wording from its own body', () {
      final expected = <String, DateTime>{
        _ccCharge: DateTime(2026, 8, 20, 20, 40),
        _accountDebit: DateTime(2026, 8, 19, 13, 2),
        _cashWithdrawal: DateTime(2026, 8, 18),
        _incomingTransfer: DateTime(2026, 8, 17),
        _outgoingTransfer: DateTime(2026, 8, 16),
      };

      expected.forEach((body, date) {
        final tx = (parser.parse(_createMessage(body)) as ParseSuccess).transaction;
        expect(tx.transactionDate, date, reason: body);
      });
    });

    test('still declines a message from another bank', () {
      final hsbc = RawFinancialMessage(
        body: 'HSBC: Your card was used',
        sender: 'HSBC',
        receivedAt: DateTime(2026, 8, 19),
        source: TransactionSource.androidSms,
      );

      expect(parser.supports(hsbc), 0.0);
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

/// The user's real credit-card charge, verbatim - including the double spaces
/// the bank sends and the trailing URL.
const _ccCharge =
    'Your credit card ending with#7956 was charged for EGP 1338.00 at '
    'Instashop on 20/08/26  at 20:40. Card available limit is EGP  77276.86. '
    'For more details, please visit https://cib.eg/mb';

const _accountDebit =
    'Your account ending with#1234 was debited with EGP 250.00 at TALABAT on '
    '19/08/26 at 13:02. Your available balance is EGP 4500.00';

const _cashWithdrawal =
    'A cash withdrawal of EGP 2000.00 was made from your account ending '
    'with#1234 on 18/08/26. Available balance is EGP 2500.00';

const _incomingTransfer =
    'An amount of EGP 5000.00 has been credited to your account ending '
    'with#1234 from AHMED ALI via InstaPay on 17/08/26. Available balance is '
    'EGP 7500.00';

const _outgoingTransfer =
    'An amount of EGP 1000.00 has been transferred from your account ending '
    'with#1234 to MOHAMED on 16/08/26. Available balance is EGP 2500.00';
