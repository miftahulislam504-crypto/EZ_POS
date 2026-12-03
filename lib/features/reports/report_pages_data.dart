import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/data/providers.dart';
import '../../core/utils/json.dart';

/// Arguments of a dated report. Records compare by value, so providers cache per combination.
typedef RangeKey = ({String from, String to, String? branch, String opt});

Future<Map<String, dynamic>> _map(Ref ref, String fn, Map<String, dynamic> params) async {
  final res = await ref.watch(supabaseProvider).rpc(fn, params: params);
  return asMap(res);
}

Future<List<Map<String, dynamic>>> _list(Ref ref, String fn, Map<String, dynamic> params) async {
  final res = await ref.watch(supabaseProvider).rpc(fn, params: params);
  return asRows(res);
}

final profitLossProvider = FutureProvider.autoDispose.family<Map<String, dynamic>, RangeKey>((ref, k) =>
    _map(ref, 'report_profit_loss', {'p_from': k.from, 'p_to': k.to, 'p_branch': k.branch, 'p_group': k.opt}));

final salesByProvider = FutureProvider.autoDispose.family<Map<String, dynamic>, RangeKey>((ref, k) =>
    _map(ref, 'report_sales_by', {'p_from': k.from, 'p_to': k.to, 'p_dim': k.opt, 'p_branch': k.branch, 'p_limit': 500}));

final discountsReportProvider = FutureProvider.autoDispose.family<Map<String, dynamic>, RangeKey>((ref, k) =>
    _map(ref, 'report_discounts', {'p_from': k.from, 'p_to': k.to, 'p_branch': k.branch}));

final taxReportProvider = FutureProvider.autoDispose.family<Map<String, dynamic>, RangeKey>((ref, k) =>
    _map(ref, 'report_tax', {'p_from': k.from, 'p_to': k.to, 'p_branch': k.branch}));

final returnsReportProvider = FutureProvider.autoDispose.family<Map<String, dynamic>, RangeKey>((ref, k) =>
    _map(ref, 'report_returns', {'p_from': k.from, 'p_to': k.to, 'p_branch': k.branch}));

final collectionsReportProvider = FutureProvider.autoDispose.family<Map<String, dynamic>, RangeKey>((ref, k) =>
    _map(ref, 'report_collections', {'p_from': k.from, 'p_to': k.to, 'p_group': k.opt, 'p_branch': k.branch}));

final purchasesReportProvider = FutureProvider.autoDispose.family<Map<String, dynamic>, RangeKey>((ref, k) =>
    _map(ref, 'report_purchases', {'p_from': k.from, 'p_to': k.to, 'p_dim': k.opt, 'p_branch': k.branch}));

final expensesReportProvider = FutureProvider.autoDispose.family<Map<String, dynamic>, RangeKey>((ref, k) =>
    _map(ref, 'report_expenses', {'p_from': k.from, 'p_to': k.to, 'p_dim': k.opt, 'p_branch': k.branch}));

final topCustomersProvider = FutureProvider.autoDispose.family<Map<String, dynamic>, RangeKey>((ref, k) =>
    _map(ref, 'report_top_customers', {'p_from': k.from, 'p_to': k.to, 'p_branch': k.branch, 'p_limit': 50}));

final analyticsOverviewProvider = FutureProvider.autoDispose.family<Map<String, dynamic>, RangeKey>((ref, k) =>
    _map(ref, 'analytics_overview', {'p_from': k.from, 'p_to': k.to, 'p_branch': k.branch}));

final analyticsProductsProvider = FutureProvider.autoDispose.family<Map<String, dynamic>, RangeKey>((ref, k) =>
    _map(ref, 'analytics_products', {'p_from': k.from, 'p_to': k.to, 'p_branch': k.branch, 'p_dead_days': int.tryParse(k.opt) ?? 60}));

/// As-of reports: k.from carries the date (empty = today).
final customerAgingProvider = FutureProvider.autoDispose.family<Map<String, dynamic>, RangeKey>((ref, k) =>
    _map(ref, 'report_customer_aging', {'p_as_of': k.from.isEmpty ? null : k.from, 'p_branch': k.branch}));

final invoiceDuesProvider = FutureProvider.autoDispose.family<Map<String, dynamic>, RangeKey>((ref, k) =>
    _map(ref, 'report_invoice_dues', {'p_as_of': k.from.isEmpty ? null : k.from, 'p_branch': k.branch}));

final supplierAgingProvider = FutureProvider.autoDispose.family<Map<String, dynamic>, RangeKey>((ref, k) =>
    _map(ref, 'report_supplier_aging', {'p_as_of': k.from.isEmpty ? null : k.from, 'p_branch': k.branch}));

final supplierPayablesProvider = FutureProvider.autoDispose.family<Map<String, dynamic>, RangeKey>((ref, k) =>
    _map(ref, 'report_supplier_payables', {'p_as_of': k.from.isEmpty ? null : k.from, 'p_branch': k.branch}));

final branchComparisonProvider = FutureProvider.autoDispose.family<List<Map<String, dynamic>>, RangeKey>((ref, k) =>
    _list(ref, 'branch_comparison', {'p_from': k.from, 'p_to': k.to}));

final stockByLocationProvider = FutureProvider.autoDispose<List<Map<String, dynamic>>>((ref) => _list(ref, 'stock_by_location', {}));

/// Monthly and yearly series for the dashboard chart.
final salesSeriesProvider = FutureProvider.autoDispose.family<List<Map<String, dynamic>>, RangeKey>((ref, k) =>
    _list(ref, 'sales_series', {'p_from': k.from, 'p_to': k.to, 'p_granularity': k.opt, 'p_branch': k.branch}));
