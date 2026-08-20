import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../application/providers/providers.dart';
import '../../../core/theme/spacing.dart';
import '../../../domain/entities/envelope.dart';
import '../../../domain/value_objects/entity_id.dart';
import '../../../domain/value_objects/money.dart';
import '../../widgets/envelope_icons.dart';
import '../../widgets/money_text.dart';
import '../../widgets/transaction_tile.dart';
import 'envelope_form_screen.dart';

/// Shows one envelope's budget and the transactions assigned to it.
class EnvelopeDetailScreen extends ConsumerWidget {
  final EnvelopeId envelopeId;

  const EnvelopeDetailScreen({super.key, required this.envelopeId});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final envelopeAsync = ref.watch(envelopeByIdProvider(envelopeId));

    return Scaffold(
      body: envelopeAsync.when(
        data: (envelope) {
          if (envelope == null) {
            return const _MissingEnvelope();
          }
          return _EnvelopeDetail(envelope: envelope);
        },
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (error, _) => Center(
          child: Padding(
            padding: const EdgeInsets.all(Spacing.screenPadding),
            child: Text('Could not load envelope: $error'),
          ),
        ),
      ),
    );
  }
}

class _MissingEnvelope extends StatelessWidget {
  const _MissingEnvelope();

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(),
      body: const Center(child: Text('This envelope no longer exists.')),
    );
  }
}

class _EnvelopeDetail extends ConsumerWidget {
  final Envelope envelope;

  const _EnvelopeDetail({required this.envelope});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final transactionsAsync =
        ref.watch(transactionsByEnvelopeProvider(envelope.id));

    return CustomScrollView(
      slivers: [
        SliverAppBar(
          pinned: true,
          title: Text(envelope.name),
          actions: [
            IconButton(
              icon: const Icon(Icons.edit_outlined),
              tooltip: 'Edit envelope',
              onPressed: () => _openEditor(context, ref),
            ),
          ],
        ),

        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.all(Spacing.screenPadding),
            child: _BudgetCard(envelope: envelope),
          ),
        ),

        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(
              Spacing.screenPadding,
              Spacing.md,
              Spacing.screenPadding,
              Spacing.sm,
            ),
            child: Text('Transactions', style: theme.textTheme.titleMedium),
          ),
        ),

        transactionsAsync.when(
          data: (transactions) {
            if (transactions.isEmpty) {
              return SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.all(Spacing.xl),
                  child: Center(
                    child: Text(
                      envelope.isSavings
                          ? 'Nothing paid into this goal yet'
                          : 'Nothing spent from this envelope yet',
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ),
              );
            }
            return SliverList(
              delegate: SliverChildBuilderDelegate(
                (context, index) => TransactionTile(
                  transaction: transactions[index],
                  showDate: true,
                ),
                childCount: transactions.length,
              ),
            );
          },
          loading: () => const SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.all(Spacing.xl),
              child: Center(child: CircularProgressIndicator()),
            ),
          ),
          error: (error, _) => SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.all(Spacing.screenPadding),
              child: Text('Could not load transactions: $error'),
            ),
          ),
        ),

        const SliverToBoxAdapter(child: SizedBox(height: 100)),
      ],
    );
  }

  Future<void> _openEditor(BuildContext context, WidgetRef ref) async {
    final navigator = Navigator.of(context);

    final result = await navigator.push<Object?>(
      MaterialPageRoute(
        builder: (_) => EnvelopeFormScreen(envelope: envelope),
      ),
    );

    // The envelope is gone — don't leave a detail screen for it on the stack.
    if (envelopeWasArchived(result) && navigator.canPop()) {
      navigator.pop();
      return;
    }

    ref.invalidate(envelopeByIdProvider(envelope.id));
  }
}

/// The envelope's headline figures.
///
/// Two readings of the same row. A spending envelope shows what is left of its
/// budget and how much of it has gone. A savings envelope shows what has been
/// put by and how close that is to the goal - counting *up*, so a full bar is
/// the goal met rather than an overspend, and is never painted in the error
/// colour.
class _BudgetCard extends StatelessWidget {
  final Envelope envelope;

  const _BudgetCard({required this.envelope});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final savings = envelope.isSavings;
    // Only a spending envelope can be overspent.
    final overspent = !savings && envelope.isOverspent;
    final goalReached = envelope.isGoalReached;
    final percentage =
        savings ? envelope.goalPercentage : envelope.usedPercentage;
    final progress = (percentage / 100).clamp(0.0, 1.0);

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(Spacing.lg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 48,
                  height: 48,
                  decoration: BoxDecoration(
                    color: theme.colorScheme.primaryContainer,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Icon(
                    envelopeIconData(envelope.icon),
                    color: theme.colorScheme.onPrimaryContainer,
                  ),
                ),
                const SizedBox(width: Spacing.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        savings ? 'Saved' : 'Remaining',
                        style: theme.textTheme.bodySmall,
                      ),
                      MoneyText(
                        money: savings
                            ? envelope.savedAmount
                            : envelope.availableAmount,
                        style: theme.textTheme.headlineSmall,
                        colorize: overspent,
                      ),
                    ],
                  ),
                ),
                Text(
                  '${percentage.round()}%',
                  style: theme.textTheme.titleMedium?.copyWith(
                    color: overspent ? theme.colorScheme.error : null,
                  ),
                ),
              ],
            ),
            const SizedBox(height: Spacing.lg),

            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                value: progress,
                minHeight: 8,
                color: overspent ? theme.colorScheme.error : null,
              ),
            ),
            const SizedBox(height: Spacing.lg),

            if (savings)
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  _Figure(label: 'Saved', money: envelope.savedAmount),
                  _Figure(
                    label: 'Goal',
                    money:
                        envelope.targetAmount ?? Money.zero(envelope.currency),
                  ),
                  _Figure(
                    label: goalReached ? 'Reached' : 'To go',
                    money: envelope.remainingToGoal,
                  ),
                ],
              )
            else
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  _Figure(label: 'Allocated', money: envelope.allocatedAmount),
                  _Figure(label: 'Spent', money: envelope.spentAmount),
                  _Figure(
                    label: 'Rollover',
                    money: envelope.rolloverAmount,
                  ),
                ],
              ),
            const SizedBox(height: Spacing.md),
            Text(
              savings
                  ? (goalReached
                      ? 'Goal reached — the money stays here until you need it'
                      : 'Money you put aside here stays until you need it')
                  : 'Rollover: ${envelope.rolloverMode.displayName}',
              style: theme.textTheme.bodySmall?.copyWith(
                color: goalReached
                    ? theme.colorScheme.primary
                    : theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Figure extends StatelessWidget {
  final String label;
  final Money money;

  const _Figure({required this.label, required this.money});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 2),
        MoneyText(money: money, style: theme.textTheme.titleSmall),
      ],
    );
  }
}
