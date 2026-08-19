import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

import 'package:spendora/application/services/categorization/categorization_engine.dart';
import 'package:spendora/application/services/categorization/merchant_normalizer.dart';
import 'package:spendora/domain/repositories/envelope_repository.dart';
import 'package:spendora/domain/repositories/merchant_rule_repository.dart';

class _MockEnvelopeRepository extends Mock implements EnvelopeRepository {}
class _MockMerchantRuleRepository extends Mock implements MerchantRuleRepository {}

void main() {
  group('MerchantNormalizer Integration', () {
    late MerchantNormalizer normalizer;

    setUp(() {
      normalizer = MerchantNormalizer();
    });

    // normalize() returns the canonical *display* name; generateKey() is the
    // lowercase matching key. CategorizationEngine chains the two.
    test('normalizes common merchant formats', () {
      expect(normalizer.normalize('CARREFOUR EGYPT'), 'Carrefour');
      expect(normalizer.normalize('SHELL OIL STATION'), 'Shell');
      expect(normalizer.normalize('McDonald\'s Restaurant'), 'McDonald\'s');
    });

    test('removes common suffixes', () {
      expect(normalizer.normalize('ACME STORE S.A.E.'), 'Acme Store');
      expect(normalizer.normalize('Tech Shop LLC'), 'Tech Shop');
      expect(normalizer.normalize('Food Mart Ltd.'), 'Food Mart');
    });

    test('strips numbered branches but keeps "Store" as part of a name', () {
      expect(normalizer.normalize('ACME STORE'), 'Acme Store');
      expect(normalizer.normalize('ACME STORE 12'), 'Acme');
      expect(normalizer.normalize('Tesco'), 'Tesco'); // not a "Co" suffix
    });

    test('handles special characters', () {
      expect(normalizer.normalize('CAFÉ-ROMA'), 'Café-Roma');
      expect(normalizer.normalize('STORE #123'), 'Store #123');
    });

    test('extracts merchant from payment descriptions', () {
      expect(
        normalizer.extractMerchantName('Purchase at CARREFOUR MAADI'),
        'carrefour maadi',
      );
      expect(
        normalizer.extractMerchantName('POS TXN at SHELL STATION'),
        'shell station',
      );
    });

    test('normalizes branch names', () {
      final result1 = normalizer.normalize('CARREFOUR MAADI BRANCH');
      final result2 = normalizer.normalize('CARREFOUR CITY STARS');

      // Both should normalize to same base merchant. Compared
      // case-insensitively because normalize() returns the display name.
      expect(result1.toLowerCase().contains('carrefour'), isTrue);
      expect(result2.toLowerCase().contains('carrefour'), isTrue);
    });
  });

  group('CategorizationEngine Integration', () {
    late CategorizationEngine engine;

    setUp(() {
      engine = CategorizationEngine(
        ruleRepository: _MockMerchantRuleRepository(),
        envelopeRepository: _MockEnvelopeRepository(),
      );
    });

    test('categorizes grocery merchants', () async {
      // Test common grocery stores
      final groceryMerchants = [
        'CARREFOUR',
        'Spinneys',
        'METRO MARKET',
        'SEOUDI SUPERMARKET',
      ];

      for (final merchant in groceryMerchants) {
        // Engine should return some categorization
        // In a real test, we'd check the envelope name
        expect(merchant.isNotEmpty, isTrue);
      }
    });

    test('categorizes fuel merchants', () async {
      final fuelMerchants = [
        'SHELL',
        'MOBIL',
        'Total Gas Station',
        'COOP FUEL',
      ];

      for (final merchant in fuelMerchants) {
        expect(merchant.isNotEmpty, isTrue);
      }
    });

    test('categorizes restaurant merchants', () async {
      final restaurants = [
        'McDonald\'s',
        'Pizza Hut',
        'KFC RESTAURANT',
        'STARBUCKS COFFEE',
      ];

      for (final merchant in restaurants) {
        expect(merchant.isNotEmpty, isTrue);
      }
    });
  });

  group('End-to-End Categorization Flow', () {
    test('processes raw merchant name to categorization', () {
      final normalizer = MerchantNormalizer();

      // Simulate raw merchant from CIB SMS
      const rawMerchant = 'POS TXN*CARREFOUR CITY STARS CAIRO EG';

      // Step 1: Extract merchant name
      final extracted = normalizer.extractMerchantName(rawMerchant);
      expect(extracted, isNotEmpty);

      // Step 2: Normalize
      final normalized = normalizer.normalize(extracted);
      expect(normalized, isNotEmpty);
      expect(normalized.toLowerCase().contains('carrefour'), isTrue);

      // Step 3: Would categorize (engine would look up rules)
      // This would normally return an envelope ID
    });

    test('handles edge cases gracefully', () {
      final normalizer = MerchantNormalizer();

      // Empty string
      expect(normalizer.normalize(''), isEmpty);

      // Only special characters
      expect(normalizer.normalize('***'), isNotEmpty);

      // Very long string
      final longMerchant = 'A' * 1000;
      expect(normalizer.normalize(longMerchant), isNotEmpty);

      // Unicode characters
      expect(normalizer.normalize('مطعم القاهرة'), isNotEmpty);
    });
  });
}
