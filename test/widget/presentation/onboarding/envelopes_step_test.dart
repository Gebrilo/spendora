import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:spendora/application/providers/envelope_actions.dart';
import 'package:spendora/domain/entities/envelope.dart';
import 'package:spendora/domain/enums/rollover_mode.dart';
import 'package:spendora/domain/value_objects/entity_id.dart';
import 'package:spendora/domain/value_objects/money.dart';
import 'package:spendora/presentation/screens/onboarding/steps/envelopes_step.dart';

/// One recorded `create` call.
typedef _Created = ({String name, String icon, int minorUnits});

/// Records creations instead of reaching the budget-period providers and the
/// database behind the real [EnvelopeActions].
class _RecordingEnvelopeActions implements EnvelopeActions {
  final List<_Created> created = <_Created>[];

  @override
  Future<Envelope> create({
    required String name,
    required String icon,
    required Money allocatedAmount,
    RolloverMode rolloverMode = RolloverMode.positiveOnly,
  }) async {
    created.add((
      name: name,
      icon: icon,
      minorUnits: allocatedAmount.minorUnits,
    ));
    return Envelope.create(
      name: name,
      icon: icon,
      budgetPeriodId: BudgetPeriodId('test-period'),
      allocatedAmount: allocatedAmount,
    );
  }

  @override
  Future<Envelope> update(
    Envelope envelope, {
    String? name,
    String? icon,
    Money? allocatedAmount,
    RolloverMode? rolloverMode,
  }) =>
      throw UnimplementedError();

  @override
  Future<void> archive(EnvelopeId id) => throw UnimplementedError();

  @override
  Future<void> unarchive(EnvelopeId id) => throw UnimplementedError();

  @override
  Future<void> reorder(List<EnvelopeId> orderedIds) =>
      throw UnimplementedError();

  @override
  Future<void> transfer({
    required EnvelopeId fromId,
    required EnvelopeId toId,
    required Money amount,
  }) =>
      throw UnimplementedError();
}

void main() {
  late _RecordingEnvelopeActions actions;
  late int advanced;

  setUp(() {
    actions = _RecordingEnvelopeActions();
    advanced = 0;
  });

  /// All twelve rows, with the amount fields the checked ones reveal, are
  /// taller than the default 600px test surface, and a `ListView` never builds
  /// what it cannot show. A tall surface keeps every row in the tree so the
  /// tests can address one by key instead of scrolling to it first.
  void useTallSurface(WidgetTester tester) {
    tester.view.physicalSize = const Size(1000, 4000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
  }

  Widget subject() {
    return ProviderScope(
      overrides: [envelopeActionsProvider.overrideWithValue(actions)],
      child: MaterialApp(
        home: Scaffold(
          body: EnvelopesStep(onContinue: () => advanced++),
        ),
      ),
    );
  }

  Future<void> setAmount(WidgetTester tester, String name, String text) async {
    await tester.enterText(find.byKey(EnvelopesStep.amountKey(name)), text);
    await tester.pump();
  }

  Future<void> toggle(WidgetTester tester, String name) async {
    await tester.tap(find.byKey(EnvelopesStep.tileKey(name)));
    await tester.pump();
  }

  group('EnvelopesStep', () {
    testWidgets('offers every default envelope', (tester) async {
      useTallSurface(tester);
      await tester.pumpWidget(subject());
      await tester.pumpAndSettle();

      for (final envelope in DefaultEnvelopes.defaults) {
        expect(
          find.byKey(EnvelopesStep.tileKey(envelope.name)),
          findsOneWidget,
          reason: '${envelope.name} should be offered',
        );
      }
    });

    testWidgets('pre-checks the six common envelopes', (tester) async {
      useTallSurface(tester);
      await tester.pumpWidget(subject());
      await tester.pumpAndSettle();

      // A checked row reveals its amount field, so the fields are the
      // observable proof of what is selected.
      for (final name in const [
        'Groceries',
        'Fuel',
        'Dining',
        'Bills',
        'Home',
        'Medical',
      ]) {
        expect(find.byKey(EnvelopesStep.amountKey(name)), findsOneWidget);
      }
      expect(find.byKey(EnvelopesStep.amountKey('Savings')), findsNothing);
    });

    testWidgets('creates only the envelopes given an amount', (tester) async {
      useTallSurface(tester);
      await tester.pumpWidget(subject());
      await tester.pumpAndSettle();

      await setAmount(tester, 'Groceries', '3000');
      await setAmount(tester, 'Fuel', '1250.50');

      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();

      expect(actions.created, hasLength(2));
      expect(
        actions.created,
        containsAll(<_Created>[
          (name: 'Groceries', icon: 'shopping_cart', minorUnits: 300000),
          (name: 'Fuel', icon: 'local_gas_station', minorUnits: 125050),
        ]),
      );
      expect(advanced, 1);
    });

    testWidgets('selecting nothing advances without creating', (tester) async {
      useTallSurface(tester);
      await tester.pumpWidget(subject());
      await tester.pumpAndSettle();

      for (final name in const [
        'Groceries',
        'Fuel',
        'Dining',
        'Bills',
        'Home',
        'Medical',
      ]) {
        await toggle(tester, name);
      }

      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();

      expect(actions.created, isEmpty);
      expect(advanced, 1);
    });

    testWidgets('a checked envelope left at zero is not created',
        (tester) async {
      useTallSurface(tester);
      await tester.pumpWidget(subject());
      await tester.pumpAndSettle();

      await setAmount(tester, 'Groceries', '0');
      await setAmount(tester, 'Fuel', '500');

      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();

      expect(actions.created.map((c) => c.name), <String>['Fuel']);
    });

    testWidgets('shows a running total of what is being allocated',
        (tester) async {
      useTallSurface(tester);
      await tester.pumpWidget(subject());
      await tester.pumpAndSettle();

      await setAmount(tester, 'Groceries', '3000');
      await setAmount(tester, 'Fuel', '1000');

      expect(
        find.text(Money.egpMajor(4000).format()),
        findsOneWidget,
      );

      // Unchecking a row must drop its amount out of the total, not merely
      // hide the field.
      await toggle(tester, 'Fuel');
      expect(
        find.text(Money.egpMajor(3000).format()),
        findsOneWidget,
      );
    });
  });
}
