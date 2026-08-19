import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:spendora/domain/enums/currency.dart';
import 'package:spendora/domain/value_objects/money.dart';
import 'package:spendora/presentation/widgets/money_text.dart';
import '../../../test_utils/test_helpers.dart';

void main() {
  group('MoneyText', () {
    testWidgets('displays formatted money value', (tester) async {
      final money = Money.fromMinorUnits(62540, Currency.egp);

      await tester.pumpWidget(
        wrapWithMaterial(
          MoneyText(money: money),
        ),
      );

      expect(find.text('E£ 625.40'), findsOneWidget);
    });

    testWidgets('hides currency symbol when showSymbol is false', (tester) async {
      final money = Money.fromMinorUnits(10000, Currency.egp);

      await tester.pumpWidget(
        wrapWithMaterial(
          MoneyText(money: money, showSymbol: false),
        ),
      );

      expect(find.text('100.00'), findsOneWidget);
      expect(find.textContaining('E£'), findsNothing);
    });

    testWidgets('shows positive sign when showSign is true', (tester) async {
      final money = Money.fromMinorUnits(5000, Currency.egp);

      await tester.pumpWidget(
        wrapWithMaterial(
          MoneyText(money: money, showSign: true),
        ),
      );

      expect(find.textContaining('+'), findsOneWidget);
    });

    testWidgets('shows negative sign for negative amounts', (tester) async {
      final money = Money.fromMinorUnits(-5000, Currency.egp);

      await tester.pumpWidget(
        wrapWithMaterial(
          MoneyText(money: money, showSign: true),
        ),
      );

      expect(find.textContaining('-'), findsOneWidget);
    });

    testWidgets('displays zero correctly', (tester) async {
      final money = Money.zero(Currency.egp);

      await tester.pumpWidget(
        wrapWithMaterial(
          MoneyText(money: money),
        ),
      );

      expect(find.text('E£ 0.00'), findsOneWidget);
    });

    testWidgets('applies custom style', (tester) async {
      final money = Money.fromMinorUnits(10000, Currency.egp);
      const customStyle = TextStyle(fontSize: 24, fontWeight: FontWeight.bold);

      await tester.pumpWidget(
        wrapWithMaterial(
          MoneyText(money: money, style: customStyle),
        ),
      );

      final textWidget = tester.widget<Text>(find.byType(Text));
      expect(textWidget.style?.fontSize, 24);
      expect(textWidget.style?.fontWeight, FontWeight.bold);
    });

    testWidgets('handles different currencies', (tester) async {
      final usdMoney = Money.fromMinorUnits(10000, Currency.usd);

      await tester.pumpWidget(
        wrapWithMaterial(
          MoneyText(money: usdMoney),
        ),
      );

      expect(find.textContaining('\$'), findsOneWidget);
    });
  });

  group('LabeledMoneyText', () {
    testWidgets('displays label and money', (tester) async {
      final money = Money.fromMinorUnits(25000, Currency.egp);

      await tester.pumpWidget(
        wrapWithMaterial(
          LabeledMoneyText(
            label: 'Balance',
            money: money,
          ),
        ),
      );

      expect(find.text('Balance'), findsOneWidget);
      expect(find.textContaining('250'), findsOneWidget);
    });

    testWidgets('can place label below money', (tester) async {
      final money = Money.fromMinorUnits(25000, Currency.egp);

      await tester.pumpWidget(
        wrapWithMaterial(
          LabeledMoneyText(
            label: 'Total',
            money: money,
            labelAbove: false,
          ),
        ),
      );

      // Both should exist
      expect(find.text('Total'), findsOneWidget);
      expect(find.byType(MoneyText), findsOneWidget);
    });
  });

  group('AnimatedMoneyText', () {
    testWidgets('renders with money value', (tester) async {
      final money = Money.fromMinorUnits(50000, Currency.egp);

      await tester.pumpWidget(
        wrapWithMaterial(
          AnimatedMoneyText(money: money),
        ),
      );

      // After animation completes
      await tester.pumpAndSettle();

      expect(find.textContaining('500'), findsOneWidget);
    });
  });
}
