import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../application/providers/account_actions.dart';
import '../../../../core/theme/spacing.dart';
import '../../../../domain/enums/account_type.dart';
import '../../../../domain/value_objects/money.dart';
import 'amount_formatter.dart';

/// The account types worth offering during a first run, in the order a new
/// user is likely to want them.
///
/// Deliberately not `AccountType.values`: `cash` is created on demand by
/// `AccountRepository.getCashAccount()` and offering it here would let someone
/// end up with two of them, and `other` is a catch-all that means nothing to a
/// person who has not used the app yet. Both stay available on the accounts
/// screen, where there is room to explain them.
const List<AccountType> _offeredTypes = [
  AccountType.bank,
  AccountType.debitCard,
  AccountType.creditCard,
  AccountType.savings,
];

/// One account the user has finished describing but that has not been written
/// yet. Held in memory until the step is left, so a user who taps Back and
/// abandons the flow leaves nothing behind in the database.
class _PendingAccount {
  const _PendingAccount({
    required this.name,
    required this.type,
    this.institution,
    this.openingBalance,
  });

  final String name;
  final AccountType type;
  final String? institution;
  final Money? openingBalance;
}

/// Second onboarding step: where the user's money actually is.
///
/// ## Why this comes before the envelopes step
///
/// Envelopes are a plan for money that already exists somewhere. Asking
/// somebody to divide EGP 12,000 across six envelopes before the app has any
/// idea that the 12,000 exists is asking them to budget into a void: the
/// envelopes step's running total has nothing to be measured against, the Home
/// screen's balance card has no balance to show, and the first imported bank
/// message lands against an account that was auto-created behind their back.
/// Collecting the account first makes the envelope amounts a division of
/// something real.
///
/// ## Nothing here blocks
///
/// The whole step is optional. `AccountRepository.getCashAccount()` creates a
/// cash account on demand, so the app is completely usable having skipped
/// this — the only cost is a Home screen that falls back to envelope totals.
/// The primary button therefore never disables on empty input; it *relabels*,
/// so skipping is a named choice the user makes rather than a greyed-out
/// button they have to guess their way past.
///
/// ## More than one account
///
/// "Add another" banks the form and clears it, because Egyptian households
/// routinely run a current account and a card at different banks, and the Home
/// screen's pager exists precisely to show them. Order matters and is shown:
/// the first account created is the one Home opens on, so the banked list
/// marks its first entry `Default`.
class BankStep extends ConsumerStatefulWidget {
  const BankStep({super.key, required this.onContinue});

  /// Advances the container to the next step.
  final VoidCallback onContinue;

  /// Key of the account name field. Public so widget tests can address a field
  /// without matching on copy that is free to change.
  static const Key nameKey = ValueKey<String>('bank-name');

  /// Key of the account type dropdown.
  static const Key typeKey = ValueKey<String>('bank-type');

  /// Key of the institution field.
  static const Key institutionKey = ValueKey<String>('bank-institution');

  /// Key of the opening balance field.
  static const Key balanceKey = ValueKey<String>('bank-balance');

  /// Key of the "add another" button.
  static const Key addAnotherKey = ValueKey<String>('bank-add-another');

  /// Key of the primary button, whose label changes with what is on screen.
  static const Key continueKey = ValueKey<String>('bank-continue');

  @override
  ConsumerState<BankStep> createState() => _BankStepState();
}

class _BankStepState extends ConsumerState<BankStep> {
  final TextEditingController _name = TextEditingController();
  final TextEditingController _institution = TextEditingController();
  final TextEditingController _balance = TextEditingController();

  final List<_PendingAccount> _pending = <_PendingAccount>[];

  AccountType _type = AccountType.bank;
  bool _saving = false;

  @override
  void dispose() {
    _name.dispose();
    _institution.dispose();
    _balance.dispose();
    super.dispose();
  }

  /// The name currently typed, or null when the field holds only whitespace.
  ///
  /// The name is the one field that decides whether there is an account at
  /// all: a balance with nothing to call it cannot be shown on Home, and an
  /// institution on its own is not an account.
  String? get _typedName {
    final String trimmed = _name.text.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  /// The institution currently typed, or null when blank.
  String? get _typedInstitution {
    final String trimmed = _institution.text.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  /// The opening balance typed, or null when blank or unparseable.
  ///
  /// Zero is kept rather than dropped, unlike the envelopes step: an account
  /// really can be empty, and "I have this account and it is at zero" is worth
  /// recording. [AmountFormatter] leaves only a lone `.` as unparseable
  /// residue, which is silently ignored mid-edit rather than shown as an error.
  Money? get _typedBalance {
    final String text = _balance.text.trim();
    if (text.isEmpty) return null;
    final double? value = double.tryParse(text);
    if (value == null) return null;
    return Money.egpMajor(value);
  }

  /// The form as an account, or null when there is no name to save it under.
  _PendingAccount? get _typedAccount {
    final String? name = _typedName;
    if (name == null) return null;
    return _PendingAccount(
      name: name,
      type: _type,
      institution: _typedInstitution,
      openingBalance: _typedBalance,
    );
  }

  /// Whether continuing would write anything at all.
  bool get _hasAnything => _pending.isNotEmpty || _typedName != null;

  /// Banks the form into [_pending] and clears it for the next account.
  void _addAnother() {
    final _PendingAccount? account = _typedAccount;
    if (account == null) return;

    setState(() {
      _pending.add(account);
      _name.clear();
      _institution.clear();
      _balance.clear();
      _type = AccountType.bank;
    });
  }

  Future<void> _continue() async {
    if (_saving) return;
    setState(() => _saving = true);

    // The half-filled form counts. Somebody who typed a name and then reached
    // straight for Continue meant to keep it, and dropping it because they did
    // not also press "Add another" would be the step silently discarding work.
    final List<_PendingAccount> toCreate = <_PendingAccount>[..._pending];
    final _PendingAccount? typed = _typedAccount;
    if (typed != null) toCreate.add(typed);

    final AccountActions actions = ref.read(accountActionsProvider);
    for (final _PendingAccount account in toCreate) {
      try {
        await actions.create(
          name: account.name,
          type: account.type,
          institution: account.institution,
          openingBalance: account.openingBalance,
        );
      } catch (_) {
        // One account that will not save must not trap the user in onboarding.
        // The others still land, and anything missing can be added later from
        // Settings then Bank Accounts.
      }
    }

    if (!mounted) return;
    setState(() => _saving = false);
    widget.onContinue();
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: Spacing.screenPadding),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: Spacing.lg),
            child: Text(
              'Add your bank account',
              style: theme.textTheme.headlineSmall,
            ),
          ),
          const SizedBox(height: Spacing.sm),
          Text(
            'Spendora shows this balance on your home screen and matches '
            'imported bank messages against it. You can add more accounts, or '
            'skip this and set one up later.',
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: Spacing.lg),
          Expanded(
            child: ListView(
              children: [
                for (int i = 0; i < _pending.length; i++)
                  _PendingRow(
                    account: _pending[i],
                    isDefault: i == 0,
                    onRemove: () => setState(() => _pending.removeAt(i)),
                  ),
                if (_pending.isNotEmpty) const Divider(height: Spacing.xxl),
                TextField(
                  key: BankStep.nameKey,
                  controller: _name,
                  textCapitalization: TextCapitalization.words,
                  // Rebuilds so the primary button's label and the "add
                  // another" button track whether there is a name to save.
                  onChanged: (_) => setState(() {}),
                  decoration: const InputDecoration(
                    labelText: 'Account name',
                    hintText: 'CIB Current Account',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: Spacing.md),
                DropdownButtonFormField<AccountType>(
                  key: BankStep.typeKey,
                  initialValue: _type,
                  decoration: const InputDecoration(
                    labelText: 'Type',
                    border: OutlineInputBorder(),
                  ),
                  items: [
                    for (final AccountType type in _offeredTypes)
                      DropdownMenuItem<AccountType>(
                        value: type,
                        child: Text(type.displayName),
                      ),
                  ],
                  onChanged: (AccountType? value) {
                    if (value != null) setState(() => _type = value);
                  },
                ),
                const SizedBox(height: Spacing.md),
                TextField(
                  key: BankStep.institutionKey,
                  controller: _institution,
                  textCapitalization: TextCapitalization.characters,
                  decoration: const InputDecoration(
                    labelText: 'Bank (optional)',
                    hintText: 'CIB',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: Spacing.md),
                TextField(
                  key: BankStep.balanceKey,
                  controller: _balance,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  inputFormatters: const [AmountFormatter()],
                  decoration: const InputDecoration(
                    labelText: 'Current balance (optional)',
                    prefixText: 'EGP ',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: Spacing.md),
                TextButton.icon(
                  key: BankStep.addAnotherKey,
                  // Disabled rather than hidden: a button that materialises the
                  // instant a letter is typed shifts the rest of the form under
                  // the user's thumb mid-tap.
                  onPressed: _saving || _typedName == null ? null : _addAnother,
                  icon: const Icon(Icons.add),
                  label: const Text('Add another account'),
                ),
              ],
            ),
          ),
          const SizedBox(height: Spacing.sm),
          FilledButton(
            key: BankStep.continueKey,
            onPressed: _saving ? null : _continue,
            child: Text(_hasAnything ? 'Continue' : 'Set this up later'),
          ),
          const SizedBox(height: Spacing.lg),
        ],
      ),
    );
  }
}

/// An account already banked by "Add another", with a way to take it back out.
class _PendingRow extends StatelessWidget {
  const _PendingRow({
    required this.account,
    required this.isDefault,
    required this.onRemove,
  });

  final _PendingAccount account;

  /// Whether this is the first one, and so the account Home will open on.
  final bool isDefault;

  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final Money? balance = account.openingBalance;

    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: Icon(_iconFor(account.type)),
      title: Text(account.name),
      subtitle: Text(
        [
          account.type.displayName,
          if (account.institution != null) account.institution!,
          if (balance != null) balance.format(),
          if (isDefault) 'Default',
        ].join(' · '),
        style: theme.textTheme.bodySmall,
      ),
      trailing: IconButton(
        icon: const Icon(Icons.close),
        tooltip: 'Remove ${account.name}',
        onPressed: onRemove,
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
}
