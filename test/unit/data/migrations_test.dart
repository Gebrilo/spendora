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

    test('already-current database needs no work', () {
      expect(migrationStatements(from: 2, to: 2), isEmpty);
    });
  });
}
