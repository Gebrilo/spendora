import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../application/providers/providers.dart';
import '../../../core/constants/transaction_labels.dart';
import '../../../core/theme/spacing.dart';
import '../../../domain/entities/account.dart';
import '../../../domain/entities/envelope.dart';
import '../../../domain/entities/transaction.dart';
import '../../../domain/enums/transaction_type.dart';
import '../../../domain/value_objects/entity_id.dart';
import '../../../domain/value_objects/money.dart';
import '../../widgets/envelope_icons.dart';

/// The kind of transaction being recorded.
enum TransactionFormKind {
  expense('Expense', 'Merchant'),
  income('Income', 'Source'),
  atm('Cash Withdrawal', null),
  transfer('Transfer', null);

  const TransactionFormKind(this.title, this.partyLabel);

  /// Screen title.
  final String title;

  /// Label for the merchant/source field, or null when the kind has none.
  final String? partyLabel;

  static TransactionFormKind fromName(String? name) {
    return TransactionFormKind.values.firstWhere(
      (kind) => kind.name == name,
      orElse: () => TransactionFormKind.expense,
    );
  }

  /// The form shape that matches an existing transaction's type.
  static TransactionFormKind forTransaction(Transaction transaction) {
    switch (transaction.transactionType) {
      case TransactionType.atmWithdrawal:
        return TransactionFormKind.atm;
      case TransactionType.transfer:
        return TransactionFormKind.transfer;
      default:
        return transaction.transactionType.isIncome
            ? TransactionFormKind.income
            : TransactionFormKind.expense;
    }
  }
}

/// Records a new transaction, or edits [transaction] when one is supplied.
class TransactionFormScreen extends ConsumerStatefulWidget {
  final TransactionFormKind kind;

  /// The transaction being edited, or null when adding.
  final Transaction? transaction;

  const TransactionFormScreen({
    super.key,
    this.kind = TransactionFormKind.expense,
    this.transaction,
  });

  bool get isEditing => transaction != null;

  @override
  ConsumerState<TransactionFormScreen> createState() =>
      _TransactionFormScreenState();
}

class _TransactionFormScreenState
    extends ConsumerState<TransactionFormScreen> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _amountController;
  late final TextEditingController _partyController;
  late final TextEditingController _notesController;
  late DateTime _date;
  EnvelopeId? _envelopeId;
  AccountId? _fromAccountId;
  AccountId? _toAccountId;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    final existing = widget.transaction;

    _amountController = TextEditingController(
      text: existing == null
          ? ''
          : existing.amount.majorUnits.toStringAsFixed(2),
    );
    _partyController = TextEditingController(
      text: existing?.merchantNormalized ?? existing?.merchantRaw ?? '',
    );
    _notesController = TextEditingController(text: existing?.notes ?? '');
    _date = existing?.transactionDate ?? DateTime.now();
    _envelopeId = existing?.envelopeId;
  }

  @override
  void dispose() {
    _amountController.dispose();
    _partyController.dispose();
    _notesController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final kind = widget.kind;
    final showParty = kind.partyLabel != null;
    final showEnvelope =
        kind == TransactionFormKind.expense && !widget.isEditing;
    final showAccounts =
        kind == TransactionFormKind.transfer && !widget.isEditing;

    return Scaffold(
      appBar: AppBar(
        title: Text(widget.isEditing ? 'Edit Transaction' : kind.title),
        actions: [
          TextButton(
            onPressed: _saving ? null : _save,
            child: Text(widget.isEditing ? 'Save' : 'Add'),
          ),
        ],
      ),
      body: Form(
        key: _formKey,
        child: ListView(
          padding: const EdgeInsets.all(Spacing.screenPadding),
          children: [
            TextFormField(
              controller: _amountController,
              autofocus: !widget.isEditing,
              keyboardType:
                  const TextInputType.numberWithOptions(decimal: true),
              inputFormatters: [
                FilteringTextInputFormatter.allow(RegExp(r'[0-9.]')),
              ],
              style: theme.textTheme.headlineSmall,
              decoration: const InputDecoration(
                labelText: 'Amount',
                prefixText: 'E£ ',
                border: OutlineInputBorder(),
              ),
              validator: (value) {
                final amount = double.tryParse((value ?? '').trim());
                if (amount == null) return 'Enter an amount';
                if (amount <= 0) return 'Amount must be greater than zero';
                return null;
              },
            ),
            const SizedBox(height: Spacing.lg),

            if (showParty) ...[
              TextFormField(
                controller: _partyController,
                textCapitalization: TextCapitalization.words,
                decoration: InputDecoration(
                  labelText: kind.partyLabel,
                  border: const OutlineInputBorder(),
                ),
                validator: (value) {
                  if (value == null || value.trim().isEmpty) {
                    return 'Enter a ${kind.partyLabel!.toLowerCase()}';
                  }
                  return null;
                },
              ),
              const SizedBox(height: Spacing.lg),
            ],

            if (showEnvelope) ...[
              _EnvelopePicker(
                date: _date,
                selected: _envelopeId,
                onChanged: (id) => setState(() => _envelopeId = id),
                onSelectionInvalid: _clearEnvelope,
              ),
              const SizedBox(height: Spacing.lg),
            ],

            if (showAccounts) ...[
              _AccountPicker(
                label: 'From account',
                selected: _fromAccountId,
                onChanged: (id) => setState(() => _fromAccountId = id),
              ),
              const SizedBox(height: Spacing.lg),
              _AccountPicker(
                label: 'To account',
                selected: _toAccountId,
                onChanged: (id) => setState(() => _toAccountId = id),
              ),
              const SizedBox(height: Spacing.lg),
            ],

            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.calendar_today_outlined),
              title: const Text('Date'),
              subtitle: Text(_formatDate(_date)),
              trailing: const Icon(Icons.chevron_right),
              onTap: _pickDate,
            ),
            const Divider(),
            const SizedBox(height: Spacing.md),

            TextFormField(
              controller: _notesController,
              maxLines: 3,
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(
                labelText: 'Notes (optional)',
                border: OutlineInputBorder(),
                alignLabelWithHint: true,
              ),
            ),

            if (widget.isEditing) ...[
              const SizedBox(height: Spacing.xl),
              const Divider(),
              TextButton.icon(
                onPressed: _saving ? null : _delete,
                icon: const Icon(Icons.delete_outline),
                label: const Text('Delete transaction'),
                style: TextButton.styleFrom(
                  foregroundColor: theme.colorScheme.error,
                ),
              ),
            ],
            const SizedBox(height: 80),
          ],
        ),
      ),
    );
  }

  String _formatDate(DateTime date) {
    const months = [
      'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
      'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
    ];
    return '${date.day} ${months[date.month - 1]} ${date.year}';
  }

  Future<void> _pickDate() async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: _date,
      firstDate: DateTime(now.year - 5),
      lastDate: DateTime(now.year + 1, 12, 31),
    );
    if (picked != null) setState(() => _date = picked);
  }

  /// Drops an envelope the newly chosen date has put out of reach.
  ///
  /// Moving the date can move the transaction into another budget period, whose
  /// envelopes are different rows entirely. Leaving the old id selected would
  /// submit a choice [TransactionActions.addExpense] refuses, and the user would
  /// see a snackbar about an envelope the picker was still showing them.
  ///
  /// Deferred to the next frame because it is called from inside
  /// [_EnvelopePicker]'s build, when the new list has just arrived; calling
  /// `setState` there would be a rebuild during a build.
  void _clearEnvelope() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _envelopeId != null) setState(() => _envelopeId = null);
    });
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;

    final kind = widget.kind;
    final amount = Money.egpMajor(double.parse(_amountController.text.trim()));
    final notes =
        _notesController.text.trim().isEmpty ? null : _notesController.text.trim();

    if (kind == TransactionFormKind.transfer &&
        !widget.isEditing &&
        (_fromAccountId == null ||
            _toAccountId == null ||
            _fromAccountId == _toAccountId)) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Choose two different accounts')),
      );
      return;
    }

    setState(() => _saving = true);
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);
    final actions = ref.read(transactionActionsProvider);

    try {
      final existing = widget.transaction;
      if (existing != null) {
        await actions.edit(
          existing,
          amount: amount,
          merchant: kind.partyLabel == null ? null : _partyController.text,
          date: _date,
          notes: notes,
        );
      } else {
        switch (kind) {
          case TransactionFormKind.expense:
            await actions.addExpense(
              amount: amount,
              merchant: _partyController.text,
              date: _date,
              envelopeId: _envelopeId,
              notes: notes,
            );
          case TransactionFormKind.income:
            await actions.addIncome(
              amount: amount,
              description: _partyController.text,
              date: _date,
              notes: notes,
            );
          case TransactionFormKind.atm:
            await actions.addAtmWithdrawal(
              amount: amount,
              date: _date,
              notes: notes,
            );
          case TransactionFormKind.transfer:
            await actions.addTransfer(
              amount: amount,
              fromAccountId: _fromAccountId!,
              toAccountId: _toAccountId!,
              date: _date,
              notes: notes,
            );
        }
      }

      if (navigator.canPop()) navigator.pop(true);
    } catch (error) {
      setState(() => _saving = false);
      messenger.showSnackBar(
        SnackBar(content: Text('Could not save transaction: $error')),
      );
    }
  }

  Future<void> _delete() async {
    final existing = widget.transaction;
    if (existing == null) return;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Delete transaction?'),
        content: const Text('This cannot be undone.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );

    if (confirmed != true || !mounted) return;

    setState(() => _saving = true);
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);

    try {
      await ref.read(transactionActionsProvider).delete(existing);
      navigator.pop(_DeletedResult());
    } catch (error) {
      setState(() => _saving = false);
      messenger.showSnackBar(
        SnackBar(content: Text('Could not delete transaction: $error')),
      );
    }
  }
}

/// Marker returned when the transaction was deleted.
class _DeletedResult {}

/// Whether a form result means the transaction no longer exists.
bool transactionWasDeleted(Object? formResult) => formResult is _DeletedResult;

/// The envelope dropdown, showing the envelopes of [date]'s budget period.
///
/// Keyed on the date being entered rather than on today, because the date
/// picker above it goes back five years and an envelope belongs to exactly one
/// period: an August envelope chosen for a March purchase is a row
/// `EnvelopeSpendSync` will not count. See `envelope_period_scope.dart`.
class _EnvelopePicker extends ConsumerWidget {
  final DateTime date;
  final EnvelopeId? selected;
  final ValueChanged<EnvelopeId?> onChanged;

  /// Called when [selected] is not in the list for [date] - the user moved the
  /// date after choosing an envelope.
  final VoidCallback onSelectionInvalid;

  const _EnvelopePicker({
    required this.date,
    required this.selected,
    required this.onChanged,
    required this.onSelectionInvalid,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final envelopesAsync = ref.watch(envelopesForDateProvider(date));

    return envelopesAsync.when(
      data: (envelopes) {
        if (envelopes.isEmpty) {
          if (selected != null) onSelectionInvalid();
          return const ListTile(
            contentPadding: EdgeInsets.zero,
            leading: Icon(Icons.info_outline),
            title: Text('No envelopes for this date'),
            subtitle: Text('The expense will be saved for review.'),
          );
        }

        // A dropdown whose value is absent from its items throws, so the stale
        // choice is dropped rather than merely refused at save time.
        final stillOffered =
            selected == null || envelopes.any((e) => e.id == selected);
        if (!stillOffered) onSelectionInvalid();

        return DropdownButtonFormField<EnvelopeId?>(
          initialValue: stillOffered ? selected : null,
          isExpanded: true,
          decoration: const InputDecoration(
            labelText: 'Envelope',
            border: OutlineInputBorder(),
          ),
          items: [
            const DropdownMenuItem<EnvelopeId?>(
              value: null,
              child: Text(TransactionLabels.uncategorizedEnvelope),
            ),
            ...envelopes.map(
              (Envelope envelope) => DropdownMenuItem<EnvelopeId?>(
                value: envelope.id,
                child: Row(
                  children: [
                    Icon(envelopeIconData(envelope.icon), size: 20),
                    const SizedBox(width: Spacing.sm),
                    Expanded(
                      child: Text(
                        envelope.name,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
          onChanged: onChanged,
        );
      },
      loading: () => const LinearProgressIndicator(),
      error: (error, _) => Text('Could not load envelopes: $error'),
    );
  }
}

class _AccountPicker extends ConsumerWidget {
  final String label;
  final AccountId? selected;
  final ValueChanged<AccountId?> onChanged;

  const _AccountPicker({
    required this.label,
    required this.selected,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final accountsAsync = ref.watch(activeAccountsProvider);

    return accountsAsync.when(
      data: (accounts) => DropdownButtonFormField<AccountId?>(
        initialValue: selected,
        isExpanded: true,
        decoration: InputDecoration(
          labelText: label,
          border: const OutlineInputBorder(),
        ),
        items: accounts
            .map(
              (Account account) => DropdownMenuItem<AccountId?>(
                value: account.id,
                child: Text(account.name, overflow: TextOverflow.ellipsis),
              ),
            )
            .toList(),
        onChanged: onChanged,
      ),
      loading: () => const LinearProgressIndicator(),
      error: (error, _) => Text('Could not load accounts: $error'),
    );
  }
}
