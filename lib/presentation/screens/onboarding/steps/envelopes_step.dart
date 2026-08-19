import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../application/providers/envelope_actions.dart';
import '../../../../core/theme/spacing.dart';
import '../../../../domain/entities/envelope.dart';
import '../../../../domain/value_objects/money.dart';
import '../../../widgets/envelope_icons.dart';

/// Envelopes that start checked.
///
/// The six an Egyptian household spends from every single month. The rest of
/// [DefaultEnvelopes.defaults] stays available but unchecked: a first-run list
/// of twelve pre-filled envelopes reads as a chore, and an envelope nobody
/// funds is clutter on the Home screen from day one.
const Set<String> _preCheckedEnvelopes = {
  'Groceries',
  'Fuel',
  'Dining',
  'Bills',
  'Home',
  'Medical',
};

/// Second onboarding step: pick the envelopes to start with, and fund them.
///
/// ## A checked envelope with no amount is not created
///
/// Six rows arrive checked, and most users will type an amount into two or
/// three of them. Creating the rest at zero would hand a brand-new user a Home
/// screen of empty envelopes to delete before the app is useful — the opposite
/// of the head start the pre-checks are meant to be.
///
/// So the check mark is read as "this is worth funding", and the *amount* is
/// read as the act of intent. Nothing is lost by being strict: adding an
/// envelope later is one tap on the envelopes screen, whereas deleting six is
/// six confirmations. Zero is treated the same as blank for the same reason —
/// someone who types `0` has decided not to fund it.
class EnvelopesStep extends ConsumerStatefulWidget {
  const EnvelopesStep({super.key, required this.onContinue});

  /// Advances the container to the next step.
  final VoidCallback onContinue;

  /// Key of [name]'s selection tile. Public so widget tests can address a row
  /// without matching on copy that is free to change.
  static Key tileKey(String name) => ValueKey<String>('envelope-tile-$name');

  /// Key of [name]'s amount field, present only while the row is checked.
  static Key amountKey(String name) =>
      ValueKey<String>('envelope-amount-$name');

  @override
  ConsumerState<EnvelopesStep> createState() => _EnvelopesStepState();
}

class _EnvelopesStepState extends ConsumerState<EnvelopesStep> {
  final Set<String> _selected = {..._preCheckedEnvelopes};

  /// One controller per default envelope, created up front and kept for the
  /// life of the step. Amounts therefore survive an accidental uncheck and
  /// re-check, which is the difference between a slip and losing typed input.
  late final Map<String, TextEditingController> _amounts = {
    for (final envelope in DefaultEnvelopes.defaults)
      envelope.name: TextEditingController(),
  };

  bool _creating = false;

  @override
  void dispose() {
    for (final controller in _amounts.values) {
      controller.dispose();
    }
    super.dispose();
  }

  /// The amount typed into [name], or null if it is blank, zero or unparseable.
  ///
  /// Unparseable is deliberately silent rather than an error: [_AmountFormatter]
  /// admits digits and at most one separator, so the only residue that fails to
  /// parse is a lone `.` or an empty string mid-edit, neither of which is worth
  /// a red message during onboarding.
  Money? _amountFor(String name) {
    final String text = _amounts[name]?.text.trim() ?? '';
    if (text.isEmpty) return null;
    final double? value = double.tryParse(text);
    if (value == null) return null;

    // Judged after the conversion to piastres, not before it. `0.004` is a
    // positive double that rounds to nothing, and an envelope allocated nothing
    // is exactly the empty row this step refuses to create — the guard has to
    // ask about the amount that would actually be stored.
    final Money amount = Money.egpMajor(value);
    return amount.isPositive ? amount : null;
  }

  Money get _total => _selected
      .map(_amountFor)
      .whereType<Money>()
      .fold(Money.zeroEgp, (sum, amount) => sum + amount);

  Future<void> _continue() async {
    if (_creating) return;
    setState(() => _creating = true);

    // Iterated over `DefaultEnvelopes.defaults` rather than over `_selected` so
    // creation order matches the order on screen: `EnvelopeActions.create`
    // derives `displayOrder` from how many envelopes already exist, so the
    // order things are created in is the order the user sees on Home.
    final EnvelopeActions actions = ref.read(envelopeActionsProvider);
    for (final envelope in DefaultEnvelopes.defaults) {
      if (!_selected.contains(envelope.name)) continue;
      final Money? amount = _amountFor(envelope.name);
      if (amount == null) continue;

      try {
        await actions.create(
          name: envelope.name,
          icon: envelope.icon,
          allocatedAmount: amount,
        );
      } catch (_) {
        // One envelope that will not save must not trap the user in
        // onboarding. The others still land, and anything missing can be added
        // from the envelopes screen.
      }
    }

    if (!mounted) return;
    setState(() => _creating = false);
    widget.onContinue();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: Spacing.screenPadding),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: Spacing.lg),
            child: Text(
              'Choose your envelopes',
              style: theme.textTheme.headlineSmall,
            ),
          ),
          const SizedBox(height: Spacing.sm),
          Text(
            'Set a monthly amount for the ones you want to start with. You '
            'can add, rename or fund the rest at any time.',
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: Spacing.lg),
          Expanded(
            child: ListView(
              children: [
                for (final envelope in DefaultEnvelopes.defaults)
                  _EnvelopeRow(
                    name: envelope.name,
                    icon: envelope.icon,
                    selected: _selected.contains(envelope.name),
                    controller: _amounts[envelope.name]!,
                    onChanged: (checked) => setState(() {
                      if (checked) {
                        _selected.add(envelope.name);
                      } else {
                        _selected.remove(envelope.name);
                      }
                    }),
                    // Rebuilds the running total as the user types.
                    onAmountChanged: () => setState(() {}),
                  ),
              ],
            ),
          ),
          const Divider(height: Spacing.lg),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text('Monthly total', style: theme.textTheme.titleMedium),
              Text(
                _total.format(),
                style: theme.textTheme.titleMedium?.copyWith(
                  color: theme.colorScheme.primary,
                ),
              ),
            ],
          ),
          const SizedBox(height: Spacing.md),
          FilledButton(
            onPressed: _creating ? null : _continue,
            child: const Text('Continue'),
          ),
          const SizedBox(height: Spacing.lg),
        ],
      ),
    );
  }
}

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
/// nothing at all — which, under this step's "no amount, no envelope" rule,
/// loses the amount with no error to explain it. Refusing the keystroke keeps
/// the field always parseable and always visibly reflecting what will be saved.
class _AmountFormatter extends TextInputFormatter {
  const _AmountFormatter();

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

/// A default envelope, its checkbox, and the amount field it reveals.
class _EnvelopeRow extends StatelessWidget {
  const _EnvelopeRow({
    required this.name,
    required this.icon,
    required this.selected,
    required this.controller,
    required this.onChanged,
    required this.onAmountChanged,
  });

  final String name;
  final String icon;
  final bool selected;
  final TextEditingController controller;
  final ValueChanged<bool> onChanged;
  final VoidCallback onAmountChanged;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        CheckboxListTile(
          key: EnvelopesStep.tileKey(name),
          value: selected,
          onChanged: (value) => onChanged(value ?? false),
          controlAffinity: ListTileControlAffinity.leading,
          secondary: Icon(envelopeIconData(icon)),
          title: Text(name),
          contentPadding: EdgeInsets.zero,
        ),
        if (selected)
          Padding(
            padding: const EdgeInsets.only(
              left: Spacing.section,
              bottom: Spacing.sm,
            ),
            child: TextField(
              key: EnvelopesStep.amountKey(name),
              controller: controller,
              onChanged: (_) => onAmountChanged(),
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              inputFormatters: const [_AmountFormatter()],
              decoration: const InputDecoration(
                labelText: 'Monthly amount',
                prefixText: 'EGP ',
                isDense: true,
                border: OutlineInputBorder(),
              ),
            ),
          ),
      ],
    );
  }
}
