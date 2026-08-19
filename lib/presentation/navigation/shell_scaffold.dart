import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../core/theme/colors.dart';
import 'app_router.dart';

/// Shell scaffold with bottom navigation.
class ShellScaffold extends StatelessWidget {
  final Widget child;

  const ShellScaffold({
    super.key,
    required this.child,
  });

  /// Tabs where adding a transaction is a sensible next action.
  ///
  /// Settings and Insights are excluded: a global add button reads as noise on
  /// a preferences list and a report, and those are the two screens where it
  /// sat on top of trailing chevrons and chart labels.
  static const _fabRoutes = <String>[
    AppRoutes.home,
    AppRoutes.transactions,
    AppRoutes.envelopes,
  ];

  @override
  Widget build(BuildContext context) {
    final location = GoRouterState.of(context).uri.path;
    final showFab = _fabRoutes.contains(location);

    return Scaffold(
      body: child,
      bottomNavigationBar: const _BottomNavBar(),
      // endFloat, not centerDocked: centerDocked is for a BottomAppBar notch,
      // and a Material 3 NavigationBar has none — the button just sat on top
      // of the bar, covering the middle. A floating button clear of the bar
      // also frees the slot that was being wasted on a dummy destination.
      floatingActionButton: showFab
          ? FloatingActionButton(
              onPressed: () => _showAddTransactionSheet(context),
              tooltip: 'Add transaction',
              child: const Icon(Icons.add),
            )
          : null,
      floatingActionButtonLocation: FloatingActionButtonLocation.endFloat,
    );
  }

  void _showAddTransactionSheet(BuildContext context) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (context) => const _QuickAddSheet(),
    );
  }
}

class _BottomNavBar extends StatelessWidget {
  const _BottomNavBar();

  @override
  Widget build(BuildContext context) {
    final location = GoRouterState.of(context).uri.path;

    return NavigationBar(
      selectedIndex: _getSelectedIndex(location),
      onDestinationSelected: (index) => _onItemTapped(context, index),
      destinations: const [
        NavigationDestination(
          icon: Icon(Icons.home_outlined),
          selectedIcon: Icon(Icons.home),
          label: 'Home',
        ),
        NavigationDestination(
          icon: Icon(Icons.receipt_long_outlined),
          selectedIcon: Icon(Icons.receipt_long),
          label: 'Transactions',
        ),
        NavigationDestination(
          icon: Icon(Icons.account_balance_wallet_outlined),
          selectedIcon: Icon(Icons.account_balance_wallet),
          label: 'Envelopes',
        ),
        NavigationDestination(
          icon: Icon(Icons.insights_outlined),
          selectedIcon: Icon(Icons.insights),
          label: 'Insights',
        ),
        NavigationDestination(
          icon: Icon(Icons.settings_outlined),
          selectedIcon: Icon(Icons.settings),
          label: 'Settings',
        ),
      ],
    );
  }

  /// Routes in the same order as [destinations], so the index mapping stays
  /// obvious instead of skipping over a placeholder slot.
  static const _destinationRoutes = <String>[
    AppRoutes.home,
    AppRoutes.transactions,
    AppRoutes.envelopes,
    AppRoutes.insights,
    AppRoutes.settings,
  ];

  int _getSelectedIndex(String location) {
    // Checked longest-first so '/transactions/review' does not fall through to
    // a shorter prefix, and '/' only matches when nothing else does.
    for (var index = _destinationRoutes.length - 1; index > 0; index--) {
      if (location.startsWith(_destinationRoutes[index])) return index;
    }
    return 0; // Home
  }

  void _onItemTapped(BuildContext context, int index) {
    context.go(_destinationRoutes[index]);
  }
}

class _QuickAddSheet extends StatelessWidget {
  const _QuickAddSheet();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Padding(
      padding: EdgeInsets.only(
        left: 16,
        right: 16,
        top: 16,
        bottom: MediaQuery.of(context).viewInsets.bottom + 16,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 40,
            height: 4,
            decoration: BoxDecoration(
              color: theme.colorScheme.outlineVariant,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          const SizedBox(height: 24),
          Text(
            'Add Transaction',
            style: theme.textTheme.titleLarge,
          ),
          const SizedBox(height: 24),
          Row(
            children: [
              Expanded(
                child: _QuickAddButton(
                  icon: Icons.shopping_cart,
                  label: 'Expense',
                  color: AppColors.expense,
                  onTap: () {
                    Navigator.pop(context);
                    context.push('/transactions/add?kind=expense');
                  },
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: _QuickAddButton(
                  icon: Icons.payments,
                  label: 'Income',
                  color: AppColors.income,
                  onTap: () {
                    Navigator.pop(context);
                    context.push('/transactions/add?kind=income');
                  },
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: _QuickAddButton(
                  icon: Icons.local_atm,
                  label: 'ATM',
                  color: AppColors.transfer,
                  onTap: () {
                    Navigator.pop(context);
                    context.push('/transactions/add?kind=atm');
                  },
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: _QuickAddButton(
                  icon: Icons.swap_horiz,
                  label: 'Transfer',
                  color: AppColors.info,
                  onTap: () {
                    Navigator.pop(context);
                    context.push('/transactions/add?kind=transfer');
                  },
                ),
              ),
            ],
          ),
          const SizedBox(height: 24),
        ],
      ),
    );
  }
}

class _QuickAddButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color color;
  final VoidCallback onTap;

  const _QuickAddButton({
    required this.icon,
    required this.label,
    required this.color,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 20),
        decoration: BoxDecoration(
          color: color.withOpacity(0.1),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: color.withOpacity(0.3)),
        ),
        child: Column(
          children: [
            Icon(icon, color: color, size: 28),
            const SizedBox(height: 8),
            Text(
              label,
              style: theme.textTheme.labelLarge?.copyWith(
                color: color,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
