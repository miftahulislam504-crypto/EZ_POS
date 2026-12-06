import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/data/providers.dart';
import '../../core/utils/json.dart';

/// One stocked product with what is on the shelf, what is held for customers and what can still be sold.
class AvailabilityRow {
  const AvailabilityRow({
    required this.productId,
    required this.name,
    required this.onHand,
    required this.damaged,
    required this.reserved,
    required this.available,
    required this.lowLimit,
    required this.status,
    required this.overBy,
    this.sku,
    this.barcode,
    this.maxLimit,
  });

  final String productId;
  final String name;
  final String? sku;
  final String? barcode;
  final double onHand;
  final double damaged;
  final double reserved;
  final double available;
  final double lowLimit;
  final double? maxLimit;

  /// out, low, over or ok
  final String status;
  final double overBy;

  factory AvailabilityRow.fromJson(Map<String, dynamic> j) => AvailabilityRow(
        productId: j['product_id'] as String,
        name: j['name'] as String,
        sku: j['sku'] as String?,
        barcode: j['barcode'] as String?,
        onHand: dbl(j['on_hand']),
        damaged: dbl(j['damaged']),
        reserved: dbl(j['reserved']),
        available: dbl(j['available']),
        lowLimit: dbl(j['low_limit']),
        maxLimit: dblOrNull(j['max_limit']),
        status: (j['status'] as String?) ?? 'ok',
        overBy: dbl(j['over_by']),
      );
}

class ReservationRow {
  const ReservationRow({
    required this.id,
    required this.productId,
    required this.productName,
    required this.quantity,
    required this.originalQuantity,
    required this.status,
    required this.createdAt,
    required this.isLapsed,
    this.sku,
    this.customerName,
    this.customerPhone,
    this.holderName,
    this.reservedUntil,
    this.note,
    this.branchName,
    this.closeReason,
  });

  final String id;
  final String productId;
  final String productName;
  final String? sku;
  final double quantity;
  final double originalQuantity;
  final String status;
  final DateTime createdAt;
  final DateTime? reservedUntil;
  final bool isLapsed;
  final String? customerName;
  final String? customerPhone;
  final String? holderName;
  final String? note;
  final String? branchName;
  final String? closeReason;

  bool get isActive => status == 'active' && !isLapsed;
  String get holder => customerName ?? holderName ?? 'Unnamed';

  factory ReservationRow.fromJson(Map<String, dynamic> j) => ReservationRow(
        id: j['id'] as String,
        productId: j['product_id'] as String,
        productName: j['product_name'] as String,
        sku: j['sku'] as String?,
        quantity: dbl(j['quantity']),
        originalQuantity: dbl(j['original_quantity']),
        status: j['status'] as String,
        createdAt: parseDate(j['created_at'])!,
        reservedUntil: parseDate(j['reserved_until']),
        isLapsed: j['is_lapsed'] == true,
        customerName: j['customer_name'] as String?,
        customerPhone: j['customer_phone'] as String?,
        holderName: j['holder_name'] as String?,
        note: j['note'] as String?,
        branchName: j['branch_name'] as String?,
        closeReason: j['close_reason'] as String?,
      );
}

class ReorderRow {
  const ReorderRow({
    required this.productId,
    required this.name,
    required this.onHand,
    required this.reserved,
    required this.available,
    required this.onOrder,
    required this.lowLimit,
    required this.dailySales,
    required this.target,
    required this.suggestedQty,
    required this.unitCost,
    required this.estCost,
    required this.reason,
    this.sku,
    this.supplierId,
    this.supplierName,
    this.maxLimit,
    this.daysLeft,
  });

  final String productId;
  final String name;
  final String? sku;
  final String? supplierId;
  final String? supplierName;
  final double onHand;
  final double reserved;
  final double available;
  final double onOrder;
  final double lowLimit;
  final double? maxLimit;
  final double dailySales;
  final double? daysLeft;
  final double target;
  final double suggestedQty;
  final double unitCost;
  final double estCost;

  /// out_of_stock, below_minimum or runs_out_soon
  final String reason;

  String get reasonLabel => switch (reason) {
        'out_of_stock' => 'Out of stock',
        'below_minimum' => 'Below minimum',
        _ => 'Runs out soon',
      };

  factory ReorderRow.fromJson(Map<String, dynamic> j) => ReorderRow(
        productId: j['product_id'] as String,
        name: j['name'] as String,
        sku: j['sku'] as String?,
        supplierId: j['supplier_id'] as String?,
        supplierName: j['supplier_name'] as String?,
        onHand: dbl(j['on_hand']),
        reserved: dbl(j['reserved']),
        available: dbl(j['available']),
        onOrder: dbl(j['on_order']),
        lowLimit: dbl(j['low_limit']),
        maxLimit: dblOrNull(j['max_limit']),
        dailySales: dbl(j['daily_sales']),
        daysLeft: dblOrNull(j['days_left']),
        target: dbl(j['target']),
        suggestedQty: dbl(j['suggested_qty']),
        unitCost: dbl(j['unit_cost']),
        estCost: dbl(j['est_cost']),
        reason: (j['reason'] as String?) ?? 'below_minimum',
      );
}

typedef AvailabilityQuery = ({String search, String? status, String? branchId});
typedef ReorderQuery = ({int days, int cover, String? supplierId, String? branchId});
typedef ReservationQuery = ({String status});

class StockGapRepository {
  StockGapRepository(this._ref);
  final Ref _ref;

  Future<List<AvailabilityRow>> availability(AvailabilityQuery q) async {
    final rows = await _ref.read(supabaseProvider).rpc('stock_availability', params: {
      'p_branch': q.branchId,
      'p_search': q.search.trim().isEmpty ? null : q.search.trim(),
      'p_status': q.status,
    });
    return [for (final r in asRows(rows)) AvailabilityRow.fromJson(r)];
  }

  Future<List<ReservationRow>> reservations(ReservationQuery q) async {
    var query = _ref.read(supabaseProvider).from('stock_reservations_view').select();
    if (q.status == 'active') {
      query = query.eq('status', 'active');
    } else if (q.status == 'closed') {
      query = query.neq('status', 'active');
    }
    final rows = await query.order('created_at', ascending: false).limit(200);
    return [for (final r in rows) ReservationRow.fromJson(r)];
  }

  Future<void> reserve({
    required String productId,
    required double quantity,
    String? customerId,
    String? holderName,
    DateTime? until,
    String? note,
    String? branchId,
  }) async {
    await _ref.read(supabaseProvider).rpc('reserve_stock', params: {
      'p': {
        'product_id': productId,
        'quantity': quantity,
        'customer_id': customerId,
        'holder_name': holderName,
        'reserved_until': until?.toUtc().toIso8601String(),
        'note': note,
        'branch_id': branchId,
      },
    });
  }

  Future<void> release(String id, String? reason) async {
    await _ref.read(supabaseProvider).rpc('release_reservation', params: {'p_id': id, 'p_reason': reason});
  }

  Future<void> extend(String id, DateTime until) async {
    await _ref.read(supabaseProvider).rpc('extend_reservation', params: {'p_id': id, 'p_until': until.toUtc().toIso8601String()});
  }

  Future<List<ReorderRow>> reorder(ReorderQuery q) async {
    final rows = await _ref.read(supabaseProvider).rpc('reorder_suggestions', params: {
      'p_branch': q.branchId,
      'p_days': q.days,
      'p_cover_days': q.cover,
      'p_supplier': q.supplierId,
    });
    return [for (final r in asRows(rows)) ReorderRow.fromJson(r)];
  }

  /// One draft purchase order for one supplier. Returns the order.
  Future<Map<String, dynamic>> createPurchaseOrder({
    required String supplierId,
    required List<({String productId, double quantity, double unitCost})> items,
    String? branchId,
  }) async {
    final res = await _ref.read(supabaseProvider).rpc('create_po_from_suggestions', params: {
      'p': {
        'supplier_id': supplierId,
        'branch_id': branchId,
        'items': [for (final i in items) {'product_id': i.productId, 'quantity': i.quantity, 'unit_cost': i.unitCost}],
      },
    });
    return asMap(res);
  }
}

final stockGapRepoProvider = Provider<StockGapRepository>((ref) => StockGapRepository(ref));

final availabilityProvider = FutureProvider.autoDispose.family<List<AvailabilityRow>, AvailabilityQuery>((ref, q) {
  return ref.watch(stockGapRepoProvider).availability(q);
});

final reservationsProvider = FutureProvider.autoDispose.family<List<ReservationRow>, ReservationQuery>((ref, q) {
  return ref.watch(stockGapRepoProvider).reservations(q);
});

final reorderProvider = FutureProvider.autoDispose.family<List<ReorderRow>, ReorderQuery>((ref, q) {
  return ref.watch(stockGapRepoProvider).reorder(q);
});
