import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/data/providers.dart';
import '../../core/models/app_user.dart';
import '../../core/utils/json.dart';

/// A listed branch price or promotion that replaces a product's list price at the working branch.
class PriceOverride {
  const PriceOverride({required this.productId, required this.sellingPrice, this.wholesalePrice, required this.source, this.label});

  final String productId;
  final double sellingPrice;
  final double? wholesalePrice;

  /// 'branch' or 'promo'
  final String source;
  final String? label;

  bool get isPromo => source == 'promo';
}

/// Overrides in force today for the working branch, keyed by product id. Empty for people who cannot sell.
final effectivePricesProvider = FutureProvider.autoDispose<Map<String, PriceOverride>>((ref) async {
  final user = ref.watch(currentUserProvider);
  if (!user.can(Perm.salesCreate)) return const {};
  final res = await ref.watch(supabaseProvider).rpc('effective_prices', params: {'p_branch': user.branchId, 'p_products': null});
  return {
    for (final r in asRows(res))
      r['product_id'] as String: PriceOverride(
        productId: r['product_id'] as String,
        sellingPrice: dbl(r['selling_price']),
        wholesalePrice: dblOrNull(r['wholesale_price']),
        source: (r['source'] as String?) ?? 'branch',
        label: r['label'] as String?,
      ),
  };
});

class ProductPrice {
  const ProductPrice({
    required this.id,
    required this.productId,
    required this.type,
    required this.sellingPrice,
    required this.isActive,
    this.branchId,
    this.branchName,
    this.label,
    this.wholesalePrice,
    this.startsOn,
    this.endsOn,
  });

  final String id;
  final String productId;

  /// 'branch' or 'promo'
  final String type;
  final String? branchId;
  final String? branchName;
  final String? label;
  final double sellingPrice;
  final double? wholesalePrice;
  final DateTime? startsOn;
  final DateTime? endsOn;
  final bool isActive;

  bool get isPromo => type == 'promo';

  /// True while a promotion's dates cover today. A branch price has no dates and is always current while active.
  bool get isRunning {
    if (!isActive) return false;
    if (!isPromo) return true;
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    return startsOn != null && endsOn != null && !today.isBefore(startsOn!) && !today.isAfter(endsOn!);
  }

  factory ProductPrice.fromJson(Map<String, dynamic> j) => ProductPrice(
        id: j['id'] as String,
        productId: j['product_id'] as String,
        type: j['price_type'] as String,
        branchId: j['branch_id'] as String?,
        branchName: (j['branches'] as Map?)?['name'] as String?,
        label: j['label'] as String?,
        sellingPrice: dbl(j['selling_price']),
        wholesalePrice: dblOrNull(j['wholesale_price']),
        startsOn: parseDate(j['starts_on']),
        endsOn: parseDate(j['ends_on']),
        isActive: j['is_active'] != false,
      );
}

class PriceChange {
  const PriceChange({required this.field, required this.at, this.oldValue, this.newValue, this.by});

  final String field;
  final double? oldValue;
  final double? newValue;
  final DateTime at;
  final String? by;

  String get fieldLabel => switch (field) {
        'purchase_price' => 'Purchase price',
        'selling_price' => 'Selling price',
        'wholesale_price' => 'Wholesale price',
        'min_selling_price' => 'Minimum selling price',
        _ => field,
      };
}

final productPricesProvider = FutureProvider.autoDispose.family<List<ProductPrice>, String>((ref, productId) async {
  final rows = await ref
      .watch(supabaseProvider)
      .from('product_prices')
      .select('*, branches(name)')
      .eq('product_id', productId)
      .order('price_type')
      .order('created_at', ascending: false);
  return [for (final r in rows) ProductPrice.fromJson(r)];
});

final priceHistoryProvider = FutureProvider.autoDispose.family<List<PriceChange>, String>((ref, productId) async {
  final rows = await ref.watch(supabaseProvider).from('price_history').select().eq('product_id', productId).order('changed_at', ascending: false).limit(80);
  return [
    for (final r in rows)
      PriceChange(
        field: r['field'] as String,
        oldValue: dblOrNull(r['old_value']),
        newValue: dblOrNull(r['new_value']),
        at: parseDate(r['changed_at']) ?? DateTime.now(),
        by: r['changed_by'] as String?,
      ),
  ];
});

class PricingRepository {
  PricingRepository(this._ref);

  final Ref _ref;

  Future<void> save(Map<String, dynamic> payload) => _ref.read(supabaseProvider).rpc('save_product_price', params: {'p': payload});

  Future<void> delete(String id) => _ref.read(supabaseProvider).rpc('delete_product_price', params: {'p_id': id});
}

final pricingRepoProvider = Provider<PricingRepository>(PricingRepository.new);
