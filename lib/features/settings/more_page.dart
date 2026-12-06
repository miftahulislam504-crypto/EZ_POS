import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/data/providers.dart';
import '../../core/models/app_user.dart';
import '../../core/theme/app_colors.dart';
import '../../core/widgets/branch_switcher.dart';
import '../../core/widgets/layout.dart';
import '../../core/widgets/surfaces.dart';

class MorePage extends ConsumerWidget {
  const MorePage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final user = ref.watch(currentUserProvider);
    final c = context.colors;
    final items = <(IconData, String, String, String, bool, Tone)>[
      (Icons.event_repeat_rounded, 'Installments', 'Plans, collection and reminders', '/installments', user.can(Perm.installmentsView), Tone.brand),
      (Icons.account_balance_wallet_outlined, 'Cash register', 'Shifts, day closing and accounts', '/cash', user.can(Perm.cashView), Tone.success),
      (Icons.swap_horiz_rounded, 'Stock transfers', 'Move stock between locations', '/inventory/transfers', user.can(Perm.transfersView), Tone.info),
      (Icons.people_alt_outlined, 'Customers', 'Profiles, dues and payments', '/customers', user.can(Perm.customersView), Tone.brand),
      (Icons.local_shipping_outlined, 'Suppliers', 'Payables and purchases', '/suppliers', user.can(Perm.suppliersView), Tone.info),
      (Icons.insights_outlined, 'Customer insight', 'Segments, follow-ups, birthdays and campaigns', '/crm', user.can(Perm.crmView), Tone.brand),
      (Icons.card_giftcard_rounded, 'Offers and loyalty', 'Promotions, points, membership, gift cards, price lists', '/programs', user.canAny([Perm.promotionsManage, Perm.loyaltyView, Perm.loyaltyManage, Perm.membershipManage, Perm.giftcardsView, Perm.giftcardsSell, Perm.pricelistsManage]), Tone.brand),
      (Icons.receipt_long_outlined, 'Purchase orders', 'Order from suppliers and receive goods', '/purchase-orders', user.can(Perm.purchasesView), Tone.info),
      (Icons.shopping_cart_checkout_rounded, 'Reorder suggestions', 'What to buy, from sales speed and stock limits', '/inventory/reorder', user.canAny([Perm.inventoryView, Perm.purchasesView]), Tone.info),
      (Icons.bookmark_added_outlined, 'Reserved stock', 'Stock held for customers', '/inventory/reservations', user.canAny([Perm.inventoryReserve, Perm.inventoryView]), Tone.brand),
      (Icons.percent_rounded, 'Sales commission', 'Earned, paid out and open', '/commission', user.canAny([Perm.commissionView, Perm.commissionManage, Perm.salesCreate]), Tone.success),
      (Icons.link_rounded, 'Online payment links', 'Links customers pay through, and payments to confirm', '/payment-links', user.can(Perm.paylinksManage), Tone.brand),
      (Icons.build_circle_outlined, 'Service and warranty', 'Repairs, warranty claims and look-up', '/service', user.can(Perm.serviceView), Tone.warning),
      (Icons.swap_horiz_rounded, 'Exchange requests', 'Approve, receive, inspect and complete exchanges', '/exchanges', user.canAny([Perm.exchangesRequest, Perm.exchangesDecide]), Tone.warning),
      (Icons.receipt_long_outlined, 'Expenses', 'Rent, bills, salaries', '/expenses', user.can(Perm.expensesView), Tone.warning),
      (Icons.bar_chart_rounded, 'Reports', 'Sales, profit, aging and analytics', '/reports/all', user.can(Perm.reportsView), Tone.success),
      (Icons.verified_outlined, 'Approvals', 'Requests that need a manager', '/approvals', true, Tone.warning),
      (Icons.import_export_rounded, 'Import and export', 'Bring in products and customers, export your data', '/data', user.canAny([Perm.bulkImport, Perm.dataExport]), Tone.info),
      (Icons.history_rounded, 'Activity log', 'Who did what and when', '/activity', user.canAny([Perm.activityView, Perm.usersManage]), Tone.neutral),
      (Icons.notifications_none_rounded, 'Notifications', 'Alerts about stock, dues and approvals', '/notifications', true, Tone.info),
      (Icons.mark_email_read_outlined, 'Message log', 'Reminders and receipts sent to customers', '/messages', user.can(Perm.customersView), Tone.brand),
      (Icons.settings_outlined, 'Settings', 'Business, team and printing', '/settings', true, Tone.neutral),
    ].where((i) => i.$5).toList();

    return PageScaffold(
      title: 'More',
      maxWidth: 760,
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 40),
        children: [
          AppCard(
            child: Row(
              children: [
                Avatar(user.fullName, size: 48),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(user.fullName, style: context.text.titleMedium?.copyWith(fontWeight: FontWeight.w800)),
                      Text('${user.roleLabel}  |  ${user.business.name}', style: context.text.bodySmall?.copyWith(color: c.textMuted)),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          const BranchSwitcher(expand: true),
          const SizedBox(height: 16),
          for (final i in items)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: AppCard(
                onTap: () => context.go(i.$4),
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
                child: Row(
                  children: [
                    IconBadge(i.$1, tone: i.$6, size: 44),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(i.$2, style: context.text.titleSmall?.copyWith(fontWeight: FontWeight.w800)),
                          Text(i.$3, style: context.text.bodySmall?.copyWith(color: c.textMuted)),
                        ],
                      ),
                    ),
                    Icon(Icons.chevron_right_rounded, color: c.textMuted),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}
