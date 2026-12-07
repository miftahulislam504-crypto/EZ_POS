import 'package:flutter/material.dart';

import '../../core/models/app_user.dart';
import '../../core/widgets/surfaces.dart';

enum AppGroup {
  daily('Daily'),
  stock('Stock'),
  people('People'),
  sales('Sales tools'),
  business('Business');

  const AppGroup(this.label);

  final String label;
}

/// One screen the person can jump to from the desktop navigation or the command centre.
@immutable
class AppEntry {
  const AppEntry(this.label, this.hint, this.icon, this.path, this.group, {this.tone = Tone.brand, this.words = ''});

  final String label;
  final String hint;
  final IconData icon;
  final String path;
  final AppGroup group;
  final Tone tone;

  /// Extra search words that are not in the label or hint.
  final String words;

  /// Every word typed must appear somewhere in the label, hint or search words.
  bool matches(String query) {
    final hay = '$label $hint $words'.toLowerCase();
    final tokens = query.toLowerCase().split(RegExp(r'\s+')).where((t) => t.isNotEmpty);
    return tokens.every((t) => hay.contains(t));
  }
}

/// Every screen the signed-in person is allowed to open, using the same permission checks as the phone menu.
List<AppEntry> appDirectory(AppUser u) {
  final all = <(bool, AppEntry)>[
    // Daily
    (u.can(Perm.dashboardView), const AppEntry('Home', 'Sales, dues and stock at a glance', Icons.space_dashboard_rounded, '/dashboard', AppGroup.daily, words: 'dashboard today')),
    (u.can(Perm.salesCreate), const AppEntry('POS', 'Scan, bill and collect', Icons.point_of_sale_rounded, '/pos', AppGroup.daily, words: 'point of sale billing checkout new sale')),
    (
      u.canAny([Perm.salesView, Perm.purchasesView, Perm.customersView, Perm.suppliersView]),
      const AppEntry('Transactions', 'Sales, purchases and payments', Icons.receipt_long_rounded, '/transactions', AppGroup.daily, tone: Tone.info, words: 'invoices bills history')
    ),
    (u.can(Perm.cashView), const AppEntry('Cash register', 'Shifts, day closing and accounts', Icons.account_balance_wallet_rounded, '/cash', AppGroup.daily, tone: Tone.success, words: 'shift drawer closing')),
    (u.can(Perm.installmentsView), const AppEntry('Installments', 'Plans, collection and reminders', Icons.event_repeat_rounded, '/installments', AppGroup.daily, words: 'emi due plan')),
    (u.can(Perm.expensesView), const AppEntry('Expenses', 'Rent, bills and salaries', Icons.payments_rounded, '/expenses', AppGroup.daily, tone: Tone.warning, words: 'cost spending')),

    // Stock
    (u.canAny([Perm.productsView, Perm.inventoryView]), const AppEntry('Inventory', 'Products, stock and valuation', Icons.inventory_2_rounded, '/inventory', AppGroup.stock, tone: Tone.info, words: 'products items catalog')),
    (u.can(Perm.transfersView), const AppEntry('Stock transfers', 'Move stock between locations', Icons.swap_horiz_rounded, '/inventory/transfers', AppGroup.stock, tone: Tone.info, words: 'branch warehouse')),
    (u.canAny([Perm.inventoryView, Perm.purchasesView]), const AppEntry('Reorder suggestions', 'What to buy, from sales speed and stock limits', Icons.shopping_cart_checkout_rounded, '/inventory/reorder', AppGroup.stock, tone: Tone.info, words: 'restock low')),
    (u.canAny([Perm.inventoryReserve, Perm.inventoryView]), const AppEntry('Reserved stock', 'Stock held for customers', Icons.bookmark_added_outlined, '/inventory/reservations', AppGroup.stock)),
    (u.can(Perm.purchasesView), const AppEntry('Purchase orders', 'Order from suppliers and receive goods', Icons.assignment_outlined, '/purchase-orders', AppGroup.stock, tone: Tone.info, words: 'po buy')),

    // People
    (u.can(Perm.customersView), const AppEntry('Customers', 'Profiles, dues and payments', Icons.people_alt_rounded, '/customers', AppGroup.people, words: 'ledger due')),
    (u.can(Perm.suppliersView), const AppEntry('Suppliers', 'Payables and purchases', Icons.local_shipping_rounded, '/suppliers', AppGroup.people, tone: Tone.info, words: 'vendor payable')),
    (u.can(Perm.crmView), const AppEntry('Customer insight', 'Segments, follow-ups and campaigns', Icons.insights_rounded, '/crm', AppGroup.people, words: 'crm birthday')),
    (
      u.canAny([Perm.commissionView, Perm.commissionManage, Perm.salesCreate]),
      const AppEntry('Sales commission', 'Earned, paid out and open', Icons.percent_rounded, '/commission', AppGroup.people, tone: Tone.success)
    ),
    (u.can(Perm.customersView), const AppEntry('Message log', 'Reminders and receipts sent to customers', Icons.mark_email_read_outlined, '/messages', AppGroup.people, words: 'sms email whatsapp')),

    // Sales tools
    (
      u.canAny([Perm.promotionsManage, Perm.loyaltyView, Perm.loyaltyManage, Perm.membershipManage, Perm.giftcardsView, Perm.giftcardsSell, Perm.pricelistsManage]),
      const AppEntry('Offers and loyalty', 'Promotions, points, gift cards, price lists', Icons.card_giftcard_rounded, '/programs', AppGroup.sales, words: 'discount membership coupon')
    ),
    (u.canAny([Perm.exchangesRequest, Perm.exchangesDecide]), const AppEntry('Exchange requests', 'Approve, receive and complete exchanges', Icons.sync_alt_rounded, '/exchanges', AppGroup.sales, tone: Tone.warning)),
    (u.can(Perm.serviceView), const AppEntry('Service and warranty', 'Repairs, warranty claims and look-up', Icons.build_circle_outlined, '/service', AppGroup.sales, tone: Tone.warning, words: 'repair')),
    (u.can(Perm.paylinksManage), const AppEntry('Online payment links', 'Links customers pay through', Icons.link_rounded, '/payment-links', AppGroup.sales, words: 'pay link bkash nagad')),

    // Business
    (u.can(Perm.reportsView), const AppEntry('Reports', 'Sales, profit, aging and analytics', Icons.bar_chart_rounded, '/reports', AppGroup.business, tone: Tone.success, words: 'profit analytics')),
    (true, const AppEntry('Approvals', 'Requests that need a manager', Icons.verified_outlined, '/approvals', AppGroup.business, tone: Tone.warning)),
    (u.canAny([Perm.bulkImport, Perm.dataExport]), const AppEntry('Import and export', 'Bring in data, export your own', Icons.import_export_rounded, '/data', AppGroup.business, tone: Tone.info, words: 'csv excel backup')),
    (u.canAny([Perm.activityView, Perm.usersManage]), const AppEntry('Activity log', 'Who did what and when', Icons.history_rounded, '/activity', AppGroup.business, tone: Tone.neutral, words: 'audit')),
    (true, const AppEntry('Notifications', 'Alerts about stock, dues and approvals', Icons.notifications_none_rounded, '/notifications', AppGroup.business, tone: Tone.info, words: 'alerts')),
    (true, const AppEntry('Settings', 'Business, team and printing', Icons.settings_rounded, '/settings', AppGroup.business, tone: Tone.neutral, words: 'team roles printer receipt branch')),
  ];
  return all.where((e) => e.$1).map((e) => e.$2).toList();
}

/// The entry that best matches [location]: the longest path that is the location or a parent of it.
/// '/inventory/transfers' picks Stock transfers, not Inventory.
String? currentEntryPath(List<AppEntry> entries, String location) {
  String? best;
  for (final e in entries) {
    final on = location == e.path || location.startsWith('${e.path}/');
    if (on && (best == null || e.path.length > best.length)) best = e.path;
  }
  return best;
}
