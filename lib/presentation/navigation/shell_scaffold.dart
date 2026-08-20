import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';

import '../../core/theme/colors.dart';
import 'app_router.dart';

/// Shell scaffold with bottom navigation.
class ShellScaffold extends StatefulWidget {
  final Widget child;

  const ShellScaffold({super.key, required this.child});

  @override
  State<ShellScaffold> createState() => _ShellScaffoldState();
}

class _ShellScaffoldState extends State<ShellScaffold> {
  /// How long a first back press stays "armed" before it is forgotten.
  static const Duration _exitWindow = Duration(seconds: 2);

  /// Runs out [_exitWindow] after a first back press on Home.
  ///
  /// A timer rather than a stored `DateTime.now()`, and the reason is
  /// testability as much as taste: `DateTime.now()` reads the wall clock, which
  /// `tester.pump(Duration)` does not advance, so the expiry could not be
  /// tested at all -- a test would press back twice, find only milliseconds of
  /// real time between them, and exit the app while claiming to prove the
  /// opposite. A timer moves with the test clock.
  Timer? _exitTimer;

  /// Whether a back press is armed, i.e. a second one would exit.
  bool get _armed => _exitTimer?.isActive ?? false;

  @override
  void dispose() {
    _exitTimer?.cancel();
    super.dispose();
  }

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

  /// Handles a system back gesture that would otherwise leave the app.
  ///
  /// The shell is the root route, so on any tab there is nothing to pop and
  /// Android takes the swipe as "close Spendora". Coming back in is not free:
  /// the encrypted database is reopened and, with biometric lock on, the user
  /// authenticates again -- a steep price for a gesture that on every other
  /// screen just means "back a bit".
  ///
  /// So back means up, then out. From any tab it returns to Home, which is
  /// where the gesture is genuinely going. Only from Home does it exit, and
  /// only on a second press within [_exitWindow], with a hint in between so the
  /// first press explains the second rather than doing nothing.
  void _handleBack(BuildContext context, String location) {
    if (location != AppRoutes.home) {
      _exitTimer?.cancel();
      context.go(AppRoutes.home);
      return;
    }

    if (_armed) {
      // Pops the whole app rather than the route: nothing above this is ours.
      SystemNavigator.pop();
      return;
    }

    _exitTimer?.cancel();
    _exitTimer = Timer(_exitWindow, () {});
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        const SnackBar(
          content: Text('Press back again to exit'),
          duration: _exitWindow,
        ),
      );
  }

  @override
  Widget build(BuildContext context) {
    final location = GoRouterState.of(context).uri.path;
    final showFab = _fabRoutes.contains(location);

    return PopScope(
      // Always false: every exit from here is decided by _handleBack, including
      // the real one, so the framework must never pop this route on its own.
      canPop: false,
      onPopInvokedWithResult: (bool didPop, Object? result) {
        if (didPop) return;
        _handleBack(context, location);
      },
      child: Scaffold(
        body: widget.child,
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
      ),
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

  // No text-scale clamp here on purpose. NavigationBar already wraps its own
  // labels in MediaQuery.withClampedTextScaling(maxScaleFactor:
  // _kMaxLabelTextScaleFactor), so an app-level clamp is dead code -- one was
  // added here and changed nothing measurable, which is how it was found.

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
          // 'Transactions' does not fit, and no amount of type tuning makes
          // it. Five destinations split a 360dp phone into 72dp each; the
          // word needs about 70dp at 12sp, so it wrapped to two lines at the
          // default font scale and three at a raised one. The screen it
          // opens is still called Transactions -- this is the label, not the
          // name.
          label: 'Activity',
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
          Text('Add Transaction', style: theme.textTheme.titleLarge),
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
