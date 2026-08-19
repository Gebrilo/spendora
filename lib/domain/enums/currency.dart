/// Supported currencies in Spendora.
///
/// Each currency defines its ISO code, symbol, minor unit divisor,
/// and display properties for proper financial formatting.
enum Currency {
  /// Egyptian Pound - Primary currency
  egp(
    code: 'EGP',
    symbol: 'E£',
    nativeSymbol: 'ج.م',
    minorUnitDivisor: 100,
    decimalPlaces: 2,
    symbolPosition: SymbolPosition.before,
  ),

  /// US Dollar - International support
  usd(
    code: 'USD',
    symbol: '\$',
    nativeSymbol: '\$',
    minorUnitDivisor: 100,
    decimalPlaces: 2,
    symbolPosition: SymbolPosition.before,
  ),

  /// Euro - International support
  eur(
    code: 'EUR',
    symbol: '€',
    nativeSymbol: '€',
    minorUnitDivisor: 100,
    decimalPlaces: 2,
    symbolPosition: SymbolPosition.before,
  ),

  /// British Pound - International support
  gbp(
    code: 'GBP',
    symbol: '£',
    nativeSymbol: '£',
    minorUnitDivisor: 100,
    decimalPlaces: 2,
    symbolPosition: SymbolPosition.before,
  ),

  /// Saudi Riyal - Regional support
  sar(
    code: 'SAR',
    symbol: 'SAR',
    nativeSymbol: 'ر.س',
    minorUnitDivisor: 100,
    decimalPlaces: 2,
    symbolPosition: SymbolPosition.before,
  ),

  /// UAE Dirham - Regional support
  aed(
    code: 'AED',
    symbol: 'AED',
    nativeSymbol: 'د.إ',
    minorUnitDivisor: 100,
    decimalPlaces: 2,
    symbolPosition: SymbolPosition.before,
  );

  const Currency({
    required this.code,
    required this.symbol,
    required this.nativeSymbol,
    required this.minorUnitDivisor,
    required this.decimalPlaces,
    required this.symbolPosition,
  });

  /// ISO 4217 currency code
  final String code;

  /// Latin/ASCII symbol for display
  final String symbol;

  /// Native language symbol (e.g., Arabic)
  final String nativeSymbol;

  /// Number of minor units per major unit (100 for most currencies)
  final int minorUnitDivisor;

  /// Number of decimal places for display
  final int decimalPlaces;

  /// Where to position the symbol relative to the amount
  final SymbolPosition symbolPosition;

  /// Parse currency from ISO code string
  static Currency? fromCode(String code) {
    final normalized = code.toUpperCase().trim();
    for (final currency in Currency.values) {
      if (currency.code == normalized) {
        return currency;
      }
    }
    return null;
  }

  /// Default currency for the app
  static Currency get defaultCurrency => Currency.egp;
}

/// Position of currency symbol relative to amount
enum SymbolPosition {
  before,
  after,
}
