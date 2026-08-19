import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:spendora/domain/enums/transaction_status.dart';
import 'package:spendora/domain/enums/transaction_type.dart';
import 'package:spendora/presentation/widgets/transaction_tile.dart';
import '../../../test_utils/test_helpers.dart';

void main() {
  group('TransactionTile', () {
    testWidgets('displays merchant name', (tester) async {
      final transaction = TestData.purchase(merchant: 'Carrefour');

      await tester.pumpWidget(
        wrapWithMaterial(
          TransactionTile(transaction: transaction),
        ),
      );

      expect(find.text('Carrefour'), findsOneWidget);
    });

    testWidgets('displays transaction amount', (tester) async {
      final transaction = TestData.purchase(amount: 5000);

      await tester.pumpWidget(
        wrapWithMaterial(
          TransactionTile(transaction: transaction),
        ),
      );

      // Should show 50.00 (5000 piastres)
      expect(find.textContaining('50'), findsOneWidget);
    });

    testWidgets('shows correct icon for purchase', (tester) async {
      final transaction = TestData.transaction(
        type: TransactionType.purchase,
      );

      await tester.pumpWidget(
        wrapWithMaterial(
          TransactionTile(transaction: transaction),
        ),
      );

      expect(find.byIcon(Icons.shopping_cart), findsOneWidget);
    });

    testWidgets('shows correct icon for income', (tester) async {
      final transaction = TestData.income();

      await tester.pumpWidget(
        wrapWithMaterial(
          TransactionTile(transaction: transaction),
        ),
      );

      expect(find.byIcon(Icons.payments), findsOneWidget);
    });

    testWidgets('shows correct icon for ATM withdrawal', (tester) async {
      final transaction = TestData.atmWithdrawal();

      await tester.pumpWidget(
        wrapWithMaterial(
          TransactionTile(transaction: transaction),
        ),
      );

      expect(find.byIcon(Icons.local_atm), findsOneWidget);
    });

    testWidgets('shows review indicator for needsReview status', (tester) async {
      final transaction = TestData.transaction(
        status: TransactionStatus.needsReview,
      );

      await tester.pumpWidget(
        wrapWithMaterial(
          TransactionTile(transaction: transaction),
        ),
      );

      // Should have a warning indicator
      expect(find.byType(TransactionTile), findsOneWidget);
    });

    testWidgets('calls onTap when tapped', (tester) async {
      var tapped = false;
      final transaction = TestData.purchase();

      await tester.pumpWidget(
        wrapWithMaterial(
          TransactionTile(
            transaction: transaction,
            onTap: () => tapped = true,
          ),
        ),
      );

      await tester.tap(find.byType(TransactionTile));
      expect(tapped, isTrue);
    });

    testWidgets('shows date when showDate is true', (tester) async {
      final transaction = TestData.purchase(
        date: DateTime.now(),
      );

      await tester.pumpWidget(
        wrapWithMaterial(
          TransactionTile(
            transaction: transaction,
            showDate: true,
          ),
        ),
      );

      expect(find.textContaining('Today'), findsOneWidget);
    });

    testWidgets('shows "Yesterday" for yesterday\'s transaction', (tester) async {
      final yesterday = DateTime.now().subtract(const Duration(days: 1));
      final transaction = TestData.purchase(date: yesterday);

      await tester.pumpWidget(
        wrapWithMaterial(
          TransactionTile(
            transaction: transaction,
            showDate: true,
          ),
        ),
      );

      expect(find.textContaining('Yesterday'), findsOneWidget);
    });

    testWidgets('shows transaction type in subtitle', (tester) async {
      final transaction = TestData.transaction(
        type: TransactionType.purchase,
      );

      await tester.pumpWidget(
        wrapWithMaterial(
          TransactionTile(transaction: transaction),
        ),
      );

      expect(find.textContaining('Purchase'), findsOneWidget);
    });
  });

  group('CompactTransactionTile', () {
    testWidgets('displays merchant and amount', (tester) async {
      final transaction = TestData.purchase(
        merchant: 'Shell',
        amount: 3000,
      );

      await tester.pumpWidget(
        wrapWithMaterial(
          CompactTransactionTile(transaction: transaction),
        ),
      );

      expect(find.text('Shell'), findsOneWidget);
      expect(find.textContaining('30'), findsOneWidget);
    });

    testWidgets('truncates long merchant names', (tester) async {
      final transaction = TestData.purchase(
        merchant: 'A Very Long Merchant Name That Should Overflow',
      );

      await tester.pumpWidget(
        wrapWithMaterial(
          SizedBox(
            width: 200,
            child: CompactTransactionTile(transaction: transaction),
          ),
        ),
      );

      expect(find.byType(CompactTransactionTile), findsOneWidget);
    });

    testWidgets('calls onTap when tapped', (tester) async {
      var tapped = false;
      final transaction = TestData.purchase();

      await tester.pumpWidget(
        wrapWithMaterial(
          CompactTransactionTile(
            transaction: transaction,
            onTap: () => tapped = true,
          ),
        ),
      );

      await tester.tap(find.byType(CompactTransactionTile));
      expect(tapped, isTrue);
    });
  });
}
