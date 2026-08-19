import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:spendora/presentation/widgets/envelope_card.dart';
import '../../../test_utils/test_helpers.dart';

void main() {
  group('EnvelopeCard', () {
    testWidgets('displays envelope name', (tester) async {
      final envelope = TestData.envelope(name: 'Groceries');

      await tester.pumpWidget(
        wrapWithMaterial(
          EnvelopeCard(envelope: envelope),
        ),
      );

      expect(find.text('Groceries'), findsOneWidget);
    });

    testWidgets('displays percentage used', (tester) async {
      // 50% used (25000 of 50000)
      final envelope = TestData.envelope(
        allocated: 50000,
        spent: 25000,
      );

      await tester.pumpWidget(
        wrapWithMaterial(
          EnvelopeCard(envelope: envelope),
        ),
      );

      expect(find.text('50%'), findsOneWidget);
    });

    testWidgets('displays progress bar', (tester) async {
      final envelope = TestData.envelope();

      await tester.pumpWidget(
        wrapWithMaterial(
          EnvelopeCard(envelope: envelope),
        ),
      );

      expect(find.byType(LinearProgressIndicator), findsOneWidget);
    });

    testWidgets('shows available amount', (tester) async {
      // 25000 remaining (50000 allocated - 25000 spent)
      final envelope = TestData.envelope(
        allocated: 50000,
        spent: 25000,
      );

      await tester.pumpWidget(
        wrapWithMaterial(
          EnvelopeCard(envelope: envelope),
        ),
      );

      // Should show 250.00 (25000 piastres)
      expect(find.textContaining('250'), findsOneWidget);
    });

    testWidgets('handles overspent envelope', (tester) async {
      // Overspent by 10000
      final envelope = TestData.envelope(
        allocated: 30000,
        spent: 40000,
      );

      await tester.pumpWidget(
        wrapWithMaterial(
          EnvelopeCard(envelope: envelope),
        ),
      );

      // Percentage should be over 100
      expect(find.text('133%'), findsOneWidget);
    });

    testWidgets('shows details when showDetails is true', (tester) async {
      final envelope = TestData.envelope(
        allocated: 50000,
        spent: 25000,
      );

      await tester.pumpWidget(
        wrapWithMaterial(
          EnvelopeCard(
            envelope: envelope,
            showDetails: true,
          ),
        ),
      );

      expect(find.text('Allocated'), findsOneWidget);
      expect(find.text('Spent'), findsOneWidget);
      expect(find.text('Remaining'), findsOneWidget);
    });

    testWidgets('calls onTap when tapped', (tester) async {
      var tapped = false;
      final envelope = TestData.envelope();

      await tester.pumpWidget(
        wrapWithMaterial(
          EnvelopeCard(
            envelope: envelope,
            onTap: () => tapped = true,
          ),
        ),
      );

      await tester.tap(find.byType(EnvelopeCard));
      expect(tapped, isTrue);
    });

    testWidgets('displays icon based on envelope icon name', (tester) async {
      final envelope = TestData.envelope(
        icon: 'shopping_cart',
      );

      await tester.pumpWidget(
        wrapWithMaterial(
          EnvelopeCard(envelope: envelope),
        ),
      );

      expect(find.byIcon(Icons.shopping_cart), findsOneWidget);
    });

    testWidgets('displays fuel icon for gas station', (tester) async {
      final envelope = TestData.envelope(
        name: 'Fuel',
        icon: 'local_gas_station',
      );

      await tester.pumpWidget(
        wrapWithMaterial(
          EnvelopeCard(envelope: envelope),
        ),
      );

      expect(find.byIcon(Icons.local_gas_station), findsOneWidget);
    });

    testWidgets('handles zero allocation', (tester) async {
      final envelope = TestData.envelope(
        allocated: 0,
        spent: 0,
      );

      await tester.pumpWidget(
        wrapWithMaterial(
          EnvelopeCard(envelope: envelope),
        ),
      );

      // Should not crash
      expect(find.byType(EnvelopeCard), findsOneWidget);
    });
  });
}
