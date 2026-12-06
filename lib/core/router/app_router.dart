import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../features/auth/auth_pages.dart';
import '../../features/customers/customer_detail_page.dart';
import '../../features/customers/customer_form_page.dart';
import '../../features/customers/customers_page.dart';
import '../../features/dashboard/dashboard_page.dart';
import '../../features/expenses/expenses_page.dart';
import '../../features/cash/accounts_page.dart';
import '../../features/cash/cash_page.dart';
import '../../features/cash/day_closing_page.dart';
import '../../features/installments/installment_report_page.dart';
import '../../features/installments/installments_page.dart';
import '../../features/installments/plan_detail_page.dart';
import '../../features/installments/reminders_page.dart';
import '../../features/inventory/inventory_page.dart';
import '../../features/inventory/serial_lookup_page.dart';
import '../../features/inventory/stock_count_page.dart';
import '../../features/inventory/transfer_detail_page.dart';
import '../../features/inventory/transfer_form_page.dart';
import '../../features/inventory/transfers_page.dart';
import '../../features/pos/pos_page.dart';
import '../../features/products/barcode_labels_page.dart';
import '../../features/products/catalog_page.dart';
import '../../features/products/product_form_page.dart';
import '../../features/purchases/purchase_detail_page.dart';
import '../../features/purchases/purchase_form_page.dart';
import '../../features/purchases/purchase_return_page.dart';
import '../../features/reports/reports_page.dart';
import '../../features/reports/report_pages.dart';
import '../../features/approvals/approvals_page.dart';
import '../../features/sales/exchange_page.dart';
import '../../features/sales/sale_detail_page.dart';
import '../../features/sales/sale_return_page.dart';
import '../../features/settings/branches_page.dart';
import '../../features/settings/business_settings_pages.dart';
import '../../features/settings/installment_settings_page.dart';
import '../../features/settings/more_page.dart';
import '../../features/settings/printer_settings_page.dart';
import '../../features/settings/settings_page.dart';
import '../../features/settings/team_pages.dart';
import '../../features/shell/app_shell.dart';
import '../../features/suppliers/supplier_detail_page.dart';
import '../../features/suppliers/supplier_form_page.dart';
import '../../features/suppliers/suppliers_page.dart';
import '../../features/transactions/transactions_page.dart';
import '../data/providers.dart';
import '../errors.dart';
import '../models/app_user.dart';
import '../widgets/buttons.dart';
import '../widgets/feedback.dart';
import '../../features/pricing/product_prices_page.dart';
import '../../features/notifications/alert_settings_page.dart';
import '../../features/notifications/message_log_page.dart';
import '../../features/notifications/messaging_settings_page.dart';
import '../../features/notifications/notifications_page.dart';
import '../../features/activity/activity_page.dart';
import '../../features/expenses/recurring_expenses_page.dart';
import '../../features/data_tools/bulk_page.dart';
import '../../features/data_tools/data_policy_page.dart';
import '../../features/reports/builder/builder_data.dart';
import '../../features/reports/builder/report_builder_page.dart';
import '../../features/reports/builder/saved_reports_page.dart';
import '../../features/sync/sync_page.dart';
import '../../features/marketing/bundle_form_page.dart';
import '../../features/marketing/gift_cards_page.dart';
import '../../features/marketing/loyalty_page.dart';
import '../../features/marketing/membership_page.dart';
import '../../features/marketing/price_lists_page.dart';
import '../../features/marketing/programs_page.dart';
import '../../features/marketing/promotions_page.dart';
import '../../features/orders/order_detail_page.dart';
import '../../features/orders/order_form_page.dart';
import '../../features/orders/orders_page.dart';
import '../../features/orders/supplier_catalog_page.dart';
import '../../features/crm/crm_page.dart';
import '../../features/service/exchange_request_form_page.dart';
import '../../features/service/exchange_request_page.dart';
import '../../features/service/exchange_requests_page.dart';
import '../../features/service/service_page.dart';
import '../../features/service/service_ticket_form_page.dart';
import '../../features/service/service_ticket_page.dart';
import '../../features/products/variable_product_page.dart';
import '../../features/inventory/reservations_page.dart';
import '../../features/inventory/availability_tab.dart';
import '../../features/installments/late_fee_report_page.dart';
import '../../features/settings/late_fee_settings_page.dart';
import '../../features/commission/commission_page.dart';
import '../../features/commission/commission_rules_page.dart';
import '../../features/paylinks/payment_links_page.dart';
import '../../features/portal/portal_page.dart';
import '../../features/portal/pay_link_page.dart';
import '../../features/integrations/accounting_page.dart';
import '../../features/integrations/channels_page.dart';
import '../../features/integrations/online_payments_page.dart';
import '../../features/integrations/scheduler_page.dart';

final _rootKey = GlobalKey<NavigatorState>(debugLabel: 'root');
final _shellKey = GlobalKey<NavigatorState>(debugLabel: 'shell');

const _publicPaths = {'/login', '/signup'};
const _bootPaths = {'/login', '/signup', '/setup', '/splash'};

/// Route -> permission check. Server-side rules are the real protection; this keeps people out of screens they cannot use.
bool _allowed(String path, AppUser u) {
  bool starts(String p) => path == p || path.startsWith('$p/');
  if (starts('/settings/team') || starts('/settings/roles')) return u.can(Perm.usersManage);
  if (starts('/settings/catalog')) return u.can(Perm.productsManage);
  if (starts('/settings/installments') || starts('/settings/branches') || starts('/settings/approvals')) return u.can(Perm.settingsManage);
  if (starts('/settings/late-fee') || starts('/settings/schedule')) return u.can(Perm.settingsManage);
  if (starts('/settings/online-payments') || starts('/settings/channels')) return u.can(Perm.integrationsManage);
  if (starts('/settings/accounting')) return u.canAny([Perm.accountingExport, Perm.integrationsManage]);
  if (starts('/commission/rules')) return u.can(Perm.commissionManage);
  if (starts('/commission')) return u.canAny([Perm.commissionView, Perm.commissionManage, Perm.salesCreate]);
  if (starts('/payment-links')) return u.can(Perm.paylinksManage);
  if (starts('/products/variable')) return u.can(Perm.productsManage);
  if (starts('/inventory/reservations')) return u.canAny([Perm.inventoryReserve, Perm.inventoryView]);
  if (starts('/reports/late-fees')) return u.canAny([Perm.latefeesView, Perm.reportsView]);
  if (starts('/settings/business') || starts('/settings/sales') || starts('/settings/receipt') || starts('/settings/payment-methods') || starts('/settings/product-rules')) {
    return u.can(Perm.settingsManage);
  }
  if (starts('/programs/promotions')) return u.can(Perm.promotionsManage);
  if (starts('/programs/loyalty')) return u.canAny([Perm.loyaltyView, Perm.loyaltyManage]);
  if (starts('/programs/membership')) return u.can(Perm.membershipManage);
  if (starts('/programs/gift-cards')) return u.canAny([Perm.giftcardsView, Perm.giftcardsSell]);
  if (starts('/programs')) return u.canAny([Perm.promotionsManage, Perm.loyaltyView, Perm.loyaltyManage, Perm.membershipManage, Perm.giftcardsView, Perm.giftcardsSell, Perm.pricelistsManage, Perm.productsManage]);
  if (starts('/price-lists')) return u.can(Perm.pricelistsManage);
  if (starts('/bundles')) return u.can(Perm.productsManage);
  if (starts('/purchase-orders')) return u.can(Perm.purchasesView);
  if (starts('/service')) return u.can(Perm.serviceView);
  if (starts('/crm')) return u.can(Perm.crmView);
  if (starts('/exchanges')) return u.canAny([Perm.exchangesRequest, Perm.exchangesDecide]);
  if (starts('/pos')) return u.can(Perm.salesCreate);
  if (starts('/installments')) return u.can(Perm.installmentsView);
  if (starts('/cash')) return u.canAny([Perm.cashView, Perm.accountsView]);
  if (starts('/inventory/transfers')) return u.can(Perm.transfersView);
  if (starts('/inventory/counts')) return u.can(Perm.inventoryCount);
  if (starts('/dashboard')) return u.can(Perm.dashboardView);
  if (starts('/reports')) return u.can(Perm.reportsView);
  if (starts('/expenses')) return u.can(Perm.expensesView);
  if (starts('/customers')) return u.can(Perm.customersView);
  if (starts('/suppliers')) return u.can(Perm.suppliersView);
  if (starts('/purchases')) return u.can(Perm.purchasesView);
  if (starts('/sales')) return u.can(Perm.salesView);
  if (starts('/products')) return u.can(Perm.productsView);
  if (starts('/inventory')) return u.canAny([Perm.productsView, Perm.inventoryView]);
  return true;
}

CustomTransitionPage<void> _fade(GoRouterState state, Widget child) => CustomTransitionPage<void>(
      key: state.pageKey,
      child: child,
      transitionDuration: const Duration(milliseconds: 220),
      reverseTransitionDuration: const Duration(milliseconds: 160),
      transitionsBuilder: (_, animation, __, c) => FadeTransition(opacity: CurvedAnimation(parent: animation, curve: Curves.easeOut), child: c),
    );

CustomTransitionPage<void> _slide(GoRouterState state, Widget child) => CustomTransitionPage<void>(
      key: state.pageKey,
      child: child,
      transitionDuration: const Duration(milliseconds: 280),
      reverseTransitionDuration: const Duration(milliseconds: 200),
      transitionsBuilder: (_, animation, __, c) {
        final curved = CurvedAnimation(parent: animation, curve: Curves.easeOutCubic);
        return FadeTransition(
          opacity: curved,
          child: SlideTransition(position: Tween<Offset>(begin: const Offset(0.04, 0), end: Offset.zero).animate(curved), child: c),
        );
      },
    );

final routerProvider = Provider<GoRouter>((ref) {
  final refresh = ValueNotifier<int>(0);
  ref.listen(userIdProvider, (_, __) => refresh.value++);
  ref.listen(appUserProvider, (_, __) => refresh.value++);
  ref.onDispose(refresh.dispose);

  GoRoute full(String path, Widget Function(GoRouterState s) builder) => GoRoute(
        path: path,
        parentNavigatorKey: _rootKey,
        pageBuilder: (context, state) => _slide(state, builder(state)),
      );

  GoRoute tab(String path, Widget child) => GoRoute(path: path, pageBuilder: (context, state) => _fade(state, child));

  return GoRouter(
    navigatorKey: _rootKey,
    initialLocation: '/splash',
    refreshListenable: refresh,
    redirect: (context, state) {
      final path = state.uri.path;
      // Customer pages are opened from a link, signed in or not.
      if (path.startsWith('/portal/') || path.startsWith('/pay/')) return null;
      final signedIn = ref.read(userIdProvider) != null;
      if (!signedIn) return _publicPaths.contains(path) ? null : '/login';

      final appUser = ref.read(appUserProvider);
      if (appUser.isLoading && !appUser.hasValue) return path == '/splash' ? null : '/splash';
      if (appUser.hasError) return path == '/splash' ? null : '/splash';
      final user = appUser.valueOrNull;
      if (user == null) return path == '/setup' ? null : '/setup';

      if (_bootPaths.contains(path) || path == '/') return user.can(Perm.dashboardView) ? '/dashboard' : (user.can(Perm.salesCreate) ? '/pos' : '/more');
      if (!_allowed(path, user)) return '/dashboard';
      return null;
    },
    routes: [
      GoRoute(path: '/splash', builder: (_, __) => const _SplashPage()),
      GoRoute(path: '/login', builder: (_, __) => const LoginPage()),
      GoRoute(path: '/signup', builder: (_, __) => const SignUpPage()),
      GoRoute(path: '/setup', builder: (_, __) => const SetupPage()),
      GoRoute(path: '/portal/:token', builder: (_, s) => PortalPage(token: s.pathParameters['token']!)),
      GoRoute(path: '/pay/:token', builder: (_, s) => PayLinkPage(token: s.pathParameters['token']!)),
      ShellRoute(
        navigatorKey: _shellKey,
        builder: (context, state, child) => AppShell(location: state.uri.path, child: child),
        routes: [
          tab('/dashboard', const DashboardPage()),
          tab('/pos', const PosPage()),
          tab('/transactions', const TransactionsPage()),
          tab('/inventory', const InventoryPage()),
          tab('/installments', const InstallmentsPage()),
          tab('/cash', const CashPage()),
          tab('/more', const MorePage()),
          tab('/customers', const CustomersPage()),
          tab('/suppliers', const SuppliersPage()),
          tab('/expenses', const ExpensesPage()),
          tab('/reports', const ReportsPage()),
          tab('/settings', const SettingsPage()),
        ],
      ),
      full('/settings/business', (_) => const BusinessProfilePage()),
      full('/settings/sales', (_) => const SalesSettingsPage()),
      full('/settings/receipt', (_) => const ReceiptSettingsPage()),
      full('/settings/product-rules', (_) => const ProductRulesPage()),
      full('/settings/printer', (_) => const PrinterSettingsPage()),
      full('/settings/payment-methods', (_) => const PaymentMethodsPage()),
      full('/settings/catalog', (_) => const CatalogPage()),
      full('/settings/team', (_) => const TeamPage()),
      full('/settings/roles', (_) => const RolesPage()),
      full('/settings/installments', (_) => const InstallmentSettingsPage()),
      full('/settings/branches', (_) => const BranchesPage()),
      full('/installments/reminders', (_) => const RemindersPage()),
      full('/installments/report', (_) => const InstallmentReportPage()),
      full('/installments/:id', (s) => PlanDetailPage(planId: s.pathParameters['id']!)),
      full('/inventory/reservations', (_) => const ReservationsPage()),
      full('/inventory/reorder', (_) => const ReorderPage()),
      full('/products/variable/new', (_) => const VariableProductPage()),
      full('/products/variable/:id', (s) => VariableProductPage(productId: s.pathParameters['id']!)),
      full('/settings/late-fee', (_) => const LateFeeSettingsPage()),
      full('/settings/schedule', (_) => const SchedulerPage()),
      full('/settings/online-payments', (_) => const OnlinePaymentSettingsPage()),
      full('/settings/channels', (_) => const ChannelsPage()),
      full('/settings/accounting', (_) => const AccountingPage()),
      full('/commission', (_) => const CommissionPage()),
      full('/commission/rules', (_) => const CommissionRulesPage()),
      full('/payment-links', (_) => const PaymentLinksPage()),
      full('/reports/late-fees', (_) => const LateFeeReportPage()),
      full('/inventory/transfers', (_) => const TransfersPage()),
      full('/inventory/transfers/new', (_) => const TransferFormPage()),
      full('/inventory/transfers/:id', (s) => TransferDetailPage(transferId: s.pathParameters['id']!)),
      full('/inventory/counts', (_) => const StockCountsPage()),
      full('/inventory/counts/new', (_) => const StockCountPage()),
      full('/inventory/counts/:id', (s) => StockCountPage(countId: s.pathParameters['id'])),
      full('/inventory/serials', (s) => SerialLookupPage(initial: s.uri.queryParameters['q'])),
      full('/inventory/expiry', (_) => const ExpiryPage()),
      full('/cash/day-closing', (_) => const DayClosingPage()),
      full('/reports/all', (_) => const ReportsHubPage()),
      full('/reports/sales', (_) => const SalesByPage()),
      full('/reports/discounts', (_) => const DiscountReportPage()),
      full('/reports/tax', (_) => const TaxReportPage()),
      full('/reports/returns', (_) => const ReturnsReportPage()),
      full('/reports/top-customers', (_) => const TopCustomersPage()),
      full('/reports/profit-loss', (_) => const ProfitLossPage()),
      full('/reports/analytics', (_) => const AnalyticsPage()),
      full('/reports/aging', (_) => const CustomerAgingPage()),
      full('/reports/invoice-dues', (_) => const InvoiceDuesPage()),
      full('/reports/collections', (_) => const CollectionsReportPage()),
      full('/reports/payables', (_) => const SupplierPayablesPage()),
      full('/reports/supplier-aging', (_) => const SupplierAgingPage()),
      full('/reports/purchases', (_) => const PurchasesReportPage()),
      full('/reports/expenses', (_) => const ExpensesReportPage()),
      full('/reports/builder', (s) => ReportBuilderPage(initial: s.extra is SavedReport ? s.extra as SavedReport : null)),
      full('/reports/saved', (_) => const SavedReportsPage()),
      full('/reports/saved/:id', (s) => SnapshotPage(snapshotId: s.pathParameters['id']!)),
      full('/data', (_) => const BulkPage()),
      full('/settings/data-policy', (_) => const DataPolicyPage()),
      full('/reports/branches', (_) => const BranchComparisonPage()),
      full('/reports/locations', (_) => const StockByLocationPage()),
      full('/approvals', (_) => const ApprovalsPage()),
      full('/notifications', (_) => const NotificationsPage()),
      full('/sync', (_) => const SyncPage()),
      full('/programs', (_) => const ProgramsHubPage()),
      full('/programs/promotions', (_) => const PromotionsPage()),
      full('/programs/loyalty', (_) => const LoyaltyPage()),
      full('/programs/membership', (_) => const MembershipPage()),
      full('/programs/gift-cards', (_) => const GiftCardsPage()),
      full('/price-lists', (_) => const PriceListsPage()),
      full('/price-lists/:id', (s) => PriceListDetailPage(listId: s.pathParameters['id']!)),
      full('/bundles', (_) => const BundlesPage()),
      full('/bundles/new', (_) => const BundleFormPage()),
      full('/bundles/:id', (s) => BundleFormPage(bundleId: s.pathParameters['id'])),
      full('/purchase-orders', (_) => const OrdersPage()),
      full('/purchase-orders/new', (_) => const OrderFormPage()),
      full('/purchase-orders/:id/edit', (s) => OrderFormPage(orderId: s.pathParameters['id'])),
      full('/purchase-orders/:id', (s) => OrderDetailPage(orderId: s.pathParameters['id']!)),
      full('/suppliers/:id/catalog', (s) => SupplierCatalogPage(supplierId: s.pathParameters['id']!)),
      full('/service', (_) => const ServicePage()),
      full('/service/new', (s) => ServiceTicketFormPage(warrantyId: s.uri.queryParameters['warranty'])),
      full('/service/:id', (s) => ServiceTicketPage(ticketId: s.pathParameters['id']!)),
      full('/crm', (_) => const CrmPage()),
      full('/exchanges', (_) => const ExchangeRequestsPage()),
      full('/exchanges/new', (s) => ExchangeRequestFormPage(saleId: s.uri.queryParameters['sale'] ?? '', ticketId: s.uri.queryParameters['ticket'])),
      full('/exchanges/:id', (s) => ExchangeRequestPage(requestId: s.pathParameters['id']!)),
      full('/activity', (_) => const ActivityPageScreen()),
      full('/expenses/recurring', (_) => const RecurringExpensesPage()),
      full('/messages', (_) => const MessageLogPage()),
      full('/settings/alerts', (_) => const AlertSettingsPage()),
      full('/settings/messaging', (_) => const MessagingSettingsPage()),
      full('/settings/message-templates', (_) => const MessageTemplatesPage()),
      full('/settings/approvals', (_) => const ApprovalRulesPage()),
      full('/cash/accounts', (_) => const AccountsPage()),
      full('/cash/accounts/:id', (s) => AccountStatementPage(accountId: s.pathParameters['id']!)),
      full('/purchases/:id/return', (s) => PurchaseReturnPage(purchaseId: s.pathParameters['id']!)),
      full('/sales/:id/exchange', (s) => ExchangePage(saleId: s.pathParameters['id']!)),
      full('/products/new', (_) => const ProductFormPage()),
      full('/products/labels', (s) => BarcodeLabelsPage(initialProductId: s.uri.queryParameters['product'])),
      full('/products/:id/edit', (s) => ProductFormPage(productId: s.pathParameters['id'])),
      full('/products/:id/prices', (s) => ProductPricesPage(productId: s.pathParameters['id']!)),
      full('/customers/new', (_) => const CustomerFormPage()),
      full('/customers/:id', (s) => CustomerDetailPage(customerId: s.pathParameters['id']!)),
      full('/customers/:id/edit', (s) => CustomerFormPage(customerId: s.pathParameters['id'])),
      full('/suppliers/new', (_) => const SupplierFormPage()),
      full('/suppliers/:id', (s) => SupplierDetailPage(supplierId: s.pathParameters['id']!)),
      full('/suppliers/:id/edit', (s) => SupplierFormPage(supplierId: s.pathParameters['id'])),
      full('/purchases/new', (s) => PurchaseFormPage(supplierId: s.uri.queryParameters['supplier'])),
      full('/purchases/:id', (s) => PurchaseDetailPage(purchaseId: s.pathParameters['id']!)),
      full('/sales/:id', (s) => SaleDetailPage(saleId: s.pathParameters['id']!)),
      full('/sales/:id/return', (s) => SaleReturnPage(saleId: s.pathParameters['id']!)),
    ],
    errorBuilder: (context, state) => Scaffold(
      body: EmptyState(icon: Icons.explore_off_outlined, title: 'Page not found', message: state.uri.toString(), actionLabel: 'Go home', onAction: () => context.go('/dashboard')),
    ),
  );
});

class _SplashPage extends ConsumerWidget {
  const _SplashPage();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(appUserProvider);
    return Scaffold(
      body: Center(
        child: state.hasError
            ? ErrorState(
                message: friendlyError(state.error!),
                onRetry: () => ref.invalidate(appUserProvider),
              )
            : const Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  BrandMark(size: 64),
                  SizedBox(height: 28),
                  SizedBox(width: 26, height: 26, child: CircularProgressIndicator(strokeWidth: 3)),
                ],
              ),
      ),
      bottomNavigationBar: state.hasError
          ? SafeArea(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: AppButton('Sign out', kind: ButtonKind.secondary, expand: true, onPressed: () => ref.read(supabaseProvider).auth.signOut()),
              ),
            )
          : null,
    );
  }
}
