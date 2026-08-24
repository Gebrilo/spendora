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

    test('every class round-trips through tryFromWireName', () {
      for (final value in AccountClass.values) {
        expect(AccountClass.tryFromWireName(value.wireName), value);
      }
    });

    test('an unknown name answers null rather than throwing or guessing', () {
      // A hand-edited or corrupted row must not throw on every account read -
      // but nor may it be silently read as an asset, which is why this is null
      // and not a fallback. The boundary composes it with `defaultFor`.
      expect(AccountClass.tryFromWireName('something-else'), isNull);
      expect(AccountClass.tryFromWireName(null), isNull);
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
