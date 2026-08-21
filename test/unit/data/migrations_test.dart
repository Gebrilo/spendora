import 'package:flutter_test/flutter_test.dart';
import 'package:spendora/data/datasources/migrations.dart';

void main() {
  group('migrationStatements', () {
    test('upgrading from v1 adds every v2 column', () {
      final statements = migrationStatements(from: 1, to: 2);

      expect(statements, hasLength(7));
      expect(statements.where((s) => s.contains('user_preferences')), hasLength(6));
      expect(statements.where((s) => s.contains('envelopes')), hasLength(1));
      for (final statement in statements) {
        expect(statement, startsWith('ALTER TABLE '));
        expect(statement, contains('ADD COLUMN'));
      }
    });

    test('display_name is nullable so existing rows survive', () {
      final statements = migrationStatements(from: 1, to: 2);
      final displayName = statements.firstWhere((s) => s.contains('display_name'));
      expect(displayName, isNot(contains('NOT NULL')));
    });

    test('notification columns default to enabled', () {
      final statements = migrationStatements(from: 1, to: 2);
      final notify = statements.where((s) => s.contains('notify_'));
      expect(notify, hasLength(4));
      for (final statement in notify) {
        expect(statement, contains('NOT NULL DEFAULT 1'));
      }
    });

    test('warn percent defaults to 80 and alert level to 0', () {
      final statements = migrationStatements(from: 1, to: 2);
      expect(statements.firstWhere((s) => s.contains('envelope_warn_percent')), contains('DEFAULT 80'));
      expect(statements.firstWhere((s) => s.contains('last_alert_level')), contains('DEFAULT 0'));
    });

    test('upgrading from v2 adds the savings envelope columns', () {
      final statements = migrationStatements(from: 2, to: 3);

      expect(statements, hasLength(2));
      for (final statement in statements) {
        expect(statement, startsWith('ALTER TABLE envelopes ADD COLUMN '));
      }
      expect(statements.any((s) => s.contains(' kind ')), isTrue);
      expect(statements.any((s) => s.contains(' target_amount_minor ')), isTrue);
    });

    test('existing envelopes migrate to the spending kind', () {
      // The whole safety of this migration. Every envelope that already
      // exists was created as a budget to spend down, and reinterpreting any
      // of them as a savings goal would both change what its figures mean and
      // switch its budget alerts off.
      final kind = migrationStatements(from: 2, to: 3)
          .firstWhere((s) => s.contains('kind'));

      expect(kind, contains("NOT NULL DEFAULT 'spending'"));
    });

    test('the goal column is nullable so "no goal" stays distinguishable', () {
      final target = migrationStatements(from: 2, to: 3)
          .firstWhere((s) => s.contains('target_amount_minor'));

      // NOT NULL DEFAULT 0 would read back as a goal of zero on every
      // pre-v3 row, which is not the same thing as no goal at all.
      expect(target.contains('NOT NULL'), isFalse);
      expect(target.contains('DEFAULT'), isFalse);
    });

    test('a v1 database is taken all the way to v3 in one pass', () {
      final statements = migrationStatements(from: 1, to: 3);

      expect(statements, hasLength(9));
      // v2 before v3: the order the statements are returned in is the order
      // they are executed in.
      expect(
        statements.indexWhere((s) => s.contains('last_alert_level')),
        lessThan(statements.indexWhere((s) => s.contains('kind'))),
      );
    });

    test('stopping at v2 does not apply the v3 columns', () {
      final statements = migrationStatements(from: 1, to: 2);

      expect(statements.any((s) => s.contains('kind')), isFalse);
      expect(
        statements.any((s) => s.contains('target_amount_minor')),
        isFalse,
      );
    });

    test('already-current database needs no work', () {
      expect(migrationStatements(from: 2, to: 2), isEmpty);
      expect(migrationStatements(from: 3, to: 3), isEmpty);
      expect(migrationStatements(from: 4, to: 4), isEmpty);
    });

    test('upgrading from v3 adds the reported-balance column', () {
      final statements = migrationStatements(from: 3, to: 4);

      expect(statements, hasLength(1));
      expect(statements.single, startsWith('ALTER TABLE transactions '));
      expect(statements.single, contains('ADD COLUMN'));
    });

    // The column definition is shared with DatabaseProvider._onCreate rather
    // than retyped there, so this assertion covers both. _v2 and _v3 rely on a
    // comment asking the next person to mirror them by hand and nothing checks
    // that they did - a fresh install could diverge from an upgraded one in
    // silence. This one cannot.
    test('the reported-balance column is the one _onCreate uses', () {
      final statements = migrationStatements(from: 3, to: 4);

      expect(statements.single, contains(reportedBalanceColumn));
    });

    test('the reported-balance column is nullable so "no balance stated" '
        'stays distinguishable', () {
      final statement = migrationStatements(from: 3, to: 4).single;

      // NOT NULL DEFAULT 0 would read back as a balance of zero on every
      // pre-v4 row and on every credit-card charge, which is not the same
      // thing as the message having stated no balance at all.
      expect(statement.contains('NOT NULL'), isFalse);
      expect(statement.contains('DEFAULT'), isFalse);
    });

    test('stopping at v3 does not apply the v4 column', () {
      final statements = migrationStatements(from: 1, to: 3);

      expect(
        statements.any((s) => s.contains('reported_balance_minor')),
        isFalse,
      );
    });

    test('a v1 database is taken all the way to v4 in one pass', () {
      final statements = migrationStatements(from: 1, to: 4);

      expect(statements, hasLength(10));
      // v3 before v4: the order the statements are returned in is the order
      // they are executed in.
      expect(
        statements.indexWhere((s) => s.contains('kind')),
        lessThan(
          statements.indexWhere((s) => s.contains('reported_balance_minor')),
        ),
      );
    });
  });
}
