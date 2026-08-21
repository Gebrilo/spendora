import 'package:flutter_test/flutter_test.dart';
import 'package:spendora/core/utils/arabic_digits.dart';

void main() {
  group('ArabicDigits.toAscii', () {
    test('rewrites Arabic-Indic digits', () {
      expect(ArabicDigits.toAscii('١٣٣٨'), '1338');
    });

    test('rewrites the Arabic decimal separator', () {
      expect(ArabicDigits.toAscii('١٣٣٨٫٠٠'), '1338.00');
    });

    test('rewrites extended Arabic-Indic digits', () {
      expect(ArabicDigits.toAscii('۱۳۳۸'), '1338');
    });

    test('leaves every other character exactly as it was', () {
      // Arabic *script* is not Arabic *numerals*: only digits are rewritten.
      // Corrupting a name in order to read an amount would trade one silent
      // data bug for another - the sender of a transfer has to survive this
      // untouched so it can still be shown as the bank wrote it.
      expect(ArabicDigits.toAscii('تحويل من أحمد'), 'تحويل من أحمد');
      expect(ArabicDigits.toAscii('EGP 1338.00 at TALABAT'),
          'EGP 1338.00 at TALABAT');
    });
  });

  // asciiFor is public because AmountFormatter calls it directly, and its null
  // contract is the opposite of the formatter's own: here null means "not a
  // numeral, leave the character alone", where the formatter's _asciiFor
  // returns null to mean "drop this character". Pinned so the two cannot be
  // unified by someone who reads only one of them.
  group('ArabicDigits.asciiFor', () {
    test('maps both Arabic ranges and the separator', () {
      expect(ArabicDigits.asciiFor('٠'.runes.single), '0');
      expect(ArabicDigits.asciiFor('٩'.runes.single), '9');
      expect(ArabicDigits.asciiFor('۰'.runes.single), '0');
      expect(ArabicDigits.asciiFor('۹'.runes.single), '9');
      expect(ArabicDigits.asciiFor('٫'.runes.single), '.');
    });

    test('returns null for an ASCII digit, which is already ASCII', () {
      // Not '5'. The caller decides what to do with a character this does not
      // claim; AmountFormatter keeps ASCII digits itself for exactly this
      // reason.
      expect(ArabicDigits.asciiFor('5'.runes.single), isNull);
    });

    test('returns null for an ASCII full stop and for Arabic script', () {
      expect(ArabicDigits.asciiFor('.'.runes.single), isNull);
      expect(ArabicDigits.asciiFor('ح'.runes.single), isNull);
    });
  });
}
