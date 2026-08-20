import 'package:flutter/services.dart';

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
  static String? _asciiFor(int code) {
    if (code >= 0x30 && code <= 0x39) return String.fromCharCode(code);
    // Arabic-Indic ٠..٩
    if (code >= 0x0660 && code <= 0x0669) {
      return String.fromCharCode(code - 0x0660 + 0x30);
    }
    // Extended Arabic-Indic ۰..۹, from Persian and Urdu layouts.
    if (code >= 0x06F0 && code <= 0x06F9) {
      return String.fromCharCode(code - 0x06F0 + 0x30);
    }
    // `.` and the Arabic decimal separator ٫ are the same instruction.
    if (code == 0x2E || code == 0x066B) return '.';
    return null;
  }
}
