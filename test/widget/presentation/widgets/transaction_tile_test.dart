import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:spendora/core/constants/transaction_labels.dart';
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

    // An SMS the engine could not place is stored as needsReview, and the only
    // thing distinguishing it in the list used to be a coloured dot. These two
    // pin the wording, because "Needs review" is what tells the user the import
    // is waiting for them rather than already filed.
    testWidgets('says a needsReview transaction is waiting', (tester) async {
      final transaction = TestData.transaction(
        status: TransactionStatus.needsReview,
      );

      await tester.pumpWidget(
        wrapWithMaterial(
          TransactionTile(transaction: transaction),
        ),
      );

      expect(
        find.textContaining(TransactionLabels.needsReview),
        findsOneWidget,
      );
    });

    testWidgets('says nothing of the sort about a confirmed one',
        (tester) async {
      final transaction = TestData.transaction(
        status: TransactionStatus.confirmed,
      );

      await tester.pumpWidget(
        wrapWithMaterial(
          TransactionTile(transaction: transaction),
        ),
      );

      expect(
        find.textContaining(TransactionLabels.needsReview),
        findsNothing,
      );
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

    // A type the parser could not pin down used to render as a bare "Unknown"
    // next to the envelope and review state, where it reads as the name of a
    // category rather than as a missing fact about the transaction.
    testWidgets('names an unclassified type without saying "Unknown"',
        (tester) async {
      final transaction = TestData.transaction(
        type: TransactionType.unknown,
      );

      await tester.pumpWidget(
        wrapWithMaterial(
          TransactionTile(transaction: transaction),
        ),
      );

      expect(find.textContaining('Unclassified'), findsOneWidget);
      expect(find.textContaining('Unknown'), findsNothing);
    });

    // Measured before this test existed: an ATM withdrawal of EGP 2000 rendered
    // as "+2,000.00" in the same green as an income row, because
    // TransactionDirection.transfer returned the amount unsigned. Both a
    // withdrawal and an outgoing transfer are stored as a single row against
    // the account the money left, so on that account it is gone.
    testWidgets('shows an ATM withdrawal as money leaving', (tester) async {
      final transaction = TestData.atmWithdrawal(amount: 200000);

      await tester.pumpWidget(
        wrapWithMaterial(
          TransactionTile(transaction: transaction),
        ),
      );

      expect(transaction.signedAmount.isNegative, isTrue);
      expect(find.textContaining('-'), findsWidgets);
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
