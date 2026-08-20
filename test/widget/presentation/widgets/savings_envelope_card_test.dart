import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:spendora/domain/enums/envelope_kind.dart';
import 'package:spendora/presentation/widgets/envelope_card.dart';
import '../../../test_utils/test_helpers.dart';

/// How [EnvelopeCard] reads a savings envelope.
///
/// The card is the one place a user sees the percentage, so it is the place a
/// savings envelope would most visibly be mis-read: showing "100%" in the
/// overspent red on a goal that has just been met would say the opposite of
/// what happened.
void main() {
  group('EnvelopeCard for a savings envelope', () {
    testWidgets('shows progress towards the goal, not budget consumed',
        (tester) async {
      // 250.00 saved of a 1000.00 goal.
      final envelope = TestData.envelope(
        name: 'Holiday',
        kind: EnvelopeKind.savings,
        allocated: 25000,
        spent: 0,
        target: 100000,
      );

      await tester.pumpWidget(wrapWithMaterial(EnvelopeCard(envelope: envelope)));

      expect(find.text('25%'), findsOneWidget);
    });

    testWidgets('a spending envelope with the same figures reads the other way',
        (tester) async {
      // The control. Allocated 250.00 with 0 spent is 0% consumed, where the
      // savings envelope above is 25% of the way to its goal.
      final envelope = TestData.envelope(
        name: 'Groceries',
        allocated: 25000,
        spent: 0,
      );

      await tester.pumpWidget(wrapWithMaterial(EnvelopeCard(envelope: envelope)));

      expect(find.text('0%'), findsOneWidget);
    });

    testWidgets('a met goal is not painted as an overspend', (tester) async {
      final envelope = TestData.envelope(
        name: 'Holiday',
        kind: EnvelopeKind.savings,
        allocated: 100000,
        spent: 0,
        target: 100000,
      );

      await tester.pumpWidget(wrapWithMaterial(EnvelopeCard(envelope: envelope)));

      expect(find.text('100%'), findsOneWidget);

      final bar = tester.widget<LinearProgressIndicator>(
        find.byType(LinearProgressIndicator),
      );
      // Green, the success colour - never the red a spending envelope gets at
      // 100%.
      expect(bar.valueColor?.value, const Color(0xFF10B981));
    });

    testWidgets('a spending envelope over budget is still painted red',
        (tester) async {
      final envelope = TestData.envelope(allocated: 50000, spent: 60000);

      await tester.pumpWidget(wrapWithMaterial(EnvelopeCard(envelope: envelope)));

      final bar = tester.widget<LinearProgressIndicator>(
        find.byType(LinearProgressIndicator),
      );
      expect(bar.valueColor?.value, const Color(0xFFEF4444));
    });

    testWidgets('the details row names the goal figures', (tester) async {
      final envelope = TestData.envelope(
        name: 'Holiday',
        kind: EnvelopeKind.savings,
        allocated: 25000,
        spent: 0,
        target: 100000,
      );

      await tester.pumpWidget(
        wrapWithMaterial(EnvelopeCard(envelope: envelope, showDetails: true)),
      );

      expect(find.text('Saved'), findsOneWidget);
      expect(find.text('Goal'), findsOneWidget);
      expect(find.text('To go'), findsOneWidget);
      // The budget wording belongs to the other kind.
      expect(find.text('Allocated'), findsNothing);
      expect(find.text('Spent'), findsNothing);
    });

    testWidgets('the details row says the goal was reached', (tester) async {
      final envelope = TestData.envelope(
        kind: EnvelopeKind.savings,
        allocated: 100000,
        spent: 0,
        target: 100000,
      );

      await tester.pumpWidget(
        wrapWithMaterial(EnvelopeCard(envelope: envelope, showDetails: true)),
      );

      expect(find.text('Reached'), findsOneWidget);
      expect(find.text('To go'), findsNothing);
    });

    testWidgets('the headline is what is left in the pot after a withdrawal',
        (tester) async {
      // 1000.00 put in, 250.00 taken back out: the card leads with the 750.00
      // still saved, not with the 1000.00 that was ever contributed.
      final envelope = TestData.envelope(
        kind: EnvelopeKind.savings,
        allocated: 100000,
        spent: 25000,
        target: 100000,
      );

      // showDetails off so the only money on the card is the headline; with
      // the details row present, its own "Saved" figure would mask a headline
      // showing the wrong one.
      await tester.pumpWidget(wrapWithMaterial(EnvelopeCard(envelope: envelope)));

      expect(find.textContaining('750'), findsOneWidget);
      expect(find.textContaining('1,000'), findsNothing);
      expect(find.text('75%'), findsOneWidget);
    });

    testWidgets('a savings envelope with no goal set does not crash',
        (tester) async {
      final envelope = TestData.envelope(
        kind: EnvelopeKind.savings,
        allocated: 25000,
        spent: 0,
      );

      await tester.pumpWidget(
        wrapWithMaterial(EnvelopeCard(envelope: envelope, showDetails: true)),
      );

      expect(find.byType(EnvelopeCard), findsOneWidget);
      expect(find.text('0%'), findsOneWidget);
    });
  });
}
