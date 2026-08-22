import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../application/providers/providers.dart';
import '../../../core/theme/spacing.dart';
import '../../../domain/entities/envelope.dart';
import '../../../domain/enums/envelope_kind.dart';
import '../../../domain/enums/rollover_mode.dart';
import '../../../domain/value_objects/money.dart';
import '../../widgets/envelope_icons.dart';

/// Creates a new envelope, or edits [envelope] when one is supplied.
class EnvelopeFormScreen extends ConsumerStatefulWidget {
  /// The envelope being edited, or null when creating.
  final Envelope? envelope;

  const EnvelopeFormScreen({super.key, this.envelope});

  /// Key of the over-allocation dialog, so a test can find it. On the widget
  /// rather than its state so it is reachable from outside.
  static const Key overAllocationDialogKey =
      ValueKey<String>('envelope-over-allocation');

  bool get isEditing => envelope != null;

  @override
  ConsumerState<EnvelopeFormScreen> createState() => _EnvelopeFormScreenState();
}

class _EnvelopeFormScreenState extends ConsumerState<EnvelopeFormScreen> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _nameController;
  late final TextEditingController _amountController;
  late final TextEditingController _goalController;
  late String _icon;
  late EnvelopeKind _kind;
  late RolloverMode _rolloverMode;
  bool _saving = false;

  bool get _isSavings => _kind.isSavings;

  /// The amount currently typed, or null while the field does not parse.
  ///
  /// Null rather than zero for a blank field: "nothing typed yet" must not read
  /// as "allocate nothing", which would report a full budget as freed up the
  /// moment the field was cleared mid-edit.
  Money? get _typedAmount {
    final value = double.tryParse(_amountController.text.trim());
    if (value == null || value < 0) return null;
    return Money.egpMajor(value);
  }

  /// The most this envelope may hold before the budget promises money that is
  /// not there, or null when there is no account to work that out from.
  ///
  /// The unallocated pool, plus - when editing - whatever this envelope already
  /// holds, because that money is already counted as allocated and raising the
  /// allocation only claims the *difference*. Without the second term, opening
  /// an existing envelope and saving it unchanged would warn about an
  /// over-allocation it is not causing.
  ///
  /// Null propagates from `unallocatedMoneyProvider`, and everything downstream
  /// of it goes quiet rather than assuming zero: with no account on file this
  /// app does not know what the user holds, and warning them about a limit it
  /// invented would be worse than saying nothing.
  Money? get _headroom {
    final unallocated = ref.watch(unallocatedMoneyProvider);
    if (unallocated == null) return null;
    final existing = widget.envelope;
    if (existing == null) return unallocated;
    return unallocated + existing.allocatedAmount;
  }

  /// Whether the typed amount claims more than [_headroom].
  bool get _overAllocates {
    final headroom = _headroom;
    final amount = _typedAmount;
    if (headroom == null || amount == null) return false;
    return amount > headroom;
  }

  /// The line under the amount field: what this allocation leaves behind, or
  /// null when there is no figure to base it on.
  ///
  /// Phrased as a consequence rather than a limit. The figure the user needs is
  /// not "the most you may enter" but "what is left afterwards", which is the
  /// number they will be budgeting with next.
  String? _allocationHelper() {
    final headroom = _headroom;
    if (headroom == null) return null;
    final amount = _typedAmount;

    if (amount == null) {
      if (headroom.isNegative) {
        return 'Your envelopes already hold ${headroom.abs.format()} '
            'more than your accounts do';
      }
      return '${headroom.format()} not in an envelope yet';
    }

    final remaining = headroom - amount;
    if (remaining.isNegative) {
      return 'Over-allocates your budget by ${remaining.abs.format()}';
    }
    return 'Leaves ${remaining.format()} unallocated';
  }

  @override
  void initState() {
    super.initState();
    final envelope = widget.envelope;

    _nameController = TextEditingController(text: envelope?.name ?? '');
    _amountController = TextEditingController(
      text: envelope == null
          ? ''
          : envelope.allocatedAmount.majorUnits.toStringAsFixed(2),
    );
    _goalController = TextEditingController(
      text: envelope?.targetAmount == null
          ? ''
          : envelope!.targetAmount!.majorUnits.toStringAsFixed(2),
    );
    _icon = envelope?.icon ?? envelopeIconNames.first;
    _kind = envelope?.kind ?? EnvelopeKind.spending;
    _rolloverMode = envelope?.rolloverMode ?? RolloverMode.positiveOnly;
  }

  @override
  void dispose() {
    _nameController.dispose();
    _amountController.dispose();
    _goalController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Scaffold(
      appBar: AppBar(
        title: Text(widget.isEditing ? 'Edit Envelope' : 'New Envelope'),
        actions: [
          TextButton(
            onPressed: _saving ? null : _save,
            child: Text(widget.isEditing ? 'Save' : 'Create'),
          ),
        ],
      ),
      body: Form(
        key: _formKey,
        child: ListView(
          padding: const EdgeInsets.all(Spacing.screenPadding),
          children: [
            TextFormField(
              controller: _nameController,
              autofocus: !widget.isEditing,
              textCapitalization: TextCapitalization.words,
              decoration: const InputDecoration(
                labelText: 'Name',
                hintText: 'Groceries',
                border: OutlineInputBorder(),
              ),
              validator: (value) {
                if (value == null || value.trim().isEmpty) {
                  return 'Give the envelope a name';
                }
                return null;
              },
            ),
            const SizedBox(height: Spacing.lg),

            SegmentedButton<EnvelopeKind>(
              segments: [
                for (final kind in EnvelopeKind.values)
                  ButtonSegment<EnvelopeKind>(
                    value: kind,
                    label: Text(kind.displayName),
                    icon: Icon(
                      kind.isSavings ? Icons.savings_outlined : Icons.wallet,
                    ),
                  ),
              ],
              selected: {_kind},
              onSelectionChanged: (selection) {
                setState(() {
                  _kind = selection.first;
                  if (_kind.isSavings) {
                    // A goal that reset every month would not be a goal, so a
                    // savings envelope always carries its balance forward.
                    // The rollover picker below is hidden for the same reason.
                    _rolloverMode = RolloverMode.all;
                  }
                });
              },
            ),
            const SizedBox(height: Spacing.sm),
            Text(
              _kind.description,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: Spacing.lg),

            TextFormField(
              controller: _amountController,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              inputFormatters: [
                FilteringTextInputFormatter.allow(RegExp(r'[0-9.]')),
              ],
              // Rebuilds the helper below on every keystroke, so the effect of
              // this amount on the rest of the budget is visible while it is
              // being typed rather than only once Create is pressed.
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                labelText:
                    _isSavings ? 'Amount already saved' : 'Monthly allocation',
                prefixText: 'E£ ',
                border: const OutlineInputBorder(),
                helperText: _allocationHelper(),
                helperMaxLines: 2,
                helperStyle: _overAllocates
                    ? theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.error,
                      )
                    : null,
              ),
              validator: (value) {
                final amount = double.tryParse((value ?? '').trim());
                if (amount == null) return 'Enter an amount';
                if (amount < 0) return 'Amount cannot be negative';
                return null;
              },
            ),

            if (_isSavings) ...[
              const SizedBox(height: Spacing.lg),
              TextFormField(
                controller: _goalController,
                keyboardType:
                    const TextInputType.numberWithOptions(decimal: true),
                inputFormatters: [
                  FilteringTextInputFormatter.allow(RegExp(r'[0-9.]')),
                ],
                decoration: const InputDecoration(
                  labelText: 'Goal amount',
                  helperText: 'What you are saving up to',
                  prefixText: 'E£ ',
                  border: OutlineInputBorder(),
                ),
                validator: (value) {
                  // Only built while the savings segment is selected, so a
                  // spending envelope is never blocked by this field.
                  final goal = double.tryParse((value ?? '').trim());
                  if (goal == null) return 'Enter a goal amount';
                  if (goal <= 0) return 'The goal must be more than zero';
                  return null;
                },
              ),
            ],
            const SizedBox(height: Spacing.xl),

            Text('Icon', style: theme.textTheme.titleSmall),
            const SizedBox(height: Spacing.sm),
            _IconPicker(
              selected: _icon,
              onSelected: (icon) => setState(() => _icon = icon),
            ),
            const SizedBox(height: Spacing.xl),

            // A savings envelope has no rollover choice to make: its whole
            // point is that the money stays put between periods, so the
            // picker is hidden rather than offered with two wrong answers.
            if (!_isSavings) ...[
              Text('Rollover', style: theme.textTheme.titleSmall),
              const SizedBox(height: Spacing.sm),
              ...RolloverMode.values.map(
                (mode) => RadioListTile<RolloverMode>(
                  value: mode,
                  groupValue: _rolloverMode,
                  onChanged: (value) {
                    if (value != null) setState(() => _rolloverMode = value);
                  },
                  title: Text(mode.displayName),
                  subtitle: Text(mode.description),
                  contentPadding: EdgeInsets.zero,
                ),
              ),
            ],

            if (widget.isEditing) ...[
              const SizedBox(height: Spacing.xl),
              const Divider(),
              const SizedBox(height: Spacing.sm),
              TextButton.icon(
                onPressed: _saving ? null : _archive,
                icon: const Icon(Icons.archive_outlined),
                label: const Text('Archive envelope'),
                style: TextButton.styleFrom(
                  foregroundColor: theme.colorScheme.error,
                ),
              ),
              Padding(
                padding: const EdgeInsets.only(left: Spacing.md),
                child: Text(
                  'Hides the envelope without deleting its transactions.',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            ],
            const SizedBox(height: 80),
          ],
        ),
      ),
    );
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;
    // The confirmation is a dialog, so everything below it is across an async
    // gap and the screen can have been popped in the meantime.
    if (!await _confirmOverAllocation()) return;
    if (!mounted) return;

    setState(() => _saving = true);
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);
    final actions = ref.read(envelopeActionsProvider);
    final amount = Money.egpMajor(double.parse(_amountController.text.trim()));
    // Null for a spending envelope, which the entity would drop anyway; the
    // validator guarantees the field parses whenever savings is selected.
    final goal = _isSavings
        ? Money.egpMajor(double.parse(_goalController.text.trim()))
        : null;

    try {
      final existing = widget.envelope;
      if (existing == null) {
        await actions.create(
          name: _nameController.text,
          icon: _icon,
          allocatedAmount: amount,
          kind: _kind,
          targetAmount: goal,
          rolloverMode: _rolloverMode,
        );
      } else {
        await actions.update(
          existing,
          name: _nameController.text,
          icon: _icon,
          allocatedAmount: amount,
          kind: _kind,
          targetAmount: goal,
          rolloverMode: _rolloverMode,
        );
      }

      if (navigator.canPop()) navigator.pop(true);
    } catch (error) {
      setState(() => _saving = false);
      messenger.showSnackBar(
        SnackBar(content: Text('Could not save envelope: $error')),
      );
    }
  }

  /// Asks before letting the envelopes promise more money than there is.
  ///
  /// Returns true when there is nothing to warn about, so the ordinary path
  /// costs no dialog. A warning rather than a refusal: the user knows things
  /// this app does not - a salary landing tomorrow, cash in a drawer, a bank
  /// whose messages it cannot read - and the budget is theirs to set.
  Future<bool> _confirmOverAllocation() async {
    if (!_overAllocates) return true;

    // Both non-null: [_overAllocates] is only true when the pool is known and
    // the field parses.
    final headroom = _headroom!;
    final amount = _typedAmount!;
    final over = amount - headroom;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        key: EnvelopeFormScreen.overAllocationDialogKey,
        title: Text(
          headroom.isPositive
              ? 'More than you have left'
              : 'Nothing left to budget',
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _DialogFigure(label: 'Unallocated', amount: headroom),
            _DialogFigure(label: 'This envelope', amount: amount),
            _DialogFigure(
              label: 'Over-allocated',
              amount: over,
              emphasise: true,
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(widget.isEditing ? 'Save anyway' : 'Create anyway'),
          ),
        ],
      ),
    );

    return confirmed == true;
  }

  Future<void> _archive() async {
    final envelope = widget.envelope;
    if (envelope == null) return;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('Archive ${envelope.name}?'),
        content: const Text(
          'The envelope is hidden from your budget. Its transactions are kept.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Archive'),
          ),
        ],
      ),
    );

    if (confirmed != true || !mounted) return;

    setState(() => _saving = true);
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);

    try {
      await ref.read(envelopeActionsProvider).archive(envelope.id);
      // Pop the form and, if opened from the detail screen, that too.
      navigator.pop(_ArchivedResult());
    } catch (error) {
      setState(() => _saving = false);
      messenger.showSnackBar(
        SnackBar(content: Text('Could not archive envelope: $error')),
      );
    }
  }
}

/// One labelled amount inside the over-allocation dialog.
class _DialogFigure extends StatelessWidget {
  const _DialogFigure({
    required this.label,
    required this.amount,
    this.emphasise = false,
  });

  final String label;
  final Money amount;

  /// Colours the figure as an error. Reserved for the shortfall itself, so the
  /// dialog reads as one number to react to rather than three warnings.
  final bool emphasise;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final style = emphasise
        ? theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.error)
        : theme.textTheme.bodyMedium;

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: Spacing.xs),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(label, style: theme.textTheme.bodyMedium),
          const SizedBox(width: Spacing.md),
          Text(amount.format(), style: style),
        ],
      ),
    );
  }
}

/// Marker returned by the form when the envelope was archived, so the caller
/// knows to close any detail screen behind it.
class _ArchivedResult {}

/// Returns true when a form result means the envelope no longer exists.
bool envelopeWasArchived(Object? formResult) => formResult is _ArchivedResult;

class _IconPicker extends StatelessWidget {
  final String selected;
  final ValueChanged<String> onSelected;

  const _IconPicker({required this.selected, required this.onSelected});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Wrap(
      spacing: Spacing.sm,
      runSpacing: Spacing.sm,
      children: envelopeIconNames.map((name) {
        final isSelected = name == selected;
        return InkWell(
          onTap: () => onSelected(name),
          borderRadius: BorderRadius.circular(12),
          child: Container(
            width: 52,
            height: 52,
            decoration: BoxDecoration(
              color: isSelected
                  ? theme.colorScheme.primaryContainer
                  : theme.colorScheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: isSelected
                    ? theme.colorScheme.primary
                    : Colors.transparent,
                width: 2,
              ),
            ),
            child: Icon(
              envelopeIconData(name),
              color: isSelected
                  ? theme.colorScheme.onPrimaryContainer
                  : theme.colorScheme.onSurfaceVariant,
            ),
          ),
        );
      }).toList(),
    );
  }
}
