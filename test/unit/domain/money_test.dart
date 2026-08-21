import 'package:flutter_test/flutter_test.dart';
import 'package:spendora/domain/enums/currency.dart';
import 'package:spendora/domain/value_objects/money.dart';

void main() {
  group('Money', () {
    group('construction', () {
      test('fromMinor creates correct amount', () {
        final money = Money.fromMinor(62540, Currency.egp);
        expect(money.minorUnits, 62540);
        expect(money.majorUnits, 625.40);
        expect(money.currency, Currency.egp);
      });

      test('fromMajor converts to minor units correctly', () {
        final money = Money.fromMajor(625.40, Currency.egp);
        expect(money.minorUnits, 62540);
      });

      test('fromMajor handles whole numbers', () {
        final money = Money.fromMajor(100, Currency.egp);
        expect(money.minorUnits, 10000);
      });

      test('egp factory creates EGP currency', () {
        final money = Money.egp(5000);
        expect(money.currency, Currency.egp);
        expect(money.minorUnits, 5000);
      });

      test('egpMajor factory creates from pounds', () {
        final money = Money.egpMajor(50);
        expect(money.minorUnits, 5000);
      });

      test('zero creates zero amount', () {
        final money = Money.zero(Currency.egp);
        expect(money.minorUnits, 0);
        expect(money.isZero, true);
      });

      test('zeroEgp creates zero EGP', () {
        expect(Money.zeroEgp.minorUnits, 0);
        expect(Money.zeroEgp.currency, Currency.egp);
      });
    });

    group('properties', () {
      test('isZero returns true for zero amount', () {
        expect(Money.zero(Currency.egp).isZero, true);
        expect(Money.egp(100).isZero, false);
      });

      test('isPositive returns true for positive amount', () {
        expect(Money.egp(100).isPositive, true);
        expect(Money.egp(0).isPositive, false);
        expect(Money.egp(-100).isPositive, false);
      });

      test('isNegative returns true for negative amount', () {
        expect(Money.egp(-100).isNegative, true);
        expect(Money.egp(0).isNegative, false);
        expect(Money.egp(100).isNegative, false);
      });

      test('isNonNegative returns true for zero or positive', () {
        expect(Money.egp(100).isNonNegative, true);
        expect(Money.egp(0).isNonNegative, true);
        expect(Money.egp(-100).isNonNegative, false);
      });

      test('abs returns absolute value', () {
        expect(Money.egp(-500).abs, Money.egp(500));
        expect(Money.egp(500).abs, Money.egp(500));
      });

      test('negated returns negated value', () {
        expect(Money.egp(500).negated, Money.egp(-500));
        expect(Money.egp(-500).negated, Money.egp(500));
      });
    });

    group('arithmetic', () {
      test('addition works correctly', () {
        final a = Money.egp(5000);
        final b = Money.egp(3000);
        expect(a + b, Money.egp(8000));
      });

      test('subtraction works correctly', () {
        final a = Money.egp(5000);
        final b = Money.egp(3000);
        expect(a - b, Money.egp(2000));
      });

      test('subtraction can produce negative', () {
        final a = Money.egp(3000);
        final b = Money.egp(5000);
        expect(a - b, Money.egp(-2000));
      });

      test('multiplication by integer works', () {
        final money = Money.egp(1000);
        expect(money * 3, Money.egp(3000));
      });

      test('multiplication by decimal works with rounding', () {
        final money = Money.egp(1000);
        expect(money * 0.5, Money.egp(500));
      });

      test('division works correctly', () {
        final money = Money.egp(3000);
        expect(money / 3, Money.egp(1000));
      });

      test('division by zero throws', () {
        final money = Money.egp(1000);
        expect(() => money / 0, throwsArgumentError);
      });

      test('unary minus works', () {
        final money = Money.egp(500);
        expect(-money, Money.egp(-500));
      });

      test('operations on different currencies throw', () {
        final egp = Money.egp(1000);
        final usd = Money.fromMinor(1000, Currency.usd);
        expect(() => egp + usd, throwsArgumentError);
        expect(() => egp - usd, throwsArgumentError);
      });
    });

    group('comparison', () {
      test('less than works', () {
        expect(Money.egp(500) < Money.egp(1000), true);
        expect(Money.egp(1000) < Money.egp(500), false);
        expect(Money.egp(500) < Money.egp(500), false);
      });

      test('less than or equal works', () {
        expect(Money.egp(500) <= Money.egp(1000), true);
        expect(Money.egp(500) <= Money.egp(500), true);
        expect(Money.egp(1000) <= Money.egp(500), false);
      });

      test('greater than works', () {
        expect(Money.egp(1000) > Money.egp(500), true);
        expect(Money.egp(500) > Money.egp(1000), false);
        expect(Money.egp(500) > Money.egp(500), false);
      });

      test('greater than or equal works', () {
        expect(Money.egp(1000) >= Money.egp(500), true);
        expect(Money.egp(500) >= Money.egp(500), true);
        expect(Money.egp(500) >= Money.egp(1000), false);
      });

      test('compareTo works', () {
        expect(Money.egp(500).compareTo(Money.egp(1000)), -1);
        expect(Money.egp(1000).compareTo(Money.egp(500)), 1);
        expect(Money.egp(500).compareTo(Money.egp(500)), 0);
      });

      test('comparison on different currencies throws', () {
        final egp = Money.egp(1000);
        final usd = Money.fromMinor(1000, Currency.usd);
        expect(() => egp < usd, throwsArgumentError);
      });

      test('max returns larger amount', () {
        expect(Money.egp(500).max(Money.egp(1000)), Money.egp(1000));
        expect(Money.egp(1000).max(Money.egp(500)), Money.egp(1000));
      });

      test('min returns smaller amount', () {
        expect(Money.egp(500).min(Money.egp(1000)), Money.egp(500));
        expect(Money.egp(1000).min(Money.egp(500)), Money.egp(500));
      });
    });

    group('equality', () {
      test('equal amounts are equal', () {
        expect(Money.egp(5000), Money.egp(5000));
      });

      test('different amounts are not equal', () {
        expect(Money.egp(5000) == Money.egp(3000), false);
      });

      test('same amount different currency not equal', () {
        expect(
          Money.egp(5000) == Money.fromMinor(5000, Currency.usd),
          false,
        );
      });
    });

    group('allocation', () {
      test('allocate splits proportionally', () {
        final money = Money.egpMajor(100);
        final parts = money.allocate([1, 1, 1]);

        expect(parts.length, 3);
        expect(parts[0] + parts[1] + parts[2], money);
      });

      test('allocate handles uneven splits without loss', () {
        final money = Money.egp(10000); // EGP 100
        final parts = money.allocate([1, 1, 1]);

        // 10000 / 3 = 3333.33... each
        // Should sum to exactly 10000
        final sum = parts[0].minorUnits + parts[1].minorUnits + parts[2].minorUnits;
        expect(sum, 10000);
      });

      test('allocate with different ratios', () {
        final money = Money.egp(10000); // EGP 100
        final parts = money.allocate([50, 30, 20]);

        expect(parts[0].minorUnits, 5000); // 50%
        expect(parts[1].minorUnits, 3000); // 30%
        expect(parts[2].minorUnits, 2000); // 20%
      });

      test('allocate throws on empty ratios', () {
        expect(() => Money.egp(1000).allocate([]), throwsArgumentError);
      });

      test('allocate throws on all zero ratios', () {
        expect(() => Money.egp(1000).allocate([0, 0]), throwsArgumentError);
      });

      test('allocate throws on negative ratios', () {
        expect(() => Money.egp(1000).allocate([1, -1]), throwsArgumentError);
      });

      test('split divides into equal parts', () {
        final money = Money.egp(10000);
        final parts = money.split(4);

        expect(parts.length, 4);
        expect(parts.every((p) => p.minorUnits == 2500), true);
      });

      test('split handles uneven division', () {
        final money = Money.egp(10000);
        final parts = money.split(3);

        final sum = parts.map((p) => p.minorUnits).reduce((a, b) => a + b);
        expect(sum, 10000);
      });

      test('split throws on zero parts', () {
        expect(() => Money.egp(1000).split(0), throwsArgumentError);
      });
    });

    group('percentage', () {
      test('percentage calculates correctly', () {
        final money = Money.egpMajor(100);
        expect(money.percentage(15), Money.egpMajor(15));
      });

      test('percentage handles decimals', () {
        final money = Money.egpMajor(100);
        expect(money.percentage(12.5).minorUnits, 1250);
      });
    });

    group('formatting', () {
      test('format produces correct string', () {
        final money = Money.egp(62540);
        expect(money.format(), 'E£ 625.40');
      });

      test('format with native symbol', () {
        final money = Money.egp(62540);
        expect(money.format(useNativeSymbol: true), 'ج.م 625.40');
      });

      test('format without symbol', () {
        final money = Money.egp(62540);
        expect(money.format(showSymbol: false), '625.40');
      });

      test('format with sign for positive', () {
        final money = Money.egp(62540);
        expect(money.format(showSign: true), 'E£ +625.40');
      });

      test('format negative amount', () {
        final money = Money.egp(-62540);
        expect(money.format(), 'E£ -625.40');
      });

      test('format large amount with thousands separator', () {
        final money = Money.egp(1234567890);
        expect(money.format(), 'E£ 12,345,678.90');
      });

      test('formatCompact removes decimals for whole numbers', () {
        final money = Money.egpMajor(1000);
        expect(money.formatCompact(), 'E£ 1,000');
      });

      test('formatCompact keeps decimals for non-whole', () {
        final money = Money.egp(100050);
        expect(money.formatCompact(), 'E£ 1,000.50');
      });

      // formatCompact formats its digits from the absolute value, so a whole
      // negative amount printed as "E£ 1,000" - a positive - while a
      // fractional negative kept its minus by delegating to format(). These two
      // sit side by side because the pair is the bug: either one alone looks
      // like a rounding choice rather than a dropped sign.
      test('formatCompact keeps the sign on a whole negative', () {
        final money = Money.egpMajor(-1000);
        expect(money.formatCompact(), 'E£ -1,000');
      });

      test('formatCompact keeps the sign on a fractional negative', () {
        final money = Money.egp(-100050);
        expect(money.formatCompact(), 'E£ -1,000.50');
      });

      test('formatAccessible produces readable string', () {
        final money = Money.egp(62540);
        expect(money.formatAccessible(), '625.4 EGP');
      });

      test('formatAccessible for negative', () {
        final money = Money.egp(-62540);
        expect(money.formatAccessible(), 'negative 625.4 EGP');
      });
    });

    group('banker\'s rounding', () {
      test('rounds down for fraction < 0.5', () {
        // 0.4 * 100 = 40, no rounding needed
        final money = Money.fromMajor(0.004, Currency.egp);
        expect(money.minorUnits, 0); // 0.4 piastres rounds to 0
      });

      test('rounds up for fraction > 0.5', () {
        final money = Money.fromMajor(0.006, Currency.egp);
        expect(money.minorUnits, 1); // 0.6 piastres rounds to 1
      });

      test('rounds to even for exactly 0.5 (even floor)', () {
        // 2.5 -> floor is 2 (even), stays at 2
        final money = Money.egp(100) * 0.025;
        expect(money.minorUnits, 2); // 2.5 rounds to 2 (even)
      });

      test('rounds to even for exactly 0.5 (odd floor)', () {
        // 3.5 -> floor is 3 (odd), rounds up to 4
        final money = Money.egp(100) * 0.035;
        expect(money.minorUnits, 4); // 3.5 rounds to 4 (even)
      });
    });

    group('list extension', () {
      test('sum calculates total', () {
        final amounts = [
          Money.egp(1000),
          Money.egp(2000),
          Money.egp(3000),
        ];
        expect(amounts.sum(), Money.egp(6000));
      });

      test('sum throws on empty list', () {
        final amounts = <Money>[];
        expect(() => amounts.sum(), throwsStateError);
      });

      test('sumOr returns zero for empty list', () {
        final amounts = <Money>[];
        expect(amounts.sumOr(Currency.egp), Money.zeroEgp);
      });

      test('sumOr calculates total for non-empty', () {
        final amounts = [Money.egp(1000), Money.egp(2000)];
        expect(amounts.sumOr(Currency.egp), Money.egp(3000));
      });
    });
  });

  group('Currency', () {
    test('fromCode parses valid code', () {
      expect(Currency.fromCode('EGP'), Currency.egp);
      expect(Currency.fromCode('egp'), Currency.egp);
      expect(Currency.fromCode('USD'), Currency.usd);
    });

    test('fromCode returns null for invalid code', () {
      expect(Currency.fromCode('XYZ'), null);
      expect(Currency.fromCode(''), null);
    });

    test('defaultCurrency is EGP', () {
      expect(Currency.defaultCurrency, Currency.egp);
    });

    test('EGP has correct properties', () {
      expect(Currency.egp.code, 'EGP');
      expect(Currency.egp.symbol, 'E£');
      expect(Currency.egp.minorUnitDivisor, 100);
      expect(Currency.egp.decimalPlaces, 2);
    });
  });
}
