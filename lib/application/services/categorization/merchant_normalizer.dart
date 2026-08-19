/// Normalizes raw merchant names to standard forms.
///
/// Handles variations in:
/// - Capitalization
/// - Spacing
/// - Common abbreviations
/// - Location suffixes
class MerchantNormalizer {
  // Common merchant patterns to normalize
  static final _normalizations = <String, String>{
    // Groceries
    'carrefour': 'Carrefour',
    'spinneys': 'Spinneys',
    'seoudi': 'Seoudi Market',
    'metro market': 'Metro Market',
    'alfa market': 'Alfa Market',
    'kazyon': 'Kazyon',
    'hyper one': 'Hyper One',
    'hyperone': 'Hyper One',
    'oscar': 'Oscar',

    // Fuel
    'shell': 'Shell',
    'mobil': 'Mobil',
    'total': 'Total',
    'chill out': 'Chill Out',
    'chillout': 'Chill Out',
    'wataniya': 'Wataniya',
    'misr petroleum': 'Misr Petroleum',

    // Fast Food
    'mcdonalds': "McDonald's",
    'mcdonald': "McDonald's",
    'kfc': 'KFC',
    'pizza hut': 'Pizza Hut',
    'pizzahut': 'Pizza Hut',
    'hardees': "Hardee's",
    'buffalo burger': 'Buffalo Burger',
    'burger king': 'Burger King',

    // Coffee
    'starbucks': 'Starbucks',
    'costa': 'Costa Coffee',
    'costa coffee': 'Costa Coffee',
    'cilantro': 'Cilantro',

    // Online/Digital
    'amazon': 'Amazon',
    'amazon.com': 'Amazon',
    'noon': 'Noon',
    'noon.com': 'Noon',
    'jumia': 'Jumia',
    'netflix': 'Netflix',
    'spotify': 'Spotify',
    'google': 'Google',
    'apple': 'Apple',
    'uber': 'Uber',
    'careem': 'Careem',

    // Retail
    'zara': 'Zara',
    'h&m': 'H&M',
    'pull&bear': 'Pull & Bear',
    'bershka': 'Bershka',

    // Pharmacies
    'seif pharmacy': 'Seif Pharmacy',
    'el ezaby': 'El Ezaby Pharmacy',
    'elezaby': 'El Ezaby Pharmacy',

    // Entertainment
    'vox cinema': 'VOX Cinemas',
    'vox cinemas': 'VOX Cinemas',
  };

  // Patterns to strip from merchant names
  static final _stripPatterns = [
    RegExp(r'\s+(cairo|egypt|eg|maadi|nasr city|heliopolis|zamalek|mohandessin|giza)$', caseSensitive: false),
    RegExp(r'\s+branch\s*\d*$', caseSensitive: false),
    // Only a *numbered* store is a branch marker. Without the digits this
    // stripped the word from genuine names, turning "Acme Store" into "Acme".
    RegExp(r'\s+store\s+\d+$', caseSensitive: false),
    RegExp(r'\s+pos\s*\d*$', caseSensitive: false),
    RegExp(r'\s*-\s*\d+$'),
    RegExp(r'\s+\d{2,}$'),  // Trailing numbers
    // Corporate/legal suffixes: "ACME STORE S.A.E." -> "ACME STORE".
    // The leading [\s,] is required so that names merely ending in these
    // letters (e.g. "Tesco") are left alone.
    RegExp(
      r'[\s,]+(?:s\.?a\.?e|l\.?l\.?c|ltd|limited|inc|corp(?:oration)?|plc)\.?\s*$',
      caseSensitive: false,
    ),
  ];

  /// Normalizes a merchant name.
  String normalize(String rawMerchant) {
    var normalized = rawMerchant.trim();

    // Convert to lowercase for matching
    final lowercase = normalized.toLowerCase();

    // Check for known merchants
    for (final entry in _normalizations.entries) {
      if (lowercase.contains(entry.key)) {
        return entry.value;
      }
    }

    // Strip location/branch suffixes
    for (final pattern in _stripPatterns) {
      normalized = normalized.replaceAll(pattern, '').trim();
    }

    // Title case the result
    normalized = _titleCase(normalized);

    // Clean up extra whitespace
    normalized = normalized.replaceAll(RegExp(r'\s+'), ' ').trim();

    return normalized;
  }

  /// Extracts the merchant name from a payment description.
  ///
  /// Strips common transaction prefixes such as "Purchase at",
  /// "POS TXN at", etc., and returns the remainder lowercased.
  String extractMerchantName(String rawDescription) {
    var name = rawDescription.trim();

    final prefixes = <RegExp>[
      RegExp(
        r'^(?:purchase|payment|spent|debit|pos\s+txn|pos|txn)\s*(?:at|from|to)?\s*[:*\-]?\s*',
        caseSensitive: false,
      ),
    ];

    for (final pattern in prefixes) {
      name = name.replaceFirst(pattern, '').trim();
    }

    return name.toLowerCase();
  }

  /// Converts string to title case.
  String _titleCase(String input) {
    if (input.isEmpty) return input;

    final words = input.toLowerCase().split(' ');
    final capitalizedWords = words.map((word) {
      if (word.isEmpty) return word;
      if (_skipTitleCase.contains(word)) return word;
      // Capitalize each hyphen-separated segment so that compound names read
      // correctly: "cafe-roma" -> "Cafe-Roma", not "Cafe-roma".
      return word
          .split('-')
          .map((part) =>
              part.isEmpty ? part : part[0].toUpperCase() + part.substring(1))
          .join('-');
    });

    return capitalizedWords.join(' ');
  }

  // Words to skip title casing (articles, prepositions)
  static const _skipTitleCase = {'and', 'or', 'the', 'a', 'an', 'of', 'in', 'on', 'at'};

  /// Generates a matching key from a merchant name.
  ///
  /// Used for comparing merchants regardless of formatting.
  String generateKey(String merchant) {
    return merchant
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9]'), '')
        .trim();
  }

  /// Checks if two merchant names likely refer to the same merchant.
  bool areSameMerchant(String merchant1, String merchant2) {
    final key1 = generateKey(normalize(merchant1));
    final key2 = generateKey(normalize(merchant2));

    if (key1 == key2) return true;

    // Check for containment (one is subset of other)
    if (key1.contains(key2) || key2.contains(key1)) {
      // Only if the shorter one is at least 4 chars
      final shorter = key1.length < key2.length ? key1 : key2;
      if (shorter.length >= 4) return true;
    }

    return false;
  }
}
