import 'package:flutter_test/flutter_test.dart';
import 'package:spendora/data/models/envelope_model.dart';
import 'package:spendora/domain/entities/envelope.dart';
import 'package:spendora/domain/enums/currency.dart';
import 'package:spendora/domain/enums/envelope_kind.dart';
import 'package:spendora/domain/enums/rollover_mode.dart';
import 'package:spendora/domain/value_objects/entity_id.dart';
import 'package:spendora/domain/value_objects/money.dart';

void main() {
  group('EnvelopeModel', () {
    group('last_alert_level is not part of the model', () {
      // These two tests guard the central design property of envelope alert
      // persistence: `last_alert_level` is notification bookkeeping owned
      // solely by EnvelopeRepository.getAlertLevel/setAlertLevel, and it must
      // never travel through EnvelopeModel.
      //
      // If either test fails, someone has added the column to the model. The
      // consequence is silent and severe: EnvelopeRepositoryImpl.update passes
      // toMap() straight to `db.update('envelopes', ...)`, so every unrelated
      // edit (rename, reallocate, reorder) would write a stale in-memory level
      // over the column. That resets the de-duplication state and the user
      // gets a duplicate 'nearing budget' notification on the next
      // transaction, or loses one entirely - with no other test failing.
      //
      // The fix is never to make this test accept the key. It is to keep the
      // level off the model and go through the two repository methods.

      test('toMap omits last_alert_level', () {
        const model = EnvelopeModel(
          id: 'env-1',
          name: 'Groceries',
          icon: 'shopping_cart',
          budgetPeriodId: 'period-1',
          allocatedAmountMinor: 500000,
          spentAmountMinor: 425000,
          currency: 'EGP',
          rolloverMode: 'positiveOnly',
          rolloverAmountMinor: 0,
          isArchived: 0,
          displayOrder: 0,
          createdAt: '2026-08-01T00:00:00.000',
          updatedAt: '2026-08-01T00:00:00.000',
        );

        expect(model.toMap().containsKey('last_alert_level'), isFalse);
      });

      test('toMap omits last_alert_level for a model built from an entity', () {
        final entity = Envelope(
          id: const EnvelopeId('env-1'),
          name: 'Groceries',
          icon: 'shopping_cart',
          budgetPeriodId: const BudgetPeriodId('period-1'),
          allocatedAmount: Money.fromMinor(500000, Currency.egp),
          spentAmount: Money.fromMinor(425000, Currency.egp),
          rolloverMode: RolloverMode.positiveOnly,
          rolloverAmount: Money.fromMinor(0, Currency.egp),
          createdAt: DateTime(2026, 8, 1),
          updatedAt: DateTime(2026, 8, 1),
        );

        final map = EnvelopeModel.fromEntity(entity).toMap();

        expect(map.containsKey('last_alert_level'), isFalse);
        // Guard the round trip too: reading a row that does carry the column
        // must not smuggle it back out through toMap.
        final withColumn = Map<String, dynamic>.from(map)
          ..['last_alert_level'] = 80;
        expect(
          EnvelopeModel.fromMap(withColumn).toMap().containsKey(
            'last_alert_level',
          ),
          isFalse,
        );
      });
    });

    group('savings envelope columns', () {
      Map<String, dynamic> row({
        String kind = 'savings',
        int? targetAmountMinor = 100000,
      }) => {
            'id': 'env-1',
            'name': 'Holiday',
            'icon': 'savings',
            'color_token': null,
            'kind': kind,
            'target_amount_minor': targetAmountMinor,
            'budget_period_id': 'period-1',
            'allocated_amount_minor': 25000,
            'spent_amount_minor': 0,
            'currency': 'EGP',
            'rollover_mode': 'all',
            'rollover_amount_minor': 0,
            'is_archived': 0,
            'display_order': 0,
            'created_at': '2026-08-01T00:00:00.000',
            'updated_at': '2026-08-01T00:00:00.000',
          };

      test('a savings row round-trips its kind and goal', () {
        final entity = EnvelopeModel.fromMap(row()).toEntity();

        expect(entity.kind, EnvelopeKind.savings);
        expect(entity.targetAmount, Money.fromMinor(100000, Currency.egp));
        expect(entity.goalPercentage, 25);

        final backToMap = EnvelopeModel.fromEntity(entity).toMap();
        expect(backToMap['kind'], 'savings');
        expect(backToMap['target_amount_minor'], 100000);
      });

      test('a row without the v3 columns reads as a spending envelope', () {
        // Guards the upgrade path and every pre-v3 fixture: a missing `kind`
        // must not throw, and must not be read as a savings goal - that would
        // reinterpret an existing budget and silence its alerts.
        final preV3 = Map<String, dynamic>.from(row())
          ..remove('kind')
          ..remove('target_amount_minor');

        final entity = EnvelopeModel.fromMap(preV3).toEntity();

        expect(entity.kind, EnvelopeKind.spending);
        expect(entity.targetAmount, isNull);
      });

      test('a goal is not written for a spending envelope', () {
        final map = EnvelopeModel.fromEntity(
          Envelope.create(
            name: 'Groceries',
            icon: 'shopping_cart',
            budgetPeriodId: const BudgetPeriodId('period-1'),
            targetAmount: Money.fromMinor(100000, Currency.egp),
          ),
        ).toMap();

        expect(map['kind'], 'spending');
        expect(map['target_amount_minor'], isNull);
      });
    });
  });
}
