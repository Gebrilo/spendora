import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:spendora/application/providers/budget_providers.dart';
import 'package:spendora/application/providers/repository_providers.dart';
import 'package:spendora/domain/entities/account.dart';
import 'package:spendora/domain/entities/envelope.dart';
import 'package:spendora/domain/entities/transaction.dart';
import 'package:spendora/domain/enums/enums.dart';
import 'package:spendora/domain/repositories/account_repository.dart';
import 'package:spendora/domain/repositories/transaction_repository.dart';
import 'package:spendora/domain/value_objects/entity_id.dart';
import 'package:spendora/domain/value_objects/money.dart';
import 'package:spendora/presentation/screens/transactions/review_inbox_screen.dart';
import 'package:spendora/presentation/screens/transactions/transaction_form_screen.dart';

/// Which envelopes the two hand-categorization screens offer.
///
/// Both used to offer `currentEnvelopesProvider` - *this month's* envelopes -
/// whatever date the transaction carried. The manual form's date picker goes
/// back five years and the review inbox is where a ninety-day SMS backfill is
/// triaged, so the offer was routinely the wrong period's, and an envelope from
/// the wrong period is one `EnvelopeSpendSync` will not count: the user would
/// pick it, see it named on the row, and see no change at all in the envelope's
/// **Spent**. See `envelope_period_scope.dart`.
///
/// ## The budget these tests model
///
/// A cycle day of the 16th, so the current calendar month holds two periods and
/// a date in the other half of *this* month already belongs to a different one.
/// That is what makes these tests evidence: a version of the screens reading
/// today's envelopes would pass anything phrased in terms of another month,
/// because the fixture would have to travel there and the test would be about
/// the date picker instead.
void main() {
  const earlyId = EnvelopeId('env-early');
  const lateId = EnvelopeId('env-late');
  const emptyHalfDate = 1;

  final today = DateTime.now();

  /// A day in the half of this month that today is *not* in.
  final otherHalfDay = today.day <= 15 ? 20 : 5;

  Envelope envelope(EnvelopeId id, String name) => Envelope(
        id: id,
        name: name,
        icon: 'shopping_cart',
        budgetPeriodId: BudgetPeriodId('period-${id.value}'),
        allocatedAmount: Money.egpMajor(5000),
        spentAmount: Money.zeroEgp,
        rolloverMode: RolloverMode.positiveOnly,
        rolloverAmount: Money.zeroEgp,
        createdAt: today,
        updatedAt: today,
      );

  /// The budget described above, as the provider the screens read.
  ///
  /// Days 1-15 are one period, 16 onwards another, and the 1st of any month is
  /// deliberately empty so the "no envelopes cover this date" copy is reachable.
  Override periodEnvelopes() {
    return envelopesForDateProvider.overrideWith((ref, date) async {
      if (date.day == emptyHalfDate) return <Envelope>[];
      return date.day <= 15
          ? [envelope(earlyId, 'First half')]
          : [envelope(lateId, 'Second half')];
    });
  }

  final currentHalfName = today.day <= 15 ? 'First half' : 'Second half';
  final otherHalfName = today.day <= 15 ? 'Second half' : 'First half';

  group('the manual expense form offers the date being entered', () {
    Widget subject() {
      return ProviderScope(
        overrides: [periodEnvelopes()],
        child: const MaterialApp(
          home: TransactionFormScreen(kind: TransactionFormKind.expense),
        ),
      );
    }

    /// Opens the envelope dropdown, whose closed state shows only the current
    /// selection.
    Future<void> openEnvelopeMenu(WidgetTester tester) async {
      await tester.tap(find.byType(DropdownButtonFormField<EnvelopeId?>));
      await tester.pumpAndSettle();
    }

    /// Opens the date tile and picks [day] in the month already shown.
    Future<void> pickDay(WidgetTester tester, int day) async {
      await tester.tap(find.text('Date'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: find.byType(Dialog),
          matching: find.text('$day'),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
    }

    testWidgets('a fresh form offers the period holding today', (tester) async {
      await tester.pumpWidget(subject());
      await tester.pumpAndSettle();
      await openEnvelopeMenu(tester);

      expect(find.text(currentHalfName), findsWidgets);
      expect(find.text(otherHalfName), findsNothing);
    });

    testWidgets('moving the date to another period changes the offer',
        (tester) async {
      await tester.pumpWidget(subject());
      await tester.pumpAndSettle();

      await pickDay(tester, otherHalfDay);
      await openEnvelopeMenu(tester);

      // The whole point. A form still reading `currentEnvelopesProvider` would
      // go on showing today's envelope for a date in another period.
      expect(find.text(otherHalfName), findsWidgets);
      expect(find.text(currentHalfName), findsNothing);
    });

    testWidgets('a date no period covers says so rather than falling back',
        (tester) async {
      await tester.pumpWidget(subject());
      await tester.pumpAndSettle();

      await pickDay(tester, emptyHalfDate);

      // Falling back to today's envelopes is exactly the behaviour that caused
      // the bug, so the empty case has to be stated rather than filled in.
      expect(find.text('No envelopes for this date'), findsOneWidget);
      expect(find.text(currentHalfName), findsNothing);
    });

    testWidgets('a choice the new date no longer offers is dropped',
        (tester) async {
      await tester.pumpWidget(subject());
      await tester.pumpAndSettle();

      await openEnvelopeMenu(tester);
      await tester.tap(find.text(currentHalfName).last);
      await tester.pumpAndSettle();
      expect(find.text(currentHalfName), findsOneWidget);

      await pickDay(tester, emptyHalfDate);

      // Left selected, the form would submit a pairing `addExpense` refuses,
      // and the user would get a snackbar about an envelope the picker had been
      // showing them. A dropdown whose value is absent from its items also
      // throws outright.
      expect(find.text(currentHalfName), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  group('the review inbox offers the reviewed row\'s date', () {
    /// A pending purchase dated in the half of this month today is not in.
    Transaction pending() {
      final date = DateTime(today.year, today.month, otherHalfDay);
      return Transaction(
        id: const TransactionId('pending-1'),
        accountId: const AccountId('acc-1'),
        transactionType: TransactionType.purchase,
        amount: Money.egpMajor(250),
        merchantRaw: 'CARREFOUR MAADI',
        merchantNormalized: 'Carrefour',
        transactionDate: date,
        source: TransactionSource.androidSms,
        sourceReferenceHash: 'hash-1',
        status: TransactionStatus.needsReview,
        createdAt: date,
        updatedAt: date,
      );
    }

    testWidgets('the sheet lists the envelopes of that row\'s period',
        (tester) async {
      await tester.pumpWidget(ProviderScope(
        overrides: [
          transactionRepositoryProvider
              .overrideWithValue(_FakeTransactions([pending()])),
          accountRepositoryProvider.overrideWithValue(const _FakeAccounts()),
          periodEnvelopes(),
        ],
        child: const MaterialApp(home: ReviewInboxScreen()),
      ));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Categorize'));
      await tester.pumpAndSettle();

      // The row's own period, not today's. A backfill puts hundreds of rows in
      // here, every one of them dated before the period the inbox is open in.
      expect(find.text(otherHalfName), findsOneWidget);
      expect(find.text(currentHalfName), findsNothing);
    });
  });
}

class _FakeTransactions implements TransactionRepository {
  _FakeTransactions(this.rows);

  final List<Transaction> rows;

  @override
  Future<List<Transaction>> getNeedsReview() async =>
      rows.where((row) => row.needsReview).toList();

  @override
  Future<int> getNeedsReviewCount() async => (await getNeedsReview()).length;

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('${invocation.memberName} not used by this test');
}

class _FakeAccounts implements AccountRepository {
  const _FakeAccounts();

  @override
  Future<List<Account>> getActive() async => const [];

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('${invocation.memberName} not used by this test');
}
