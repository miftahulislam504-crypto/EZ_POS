import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/data/providers.dart';
import '../../core/utils/json.dart';

/// One variant of a variable product: a real product with its own SKU, barcode, price and stock.
class VariantRow {
  const VariantRow({
    required this.id,
    required this.name,
    required this.attributes,
    required this.sellingPrice,
    required this.purchasePrice,
    required this.isActive,
    required this.onHand,
    required this.reserved,
    required this.available,
    this.sku,
    this.barcode,
    this.wholesalePrice,
    this.minSellingPrice,
    this.lowStockLimit = 0,
    this.maxStockLimit,
  });

  final String id;
  final String name;
  final Map<String, String> attributes;
  final String? sku;
  final String? barcode;
  final double sellingPrice;
  final double purchasePrice;
  final double? wholesalePrice;
  final double? minSellingPrice;
  final double lowStockLimit;
  final double? maxStockLimit;
  final bool isActive;
  final double onHand;
  final double reserved;
  final double available;

  /// Option values in a short form, for example "M / Red".
  String get label => attributes.values.join(' / ');

  factory VariantRow.fromJson(Map<String, dynamic> j) => VariantRow(
        id: j['id'] as String,
        name: j['name'] as String,
        attributes: j['attributes'] is Map ? {for (final e in (j['attributes'] as Map).entries) e.key.toString(): e.value.toString()} : const {},
        sku: j['sku'] as String?,
        barcode: j['barcode'] as String?,
        sellingPrice: dbl(j['selling_price']),
        purchasePrice: dbl(j['purchase_price']),
        wholesalePrice: dblOrNull(j['wholesale_price']),
        minSellingPrice: dblOrNull(j['min_selling_price']),
        lowStockLimit: dbl(j['low_stock_limit']),
        maxStockLimit: dblOrNull(j['max_stock_limit']),
        isActive: j['is_active'] != false,
        onHand: dbl(j['on_hand']),
        reserved: dbl(j['reserved']),
        available: dbl(j['available']),
      );
}

class VariantsRepository {
  VariantsRepository(this._ref);
  final Ref _ref;

  /// Creates or updates the variable product and adds every option combination that does not exist yet.
  /// Returns {id, created, existing}.
  Future<Map<String, dynamic>> saveVariableProduct(Map<String, dynamic> payload) async {
    final res = await _ref.read(supabaseProvider).rpc('save_variable_product', params: {'p': payload});
    return asMap(res);
  }

  /// Edits one variant (payload has id) or adds a single one (payload has parent_id and attributes).
  Future<String> saveVariant(Map<String, dynamic> payload) async {
    final res = await _ref.read(supabaseProvider).rpc('save_variant', params: {'p': payload});
    return res.toString();
  }

  Future<List<VariantRow>> matrix(String parentId) async {
    final rows = await _ref.read(supabaseProvider).rpc('variant_matrix', params: {'p_parent': parentId});
    return [for (final r in asRows(rows)) VariantRow.fromJson(r)];
  }
}

final variantsRepoProvider = Provider<VariantsRepository>((ref) => VariantsRepository(ref));

final variantMatrixProvider = FutureProvider.autoDispose.family<List<VariantRow>, String>((ref, parentId) {
  return ref.watch(variantsRepoProvider).matrix(parentId);
});
