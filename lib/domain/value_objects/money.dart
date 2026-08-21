import 'package:equatable/equatable.dart';
import '../enums/currency.dart';

/// Immutable value object representing a monetary amount.
///
/// All amounts are stored as integers in minor units (e.g., piastres for EGP)
/// to avoid floating-point precision issues in financial calculations.
///
/// Example:
/// ```dart
/// final price = Money.egp(62540); // EGP 625.40
/// final tax = Money.fromMajor(50, Currency.egp); // EGP 50.00
/// final total = price + tax; // EGP 675.40
/// ```
class Money extends Equatable implements Comparable<Money> {
  /// Amount in minor units (e.g., piastres, cents)
  final int minorUnits;

  /// The currency of this money amount
  final Currency currency;

  const Money._({
    required this.minorUnits,
    required this.currency,
  });

  /// Creates a Money instance from minor units (e.g., piastres, cents).
  ///
  /// Example: `Money.fromMinor(62540, Currency.egp)` = EGP 625.40
  factory Money.fromMinor(int minorUnits, Currency currency) {
    return Money._(minorUnits: minorUnits, currency: currency);
  }

  /// Creates a Money instance from minor units (e.g., piastres, cents).
  ///
  /// Alias for [fromMinor]. Example: `Money.fromMinorUnits(62540, Currency.egp)` = EGP 625.40
  factory Money.fromMinorUnits(int minorUnits, Currency currency) {
    return Money.fromMinor(minorUnits, currency);
  }

  /// Creates a Money instance from a major unit amount.
  ///
  /// Example: `Money.fromMajor(625.40, Currency.egp)` = 62540 piastres
  ///
  /// Note: Use this for user input. Internally converted to minor units
  /// with banker's rounding.
  factory Money.fromMajor(double majorUnits, Currency currency) {
    final minorUnits = _roundToInt(majorUnits * currency.minorUnitDivisor);
    return Money._(minorUnits: minorUnits, currency: currency);
  }

  /// Creates a zero amount in the specified currency.
  factory Money.zero(Currency currency) {
    return Money._(minorUnits: 0, currency: currency);
  }

  /// Creates an EGP amount from minor units (piastres).
  factory Money.egp(int piastres) {
    return Money._(minorUnits: piastres, currency: Currency.egp);
  }

  /// Creates an EGP amount from major units (pounds).
  factory Money.egpMajor(double pounds) {
    return Money.fromMajor(pounds, Currency.egp);
  }

  /// Zero EGP
  static Money get zeroEgp => Money.zero(Currency.egp);

  /// Returns the amount in major units (e.g., pounds, dollars).
  double get majorUnits => minorUnits / currency.minorUnitDivisor;

  /// Whether this amount is zero.
  bool get isZero => minorUnits == 0;

  /// Whether this amount is positive (> 0).
  bool get isPositive => minorUnits > 0;

  /// Whether this amount is negative (< 0).
  bool get isNegative => minorUnits < 0;

  /// Whether this amount is non-negative (>= 0).
  bool get isNonNegative => minorUnits >= 0;

  /// Returns the absolute value of this amount.
  Money get abs => Money._(minorUnits: minorUnits.abs(), currency: currency);

  /// Returns this amount negated.
  Money get negated => Money._(minorUnits: -minorUnits, currency: currency);

  /// Adds two money amounts. Must be same currency.
  Money operator +(Money other) {
    _assertSameCurrency(other);
    return Money._(minorUnits: minorUnits + other.minorUnits, currency: currency);
  }

  /// Subtracts two money amounts. Must be same currency.
  Money operator -(Money other) {
    _assertSameCurrency(other);
    return Money._(minorUnits: minorUnits - other.minorUnits, currency: currency);
  }

  /// Multiplies money by a scalar (e.g., for percentage calculations).
  /// Uses banker's rounding for the result.
  Money operator *(num multiplier) {
    final result = _roundToInt(minorUnits * multiplier);
    return Money._(minorUnits: result, currency: currency);
  }

  /// Divides money by a scalar.
  /// Uses banker's rounding for the result.
  Money operator /(num divisor) {
    if (divisor == 0) {
      throw ArgumentError('Cannot divide money by zero');
    }
    final result = _roundToInt(minorUnits / divisor);
    return Money._(minorUnits: result, currency: currency);
  }

  /// Unary minus operator.
  Money operator -() => negated;

  /// Less than comparison. Must be same currency.
  bool operator <(Money other) {
    _assertSameCurrency(other);
    return minorUnits < other.minorUnits;
  }

  /// Less than or equal comparison. Must be same currency.
  bool operator <=(Money other) {
    _assertSameCurrency(other);
    return minorUnits <= other.minorUnits;
  }

  /// Greater than comparison. Must be same currency.
  bool operator >(Money other) {
    _assertSameCurrency(other);
    return minorUnits > other.minorUnits;
  }

  /// Greater than or equal comparison. Must be same currency.
  bool operator >=(Money other) {
    _assertSameCurrency(other);
    return minorUnits >= other.minorUnits;
  }

  @override
  int compareTo(Money other) {
    _assertSameCurrency(other);
    return minorUnits.compareTo(other.minorUnits);
  }

  /// Allocates this amount across multiple parts proportionally.
  ///
  /// Uses the largest remainder method to ensure the total equals
  /// the original amount (no rounding loss).
  ///
  /// Example:
  /// ```dart
  /// Money.egpMajor(100).allocate([1, 1, 1]) // [33.34, 33.33, 33.33]
  /// ```
  List<Money> allocate(List<int> ratios) {
    if (ratios.isEmpty) {
      throw ArgumentError('Ratios cannot be empty');
    }
    if (ratios.any((r) => r < 0)) {
      throw ArgumentError('Ratios cannot be negative');
    }

    final totalRatio = ratios.fold<int>(0, (sum, r) => sum + r);
    if (totalRatio == 0) {
      throw ArgumentError('Total ratio cannot be zero');
    }

    // Calculate initial allocations (floor)
    final allocations = <int>[];
    var allocated = 0;
    for (final ratio in ratios) {
      final share = (minorUnits * ratio) ~/ totalRatio;
      allocations.add(share);
      allocated += share;
    }

    // Distribute remainder using largest remainder method
    var remainder = minorUnits - allocated;
    if (remainder > 0) {
      // Calculate remainders for each allocation
      final remainders = <int, double>{};
      for (var i = 0; i < ratios.length; i++) {
        final exactShare = (minorUnits * ratios[i]) / totalRatio;
        remainders[i] = exactShare - allocations[i];
      }

      // Sort indices by remainder (descending)
      final sortedIndices = remainders.keys.toList()
        ..sort((a, b) => remainders[b]!.compareTo(remainders[a]!));

      // Distribute remainder one unit at a time
      for (var i = 0; i < remainder && i < sortedIndices.length; i++) {
        allocations[sortedIndices[i]]++;
      }
    }

    return allocations
        .map((units) => Money._(minorUnits: units, currency: currency))
        .toList();
  }

  /// Splits this amount into equal parts.
  ///
  /// Any remainder is distributed to the first parts.
  ///
  /// Example:
  /// ```dart
  /// Money.egpMajor(100).split(3) // [33.34, 33.33, 33.33]
  /// ```
  List<Money> split(int parts) {
    if (parts <= 0) {
      throw ArgumentError('Parts must be positive');
    }
    return allocate(List.filled(parts, 1));
  }

  /// Calculates a percentage of this amount.
  ///
  /// Example:
  /// ```dart
  /// Money.egpMajor(100).percentage(15) // EGP 15.00
  /// ```
  Money percentage(num percent) {
    return this * (percent / 100);
  }

  /// Returns the maximum of this and another amount.
  Money max(Money other) {
    _assertSameCurrency(other);
    return minorUnits >= other.minorUnits ? this : other;
  }

  /// Returns the minimum of this and another amount.
  Money min(Money other) {
    _assertSameCurrency(other);
    return minorUnits <= other.minorUnits ? this : other;
  }

  /// Formats this amount for display.
  ///
  /// Example: `Money.egp(62540).format()` returns "E£ 625.40"
  String format({
    bool showSymbol = true,
    bool useNativeSymbol = false,
    bool showSign = false,
    String? thousandsSeparator,
    String? decimalSeparator,
  }) {
    final absAmount = minorUnits.abs();
    final major = absAmount ~/ currency.minorUnitDivisor;
    final minor = absAmount % currency.minorUnitDivisor;

    // Format the number
    final majorStr = _formatWithThousands(major, thousandsSeparator ?? ',');
    final minorStr = minor.toString().padLeft(currency.decimalPlaces, '0');
    final decSep = decimalSeparator ?? '.';

    var formatted = '$majorStr$decSep$minorStr';

    // Add sign if needed
    if (showSign && minorUnits > 0) {
      formatted = '+$formatted';
    } else if (minorUnits < 0) {
      formatted = '-$formatted';
    }

    // Add symbol if needed
    if (showSymbol) {
      final symbol = useNativeSymbol ? currency.nativeSymbol : currency.symbol;
      if (currency.symbolPosition == SymbolPosition.before) {
        formatted = '$symbol $formatted';
      } else {
        formatted = '$formatted $symbol';
      }
    }

    return formatted;
  }

  /// Compact format for display (no decimals if whole number).
  String formatCompact({bool showSymbol = true}) {
    final isWhole = minorUnits % currency.minorUnitDivisor == 0;
    if (isWhole) {
      final major = minorUnits ~/ currency.minorUnitDivisor;
      final symbol = showSymbol ? '${currency.symbol} ' : '';
      // The sign is carried explicitly because the digits are formatted from
      // the absolute value: without it a whole negative amount printed as a
      // positive one, while a fractional negative kept its minus via format()
      // below - an inconsistency that reads as a rendering glitch.
      final sign = minorUnits < 0 ? '-' : '';
      return '$symbol$sign${_formatWithThousands(major.abs(), ',')}';
    }
    return format(showSymbol: showSymbol);
  }

  /// Formats for accessibility/screen readers.
  String formatAccessible() {
    final amount = majorUnits.abs();
    final sign = isNegative ? 'negative ' : '';
    return '$sign$amount ${currency.code}';
  }

  void _assertSameCurrency(Money other) {
    if (currency != other.currency) {
      throw ArgumentError(
        'Cannot operate on different currencies: ${currency.code} and ${other.currency.code}',
      );
    }
  }

  static String _formatWithThousands(int value, String separator) {
    final str = value.toString();
    final buffer = StringBuffer();
    var count = 0;
    for (var i = str.length - 1; i >= 0; i--) {
      if (count > 0 && count % 3 == 0) {
        buffer.write(separator);
      }
      buffer.write(str[i]);
      count++;
    }
    return buffer.toString().split('').reversed.join();
  }

  /// Banker's rounding (round half to even)
  static int _roundToInt(num value) {
    final floor = value.floor();
    final fraction = value - floor;

    if (fraction < 0.5) {
      return floor;
    } else if (fraction > 0.5) {
      return floor + 1;
    } else {
      // Exactly 0.5 - round to even
      return floor.isEven ? floor : floor + 1;
    }
  }

  @override
  List<Object?> get props => [minorUnits, currency];

  @override
  String toString() => format();
}

/// Extension for summing lists of Money
extension MoneyListExtension on Iterable<Money> {
  /// Sums all money amounts. All must be same currency.
  Money sum() {
    if (isEmpty) {
      throw StateError('Cannot sum empty list of Money');
    }
    return reduce((a, b) => a + b);
  }

  /// Sums all money amounts, returning zero if empty.
  Money sumOr(Currency currency) {
    if (isEmpty) {
      return Money.zero(currency);
    }
    return reduce((a, b) => a + b);
  }
}
