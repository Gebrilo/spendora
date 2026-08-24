import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../application/providers/providers.dart';
import '../../../core/theme/spacing.dart';
import '../../../domain/entities/account.dart';
import '../../../domain/entities/card.dart' as domain;
import '../../../domain/enums/account_class.dart';
import '../../../domain/enums/account_type.dart';
import '../../../domain/enums/card_kind.dart';
import '../../../domain/enums/currency.dart';
import '../../../domain/value_objects/entity_id.dart';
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

  /// Key of the confirmation raised before a card is removed. Distinct from
  /// [deleteDialogKey] because the two lose entirely different things: an
  /// account takes its transactions with it, a card takes only four digits.
  static const Key cardDeleteDialogKey = ValueKey<String>('card-delete-confirm');

  /// Key of the tappable card entry under an account, so a test can open one
  /// card rather than whichever happens to be first.
  static Key cardKey(CardId id) => ValueKey<String>('card-${id.value}');

  /// The three things the add sheet can record. A debit card is not an
  /// account - see [domain.Card] - so it is a genuinely different form and not
  /// a different value in the type dropdown.
  static const Key kindBankKey = ValueKey<String>('add-kind-bank');
  static const Key kindCreditKey = ValueKey<String>('add-kind-credit');
  static const Key kindDebitKey = ValueKey<String>('add-kind-debit');

  /// Whether the account holds money or records money owed. Present on every
  /// edit sheet: an account filed under the wrong class has to be correctable.
  static const Key accountClassKey = ValueKey<String>('account-class');

  /// Fields that exist for some kinds and must be absent for others, keyed so a
  /// test can assert the absence as well as the presence.
  static const Key currencyKey = ValueKey<String>('account-currency');
  static const Key creditLimitKey = ValueKey<String>('account-credit-limit');
  static const Key openingBalanceKey = ValueKey<String>('account-opening');
  static const Key amountOwedKey = ValueKey<String>('account-amount-owed');
  static const Key openingDateKey = ValueKey<String>('account-opening-date');
  static const Key cardAccountKey = ValueKey<String>('card-account');
  static const Key nameKey = ValueKey<String>('account-name');
  static const Key typeKey = ValueKey<String>('account-type');
  static const Key last4Key = ValueKey<String>('account-last4');
  static const Key saveKey = ValueKey<String>('account-save');

  /// The opening-figure correction, and the sheet it opens.
  ///
  /// Keyed apart from [saveKey] and from the ordinary fields because it is a
  /// deliberately separate operation: `AccountActions.update` cannot move the
  /// opening balance and must not learn how, so a test that could only reach
  /// this through the edit form would be testing the wrong thing.
  static const Key restateOpeningKey = ValueKey<String>('account-restate');
  static const Key restateAmountKey =
      ValueKey<String>('account-restate-amount');
  static const Key restateDateKey = ValueKey<String>('account-restate-date');
  static const Key restateSaveKey = ValueKey<String>('account-restate-save');

  /// The confirmation that names the balance the restatement will produce.
  /// Distinct from [deleteDialogKey]: this one exists to show a consequence,
  /// not to warn about a loss.
  static const Key restateDialogKey =
      ValueKey<String>('account-restate-confirm');

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final accountsAsync = ref.watch(accountsProvider);
    final defaultAccount = ref.watch(defaultAccountProvider).valueOrNull;
    // Cards are a garnish on this screen, not its subject: a store that cannot
    // answer leaves the rows without their card lines rather than replacing the
    // account list with an error about cards.
    final cards = ref.watch(cardsProvider).valueOrNull ?? const <domain.Card>[];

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
              final accountCards = [
                for (final card in cards)
                  if (card.accountId == account.id) card,
              ];

              return ListTile(
                isThreeLine: accountCards.isNotEmpty,
                leading: Icon(_iconFor(account.type)),
                title: Text(account.name),
                subtitle: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      [
                        account.type.displayName,
                        if (account.institution != null) account.institution!,
                        if (account.maskedCardDigits != null)
                          '•••• ${account.maskedCardDigits}',
                        // Said on the row, not only in the edit sheet. The v8
                        // backfill re-filed every credit card as a liability,
                        // which takes its balance out of the cash the user
                        // budgets from; without this the money left the figure
                        // on Home with nothing anywhere to explain it.
                        if (account.accountClass.isLiability)
                          accountClassLabel(account.accountClass),
                        // Told here rather than only in the edit sheet, because
                        // "which one does Home open on" is a question about the
                        // list, and answering it should not cost a tap per row.
                        if (isDefault) 'Default',
                      ].join(' · '),
                    ),
                    // Each card is its own tap target rather than one
                    // joined line. Four wrong digits route an imported message
                    // to the wrong account silently, so correcting them has to
                    // be reachable from where they are shown - and it cannot
                    // be the row's own tap, which belongs to the account.
                    if (accountCards.isNotEmpty)
                      Wrap(
                        spacing: Spacing.md,
                        children: [
                          for (final card in accountCards)
                            InkWell(
                              key: AccountsScreen.cardKey(card.id),
                              onTap: () => _openCardForm(context, card),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  vertical: Spacing.xs,
                                ),
                                child: Text(
                                  card.displayName,
                                  style: TextStyle(
                                    color:
                                        Theme.of(context).colorScheme.primary,
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                  ],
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

  /// Opens the sheet that corrects or removes one card.
  ///
  /// A separate sheet from [_openForm] rather than a section inside it,
  /// because a card is not an account: it has no balance, no class and no
  /// currency, and the two fields it does have belong to a different row.
  Future<void> _openCardForm(BuildContext context, domain.Card card) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (_) => _CardForm(card: card),
    );
  }
}

/// What the add sheet is being used to record.
///
/// [debitCard] is not an account at all: it writes a `cards` row against an
/// account that already exists. Keeping it here rather than as an
/// [AccountType] option is the whole point - a debit card is a name for four
/// digits, not a second pool of money beside the current account it spends
/// from.
enum _AddKind { bankAccount, creditCard, debitCard }

/// Which [AccountType]s the bank-account form offers.
///
/// The two card types are absent because the other two kinds cover them, and
/// offering them here would let a user create a credit card with no limit
/// field and an asset class. The edit sheet still offers every type, so an
/// account already filed as a card can be re-typed.
const _bankTypes = <AccountType>[
  AccountType.bank,
  AccountType.savings,
  AccountType.cash,
  AccountType.other,
];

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
  late final TextEditingController _limitController;
  late AccountType _type;
  late AccountClass _accountClass;
  late Currency _currency;
  late DateTime _openingDay;
  _AddKind _kind = _AddKind.bankAccount;
  AccountId? _cardAccountId;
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
    _limitController = TextEditingController(
      text: account?.creditLimit == null
          ? ''
          : _majorText(account!.creditLimit!),
    );
    _type = account?.type ?? AccountType.bank;
    _accountClass = account?.accountClass ?? AccountClass.asset;
    _currency = account?.currency ?? Currency.egp;
    // A day, not an instant. The instant is decided at submission - see
    // [openingBalanceInstant].
    final now = DateTime.now();
    _openingDay = DateTime(now.year, now.month, now.day);
  }

  @override
  void dispose() {
    _nameController.dispose();
    _institutionController.dispose();
    _digitsController.dispose();
    _balanceController.dispose();
    _limitController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final accounts = ref.watch(accountsProvider).valueOrNull ?? const <Account>[];

    return Padding(
      padding: EdgeInsets.only(
        left: Spacing.screenPadding,
        right: Spacing.screenPadding,
        top: Spacing.lg,
        bottom: MediaQuery.of(context).viewInsets.bottom + Spacing.lg,
      ),
      child: SingleChildScrollView(
        child: Form(
          key: _formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(_title, style: theme.textTheme.titleLarge),
              const SizedBox(height: Spacing.lg),

              if (!_isEditing) ...[
                Wrap(
                  spacing: Spacing.sm,
                  children: [
                    _kindChip(_AddKind.bankAccount, 'Bank account',
                        AccountsScreen.kindBankKey),
                    _kindChip(_AddKind.creditCard, 'Credit card',
                        AccountsScreen.kindCreditKey),
                    _kindChip(_AddKind.debitCard, 'Debit card',
                        AccountsScreen.kindDebitKey),
                  ],
                ),
                const SizedBox(height: Spacing.lg),
              ],

              if (_isEditing)
                ..._editFields(theme)
              else
                ...switch (_kind) {
                  _AddKind.bankAccount => _bankFields(),
                  _AddKind.creditCard => _creditFields(theme),
                  _AddKind.debitCard => _debitFields(theme, accounts),
                },

              const SizedBox(height: Spacing.lg),
              FilledButton(
                key: AccountsScreen.saveKey,
                onPressed: _saving ? null : _save,
                child: Text(_isEditing ? 'Save' : _addButtonLabel),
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

              // Its own action, and deliberately not a field above the Save
              // button. Save goes through `AccountActions.update`, which
              // cannot move the opening figure and must not learn how: it runs
              // on every rename and re-type, and an opening balance reachable
              // from there would move silently, taking every balance derived
              // since with it. Correcting one is a different act, so it is a
              // different button leading to a different sheet.
              if (_isEditing) ...[
                const SizedBox(height: Spacing.sm),
                TextButton.icon(
                  key: AccountsScreen.restateOpeningKey,
                  onPressed: _saving ? null : _restateOpening,
                  icon: const Icon(Icons.history_edu_outlined),
                  label: Text(
                    restatementActionLabel(widget.account!.accountClass),
                  ),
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
      ),
    );
  }

  String get _title {
    if (_isEditing) return 'Edit account';
    return switch (_kind) {
      _AddKind.bankAccount => 'Add bank account',
      _AddKind.creditCard => 'Add credit card',
      _AddKind.debitCard => 'Add debit card',
    };
  }

  String get _addButtonLabel => switch (_kind) {
        _AddKind.bankAccount => 'Add account',
        _AddKind.creditCard => 'Add credit card',
        _AddKind.debitCard => 'Add debit card',
      };

  Widget _kindChip(_AddKind kind, String label, Key key) {
    return ChoiceChip(
      key: key,
      label: Text(label),
      selected: _kind == kind,
      onSelected: (_) => setState(() => _kind = kind),
    );
  }

  // ---------------------------------------------------------------------------
  // Field groups
  // ---------------------------------------------------------------------------

  List<Widget> _bankFields() {
    return [
      _institutionField(),
      const SizedBox(height: Spacing.md),
      _nameField('Name', 'CIB Current Account'),
      const SizedBox(height: Spacing.md),
      DropdownButtonFormField<AccountType>(
        key: AccountsScreen.typeKey,
        initialValue: _bankTypes.contains(_type) ? _type : AccountType.bank,
        decoration: const InputDecoration(
          labelText: 'Type',
          border: OutlineInputBorder(),
        ),
        items: [
          for (final type in _bankTypes)
            DropdownMenuItem(value: type, child: Text(type.displayName)),
        ],
        onChanged: (value) {
          if (value != null) setState(() => _type = value);
        },
      ),
      const SizedBox(height: Spacing.md),
      _currencyField(),
      const SizedBox(height: Spacing.md),
      // Not "(optional)", and not defaulted. An empty field used to mean null,
      // which `Account.create` read as zero, so an account holding E£56,000
      // opened at zero and the first imported purchase left it at −56,000.
      // Nobody typed a wrong number; the form invented one.
      _amountField(
        key: AccountsScreen.openingBalanceKey,
        controller: _balanceController,
        label: 'Balance today',
        helper: 'What the account holds right now. Enter 0 if it is empty - '
            'leaving it blank would have this account open at zero.',
        validator: _requiredAmount,
      ),
      const SizedBox(height: Spacing.md),
      _openingDateField(
        label: 'Balance as of',
        helper: 'Anything imported from before this is already inside the '
            'balance above, so it is not counted again.',
      ),
    ];
  }

  List<Widget> _creditFields(ThemeData theme) {
    return [
      _institutionField(),
      const SizedBox(height: Spacing.md),
      _nameField('Card name', 'CIB Titanium'),
      const SizedBox(height: Spacing.md),
      _currencyField(),
      const SizedBox(height: Spacing.md),
      _amountField(
        key: AccountsScreen.creditLimitKey,
        controller: _limitController,
        label: 'Credit limit (optional)',
        helper: 'Leave this blank if you would rather not say. The available '
            'credit figure is then left out rather than guessed at.',
        validator: _optionalAmount,
      ),
      const SizedBox(height: Spacing.md),
      _amountField(
        key: AccountsScreen.amountOwedKey,
        controller: _balanceController,
        label: 'Owed today',
        helper: 'What you currently owe on the card. Enter 0 if it is clear.',
        validator: _requiredAmount,
      ),
      const SizedBox(height: Spacing.md),
      // The same control the bank form has, for the same reason. A user
      // entering a card whose statement they read yesterday was previously
      // forced to date that figure now, which puts yesterday's purchases
      // *after* an opening balance that already contains them.
      _openingDateField(
        label: 'Owed as of',
        helper: 'The day you read this figure. Anything imported from before '
            'it is already inside the amount above, so it is not counted '
            'again.',
      ),
      const SizedBox(height: Spacing.md),
      _digitsField(),
      const SizedBox(height: Spacing.md),
      _explanation(theme, accountClassExplanation(AccountClass.liability)),
    ];
  }

  List<Widget> _debitFields(ThemeData theme, List<Account> accounts) {
    final selected = _selectedCardAccount(accounts);

    return [
      if (accounts.isEmpty)
        _explanation(
          theme,
          'A debit card spends from an account, so add the account it belongs '
          'to first.',
        )
      else
        DropdownButtonFormField<AccountId>(
          key: AccountsScreen.cardAccountKey,
          initialValue: selected,
          decoration: const InputDecoration(
            labelText: 'Spends from',
            border: OutlineInputBorder(),
          ),
          items: [
            for (final account in accounts)
              DropdownMenuItem(
                value: account.id,
                child: Text(account.displayName),
              ),
          ],
          onChanged: (value) => setState(() => _cardAccountId = value),
        ),
      const SizedBox(height: Spacing.md),
      _nameField('Nickname', 'Travel Visa'),
      const SizedBox(height: Spacing.md),
      _digitsField(),
      const SizedBox(height: Spacing.md),
      // Stated, because its absence is the design. There is deliberately no
      // balance field below this line: a debit card holds no money.
      _explanation(
        theme,
        'A debit card holds no balance of its own. What you spend on it comes '
        'out of the account above.',
      ),
    ];
  }

  List<Widget> _editFields(ThemeData theme) {
    return [
      _nameField('Name', 'CIB Current Account'),
      const SizedBox(height: Spacing.md),
      DropdownButtonFormField<AccountType>(
        key: AccountsScreen.typeKey,
        initialValue: _type,
        decoration: const InputDecoration(
          labelText: 'Type',
          border: OutlineInputBorder(),
        ),
        items: [
          for (final type in AccountType.values)
            DropdownMenuItem(value: type, child: Text(type.displayName)),
        ],
        onChanged: (value) {
          if (value == null) return;
          setState(() {
            _type = value;
            // Follows `Account.copyWith`: re-typing re-seeds the class only
            // while nothing has overruled it, so the control shows what the
            // save would actually store rather than going stale against it.
            final account = widget.account;
            final neverOverruled = account != null &&
                account.accountClass == AccountClass.defaultFor(account.type);
            if (neverOverruled) {
              _accountClass = AccountClass.defaultFor(value);
            }
          });
        },
      ),
      const SizedBox(height: Spacing.md),
      _institutionField(),
      const SizedBox(height: Spacing.md),
      _digitsField(),
      const SizedBox(height: Spacing.md),
      DropdownButtonFormField<AccountClass>(
        key: AccountsScreen.accountClassKey,
        initialValue: _accountClass,
        decoration: InputDecoration(
          labelText: 'Counted as',
          border: const OutlineInputBorder(),
          helperText: accountClassExplanation(_accountClass),
          helperMaxLines: 3,
        ),
        items: [
          for (final value in AccountClass.values)
            DropdownMenuItem(value: value, child: Text(accountClassLabel(value))),
        ],
        onChanged: (value) {
          if (value != null) setState(() => _accountClass = value);
        },
      ),
      if (_accountClass.isLiability) ...[
        const SizedBox(height: Spacing.lg),
        _amountField(
          key: AccountsScreen.creditLimitKey,
          controller: _limitController,
          label: 'Credit limit (optional)',
          helper: 'Blank leaves the available credit figure out rather than '
              'guessing at it.',
          validator: _optionalAmount,
        ),
      ],
    ];
  }

  // ---------------------------------------------------------------------------
  // Shared fields
  // ---------------------------------------------------------------------------

  Widget _nameField(String label, String hint) {
    return TextFormField(
      key: AccountsScreen.nameKey,
      controller: _nameController,
      autofocus: !_isEditing,
      textCapitalization: TextCapitalization.words,
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        border: const OutlineInputBorder(),
      ),
      validator: (value) =>
          (value == null || value.trim().isEmpty) ? 'Enter a name' : null,
    );
  }

  Widget _institutionField() {
    return TextFormField(
      controller: _institutionController,
      decoration: const InputDecoration(
        labelText: 'Bank (optional)',
        hintText: 'CIB',
        border: OutlineInputBorder(),
      ),
    );
  }

  Widget _digitsField() => _digitsFormField(_digitsController);

  Widget _currencyField() {
    return DropdownButtonFormField<Currency>(
      key: AccountsScreen.currencyKey,
      initialValue: _currency,
      decoration: const InputDecoration(
        labelText: 'Currency',
        border: OutlineInputBorder(),
      ),
      items: [
        for (final currency in Currency.values)
          DropdownMenuItem(
            value: currency,
            child: Text('${currency.code} (${currency.symbol})'),
          ),
      ],
      // Every amount on this form is built from `_currency` at save time, so
      // changing it here re-denominates the lot together. That is what keeps
      // `Account`'s debug-only credit-limit assert honest in release: a limit
      // cannot be built in a currency the account does not hold, because there
      // is only one currency in the form to build it from.
      onChanged: (value) {
        if (value != null) setState(() => _currency = value);
      },
    );
  }

  Widget _amountField({
    required Key key,
    required TextEditingController controller,
    required String label,
    required String helper,
    required String? Function(String?) validator,
  }) {
    return _amountFormField(
      key: key,
      controller: controller,
      currency: _currency,
      label: label,
      helper: helper,
      validator: validator,
    );
  }

  /// The day the figure above it was read.
  ///
  /// Labelled by the caller because the figure differs - a bank account holds
  /// a balance, a credit card owes one - while the rule behind the day does
  /// not: both go through [openingBalanceInstant].
  Widget _openingDateField({required String label, required String helper}) {
    return _dayFormField(
      context: context,
      key: AccountsScreen.openingDateKey,
      day: _openingDay,
      label: label,
      helper: helper,
      onTap: _pickOpeningDay,
    );
  }

  Widget _explanation(ThemeData theme, String text) {
    return Text(
      text,
      style: theme.textTheme.bodySmall
          ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
    );
  }

  AccountId? _selectedCardAccount(List<Account> accounts) {
    final chosen = _cardAccountId;
    for (final account in accounts) {
      if (account.id == chosen) return chosen;
    }
    return accounts.isEmpty ? null : accounts.first.id;
  }

  Future<void> _pickOpeningDay() async {
    final picked = await _pickDay(context, _openingDay);
    if (picked != null) setState(() => _openingDay = picked);
  }

  // ---------------------------------------------------------------------------
  // Validation and parsing
  // ---------------------------------------------------------------------------

  /// The amount [controller] holds, in [_currency], or null when it is blank.
  ///
  /// Every amount this form stores goes through here, so every one of them is
  /// denominated in the single currency the user picked. That is the whole
  /// defence behind `Account`'s credit-limit assert, which is compiled out of
  /// release builds - see `AccountActions._requireCurrency`.
  Money? _amount(TextEditingController controller) =>
      _amountIn(controller, _currency);

  // ---------------------------------------------------------------------------
  // Saving
  // ---------------------------------------------------------------------------

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;

    setState(() => _saving = true);
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);

    try {
      if (_isEditing) {
        await _saveEdit();
      } else {
        switch (_kind) {
          case _AddKind.bankAccount:
            await _createBankAccount();
          case _AddKind.creditCard:
            await _createCreditCard();
          case _AddKind.debitCard:
            await _createDebitCard();
        }
      }

      navigator.pop();
    } catch (error) {
      if (!mounted) return;
      setState(() => _saving = false);
      messenger.showSnackBar(
        SnackBar(content: Text('Could not save account: $error')),
      );
    }
  }

  Future<void> _createBankAccount() async {
    await ref.read(accountActionsProvider).create(
          name: _nameController.text,
          type: _type,
          institution: _institutionController.text,
          currency: _currency,
          accountClass: AccountClass.asset,
          openingBalance: _amount(_balanceController),
          openingBalanceDate:
              openingBalanceInstant(_openingDay, DateTime.now()),
        );
  }

  Future<void> _createCreditCard() async {
    final owed = _amount(_balanceController);

    await ref.read(accountActionsProvider).create(
          name: _nameController.text,
          type: AccountType.creditCard,
          institution: _institutionController.text,
          maskedCardDigits: _digitsController.text,
          currency: _currency,
          accountClass: AccountClass.liability,
          creditLimit: _amount(_limitController),
          // Negated on the way in. A balance is signed from the holder's point
          // of view whichever class it is, so owing E£25,000 is −2,500,000 and
          // not 2,500,000 - see `AccountClass`. Stored positive, the card would
          // read as a pool of money and be added to the cash the user budgets
          // from, which is the exact bug the class was added to fix.
          openingBalance: owed?.negated,
          // The same helper the bank form uses, and deliberately not a second
          // copy of the rule: today keeps the submission instant so this
          // morning's imports are not applied on top of a figure that already
          // contains them, while an earlier day keeps its midnight so that
          // day's are not swallowed.
          openingBalanceDate:
              openingBalanceInstant(_openingDay, DateTime.now()),
        );
  }

  Future<void> _createDebitCard() async {
    final accounts = ref.read(accountsProvider).valueOrNull ?? const <Account>[];
    final accountId = _selectedCardAccount(accounts);
    if (accountId == null) {
      throw StateError('A debit card needs an account to spend from.');
    }

    await ref.read(cardActionsProvider).create(
          accountId: accountId,
          nickname: _nameController.text,
          last4: _digitsController.text,
          kind: CardKind.debit,
        );
  }

  Future<void> _saveEdit() async {
    await ref.read(accountActionsProvider).update(
          widget.account!,
          name: _nameController.text,
          type: _type,
          institution: _institutionController.text.trim().isEmpty
              ? null
              : _institutionController.text.trim(),
          maskedCardDigits: _digitsController.text.trim().isEmpty
              ? null
              : _digitsController.text.trim(),
          accountClass: _accountClass,
          creditLimit:
              _accountClass.isLiability ? _amount(_limitController) : null,
        );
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

  /// Opens the sheet that corrects what this account opened with.
  ///
  /// Closes the edit sheet behind it on success, and that is a correctness
  /// requirement rather than tidiness. `widget.account` is a snapshot taken
  /// when this sheet opened; pressing Save afterwards would send that stale
  /// entity through `AccountRepository.update`, which writes the whole row -
  /// including `opening_balance_minor` - and so would silently undo the
  /// correction that had just been made.
  Future<void> _restateOpening() async {
    final account = widget.account;
    if (account == null) return;

    final navigator = Navigator.of(context);
    final restated = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      builder: (_) => _RestateOpeningSheet(account: account),
    );

    if (restated == true && mounted) navigator.pop();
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

/// Corrects what an account opened with - the one figure the edit sheet cannot
/// touch.
///
/// ## Why this exists at all
///
/// An account created through the add sheet is asked for its opening figure and
/// has it dated at submission. An account that existed **before** the v8
/// migration was asked nothing: its `opening_balance_minor` is whatever
/// `current_balance_minor` happened to hold when the backfill ran, and its
/// `opening_balance_date` is NULL. On a credit card that inherited number is
/// the entire basis of the reported debt, because a liability is never anchored
/// by a bank-quoted balance - `deriveAccountBalance` refuses to adopt one - so
/// nothing later in the sum can correct it. The only route before this was
/// delete-and-recreate, which takes the account's transactions with it.
///
/// ## Why it is a separate sheet
///
/// Because the ordinary edit still cannot do this, and must not learn how. The
/// invariant on `Account.copyWith` and `AccountActions.update` is about the
/// paths that run on every rename and re-type; weakening those would make the
/// opening figure movable *silently*. Here it moves loudly: a named action, a
/// figure typed on purpose, and a confirmation that states the balance the
/// change will produce before it is written.
///
/// ## Offered on every account, and always
///
/// Not only on liabilities: a migrated bank account has the identical problem
/// and only the wording differs. And not only while `openingBalanceDate` is
/// null - locking after the first statement would strand the user who typos
/// their correction back into delete-and-recreate, which is the trap this
/// exists to remove, and it would make the affordance appear and disappear on
/// a fact, whether a date column is null, that the user can neither see nor
/// reason about.
class _RestateOpeningSheet extends ConsumerStatefulWidget {
  final Account account;

  const _RestateOpeningSheet({required this.account});

  @override
  ConsumerState<_RestateOpeningSheet> createState() =>
      _RestateOpeningSheetState();
}

class _RestateOpeningSheetState extends ConsumerState<_RestateOpeningSheet> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _amountController;
  late DateTime _asOfDay;
  bool _saving = false;

  Account get _account => widget.account;

  bool get _isLiability => _account.accountClass.isLiability;

  @override
  void initState() {
    super.initState();
    // Prefilled with the figure on record, stated the way the user states it:
    // a liability's is stored negative and is read back as what it owes. The
    // point of the prefill is that the wrong number is the one being corrected,
    // so it should be on screen rather than recalled from memory.
    _amountController = TextEditingController(
      text: _majorText(
        _isLiability
            ? _account.openingBalance.negated
            : _account.openingBalance,
      ),
    );
    // A day, not an instant, exactly as the add sheet holds it. The instant is
    // decided at submission by [openingBalanceInstant].
    final date = _account.openingBalanceDate ?? DateTime.now();
    _asOfDay = DateTime(date.year, date.month, date.day);
  }

  @override
  void dispose() {
    _amountController.dispose();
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
      child: SingleChildScrollView(
        child: Form(
          key: _formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                restatementActionLabel(_account.accountClass),
                style: theme.textTheme.titleLarge,
              ),
              const SizedBox(height: Spacing.md),
              Text(
                restatementExplanation(_account.accountClass),
                style: theme.textTheme.bodySmall
                    ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
              ),
              const SizedBox(height: Spacing.lg),
              _amountFormField(
                key: AccountsScreen.restateAmountKey,
                controller: _amountController,
                currency: _account.currency,
                label: restatementAmountLabel(_account.accountClass),
                helper: 'Enter 0 if there was nothing on it. This figure is '
                    'what everything imported since is added on top of.',
                validator: _requiredAmount,
              ),
              const SizedBox(height: Spacing.md),
              _dayFormField(
                context: context,
                key: AccountsScreen.restateDateKey,
                day: _asOfDay,
                label: 'As of',
                helper: 'The day that figure describes. Anything imported from '
                    'before it is treated as already inside it, so it is not '
                    'counted again.',
                onTap: _pickAsOfDay,
              ),
              const SizedBox(height: Spacing.lg),
              FilledButton(
                key: AccountsScreen.restateSaveKey,
                onPressed: _saving ? null : _submit,
                child: const Text('Review the change'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _pickAsOfDay() async {
    final picked = await _pickDay(context, _asOfDay);
    if (picked != null) setState(() => _asOfDay = picked);
  }

  /// Previews, confirms, then writes.
  ///
  /// The instant is computed once and used for both halves on purpose. Calling
  /// [openingBalanceInstant] again after a dialog the user may sit on for a
  /// minute would preview one instant and store another, so the balance shown
  /// would not be the balance stored.
  Future<void> _submit() async {
    if (!_formKey.currentState!.validate()) return;

    final stated = _amountIn(_amountController, _account.currency);
    if (stated == null) return;
    // Negated for a liability on the way in, the same as the add sheet does.
    // A balance is signed from the holder's point of view whichever class it
    // is - see `AccountClass` - so owing E$25,000 is minus 2,500,000. Stored
    // positive the card reads as a pool of money, `outstandingBalance` clamps
    // its debt to zero, and the whole limit reports as available.
    final openingBalance = _isLiability ? stated.negated : stated;
    final asOf = openingBalanceInstant(_asOfDay, DateTime.now());

    final actions = ref.read(accountActionsProvider);
    var messenger = ScaffoldMessenger.of(context);
    setState(() => _saving = true);

    final OpeningRestatement preview;
    try {
      preview = await actions.previewOpeningRestatement(
        _account,
        openingBalance: openingBalance,
        asOf: asOf,
      );
    } catch (error) {
      if (!mounted) return;
      setState(() => _saving = false);
      messenger.showSnackBar(
        SnackBar(content: Text('Could not work out the new balance: $error')),
      );
      return;
    }

    if (!mounted) return;
    setState(() => _saving = false);

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        key: AccountsScreen.restateDialogKey,
        title: const Text('Save this correction?'),
        content: Text(
          restatementSummary(account: _account, preview: preview),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Save'),
          ),
        ],
      ),
    );

    if (confirmed != true || !mounted) return;

    setState(() => _saving = true);
    // Re-read across the await above: the old messenger belongs to a context
    // the dialog may have outlived.
    messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);

    try {
      await actions.restateOpeningBalance(
        _account,
        openingBalance: openingBalance,
        asOf: asOf,
      );
      navigator.pop(true);
    } catch (error) {
      if (!mounted) return;
      setState(() => _saving = false);
      messenger.showSnackBar(
        SnackBar(content: Text('Could not save the correction: $error')),
      );
    }
  }
}

/// What the correction is called, for an account of [accountClass].
///
/// Named for the figure the user recognises rather than for the column. On a
/// card the opening figure is a debt, and calling it a "balance" invites the
/// user to type it negative; on a bank account it is a balance, and calling it
/// "owed" is simply false.
///
/// A top-level function for the reason [deleteWarningFor] is one: the wording
/// is the point, and it should be assertable without pumping a sheet.
@visibleForTesting
String restatementActionLabel(AccountClass accountClass) {
  return accountClass.isLiability
      ? 'Correct what this card started owing'
      : 'Correct what this account started with';
}

/// Why the figure above the field matters, for an account of [accountClass].
@visibleForTesting
String restatementExplanation(AccountClass accountClass) {
  if (accountClass.isLiability) {
    return 'This is what the card owed before anything was imported. '
        'Everything since is added on top of it, so if it is wrong then every '
        'figure this card reports is wrong by the same amount.';
  }
  return 'This is what the account held before anything was imported. '
      'Everything since is added on top of it, unless your bank has quoted a '
      'balance more recently - a quoted balance replaces it.';
}

/// What the amount field asks for, for an account of [accountClass].
///
/// Both are stated positive. The sign is the app's business and not the
/// user's: nobody types their credit card debt as a negative number.
@visibleForTesting
String restatementAmountLabel(AccountClass accountClass) {
  return accountClass.isLiability ? 'Owed on that day' : 'Held on that day';
}

/// The balance [account] will report if [preview] is committed.
///
/// Shown before the write, which is what makes this correction deliberate
/// rather than silent - and that is the reason an operation moving the opening
/// figure is allowed to exist beside an [Account.copyWith] that refuses to.
///
/// The debt figure is read off the projected account rather than recomputed
/// here, so the clamp `Account.outstandingBalance` applies - an overpaid card
/// owes zero, not a negative amount - cannot drift out of step with the one the
/// card panel shows.
///
/// [OpeningRestatement.supersededByBank] gets a sentence of its own because the
/// alternative is baffling. On an asset account the bank's last quoted balance
/// replaces the opening figure entirely, so a correct restatement can move
/// nothing at all; a user told only the unchanged figure reads that as a failed
/// save and tries again with a larger number.
@visibleForTesting
String restatementSummary({
  required Account account,
  required OpeningRestatement preview,
}) {
  final projected = account.copyWith(currentBalance: preview.balance);
  final owed = projected.outstandingBalance;
  final result = owed != null
      ? '${account.name} will show ${owed.format()} owed.'
      : '${account.name} will show a balance of ${preview.balance.format()}.';

  if (preview.supersededByBank) {
    return '$result Correcting the opening figure will not move that number: '
        'your bank has quoted a balance for this account since, and a quoted '
        'balance replaces the opening figure entirely.';
  }
  if (preview.balance == account.currentBalance) {
    return '$result That is what it shows already, so nothing on screen '
        'changes.';
  }
  return result;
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

/// What an [AccountClass] is called in front of the user.
///
/// Deliberately not "asset" and "liability". The words the user needs are the
/// ones that answer the question the v8 backfill raised for them - why has
/// this balance stopped counting? - and "money you owe" answers it where
/// "liability" only names it.
@visibleForTesting
String accountClassLabel(AccountClass accountClass) {
  return accountClass.isLiability ? 'Money you owe' : 'Money you have';
}

/// What choosing [accountClass] does to the figures the user sees.
///
/// The migration re-filed every credit card as a liability, correctly taking
/// that money out of the pool there is to budget from. But nothing on any
/// screen said the class existed, so the balance left the cash figure with no
/// explanation and no way to put it back. This is the explanation; the control
/// beside it is the way back.
///
/// A top-level function for the reason [deleteWarningFor] is one: the wording
/// is the point, and it should be assertable without pumping a sheet.
@visibleForTesting
String accountClassExplanation(AccountClass accountClass) {
  if (accountClass.isLiability) {
    return 'Money you owe: this balance is debt. It is kept out of the cash '
        'you have to budget with, and shown as owed instead.';
  }
  return 'Money you have: this balance counts towards the cash you have to '
      'budget with.';
}

/// The instant an opening balance dated [day] describes, given the [now] at
/// which the form was submitted.
///
/// A date picker hands back midnight, and midnight is wrong for today. A
/// balance the user reads off their banking app at noon already includes that
/// morning's coffee; dated midnight, the imported coffee is *after* the
/// opening balance and is applied on top of a figure that already contains it.
/// That is precisely the double-count `deriveAccountBalance`'s date guard
/// exists to kill, surviving in a one-day window - and the guard's own doc asks
/// whoever wires this form to close it with a submission-time `DateTime.now()`.
///
/// For any earlier day midnight is right, and deliberately so: the user is
/// stating what the account held at the start of that day, and
/// `deriveAccountBalance` applies a transaction dated exactly on the opening
/// date rather than dropping it. Using [now]'s clock time on an old day would
/// silently swallow that morning's transactions instead.
@visibleForTesting
DateTime openingBalanceInstant(DateTime day, DateTime now) {
  final isToday =
      day.year == now.year && day.month == now.month && day.day == now.day;
  return isToday ? now : DateTime(day.year, day.month, day.day);
}

/// The amount field every form on this screen uses.
///
/// Takes the currency rather than reading one, so the two sheets cannot drift:
/// every amount stored by this screen is built in the single currency its
/// account holds. That is the whole defence behind `Account`'s credit-limit
/// assert, which is compiled out of release builds - see
/// `AccountActions._requireCurrency`.
Widget _amountFormField({
  required Key key,
  required TextEditingController controller,
  required Currency currency,
  required String label,
  required String helper,
  required String? Function(String?) validator,
}) {
  return TextFormField(
    key: key,
    controller: controller,
    keyboardType: const TextInputType.numberWithOptions(decimal: true),
    inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.]'))],
    decoration: InputDecoration(
      labelText: label,
      prefixText: '${currency.symbol} ',
      border: const OutlineInputBorder(),
      helperText: helper,
      helperMaxLines: 3,
    ),
    validator: validator,
  );
}

/// The "which day does that figure describe" field, shared by the add sheet and
/// the restatement sheet.
///
/// A day, not an instant. [openingBalanceInstant] is what turns it into one at
/// submission, and there is deliberately only one of those.
Widget _dayFormField({
  required BuildContext context,
  required Key key,
  required DateTime day,
  required String label,
  required String helper,
  required VoidCallback onTap,
}) {
  final localizations = MaterialLocalizations.of(context);

  return InkWell(
    key: key,
    onTap: onTap,
    child: InputDecorator(
      decoration: InputDecoration(
        labelText: label,
        border: const OutlineInputBorder(),
        helperText: helper,
        helperMaxLines: 3,
      ),
      child: Text(localizations.formatMediumDate(day)),
    ),
  );
}

/// Asks for a day no later than today.
///
/// `lastDate` is today for both callers, and not a detail: a balance nobody has
/// read yet is not a fact about the account, and dating one ahead would
/// suppress every transaction until that day arrived.
Future<DateTime?> _pickDay(BuildContext context, DateTime initial) {
  final now = DateTime.now();
  return showDatePicker(
    context: context,
    initialDate: initial,
    firstDate: DateTime(now.year - 10),
    lastDate: DateTime(now.year, now.month, now.day),
  );
}

String? _requiredAmount(String? value) {
  final text = value?.trim() ?? '';
  if (text.isEmpty) return 'Enter an amount, or 0';
  return double.tryParse(text) == null ? 'Enter a number' : null;
}

String? _optionalAmount(String? value) {
  final text = value?.trim() ?? '';
  if (text.isEmpty) return null;
  return double.tryParse(text) == null ? 'Enter a number' : null;
}

/// The amount [controller] holds, in [currency], or null when it is blank.
Money? _amountIn(TextEditingController controller, Currency currency) {
  final text = controller.text.trim();
  if (text.isEmpty) return null;
  final parsed = double.tryParse(text);
  if (parsed == null) return null;
  return Money.fromMajor(parsed, currency);
}

String _majorText(Money money) {
  final major = money.majorUnits;
  return major == major.roundToDouble()
      ? major.toStringAsFixed(0)
      : major.toString();
}

/// The "last 4 card digits" field, shared by every form on this screen.
///
/// One widget rather than one per form because the helper text is the shared
/// part: it is the only place the app tells the user that four digits do not
/// identify one card, and two copies of that sentence would be free to drift
/// apart while both stayed true-looking.
Widget _digitsFormField(TextEditingController controller) {
  return TextFormField(
    key: AccountsScreen.last4Key,
    controller: controller,
    keyboardType: TextInputType.number,
    maxLength: 4,
    inputFormatters: [FilteringTextInputFormatter.digitsOnly],
    decoration: const InputDecoration(
      labelText: 'Last 4 card digits (optional)',
      border: OutlineInputBorder(),
      counterText: '',
      // Says what four digits are worth without promising they identify one
      // card. They do not: two cards can end the same way, and a message
      // matching both is flagged rather than guessed - see `CardRepository`.
      helperText: 'Used to match imported bank messages. Two cards can end '
          'in the same four digits; a message matching both is set aside '
          'for you rather than guessed at.',
      helperMaxLines: 3,
    ),
  );
}

/// Corrects or removes one card.
///
/// Editing exists because a mistyped `last4` is not cosmetic. The digits are
/// what `MessageIngestionService._resolveAccount` matches on, so four wrong
/// ones route an imported purchase to the wrong account without ever looking
/// wrong on screen - and until this sheet existed, fixing them meant opening
/// the database.
class _CardForm extends ConsumerStatefulWidget {
  final domain.Card card;

  const _CardForm({required this.card});

  @override
  ConsumerState<_CardForm> createState() => _CardFormState();
}

class _CardFormState extends ConsumerState<_CardForm> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _nicknameController;
  late final TextEditingController _digitsController;
  late AccountId _accountId;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _nicknameController = TextEditingController(text: widget.card.nickname);
    _digitsController = TextEditingController(text: widget.card.last4 ?? '');
    _accountId = widget.card.accountId;
  }

  @override
  void dispose() {
    _nicknameController.dispose();
    _digitsController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final accounts =
        ref.watch(accountsProvider).valueOrNull ?? const <Account>[];

    return Padding(
      padding: EdgeInsets.only(
        left: Spacing.screenPadding,
        right: Spacing.screenPadding,
        top: Spacing.lg,
        bottom: MediaQuery.of(context).viewInsets.bottom + Spacing.lg,
      ),
      child: SingleChildScrollView(
        child: Form(
          key: _formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('Edit card', style: theme.textTheme.titleLarge),
              const SizedBox(height: Spacing.lg),

              // Offered because a card genuinely moves - a bank reissues one
              // against a different account - and nothing derived has to be
              // corrected afterwards, since a card holds no balance.
              DropdownButtonFormField<AccountId>(
                key: AccountsScreen.cardAccountKey,
                initialValue: _selectedAccount(accounts),
                decoration: const InputDecoration(
                  labelText: 'Spends from',
                  border: OutlineInputBorder(),
                ),
                items: [
                  for (final account in accounts)
                    DropdownMenuItem(
                      value: account.id,
                      child: Text(account.displayName),
                    ),
                ],
                onChanged: (value) {
                  if (value != null) setState(() => _accountId = value);
                },
              ),
              const SizedBox(height: Spacing.md),

              TextFormField(
                key: AccountsScreen.nameKey,
                controller: _nicknameController,
                textCapitalization: TextCapitalization.words,
                decoration: const InputDecoration(
                  labelText: 'Nickname',
                  hintText: 'Travel Visa',
                  border: OutlineInputBorder(),
                ),
                validator: (value) => (value == null || value.trim().isEmpty)
                    ? 'Enter a name'
                    : null,
              ),
              const SizedBox(height: Spacing.md),

              _digitsFormField(_digitsController),
              const SizedBox(height: Spacing.md),

              // Said plainly, because this is the one edit on this screen whose
              // effect is invisible once it is made: nothing about a wrongly
              // routed transaction looks wrong, it is simply filed against
              // another account.
              _explanation(
                theme,
                'These digits are how an imported message finds this card. '
                'Changing them changes which account future messages land in. '
                'Anything already imported stays where it was filed.',
              ),

              const SizedBox(height: Spacing.lg),
              FilledButton(
                key: AccountsScreen.saveKey,
                onPressed: _saving ? null : _save,
                child: const Text('Save'),
              ),

              const SizedBox(height: Spacing.sm),
              TextButton.icon(
                onPressed: _saving ? null : _delete,
                icon: const Icon(Icons.delete_outline),
                label: const Text('Delete card'),
                style: TextButton.styleFrom(
                  foregroundColor: theme.colorScheme.error,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _explanation(ThemeData theme, String text) {
    return Text(
      text,
      style: theme.textTheme.bodySmall
          ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
    );
  }

  /// The chosen account if it is still on the list, else null.
  ///
  /// Null rather than "the first one", unlike the add form: falling back there
  /// picks a default for a card that has none yet, whereas falling back here
  /// would quietly re-point an existing card at an unrelated account.
  AccountId? _selectedAccount(List<Account> accounts) {
    for (final account in accounts) {
      if (account.id == _accountId) return _accountId;
    }
    return null;
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;

    setState(() => _saving = true);
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);

    try {
      // `widget.card` and not "the card at this index": the sheet was opened
      // for one card and must write to that one, however many share a nickname
      // or a suffix.
      await ref.read(cardActionsProvider).update(
            widget.card,
            accountId: _accountId,
            nickname: _nicknameController.text,
            last4: _digitsController.text,
          );
      navigator.pop();
    } catch (error) {
      if (!mounted) return;
      setState(() => _saving = false);
      messenger.showSnackBar(
        SnackBar(content: Text('Could not save card: $error')),
      );
    }
  }

  /// Confirms, then removes the card.
  ///
  /// No count is taken first, unlike deleting an account: there is nothing to
  /// count. Transactions reference accounts and never cards, so the question
  /// this dialog asks has a fixed answer and does not need the store to
  /// produce it.
  Future<void> _delete() async {
    final card = widget.card;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        key: AccountsScreen.cardDeleteDialogKey,
        title: Text('Delete ${card.nickname}?'),
        content: Text(cardDeleteWarningFor(card.last4)),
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
    // Re-read across the await above: the old context may not have outlived
    // the dialog.
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);

    try {
      await ref.read(cardActionsProvider).delete(card.id);
      navigator.pop();
    } catch (error) {
      if (!mounted) return;
      setState(() => _saving = false);
      messenger.showSnackBar(
        SnackBar(content: Text('Could not delete card: $error')),
      );
    }
  }
}

/// What deleting a card ending in [last4] will and will not do.
///
/// Deliberately quieter than [deleteWarningFor]. An account takes its
/// transactions with it and rewrites the envelopes they were budgeted to; a
/// card holds no balance and owns no transactions, so nothing here is
/// irreversible in the way that is, and borrowing that warning's alarm would
/// teach the user to dismiss both.
///
/// What it does say is the part that is not obvious: the digits were doing
/// work. Losing them does not lose a message, it loses the shortcut that
/// filed one - the remaining steps of `MessageIngestionService._resolveAccount`
/// still run, and anything they cannot answer is set aside for review rather
/// than guessed at.
///
/// A top-level function for the reason [deleteWarningFor] is one: the wording
/// is the point, and it should be assertable without pumping a sheet.
@visibleForTesting
String cardDeleteWarningFor(String? last4) {
  const nothingElse = 'The card is removed. It holds no balance and no '
      'transactions are recorded against it, so no money moves and no figure '
      'changes.';

  if (last4 == null || last4.isEmpty) return nothingElse;

  return '$nothingElse What goes with it is the link from •••• $last4 to this '
      'account: an imported message matching those digits will fall through to '
      'the other ways of identifying an account, and one that none of them '
      'answers is set aside for you to review.';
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
