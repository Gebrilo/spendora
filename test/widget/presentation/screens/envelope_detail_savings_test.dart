import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:spendora/application/providers/providers.dart';
import 'package:spendora/domain/entities/envelope.dart';
import 'package:spendora/domain/entities/transaction.dart';
import 'package:spendora/domain/enums/envelope_kind.dart';
import 'package:spendora/domain/value_objects/money.dart';
import 'package:spendora/presentation/screens/envelopes/envelope_detail_screen.dart';
import 'package:spendora/presentation/widgets/money_text.dart';
import '../../../test_utils/test_helpers.dart';

/// How the envelope detail screen reads a savings envelope.
void main() {
  Future<void> pumpDetail(WidgetTester tester, Envelope envelope) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          envelopeByIdProvider(envelope.id).overrideWith((ref) async => envelope),
          transactionsByEnvelopeProvider(envelope.id)
              .overrideWith((ref) async => <Transaction>[]),
        ],
        child: MaterialApp(
          home: EnvelopeDetailScreen(envelopeId: envelope.id),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  group('EnvelopeDetailScreen for a savings envelope', () {
    testWidgets('leads with what has been saved, against the goal',
        (tester) async {
      await pumpDetail(
        tester,
        TestData.envelope(
          id: 'holiday',
          name: 'Holiday',
          kind: EnvelopeKind.savings,
          allocated: 25000,
          spent: 0,
          target: 100000,
        ),
      );

      expect(find.text('Saved'), findsWidgets);
      expect(find.text('Goal'), findsOneWidget);
      expect(find.text('To go'), findsOneWidget);
      // 25% of the way there, not 0% of a budget consumed.
      expect(find.text('25%'), findsOneWidget);
      expect(find.text('Remaining'), findsNothing);
    });

    testWidgets('the headline figure is what is left in the pot',
        (tester) async {
      // 1000.00 put in, 250.00 taken back out. The headline leads with the
      // 750.00 still saved, not the 1000.00 ever contributed.
      await pumpDetail(
        tester,
        TestData.envelope(
          id: 'holiday-partial',
          name: 'Holiday',
          kind: EnvelopeKind.savings,
          allocated: 100000,
          spent: 25000,
          target: 100000,
        ),
      );

      // The headline is the first MoneyText on the screen, above the figures.
      final headline = tester.widgetList<MoneyText>(find.byType(MoneyText)).first;
      expect(headline.money, Money.egp(75000));
    });

    testWidgets('says the goal was reached rather than that it is overspent',
        (tester) async {
      await pumpDetail(
        tester,
        TestData.envelope(
          id: 'holiday-done',
          name: 'Holiday',
          kind: EnvelopeKind.savings,
          allocated: 100000,
          spent: 0,
          target: 100000,
        ),
      );

      expect(find.text('100%'), findsOneWidget);
      expect(find.text('Reached'), findsOneWidget);
      expect(
        find.textContaining('Goal reached'),
        findsOneWidget,
      );
    });

    testWidgets('a spending envelope still reads as a budget', (tester) async {
      await pumpDetail(
        tester,
        TestData.envelope(
          id: 'groceries',
          name: 'Groceries',
          allocated: 100000,
          spent: 25000,
        ),
      );

      expect(find.text('Remaining'), findsOneWidget);
      expect(find.text('Allocated'), findsOneWidget);
      expect(find.text('25%'), findsOneWidget);
      expect(find.text('Goal'), findsNothing);
    });

    testWidgets('the empty transaction list is worded for a goal',
        (tester) async {
      await pumpDetail(
        tester,
        TestData.envelope(
          id: 'holiday-empty',
          name: 'Holiday',
          kind: EnvelopeKind.savings,
          allocated: 0,
          spent: 0,
          target: 100000,
        ),
      );

      expect(find.text('Nothing paid into this goal yet'), findsOneWidget);
    });
  });
}
