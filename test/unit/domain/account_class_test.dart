import 'package:flutter_test/flutter_test.dart';
import 'package:spendora/domain/enums/account_class.dart';
import 'package:spendora/domain/enums/account_type.dart';

void main() {
  group('AccountClass', () {
    test('wire names are the literals the v8 migration writes', () {
      // Pinned, not derived: the migration writes 'liability' as a raw SQL
      // literal, so nothing else would catch a rename of these strings.
      expect(AccountClass.asset.wireName, 'asset');
      expect(AccountClass.liability.wireName, 'liability');
    });

    test('every class round-trips through fromWireName', () {
      for (final value in AccountClass.values) {
        expect(AccountClass.fromWireName(value.wireName), value);
      }
    });

    test('an unknown name falls back to asset rather than throwing', () {
      // A hand-edited or corrupted row must not throw on every account read.
      expect(AccountClass.fromWireName('something-else'), AccountClass.asset);
    });

    test('a credit card is the only type that defaults to liability', () {
      for (final type in AccountType.values) {
        expect(
          AccountClass.defaultFor(type),
          type == AccountType.creditCard
              ? AccountClass.liability
              : AccountClass.asset,
          reason: 'wrong default for $type',
        );
      }
    });
  });
}
