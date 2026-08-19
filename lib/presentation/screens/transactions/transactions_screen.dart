import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../application/providers/providers.dart';
import '../../../core/theme/spacing.dart';
import '../../../domain/entities/transaction.dart';
import '../../../domain/enums/transaction_status.dart';
import '../../widgets/transaction_tile.dart';
import 'transaction_form_screen.dart';

/// Transactions list screen with search and status filtering.
class TransactionsScreen extends ConsumerStatefulWidget {
  const TransactionsScreen({super.key});

  @override
  ConsumerState<TransactionsScreen> createState() => _TransactionsScreenState();
}

class _TransactionsScreenState extends ConsumerState<TransactionsScreen> {
  final _searchController = TextEditingController();
  bool _searching = false;
  String _query = '';
  TransactionStatus? _statusFilter;

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final transactionsAsync = ref.watch(recentTransactionsProvider);

    return Scaffold(
      appBar: AppBar(
        title: _searching
            ? TextField(
                controller: _searchController,
                autofocus: true,
                decoration: const InputDecoration(
                  hintText: 'Search merchant or note',
                  border: InputBorder.none,
                ),
                onChanged: (value) => setState(() => _query = value),
              )
            : const Text('Transactions'),
        actions: [
          IconButton(
            icon: Icon(_searching ? Icons.close : Icons.search),
            tooltip: _searching ? 'Close search' : 'Search',
            onPressed: () {
              setState(() {
                _searching = !_searching;
                if (!_searching) {
                  _searchController.clear();
                  _query = '';
                }
              });
            },
          ),
          IconButton(
            icon: Icon(
              _statusFilter == null ? Icons.filter_list : Icons.filter_alt,
            ),
            tooltip: 'Filter',
            onPressed: _pickFilter,
          ),
        ],
      ),
      body: transactionsAsync.when(
        data: (transactions) {
          final visible = _applyFilters(transactions);

          if (transactions.isEmpty) {
            return const _EmptyTransactionsState();
          }
          if (visible.isEmpty) {
            return _NoMatchesState(
              onClear: () => setState(() {
                _statusFilter = null;
                _query = '';
                _searchController.clear();
                _searching = false;
              }),
            );
          }

          final grouped = _groupByDate(visible);

          return Column(
            children: [
              if (_statusFilter != null)
                _FilterChipBar(
                  status: _statusFilter!,
                  onCleared: () => setState(() => _statusFilter = null),
                ),
              Expanded(
                child: ListView.builder(
                  padding: const EdgeInsets.only(bottom: 100),
                  itemCount: grouped.length,
                  itemBuilder: (context, index) {
                    final entry = grouped.entries.elementAt(index);
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Padding(
                          padding: const EdgeInsets.fromLTRB(
                            Spacing.screenPadding,
                            Spacing.lg,
                            Spacing.screenPadding,
                            Spacing.sm,
                          ),
                          child: Text(
                            entry.key,
                            style: theme.textTheme.titleSmall?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                        ...entry.value.map(
                          (transaction) => TransactionTile(
                            transaction: transaction,
                            onTap: () => _openTransaction(transaction),
                          ),
                        ),
                      ],
                    );
                  },
                ),
              ),
            ],
          );
        },
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (error, _) => Center(
          child: Padding(
            padding: const EdgeInsets.all(Spacing.screenPadding),
            child: Text('Error loading transactions: $error'),
          ),
        ),
      ),
    );
  }

  /// Applies the search text and status filter to the loaded list.
  List<Transaction> _applyFilters(List<Transaction> transactions) {
    final query = _query.trim().toLowerCase();

    return transactions.where((transaction) {
      if (_statusFilter != null && transaction.status != _statusFilter) {
        return false;
      }
      if (query.isEmpty) return true;

      final haystack = [
        transaction.merchantNormalized,
        transaction.merchantRaw,
        transaction.notes,
        transaction.transactionType.displayName,
      ].whereType<String>().join(' ').toLowerCase();

      return haystack.contains(query);
    }).toList();
  }

  Future<void> _openTransaction(Transaction transaction) async {
    await Navigator.of(context).push<Object?>(
      MaterialPageRoute(
        builder: (_) => TransactionFormScreen(
          kind: TransactionFormKind.forTransaction(transaction),
          transaction: transaction,
        ),
      ),
    );
    // The action layer already refreshed the providers; nothing to do here.
  }

  Future<void> _pickFilter() async {
    final selected = await showModalBottomSheet<Object?>(
      context: context,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: Spacing.md),
            ListTile(
              leading: const Icon(Icons.clear_all),
              title: const Text('All transactions'),
              selected: _statusFilter == null,
              onTap: () => Navigator.of(sheetContext).pop('all'),
            ),
            ...TransactionStatus.values.map(
              (status) => ListTile(
                leading: Icon(_statusIcon(status)),
                title: Text(status.displayName),
                selected: _statusFilter == status,
                onTap: () => Navigator.of(sheetContext).pop(status),
              ),
            ),
            const SizedBox(height: Spacing.md),
          ],
        ),
      ),
    );

    if (selected == null) return;
    setState(() {
      _statusFilter = selected is TransactionStatus ? selected : null;
    });
  }

  static IconData _statusIcon(TransactionStatus status) {
    switch (status) {
      case TransactionStatus.confirmed:
        return Icons.check_circle_outline;
      case TransactionStatus.needsReview:
        return Icons.pending_outlined;
      case TransactionStatus.ignored:
        return Icons.cancel_outlined;
    }
  }

  Map<String, List<Transaction>> _groupByDate(List<Transaction> transactions) {
    final grouped = <String, List<Transaction>>{};
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final yesterday = today.subtract(const Duration(days: 1));

    for (final transaction in transactions) {
      final date = DateTime(
        transaction.transactionDate.year,
        transaction.transactionDate.month,
        transaction.transactionDate.day,
      );

      String key;
      if (date == today) {
        key = 'Today';
      } else if (date == yesterday) {
        key = 'Yesterday';
      } else {
        key = '${_monthName(date.month)} ${date.day}';
      }

      grouped.putIfAbsent(key, () => []).add(transaction);
    }

    return grouped;
  }

  static String _monthName(int month) {
    const months = [
      'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
      'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'
    ];
    return months[month - 1];
  }
}

class _FilterChipBar extends StatelessWidget {
  final TransactionStatus status;
  final VoidCallback onCleared;

  const _FilterChipBar({required this.status, required this.onCleared});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: Spacing.screenPadding,
        vertical: Spacing.sm,
      ),
      child: Align(
        alignment: Alignment.centerLeft,
        child: InputChip(
          label: Text(status.displayName),
          onDeleted: onCleared,
        ),
      ),
    );
  }
}

class _NoMatchesState extends StatelessWidget {
  final VoidCallback onClear;

  const _NoMatchesState({required this.onClear});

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
              Icons.search_off,
              size: 56,
              color: theme.colorScheme.outline,
            ),
            const SizedBox(height: Spacing.lg),
            Text(
              'No matching transactions',
              style: theme.textTheme.titleMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: Spacing.lg),
            TextButton(
              onPressed: onClear,
              child: const Text('Clear search and filters'),
            ),
          ],
        ),
      ),
    );
  }
}

class _EmptyTransactionsState extends StatelessWidget {
  const _EmptyTransactionsState();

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
              Icons.receipt_long_outlined,
              size: 64,
              color: theme.colorScheme.outline,
            ),
            const SizedBox(height: Spacing.lg),
            Text(
              'No transactions yet',
              style: theme.textTheme.titleMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: Spacing.sm),
            Text(
              'Add one with the + button, or import your bank messages',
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
