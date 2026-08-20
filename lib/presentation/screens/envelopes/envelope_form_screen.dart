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
              decoration: InputDecoration(
                labelText:
                    _isSavings ? 'Amount already saved' : 'Monthly allocation',
                prefixText: 'E£ ',
                border: const OutlineInputBorder(),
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
