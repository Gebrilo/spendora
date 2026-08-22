import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../application/providers/providers.dart';
import '../../../core/theme/spacing.dart';
import '../../../domain/entities/account.dart';
import '../../../domain/enums/account_type.dart';
import '../../../domain/value_objects/money.dart';
import '../../widgets/money_text.dart';

/// Lists the user's accounts and allows adding, editing, and deleting them.
class AccountsScreen extends ConsumerWidget {
  const AccountsScreen({super.key});

  /// Key of the "make this the default account" button inside the edit sheet.
  /// Present only for an account that is not already the default.
  static const Key setDefaultKey = ValueKey<String>('account-set-default');

  /// Key of the delete confirmation dialog, so a test can assert on what it
  /// says about the transactions that are about to go with the account.
  static const Key deleteDialogKey = ValueKey<String>('account-delete-confirm');

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final accountsAsync = ref.watch(accountsProvider);
    final defaultAccount = ref.watch(defaultAccountProvider).valueOrNull;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Bank Accounts'),
        actions: [
          IconButton(
            icon: const Icon(Icons.add),
            tooltip: 'Add account',
            onPressed: () => _openForm(context, ref),
          ),
        ],
      ),
      body: accountsAsync.when(
        data: (accounts) {
          if (accounts.isEmpty) {
            return _EmptyState(onAdd: () => _openForm(context, ref));
          }

          return ListView.separated(
            padding: const EdgeInsets.symmetric(vertical: Spacing.sm),
            itemCount: accounts.length,
            separatorBuilder: (_, __) => const Divider(height: 1),
            itemBuilder: (context, index) {
              final account = accounts[index];
              final isDefault = account.id == defaultAccount?.id;

              return ListTile(
                leading: Icon(_iconFor(account.type)),
                title: Text(account.name),
                subtitle: Text(
                  [
                    account.type.displayName,
                    if (account.institution != null) account.institution!,
                    if (account.maskedCardDigits != null)
                      '•••• ${account.maskedCardDigits}',
                    // Told here rather than only in the edit sheet, because
                    // "which one does Home open on" is a question about the
                    // list, and answering it should not cost a tap per row.
                    if (isDefault) 'Default',
                  ].join(' · '),
                ),
                trailing: MoneyText(money: account.currentBalance),
                onTap: () => _openForm(context, ref, account: account),
              );
            },
          );
        },
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (error, _) => Center(
          child: Padding(
            padding: const EdgeInsets.all(Spacing.screenPadding),
            child: Text('Could not load accounts: $error'),
          ),
        ),
      ),
    );
  }

  static IconData _iconFor(AccountType type) {
    switch (type) {
      case AccountType.bank:
        return Icons.account_balance;
      case AccountType.debitCard:
      case AccountType.creditCard:
        return Icons.credit_card;
      case AccountType.cash:
        return Icons.payments;
      case AccountType.savings:
        return Icons.savings;
      case AccountType.other:
        return Icons.account_balance_wallet;
    }
  }

  Future<void> _openForm(
    BuildContext context,
    WidgetRef ref, {
    Account? account,
  }) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (_) => _AccountForm(account: account),
    );
  }
}

class _AccountForm extends ConsumerStatefulWidget {
  final Account? account;

  const _AccountForm({this.account});

  @override
  ConsumerState<_AccountForm> createState() => _AccountFormState();
}

class _AccountFormState extends ConsumerState<_AccountForm> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _nameController;
  late final TextEditingController _institutionController;
  late final TextEditingController _digitsController;
  late final TextEditingController _balanceController;
  late AccountType _type;
  bool _saving = false;

  bool get _isEditing => widget.account != null;

  /// Whether the account being edited is already the one Home opens on.
  ///
  /// Read live rather than passed in, so the row disappears the moment the
  /// button is pressed instead of inviting a second, pointless reorder.
  bool get _isDefault {
    final account = widget.account;
    if (account == null) return false;
    return ref.watch(defaultAccountProvider).valueOrNull?.id == account.id;
  }

  @override
  void initState() {
    super.initState();
    final account = widget.account;
    _nameController = TextEditingController(text: account?.name ?? '');
    _institutionController =
        TextEditingController(text: account?.institution ?? '');
    _digitsController =
        TextEditingController(text: account?.maskedCardDigits ?? '');
    _balanceController = TextEditingController();
    _type = account?.type ?? AccountType.bank;
  }

  @override
  void dispose() {
    _nameController.dispose();
    _institutionController.dispose();
    _digitsController.dispose();
    _balanceController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Padding(
      padding: EdgeInsets.only(
        left: Spacing.screenPadding,
        right: Spacing.screenPadding,
        top: Spacing.lg,
        bottom: MediaQuery.of(context).viewInsets.bottom + Spacing.lg,
      ),
      child: Form(
        key: _formKey,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              _isEditing ? 'Edit account' : 'Add account',
              style: theme.textTheme.titleLarge,
            ),
            const SizedBox(height: Spacing.lg),

            TextFormField(
              controller: _nameController,
              autofocus: !_isEditing,
              textCapitalization: TextCapitalization.words,
              decoration: const InputDecoration(
                labelText: 'Name',
                hintText: 'CIB Current Account',
                border: OutlineInputBorder(),
              ),
              validator: (value) =>
                  (value == null || value.trim().isEmpty) ? 'Enter a name' : null,
            ),
            const SizedBox(height: Spacing.md),

            DropdownButtonFormField<AccountType>(
              initialValue: _type,
              decoration: const InputDecoration(
                labelText: 'Type',
                border: OutlineInputBorder(),
              ),
              items: AccountType.values
                  .map(
                    (type) => DropdownMenuItem(
                      value: type,
                      child: Text(type.displayName),
                    ),
                  )
                  .toList(),
              onChanged: (value) {
                if (value != null) setState(() => _type = value);
              },
            ),
            const SizedBox(height: Spacing.md),

            TextFormField(
              controller: _institutionController,
              decoration: const InputDecoration(
                labelText: 'Bank (optional)',
                hintText: 'CIB',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: Spacing.md),

            TextFormField(
              controller: _digitsController,
              keyboardType: TextInputType.number,
              maxLength: 4,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              decoration: const InputDecoration(
                labelText: 'Last 4 card digits (optional)',
                border: OutlineInputBorder(),
                counterText: '',
                helperText: 'Used to match imported bank messages',
              ),
            ),

            if (!_isEditing) ...[
              const SizedBox(height: Spacing.md),
              TextFormField(
                controller: _balanceController,
                keyboardType:
                    const TextInputType.numberWithOptions(decimal: true),
                inputFormatters: [
                  FilteringTextInputFormatter.allow(RegExp(r'[0-9.]')),
                ],
                decoration: const InputDecoration(
                  labelText: 'Opening balance (optional)',
                  prefixText: 'E£ ',
                  border: OutlineInputBorder(),
                ),
              ),
            ],

            const SizedBox(height: Spacing.lg),
            FilledButton(
              onPressed: _saving ? null : _save,
              child: Text(_isEditing ? 'Save' : 'Add account'),
            ),

            if (_isEditing && !_isDefault) ...[
              const SizedBox(height: Spacing.sm),
              TextButton.icon(
                key: AccountsScreen.setDefaultKey,
                onPressed: _saving ? null : _setDefault,
                icon: const Icon(Icons.push_pin_outlined),
                label: const Text('Make this the default account'),
              ),
            ],

            if (_isEditing) ...[
              const SizedBox(height: Spacing.sm),
              TextButton.icon(
                onPressed: _saving ? null : _delete,
                icon: const Icon(Icons.delete_outline),
                label: const Text('Delete account'),
                style: TextButton.styleFrom(
                  foregroundColor: theme.colorScheme.error,
                ),
              ),
            ],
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
    final actions = ref.read(accountActionsProvider);

    try {
      final existing = widget.account;
      if (existing == null) {
        final balanceText = _balanceController.text.trim();
        await actions.create(
          name: _nameController.text,
          type: _type,
          institution: _institutionController.text,
          maskedCardDigits: _digitsController.text,
          openingBalance: balanceText.isEmpty
              ? null
              : Money.egpMajor(double.parse(balanceText)),
        );
      } else {
        await actions.update(
          existing,
          name: _nameController.text,
          type: _type,
          institution: _institutionController.text.trim().isEmpty
              ? null
              : _institutionController.text.trim(),
          maskedCardDigits: _digitsController.text.trim().isEmpty
              ? null
              : _digitsController.text.trim(),
        );
      }

      navigator.pop();
    } catch (error) {
      setState(() => _saving = false);
      messenger.showSnackBar(
        SnackBar(content: Text('Could not save account: $error')),
      );
    }
  }

  /// Moves this account to the front of the display order, which is what
  /// "default" means — see `defaultAccountProvider`.
  Future<void> _setDefault() async {
    final account = widget.account;
    if (account == null) return;

    setState(() => _saving = true);
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);

    try {
      await ref.read(accountActionsProvider).setDefault(account.id);
      navigator.pop();
    } catch (error) {
      setState(() => _saving = false);
      messenger.showSnackBar(
        SnackBar(content: Text('Could not set the default account: $error')),
      );
    }
  }

  /// Confirms, then deletes the account and everything recorded against it.
  ///
  /// The count is read *before* the dialog is raised rather than after, because
  /// it is the whole content of the question being asked. Deleting an account
  /// takes its transactions with it - `AccountRepository.delete` explains why
  /// there is no alternative - and this screen used to promise the opposite in
  /// so many words while the delete itself failed on a foreign key.
  Future<void> _delete() async {
    final account = widget.account;
    if (account == null) return;

    final actions = ref.read(accountActionsProvider);
    var messenger = ScaffoldMessenger.of(context);

    setState(() => _saving = true);

    final int transactionCount;
    try {
      transactionCount = await actions.transactionCount(account.id);
    } catch (error) {
      if (!mounted) return;
      setState(() => _saving = false);
      messenger.showSnackBar(
        SnackBar(content: Text('Could not check the account: $error')),
      );
      return;
    }

    if (!mounted) return;
    setState(() => _saving = false);

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        key: AccountsScreen.deleteDialogKey,
        title: Text('Delete ${account.name}?'),
        content: Text(deleteWarningFor(transactionCount)),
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
    // Re-read across the await above: the old messenger belongs to a context
    // that the dialog may have outlived.
    messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);

    try {
      await actions.delete(account.id);
      navigator.pop();
    } catch (error) {
      if (!mounted) return;
      setState(() => _saving = false);
      messenger.showSnackBar(
        SnackBar(content: Text('Could not delete account: $error')),
      );
    }
  }
}

/// What deleting an account with [transactionCount] transactions will do.
///
/// A top-level function so the wording can be asserted without pumping the
/// sheet, and so the singular case cannot quietly read "1 transactions".
@visibleForTesting
String deleteWarningFor(int transactionCount) {
  if (transactionCount <= 0) {
    return 'The account is removed. Nothing has been recorded against it yet, '
        'so nothing else changes.';
  }

  final plural = transactionCount == 1 ? 'transaction' : 'transactions';
  return 'This also deletes the $transactionCount $plural recorded against it, '
      'and takes their spending back out of the envelopes they were budgeted '
      'to. This cannot be undone.';
}


class _EmptyState extends StatelessWidget {
  final VoidCallback onAdd;

  const _EmptyState({required this.onAdd});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Center(
      child: Padding(
        padding: const EdgeInsets.all(Spacing.xxl),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              Icons.account_balance_outlined,
              size: 64,
              color: theme.colorScheme.outline,
            ),
            const SizedBox(height: Spacing.lg),
            Text(
              'No accounts yet',
              style: theme.textTheme.titleMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: Spacing.xl),
            ElevatedButton.icon(
              onPressed: onAdd,
              icon: const Icon(Icons.add),
              label: const Text('Add account'),
            ),
          ],
        ),
      ),
    );
  }
}
