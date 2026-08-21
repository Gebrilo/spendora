import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:spendora/application/providers/repository_providers.dart';
import 'package:spendora/domain/entities/account.dart';
import 'package:spendora/domain/enums/account_type.dart';
import 'package:spendora/domain/repositories/account_repository.dart';
import 'package:spendora/domain/value_objects/entity_id.dart';
import 'package:spendora/domain/value_objects/money.dart';
import 'package:spendora/presentation/screens/onboarding/steps/bank_step.dart';

/// In-memory stand-in so the step never reaches SQLite.
class _FakeAccountRepository implements AccountRepository {
  final List<Account> created = <Account>[];

  /// When set, [create] throws for the account of this name and only that one.
  String? failFor;

  @override
  Future<Account> create(Account account) async {
    if (account.name == failFor) throw Exception('write failed');
    created.add(account);
    return account;
  }

  @override
  Future<List<Account>> getAll() async => created;

  @override
  Future<List<Account>> getActive() async =>
      created.where((a) => a.isActive).toList();

  @override
  Future<Account?> getById(AccountId id) async {
    for (final account in created) {
      if (account.id == id) return account;
    }
    return null;
  }

  @override
  Future<Account> getCashAccount() async => create(Account.cash());

  @override
  Future<Account> update(Account account) async => account;

  @override
  Future<void> delete(AccountId id, {bool deleteTransactions = false}) async {}

  @override
  Future<void> updateBalance(AccountId id, Money newBalance) async {
    // `created` is final, so replace in place rather than reassigning.
    for (var i = 0; i < created.length; i++) {
      if (created[i].id == id) {
        created[i] = created[i].copyWith(currentBalance: newBalance);
      }
    }
  }

  @override
  Future<void> reorder(List<AccountId> orderedIds) async {}

  @override
  Stream<List<Account>> watchAll() => Stream.value(created);

  @override
  Stream<List<Account>> watchActive() => Stream.value(created);
}

void main() {
  late _FakeAccountRepository repository;
  late int advanced;

  setUp(() {
    repository = _FakeAccountRepository();
    advanced = 0;
  });

  Widget subject() {
    return ProviderScope(
      overrides: [
        accountRepositoryProvider.overrideWithValue(repository),
      ],
      child: MaterialApp(
        home: Scaffold(
          body: BankStep(onContinue: () => advanced++),
        ),
      ),
    );
  }

  Future<void> typeAccount(
    WidgetTester tester, {
    required String name,
    String? institution,
    String? balance,
  }) async {
    await tester.enterText(find.byKey(BankStep.nameKey), name);
    if (institution != null) {
      await tester.enterText(find.byKey(BankStep.institutionKey), institution);
    }
    if (balance != null) {
      await tester.enterText(find.byKey(BankStep.balanceKey), balance);
    }
    await tester.pump();
  }

  Future<void> tapContinue(WidgetTester tester) async {
    await tester.ensureVisible(find.byKey(BankStep.continueKey));
    await tester.tap(find.byKey(BankStep.continueKey));
    await tester.pumpAndSettle();
  }

  group('BankStep', () {
    testWidgets('an untouched step writes nothing and still advances',
        (tester) async {
      await tester.pumpWidget(subject());
      await tester.pumpAndSettle();

      // The label is the skip affordance: this step has no separate skip
      // button, so a user who wants past it must be told the button is safe.
      expect(find.text('Set this up later'), findsOneWidget);
      expect(find.text('Continue'), findsNothing);

      await tapContinue(tester);

      expect(repository.created, isEmpty);
      expect(advanced, 1);
    });

    testWidgets('whitespace alone is not an account', (tester) async {
      await tester.pumpWidget(subject());
      await tester.pumpAndSettle();

      // A stray space must not create an account called "" that then shows up
      // on Home as a nameless balance card.
      await typeAccount(tester, name: '   ');
      expect(find.text('Set this up later'), findsOneWidget);

      await tapContinue(tester);

      expect(repository.created, isEmpty);
      expect(advanced, 1);
    });

    testWidgets('a name alone is enough to create an account', (tester) async {
      await tester.pumpWidget(subject());
      await tester.pumpAndSettle();

      await typeAccount(tester, name: 'CIB Current');
      // The label flips once there is something to save, so the same button is
      // never both "skip" and "save" without saying which.
      expect(find.text('Continue'), findsOneWidget);
      expect(find.text('Set this up later'), findsNothing);

      await tapContinue(tester);

      expect(repository.created, hasLength(1));
      expect(repository.created.single.name, 'CIB Current');
      expect(repository.created.single.type, AccountType.bank);
      expect(repository.created.single.currentBalance, Money.zeroEgp);
      expect(advanced, 1);
    });

    testWidgets('the opening balance is stored as typed', (tester) async {
      await tester.pumpWidget(subject());
      await tester.pumpAndSettle();

      await typeAccount(
        tester,
        name: 'CIB Current',
        institution: 'CIB',
        balance: '12500.50',
      );
      await tapContinue(tester);

      final Account account = repository.created.single;
      expect(account.institution, 'CIB');
      // Asserted against a literal built from the typed digits rather than
      // against anything re-derived from the field, so a formatter that eats a
      // digit cannot agree with itself.
      expect(account.currentBalance, Money.egpMajor(12500.50));
    });

    testWidgets('Arabic-Indic digits reach the stored balance',
        (tester) async {
      await tester.pumpWidget(subject());
      await tester.pumpAndSettle();

      await typeAccount(tester, name: 'CIB Current', balance: '٣٠٠٠');
      await tapContinue(tester);

      // An Arabic keyboard is the common case in Egypt. Without translation
      // the field parses to nothing and the account silently opens at zero.
      expect(repository.created.single.currentBalance, Money.egpMajor(3000));
    });

    testWidgets('a chosen type is what gets stored', (tester) async {
      await tester.pumpWidget(subject());
      await tester.pumpAndSettle();

      await typeAccount(tester, name: 'CIB Visa');
      await tester.tap(find.byKey(BankStep.typeKey));
      await tester.pumpAndSettle();
      await tester.tap(find.text(AccountType.creditCard.displayName).last);
      await tester.pumpAndSettle();

      await tapContinue(tester);

      expect(repository.created.single.type, AccountType.creditCard);
    });

    testWidgets('cash is not offered, so nobody ends up with two',
        (tester) async {
      await tester.pumpWidget(subject());
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(BankStep.typeKey));
      await tester.pumpAndSettle();

      expect(find.text(AccountType.bank.displayName), findsWidgets);
      expect(find.text(AccountType.cash.displayName), findsNothing);
      expect(find.text(AccountType.other.displayName), findsNothing);
    });

    testWidgets('"add another" banks the form and clears it', (tester) async {
      await tester.pumpWidget(subject());
      await tester.pumpAndSettle();

      await typeAccount(tester, name: 'CIB Current', balance: '1000');
      await tester.tap(find.byKey(BankStep.addAnotherKey));
      await tester.pumpAndSettle();

      // Banked, not written: nothing is persisted until the step is left.
      expect(repository.created, isEmpty);
      final TextField name = tester.widget(find.byKey(BankStep.nameKey));
      expect(name.controller!.text, isEmpty);
      final TextField balance = tester.widget(find.byKey(BankStep.balanceKey));
      expect(balance.controller!.text, isEmpty);
      // The banked one is shown back, and marked as the one Home will open on.
      expect(find.text('CIB Current'), findsOneWidget);
      expect(find.textContaining('Default'), findsOneWidget);
    });

    testWidgets('a banked account and the half-filled form are both saved',
        (tester) async {
      await tester.pumpWidget(subject());
      await tester.pumpAndSettle();

      await typeAccount(tester, name: 'CIB Current', balance: '1000');
      await tester.tap(find.byKey(BankStep.addAnotherKey));
      await tester.pumpAndSettle();

      // Typed but never banked. Continuing must not throw this away: the user
      // pressed the button that says Continue, not the one that says discard.
      await typeAccount(tester, name: 'QNB Savings', balance: '250');
      await tapContinue(tester);

      expect(
        repository.created.map((a) => a.name).toList(),
        ['CIB Current', 'QNB Savings'],
      );
      expect(repository.created.first.currentBalance, Money.egpMajor(1000));
      expect(repository.created.last.currentBalance, Money.egpMajor(250));
      expect(advanced, 1);
    });

    testWidgets('a banked account can be taken back out', (tester) async {
      await tester.pumpWidget(subject());
      await tester.pumpAndSettle();

      await typeAccount(tester, name: 'CIB Current');
      await tester.tap(find.byKey(BankStep.addAnotherKey));
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('Remove CIB Current'));
      await tester.pumpAndSettle();

      await tapContinue(tester);

      expect(repository.created, isEmpty);
      expect(advanced, 1);
    });

    testWidgets('"add another" is disabled until there is a name',
        (tester) async {
      await tester.pumpWidget(subject());
      await tester.pumpAndSettle();

      TextButton button() => tester.widget(find.byKey(BankStep.addAnotherKey));
      expect(button().onPressed, isNull);

      await typeAccount(tester, name: 'CIB Current');
      expect(button().onPressed, isNotNull);
    });

    testWidgets('one account that will not save does not trap the user',
        (tester) async {
      repository.failFor = 'CIB Current';
      await tester.pumpWidget(subject());
      await tester.pumpAndSettle();

      await typeAccount(tester, name: 'CIB Current');
      await tester.tap(find.byKey(BankStep.addAnotherKey));
      await tester.pumpAndSettle();
      await typeAccount(tester, name: 'QNB Savings');
      await tapContinue(tester);

      // The survivor still lands and onboarding still moves on. A first run
      // that dead-ends on a failed write is a first run the user abandons.
      expect(repository.created.map((a) => a.name).toList(), ['QNB Savings']);
      expect(advanced, 1);
    });
  });
}
