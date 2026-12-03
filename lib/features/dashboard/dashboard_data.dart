import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/data/providers.dart';
import '../../core/utils/json.dart';
import '../inventory/inventory_data.dart';

class DashboardSummary {
  const DashboardSummary({
    required this.sales,
    required this.invoices,
    required this.purchases,
    required this.returns,
    required this.expenses,
    required this.collected,
    required this.customerDue,
    required this.supplierPayable,
    required this.products,
    required this.lowStock,
    required this.outOfStock,
    required this.canViewProfit,
    this.profit,
    this.stockValue,
  });

  final double sales;
  final int invoices;
  final double purchases;
  final double returns;
  final double expenses;
  final double collected;
  final double customerDue;
  final double supplierPayable;
  final int products;
  final int lowStock;
  final int outOfStock;
  final bool canViewProfit;
  final double? profit;
  final double? stockValue;

  factory DashboardSummary.fromJson(Map<String, dynamic> j) => DashboardSummary(
        sales: dbl(j['sales']),
        invoices: intOf(j['invoices']),
        purchases: dbl(j['purchases']),
        returns: dbl(j['returns']),
        expenses: dbl(j['expenses']),
        collected: dbl(j['collected']),
        customerDue: dbl(j['customer_due']),
        supplierPayable: dbl(j['supplier_payable']),
        products: intOf(j['products']),
        lowStock: intOf(j['low_stock']),
        outOfStock: intOf(j['out_of_stock']),
        canViewProfit: j['can_view_profit'] == true,
        profit: dblOrNull(j['profit']),
        stockValue: dblOrNull(j['stock_value']),
      );
}

class TrendPoint {
  const TrendPoint({required this.day, required this.sales, required this.invoices, this.profit});

  final DateTime day;
  final double sales;
  final int invoices;
  final double? profit;
}

class TopItem {
  const TopItem({required this.name, required this.quantity, required this.revenue});

  final String name;
  final double quantity;
  final double revenue;
}

final dashboardSummaryProvider = FutureProvider.autoDispose<DashboardSummary>((ref) async {
  final res = await ref.watch(supabaseProvider).rpc('dashboard_summary', params: {'p_branch': null});
  return DashboardSummary.fromJson(asMap(res));
});

String _isoDay(DateTime d) => '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

/// Last [days] days including today.
final salesTrendProvider = FutureProvider.autoDispose.family<List<TrendPoint>, int>((ref, days) async {
  final now = DateTime.now();
  final from = DateTime(now.year, now.month, now.day).subtract(Duration(days: days - 1));
  final res = await ref.watch(supabaseProvider).rpc('sales_trend', params: {'p_from': _isoDay(from), 'p_to': _isoDay(now), 'p_branch': null});
  return [
    for (final r in asRows(res))
      TrendPoint(day: DateTime.parse(r['day'] as String), sales: dbl(r['sales']), invoices: intOf(r['invoices']), profit: dblOrNull(r['profit']))
  ];
});

Future<List<TopItem>> _top(Ref ref, String fn, int days) async {
  final now = DateTime.now();
  final from = DateTime(now.year, now.month, now.day).subtract(Duration(days: days - 1));
  final res = await ref.watch(supabaseProvider).rpc(fn, params: {'p_from': _isoDay(from), 'p_to': _isoDay(now), 'p_branch': null, 'p_limit': 5});
  return [for (final r in asRows(res)) TopItem(name: r['name'] as String, quantity: dbl(r['quantity']), revenue: dbl(r['revenue']))];
}

final topProductsProvider = FutureProvider.autoDispose.family<List<TopItem>, int>((ref, days) => _top(ref, 'top_products', days));
final topCategoriesProvider = FutureProvider.autoDispose.family<List<TopItem>, int>((ref, days) => _top(ref, 'top_categories', days));

final lowStockProvider = FutureProvider.autoDispose<List<StockRow>>((ref) {
  return ref.watch(inventoryRepoProvider).stockReport((filter: 'attention', search: '', limit: 8));
});


/// The home screen sections a person can reorder or hide. The greeting and quick actions always stay on top.
class DashboardSection {
  const DashboardSection(this.key, this.label, this.description);

  final String key;
  final String label;
  final String description;

  static const all = <DashboardSection>[
    DashboardSection('summary', 'Today at a glance', 'Sales, purchases, dues, stock value and more'),
    DashboardSection('cash', 'Cash and installments', 'Open cash register and installments due'),
    DashboardSection('trend', 'Sales trend', 'Line chart by week, month or year'),
    DashboardSection('top', 'Top sellers', 'Best products and categories'),
    DashboardSection('stock_sales', 'Stock alerts and recent sales', 'What needs attention and what just sold'),
    DashboardSection('collections', 'Recent collections', 'Payments received from customers'),
  ];
}

/// One person's home screen: the order of sections, the hidden ones and the chart range (week, month or year).
class DashboardLayout {
  const DashboardLayout({required this.order, required this.hidden, required this.range});

  final List<String> order;
  final Set<String> hidden;

  /// week, month or year
  final String range;

  static DashboardLayout get standard => DashboardLayout(order: [for (final s in DashboardSection.all) s.key], hidden: const {}, range: 'week');

  /// Reads what was saved and makes sure every known section appears exactly once, so a newer app version never loses a section.
  factory DashboardLayout.fromJson(Map<String, dynamic>? j) {
    if (j == null || j.isEmpty) return standard;
    final known = [for (final s in DashboardSection.all) s.key];
    final saved = [for (final k in (j['order'] as List? ?? const [])) k.toString()].where(known.contains).toList();
    final order = [...{...saved, ...known}];
    final hidden = {for (final k in (j['hidden'] as List? ?? const [])) k.toString()}.where(known.contains).toSet();
    final r = j['range'] as String?;
    return DashboardLayout(order: order, hidden: hidden, range: const ['week', 'month', 'year'].contains(r) ? r! : 'week');
  }

  Map<String, dynamic> toJson() => {'order': order, 'hidden': hidden.toList(), 'range': range};

  DashboardLayout copyWith({List<String>? order, Set<String>? hidden, String? range}) => DashboardLayout(order: order ?? this.order, hidden: hidden ?? this.hidden, range: range ?? this.range);

  /// Days covered by the chart and the top lists.
  int get days => switch (range) {
        'month' => 30,
        'year' => 365,
        _ => 7,
      };
}

final dashboardLayoutProvider = FutureProvider.autoDispose<DashboardLayout>((ref) async {
  final uid = ref.watch(userIdProvider);
  if (uid == null) return DashboardLayout.standard;
  final row = await ref.watch(supabaseProvider).from('dashboard_layouts').select('layout').eq('user_id', uid).maybeSingle();
  return DashboardLayout.fromJson(row == null ? null : asMap(row['layout']));
});

Future<void> saveDashboardLayout(WidgetRef ref, DashboardLayout layout) async {
  await ref.read(supabaseProvider).rpc('save_dashboard_layout', params: {'p_layout': layout.toJson()});
}

/// Twelve months ending this month, for the Year view of the chart.
final monthlySalesProvider = FutureProvider.autoDispose<List<TrendPoint>>((ref) async {
  final now = DateTime.now();
  final from = DateTime(now.year, now.month - 11, 1);
  final res = await ref.watch(supabaseProvider).rpc('sales_series', params: {'p_from': _isoDay(from), 'p_to': _isoDay(now), 'p_granularity': 'month', 'p_branch': null});
  final byMonth = {
    for (final r in asRows(res)) DateTime.parse(r['period'] as String).toLocal().year * 12 + DateTime.parse(r['period'] as String).month: r,
  };
  return [
    for (var i = 0; i < 12; i++)
      () {
        final m = DateTime(from.year, from.month + i, 1);
        final r = byMonth[m.year * 12 + m.month];
        return TrendPoint(day: m, sales: r == null ? 0 : dbl(r['sales']), invoices: r == null ? 0 : intOf(r['invoices']), profit: r == null ? null : dblOrNull(r['profit']));
      }()
  ];
});
