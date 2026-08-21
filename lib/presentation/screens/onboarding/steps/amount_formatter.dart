import 'package:flutter/services.dart';

import '../../../../core/utils/arabic_digits.dart';

/// Keeps an amount field to one parseable number, in whichever digits the
/// user's keyboard produces.
///
/// ## Arabic digits are translated, not thrown away
///
/// This app is for Egypt, and an Arabic keyboard on either platform emits
/// U+0660–U+0669 for its digits and U+066B for the decimal comma; a Persian or
/// Urdu layout emits the extended range at U+06F0–U+06F9. A plain
/// `FilteringTextInputFormatter.allow(RegExp(r'[0-9.]'))` matches none of them,
/// so typing `٣٠٠` used to leave the field empty: the envelope was silently not
/// created and the only hint was a running total that refused to move. Every
/// one of those code points means a digit, so the formatter maps them to ASCII
/// and lets [double.tryParse] see the number the user typed.
///
/// ## Only one separator
///
/// A second `.` is refused rather than admitted, because `1.2.3` parses to
/// nothing at all — which, under the envelopes step's "no amount, no envelope"
/// rule, loses the amount with no error to explain it. Refusing the keystroke
/// keeps the field always parseable and always visibly reflecting what will be
/// saved.
///
/// Shared by every onboarding step that takes an amount — envelope funding and
/// an account's opening balance — because an Arabic keyboard that works on one
/// page of a four-page flow and silently eats digits on the next is worse than
/// one that never worked at all.
class AmountFormatter extends TextInputFormatter {
  /// Creates the formatter. Stateless, so a `const` instance per field is fine.
  const AmountFormatter();

  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    final int cursor = newValue.selection.baseOffset;
    final StringBuffer kept = StringBuffer();
    int keptBeforeCursor = 0;
    bool hasSeparator = false;

    for (int i = 0; i < newValue.text.length; i++) {
      final String? char = _asciiFor(newValue.text.codeUnitAt(i));
      if (char == null) continue;
      if (char == '.') {
        if (hasSeparator) continue;
        hasSeparator = true;
      }
      kept.write(char);
      if (i < cursor) keptBeforeCursor++;
    }

    // Handed back untouched when nothing was rewritten, so the engine's own
    // selection and composing region survive the common keystroke. Rebuilding
    // the string is what forces a new offset, and that offset is the count of
    // surviving characters that were before the caret — anything else sends the
    // caret to the end and makes editing mid-number impossible.
    final String text = kept.toString();
    if (text == newValue.text) return newValue;

    return TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(
        offset: cursor < 0 ? text.length : keptBeforeCursor,
      ),
    );
  }

  /// The ASCII character [code] stands for in an amount, or null if it does not
  /// belong in one.
  ///
  /// **Null here means "drop this character", which is the opposite of what
  /// null means from [ArabicDigits.asciiFor].** Same signature, inverted
  /// contract: this method is a filter, deciding what may appear in an amount
  /// field, so a letter or a currency symbol returns null and is discarded by
  /// the caller. The shared helper is a translator, so null there means "not a
  /// numeral I rewrite - leave it exactly as it was", which is how an Arabic
  /// merchant name survives an SMS body unharmed.
  ///
  /// The two must not be collapsed into one function. Giving this method the
  /// helper's contract would let every letter through into the amount field;
  /// giving the helper this one would strip Arabic script out of every
  /// merchant and sender name. Only the numeral *mapping* is shared, which is
  /// the part that was duplicated and could drift.
  static String? _asciiFor(int code) {
    if (code >= 0x30 && code <= 0x39) return String.fromCharCode(code);
    // Arabic-Indic, extended Arabic-Indic and the Arabic decimal separator,
    // from the one shared table - so a keyboard that works here cannot stop
    // working when the same digits arrive by SMS.
    final translated = ArabicDigits.asciiFor(code);
    if (translated != null) return translated;
    // ASCII '.' stays local: the helper does not claim it, because a character
    // that is already ASCII needs no translation.
    if (code == 0x2E) return '.';
    return null;
  }
}
