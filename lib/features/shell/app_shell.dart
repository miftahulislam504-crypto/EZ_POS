import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/data/providers.dart';
import '../../core/models/app_user.dart';
import '../../core/theme/app_colors.dart';
import '../../core/widgets/layout.dart';
import '../activity/activity_data.dart';
import '../expenses/recurring_expenses_page.dart';
import '../sync/offline_banner.dart';
import 'desktop_frame.dart';

class _Dest {
  const _Dest(this.label, this.icon, this.selectedIcon, this.path, this.allowed, {this.mobile = false});

  final String label;
  final IconData icon;
  final IconData selectedIcon;
  final String path;
  final bool Function(AppUser) allowed;
  final bool mobile;
}

final _destinations = <_Dest>[
  _Dest('Home', Icons.space_dashboard_outlined, Icons.space_dashboard_rounded, '/dashboard', (u) => u.can(Perm.dashboardView), mobile: true),
  _Dest('POS', Icons.point_of_sale_outlined, Icons.point_of_sale_rounded, '/pos', (u) => u.can(Perm.salesCreate), mobile: true),
  _Dest('Transactions', Icons.receipt_long_outlined, Icons.receipt_long_rounded, '/transactions',
      (u) => u.canAny([Perm.salesView, Perm.purchasesView, Perm.customersView, Perm.suppliersView]), mobile: true),
  _Dest('Inventory', Icons.inventory_2_outlined, Icons.inventory_2_rounded, '/inventory', (u) => u.canAny([Perm.productsView, Perm.inventoryView]), mobile: true),
  _Dest('Installments', Icons.event_repeat_outlined, Icons.event_repeat_rounded, '/installments', (u) => u.can(Perm.installmentsView)),
  _Dest('Cash', Icons.account_balance_wallet_outlined, Icons.account_balance_wallet_rounded, '/cash', (u) => u.can(Perm.cashView)),
  _Dest('Customers', Icons.people_alt_outlined, Icons.people_alt_rounded, '/customers', (u) => u.can(Perm.customersView)),
  _Dest('Suppliers', Icons.local_shipping_outlined, Icons.local_shipping_rounded, '/suppliers', (u) => u.can(Perm.suppliersView)),
  _Dest('Expenses', Icons.payments_outlined, Icons.payments_rounded, '/expenses', (u) => u.can(Perm.expensesView)),
  _Dest('Reports', Icons.bar_chart_outlined, Icons.bar_chart_rounded, '/reports', (u) => u.can(Perm.reportsView)),
  _Dest('Settings', Icons.settings_outlined, Icons.settings_rounded, '/settings', (u) => true),
];

class AppShell extends ConsumerWidget {
  const AppShell({super.key, required this.location, required this.child});

  final String location;
  final Widget child;

  bool _active(String path) => location == path || location.startsWith('$path/');

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final user = ref.watch(currentUserProvider);
    ref.watch(sessionLogProvider);
    ref.watch(autoPostRecurringProvider);
    final wide = Breakpoints.isWide(context);

    if (wide) {
      return Scaffold(
        backgroundColor: Colors.transparent,
        body: DesktopFrame(user: user, location: location, child: child),
      );
    }

    final mobile = <_Dest>[..._destinations.where((d) => d.mobile && d.allowed(user)), _Dest('More', Icons.grid_view_outlined, Icons.grid_view_rounded, '/more', (_) => true)];
    var index = mobile.indexWhere((d) => d.path != '/more' && _active(d.path));
    if (index < 0) index = mobile.length - 1;

    return Scaffold(
      body: child,
      bottomNavigationBar: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const OfflineBanner(),
          Container(
        decoration: BoxDecoration(border: Border(top: BorderSide(color: context.colors.border))),
        child: NavigationBar(
          selectedIndex: index,
          labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
          onDestinationSelected: (i) => context.go(mobile[i].path),
          destinations: [
            for (final d in mobile) NavigationDestination(icon: Icon(d.icon), selectedIcon: Icon(d.selectedIcon), label: d.label),
          ],
        ),
      ),
        ],
      ),
    );
  }
}
