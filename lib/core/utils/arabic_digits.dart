/// Rewrites Arabic numerals as the ASCII digits the rest of the app parses.
///
/// Egyptian bank messages arrive in either script, and every amount, date and
/// card pattern in the parsing layer captures `[0-9]`, which is ASCII-only
/// under Dart's regex semantics. A body has to be translated *before* those
/// patterns run: converting after the fact - which is what the parser used to
/// attempt - cannot help, because the pattern never matched in the first place.
///
/// Measured before this existed: `debited with EGP ١٣٣٨٫٠٠ at TALABAT` produced
/// no transaction at all, and the same message carrying a Western-digit balance
/// produced 4500.00 - the balance booked as the purchase, because the real
/// amount was invisible to every pattern and the generic fallback took the
/// first figure it could see.
///
/// Shared by the parsing layer and by `AmountFormatter` in the onboarding
/// steps, which had its own copy of this mapping. One table, so a keyboard that
/// works when typing an envelope's budget cannot stop working when the same
/// digits arrive by SMS.
abstract class ArabicDigits {
  /// [text] with Arabic-Indic and extended Arabic-Indic digits rewritten as
  /// ASCII, and the Arabic decimal separator as '.'.
  ///
  /// Every other character is preserved exactly, Arabic *script* included: this
  /// translates numerals, not language, so a merchant or sender name written in
  /// Arabic survives untouched and can still be shown to the user as the bank
  /// wrote it.
  ///
  /// Iterates runes rather than code units so a character outside the Basic
  /// Multilingual Plane is carried across whole instead of being split into
  /// surrogates and reassembled.
  static String toAscii(String text) {
    final out = StringBuffer();
    for (final code in text.runes) {
      out.write(asciiFor(code) ?? String.fromCharCode(code));
    }
    return out.toString();
  }

  /// The ASCII character [code] stands for, or null if it is not an Arabic
  /// numeral or separator.
  ///
  /// Null means "this is not a numeral I translate" and the caller should leave
  /// the character alone - which is what [toAscii] does. Note that
  /// `AmountFormatter._asciiFor` has the same signature and the opposite
  /// contract: there, null means "drop this character, it does not belong in an
  /// amount". The two must not be merged; see the comment at that call site.
  ///
  /// An ASCII digit returns null for the same reason: it needs no translation,
  /// so claiming it here would force every caller to distinguish "already
  /// ASCII" from "converted", which is a distinction none of them wants.
  static String? asciiFor(int code) {
    // Arabic-Indic ٠..٩
    if (code >= 0x0660 && code <= 0x0669) {
      return String.fromCharCode(code - 0x0660 + 0x30);
    }
    // Extended Arabic-Indic ۰..۹, from Persian and Urdu layouts.
    if (code >= 0x06F0 && code <= 0x06F9) {
      return String.fromCharCode(code - 0x06F0 + 0x30);
    }
    // The Arabic decimal separator ٫ means what '.' means.
    if (code == 0x066B) return '.';
    return null;
  }
}
