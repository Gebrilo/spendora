import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../application/providers/providers.dart';
import '../../../core/theme/spacing.dart';
import '../../../domain/entities/account.dart';
import '../../../domain/entities/envelope.dart';
import '../../../domain/entities/transaction.dart';
import '../../../domain/value_objects/entity_id.dart';
import '../../widgets/envelope_icons.dart';
import '../../widgets/money_text.dart';

/// Key of the Expense/Income/Transfer selector in the review sheet.
const Key reviewKindSelectorKey = ValueKey<String>('review-kind-selector');

/// Key of the button that commits a chosen transfer. Disabled until both ends
/// are named, so a test can read "this pair is not recordable" off it.
const Key reviewTransferSaveKey = ValueKey<String>('review-transfer-save');

/// Key of the button that records the row as money arriving.
const Key reviewIncomeSaveKey = ValueKey<String>('review-income-save');

/// Key of [account]'s row in the transfer's *source* list.
Key reviewTransferFromOptionKey(AccountId account) =>
    ValueKey<String>('review-transfer-from-${account.value}');

/// Key of [account]'s row in the transfer's *destination* list.
///
/// Absent exactly when the account may not be the destination — which is the
/// whole enforcement of "money cannot move from an account to itself". The
/// source is not offered rather than being offered and then complained about,
/// so there is no invalid pair for a later check to have to catch.
Key reviewTransferToOptionKey(AccountId account) =>
    ValueKey<String>('review-transfer-to-${account.value}');

/// Lets the user categorize or dismiss imported transactions that the parser
/// could not confidently assign to an envelope.
class ReviewInboxScreen extends ConsumerWidget {
  const ReviewInboxScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final pendingAsync = ref.watch(needsReviewTransactionsProvider);

    return Scaffold(
      appBar: AppBar(title: const Text('Needs Review')),
      body: pendingAsync.when(
        data: (pending) {
          if (pending.isEmpty) return const _AllReviewedState();

          return ListView.separated(
            padding: const EdgeInsets.all(Spacing.screenPadding),
            itemCount: pending.length,
            separatorBuilder: (_, __) => const SizedBox(height: Spacing.md),
            itemBuilder: (context, index) => _ReviewCard(
              transaction: pending[index],
            ),
          );
        },
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (error, _) => Center(
          child: Padding(
            padding: const EdgeInsets.all(Spacing.screenPadding),
            child: Text('Could not load transactions: $error'),
          ),
        ),
      ),
    );
  }
}

/// The three ways a reviewed row can be recorded.
///
/// Transfer is not a kind of spending sitting alongside the others — it is the
/// answer to a different question. Money moved between the user's own accounts
/// is neither an expense nor income, and paying a credit card is a transfer of
/// debt the user already owed rather than new spending. Offering it here is
/// what stops that payment being counted a second time on top of the purchases
/// that created the balance.
enum _ReviewKind {
  expense('Expense'),
  income('Income'),
  transfer('Transfer');

  const _ReviewKind(this.label);

  /// Label on the segment.
  final String label;
}

/// What the user settled on in the review sheet.
///
/// Carries the chosen accounts as entities rather than ids so the card can name
/// them in its confirmation without going back to the repository for something
/// the sheet had in hand.
class _ReviewOutcome {
  final _ReviewKind kind;
  final Envelope? envelope;
  final Account? from;
  final Account? to;

  const _ReviewOutcome.expense(Envelope this.envelope)
      : kind = _ReviewKind.expense,
        from = null,
        to = null;

  const _ReviewOutcome.income()
      : kind = _ReviewKind.income,
        envelope = null,
        from = null,
        to = null;

  const _ReviewOutcome.transfer({
    required Account this.from,
    required Account this.to,
  })  : kind = _ReviewKind.transfer,
        envelope = null;
}

class _ReviewCard extends ConsumerStatefulWidget {
  final Transaction transaction;

  const _ReviewCard({required this.transaction});

  @override
  ConsumerState<_ReviewCard> createState() => _ReviewCardState();
}

class _ReviewCardState extends ConsumerState<_ReviewCard> {
  bool _busy = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final transaction = widget.transaction;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(Spacing.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        transaction.displayMerchant,
                        style: theme.textTheme.titleMedium,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '${transaction.transactionType.displayName} · '
                        '${_formatDate(transaction.transactionDate)}',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                MoneyText(
                  money: transaction.signedAmount,
                  style: theme.textTheme.titleMedium,
                  showSign: true,
                ),
              ],
            ),
            const SizedBox(height: Spacing.md),

            if (_busy)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: Spacing.sm),
                child: LinearProgressIndicator(),
              )
            else
              Row(
                children: [
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: _review,
                      icon: const Icon(Icons.folder_outlined, size: 18),
                      label: const Text('Categorize'),
                    ),
                  ),
                  const SizedBox(width: Spacing.sm),
                  IconButton(
                    onPressed: _ignore,
                    icon: const Icon(Icons.block),
                    tooltip: 'Ignore',
                  ),
                ],
              ),
          ],
        ),
      ),
    );
  }

  static String _formatDate(DateTime date) {
    const months = [
      'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
      'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
    ];
    return '${date.day} ${months[date.month - 1]}';
  }

  Future<void> _review() async {
    final outcome = await showModalBottomSheet<_ReviewOutcome>(
      context: context,
      // The transfer body carries two account lists, which on a short phone is
      // taller than the default half-screen sheet allows.
      isScrollControlled: true,
      builder: (_) => _ReviewSheet(transaction: widget.transaction),
    );

    if (outcome == null || !mounted) return;

    setState(() => _busy = true);
    final messenger = ScaffoldMessenger.of(context);
    final actions = ref.read(transactionActionsProvider);

    try {
      switch (outcome.kind) {
        case _ReviewKind.expense:
          final envelope = outcome.envelope!;
          await actions.categorize(widget.transaction, envelope.id);
          messenger.showSnackBar(
            SnackBar(
              content: Text(
                'Moved to ${envelope.name}. '
                'Future imports will match automatically.',
              ),
            ),
          );
        case _ReviewKind.income:
          await actions.markAsIncome(widget.transaction);
          messenger.showSnackBar(
            const SnackBar(content: Text('Recorded as income.')),
          );
        case _ReviewKind.transfer:
          await actions.markAsTransfer(
            widget.transaction,
            fromAccountId: outcome.from!.id,
            toAccountId: outcome.to!.id,
          );
          messenger.showSnackBar(
            SnackBar(
              content: Text(
                'Moved to ${outcome.to!.displayName}. '
                'Transfers are not counted as spending.',
              ),
            ),
          );
      }
    } catch (error) {
      if (mounted) setState(() => _busy = false);
      messenger.showSnackBar(
        SnackBar(content: Text('Could not record: $error')),
      );
    }
  }

  Future<void> _ignore() async {
    setState(() => _busy = true);
    final messenger = ScaffoldMessenger.of(context);

    try {
      await ref.read(transactionActionsProvider).ignore(widget.transaction.id);
    } catch (error) {
      if (mounted) setState(() => _busy = false);
      messenger.showSnackBar(
        SnackBar(content: Text('Could not ignore transaction: $error')),
      );
    }
  }
}

/// Asks how one reviewed row should be recorded, and gathers whatever that
/// answer needs.
///
/// One sheet rather than a chain of them: the answer decides which follow-up
/// question exists at all, and a user who picks Transfer and then realises the
/// row was an ordinary purchase can change their mind without backing out
/// through anything.
class _ReviewSheet extends ConsumerStatefulWidget {
  final Transaction transaction;

  const _ReviewSheet({required this.transaction});

  @override
  ConsumerState<_ReviewSheet> createState() => _ReviewSheetState();
}

class _ReviewSheetState extends ConsumerState<_ReviewSheet> {
  _ReviewKind _kind = _ReviewKind.expense;
  AccountId? _from;
  AccountId? _to;

  @override
  void initState() {
    super.initState();
    // The row already knows which account the money left — it is what the bank
    // message named — and a transfer is stored from that account's point of
    // view. Starting there leaves the user with one question to answer instead
    // of two, and re-stating a fact the import already established is how a
    // wrong source gets picked.
    _from = widget.transaction.accountId;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return SafeArea(
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.all(Spacing.md),
              child: Text(
                'How should this be recorded?',
                style: theme.textTheme.titleMedium,
              ),
            ),
            Padding(
              padding:
                  const EdgeInsets.symmetric(horizontal: Spacing.md),
              child: SegmentedButton<_ReviewKind>(
                key: reviewKindSelectorKey,
                // Three segments on a phone is already tight; the check mark
                // would push the labels to wrap.
                showSelectedIcon: false,
                segments: [
                  for (final kind in _ReviewKind.values)
                    ButtonSegment<_ReviewKind>(
                      value: kind,
                      label: Text(kind.label),
                    ),
                ],
                selected: {_kind},
                onSelectionChanged: (selection) =>
                    setState(() => _kind = selection.first),
              ),
            ),
            const SizedBox(height: Spacing.sm),
            switch (_kind) {
              _ReviewKind.expense => _buildExpense(theme),
              _ReviewKind.income => _buildIncome(theme),
              _ReviewKind.transfer => _buildTransfer(theme),
            },
            const SizedBox(height: Spacing.lg),
          ],
        ),
      ),
    );
  }

  /// The envelopes this row may be filed in.
  ///
  /// Keyed on the *transaction's* date, not on today. The inbox is where an
  /// imported message is categorized, and a first sweep imports ninety days of
  /// them, so "today's envelopes" was routinely the wrong month's - and
  /// `EnvelopeSpendSync` would not count the row against them, leaving the
  /// choice a silent no-op. See `envelope_period_scope.dart`.
  Widget _buildExpense(ThemeData theme) {
    final envelopesAsync = ref.watch(
      envelopesForDateProvider(widget.transaction.transactionDate),
    );

    return envelopesAsync.when(
      data: (envelopes) {
        if (envelopes.isEmpty) {
          return _note(
            theme,
            'No envelopes cover this date. It falls outside every budget '
            'period you have, so there is nothing to file it against.',
          );
        }
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final envelope in envelopes)
              ListTile(
                leading: Icon(envelopeIconData(envelope.icon)),
                title: Text(envelope.name),
                subtitle:
                    Text('Remaining ${envelope.availableAmount.format()}'),
                onTap: () => Navigator.of(context)
                    .pop(_ReviewOutcome.expense(envelope)),
              ),
          ],
        );
      },
      loading: () => const _SheetSpinner(),
      error: (error, _) => _note(theme, 'Could not load envelopes: $error'),
    );
  }

  Widget _buildIncome(ThemeData theme) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _note(
          theme,
          'Money arriving from outside your own accounts. '
          'It belongs to no envelope.',
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: Spacing.md),
          child: FilledButton(
            key: reviewIncomeSaveKey,
            onPressed: () =>
                Navigator.of(context).pop(const _ReviewOutcome.income()),
            child: const Text('Record as income'),
          ),
        ),
      ],
    );
  }

  Widget _buildTransfer(ThemeData theme) {
    final accountsAsync = ref.watch(activeAccountsProvider);

    return accountsAsync.when(
      data: (accounts) {
        if (accounts.length < 2) {
          return _note(
            theme,
            'A transfer needs a second account of your own to move money into.',
          );
        }

        // The source is removed from the destinations rather than rejected
        // after the fact: an account cannot receive money from itself, so that
        // pair is never on offer to begin with. Every other account the user
        // owns stays — a credit card included, because paying one is the case
        // this exists for, and a different bank included, because a CIB
        // current account settling a QNB card is an ordinary Tuesday.
        final destinations =
            accounts.where((account) => account.id != _from).toList();
        final from = _from;
        final to = _to;

        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _sectionLabel(theme, 'From'),
            for (final account in accounts)
              _accountTile(
                key: reviewTransferFromOptionKey(account.id),
                account: account,
                selected: account.id == from,
                onTap: () => setState(() {
                  _from = account.id;
                  // The destination cannot stay where the source has just
                  // moved to.
                  if (_to == account.id) _to = null;
                }),
              ),
            const Divider(height: Spacing.lg),
            _sectionLabel(theme, 'To'),
            for (final account in destinations)
              _accountTile(
                key: reviewTransferToOptionKey(account.id),
                account: account,
                selected: account.id == to,
                onTap: () => setState(() => _to = account.id),
              ),
            const SizedBox(height: Spacing.md),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: Spacing.md),
              child: FilledButton(
                key: reviewTransferSaveKey,
                onPressed: (from == null || to == null)
                    ? null
                    : () => Navigator.of(context).pop(
                          _ReviewOutcome.transfer(
                            from: accounts
                                .firstWhere((account) => account.id == from),
                            to: destinations
                                .firstWhere((account) => account.id == to),
                          ),
                        ),
                child: const Text('Record transfer'),
              ),
            ),
          ],
        );
      },
      loading: () => const _SheetSpinner(),
      error: (error, _) => _note(theme, 'Could not load accounts: $error'),
    );
  }

  Widget _accountTile({
    required Key key,
    required Account account,
    required bool selected,
    required VoidCallback onTap,
  }) {
    return ListTile(
      key: key,
      selected: selected,
      leading: Icon(
        account.accountClass.isLiability
            ? Icons.credit_card
            : Icons.account_balance_outlined,
      ),
      title: Text(account.displayName),
      // What the account *is*, spelled out, because the choice that matters
      // here is between money the user holds and money they owe.
      subtitle: Text(
        account.accountClass.isLiability ? 'Card balance owed' : 'Money held',
      ),
      trailing: selected ? const Icon(Icons.check) : null,
      onTap: onTap,
    );
  }

  Widget _sectionLabel(ThemeData theme, String text) {
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: Spacing.md,
        vertical: Spacing.xs,
      ),
      child: Text(
        text,
        style: theme.textTheme.labelLarge?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }

  Widget _note(ThemeData theme, String text) {
    return Padding(
      padding: const EdgeInsets.all(Spacing.md),
      child: Text(
        text,
        style: theme.textTheme.bodyMedium?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }
}

class _SheetSpinner extends StatelessWidget {
  const _SheetSpinner();

  @override
  Widget build(BuildContext context) {
    return const Padding(
      padding: EdgeInsets.all(Spacing.xxl),
      child: Center(child: CircularProgressIndicator()),
    );
  }
}

class _AllReviewedState extends StatelessWidget {
  const _AllReviewedState();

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
              Icons.check_circle_outline,
              size: 64,
              color: theme.colorScheme.primary,
            ),
            const SizedBox(height: Spacing.lg),
            Text(
              'Nothing to review',
              style: theme.textTheme.titleMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: Spacing.sm),
            Text(
              'Imported transactions that need a category will appear here',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.outline,
              ),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }
}
