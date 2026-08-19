import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../application/providers/providers.dart';
import '../../../core/theme/spacing.dart';
import '../../../domain/entities/envelope.dart';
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
  late String _icon;
  late RolloverMode _rolloverMode;
  bool _saving = false;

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
    _icon = envelope?.icon ?? envelopeIconNames.first;
    _rolloverMode = envelope?.rolloverMode ?? RolloverMode.positiveOnly;
  }

  @override
  void dispose() {
    _nameController.dispose();
    _amountController.dispose();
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

            TextFormField(
              controller: _amountController,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              inputFormatters: [
                FilteringTextInputFormatter.allow(RegExp(r'[0-9.]')),
              ],
              decoration: const InputDecoration(
                labelText: 'Monthly allocation',
                prefixText: 'E£ ',
                border: OutlineInputBorder(),
              ),
              validator: (value) {
                final amount = double.tryParse((value ?? '').trim());
                if (amount == null) return 'Enter an amount';
                if (amount < 0) return 'Amount cannot be negative';
                return null;
              },
            ),
            const SizedBox(height: Spacing.xl),

            Text('Icon', style: theme.textTheme.titleSmall),
            const SizedBox(height: Spacing.sm),
            _IconPicker(
              selected: _icon,
              onSelected: (icon) => setState(() => _icon = icon),
            ),
            const SizedBox(height: Spacing.xl),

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

    try {
      final existing = widget.envelope;
      if (existing == null) {
        await actions.create(
          name: _nameController.text,
          icon: _icon,
          allocatedAmount: amount,
          rolloverMode: _rolloverMode,
        );
      } else {
        await actions.update(
          existing,
          name: _nameController.text,
          icon: _icon,
          allocatedAmount: amount,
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
