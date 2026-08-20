import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:spendora/domain/entities/envelope.dart';
import 'package:spendora/domain/enums/envelope_kind.dart';
import 'package:spendora/domain/enums/rollover_mode.dart';
import 'package:spendora/application/providers/envelope_actions.dart';
import 'package:spendora/application/providers/providers.dart';
import 'package:spendora/domain/value_objects/entity_id.dart';
import 'package:spendora/domain/value_objects/money.dart';
import 'package:spendora/presentation/screens/envelopes/envelope_form_screen.dart';
import '../../../test_utils/test_helpers.dart';

/// One recorded `create` call.
typedef _Created = ({EnvelopeKind kind, Money? target, RolloverMode rollover});

/// Records creations instead of reaching the budget-period providers and the
/// database behind the real [EnvelopeActions].
class _RecordingEnvelopeActions implements EnvelopeActions {
  final List<_Created> created = <_Created>[];

  @override
  Future<Envelope> create({
    required String name,
    required String icon,
    required Money allocatedAmount,
    EnvelopeKind kind = EnvelopeKind.spending,
    Money? targetAmount,
    RolloverMode rolloverMode = RolloverMode.positiveOnly,
  }) async {
    created.add((kind: kind, target: targetAmount, rollover: rolloverMode));
    return Envelope.create(
      name: name,
      icon: icon,
      budgetPeriodId: const BudgetPeriodId('test-period'),
      allocatedAmount: allocatedAmount,
      kind: kind,
      targetAmount: targetAmount,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

/// The savings half of the envelope form.
void main() {
  late _RecordingEnvelopeActions actions;

  setUp(() => actions = _RecordingEnvelopeActions());

  Future<void> pumpForm(WidgetTester tester, {Envelope? envelope}) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          envelopeActionsProvider.overrideWithValue(actions),
        ],
        child: MaterialApp(
          home: EnvelopeFormScreen(envelope: envelope),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  group('EnvelopeFormScreen kind selector', () {
    testWidgets('a new envelope starts as a spending envelope',
        (tester) async {
      await pumpForm(tester);

      expect(find.text('Monthly allocation'), findsOneWidget);
      expect(find.text('Goal amount'), findsNothing);
      // The rollover choice belongs to a budget you spend down.
      expect(find.text('Rollover'), findsOneWidget);
    });

    testWidgets('choosing savings reveals the goal field', (tester) async {
      await pumpForm(tester);

      await tester.tap(find.text(EnvelopeKind.savings.displayName));
      await tester.pumpAndSettle();

      expect(find.text('Goal amount'), findsOneWidget);
      expect(find.text('Amount already saved'), findsOneWidget);
      expect(find.text('Monthly allocation'), findsNothing);
      // A savings envelope has no rollover choice to make - the money staying
      // put between periods is the whole point of one - so the picker is gone
      // rather than offered with two wrong answers.
      expect(find.text('Rollover'), findsNothing);
    });

    testWidgets('switching back to spending hides the goal field again',
        (tester) async {
      await pumpForm(tester);

      await tester.tap(find.text(EnvelopeKind.savings.displayName));
      await tester.pumpAndSettle();
      await tester.tap(find.text(EnvelopeKind.spending.displayName));
      await tester.pumpAndSettle();

      expect(find.text('Goal amount'), findsNothing);
      expect(find.text('Monthly allocation'), findsOneWidget);
    });

    testWidgets('a savings envelope will not save without a goal',
        (tester) async {
      await pumpForm(tester);

      await tester.tap(find.text(EnvelopeKind.savings.displayName));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Name'),
        'Holiday',
      );
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Amount already saved'),
        '0',
      );
      await tester.tap(find.text('Create'));
      await tester.pumpAndSettle();

      // A goal of nothing is not a goal, and Envelope.hasGoal would read a
      // zero target as no target at all.
      expect(find.text('Enter a goal amount'), findsOneWidget);
    });

    testWidgets('a zero goal is rejected', (tester) async {
      await pumpForm(tester);

      await tester.tap(find.text(EnvelopeKind.savings.displayName));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Name'),
        'Holiday',
      );
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Amount already saved'),
        '0',
      );
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Goal amount'),
        '0',
      );
      await tester.tap(find.text('Create'));
      await tester.pumpAndSettle();

      expect(find.text('The goal must be more than zero'), findsOneWidget);
    });

    testWidgets('editing a savings envelope loads its kind and goal',
        (tester) async {
      await pumpForm(
        tester,
        envelope: TestData.envelope(
          name: 'Holiday',
          kind: EnvelopeKind.savings,
          allocated: 25000,
          spent: 0,
          target: 100000,
          rolloverMode: RolloverMode.all,
        ),
      );

      expect(find.text('Goal amount'), findsOneWidget);
      // 100000 piastres, shown in pounds.
      expect(find.text('1000.00'), findsOneWidget);
    });

    testWidgets('a valid savings envelope reaches the actions with its goal',
        (tester) async {
      await pumpForm(tester);

      await tester.tap(find.text(EnvelopeKind.savings.displayName));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Name'),
        'Holiday',
      );
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Amount already saved'),
        '250',
      );
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Goal amount'),
        '1000',
      );
      await tester.tap(find.text('Create'));
      await tester.pumpAndSettle();

      expect(actions.created, hasLength(1));
      expect(actions.created.single.kind, EnvelopeKind.savings);
      expect(actions.created.single.target, Money.egpMajor(1000));
      // A goal that reset each period would not be a goal.
      expect(actions.created.single.rollover, RolloverMode.all);
    });

    testWidgets('a spending envelope reaches the actions with no goal',
        (tester) async {
      await pumpForm(tester);

      await tester.enterText(
        find.widgetWithText(TextFormField, 'Name'),
        'Groceries',
      );
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Monthly allocation'),
        '500',
      );
      await tester.tap(find.text('Create'));
      await tester.pumpAndSettle();

      expect(actions.created.single.kind, EnvelopeKind.spending);
      expect(actions.created.single.target, isNull);
    });
  });
}
