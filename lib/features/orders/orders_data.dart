import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/data/providers.dart';
import '../../core/utils/format.dart';
import '../../core/utils/json.dart';

/// Order stages in the order they happen.
const poStatusLabels = {
  'draft': 'Draft',
  'pending_approval': 'Waiting for approval',
  'approved': 'Approved',
  'sent': 'Sent to supplier',
  'partially_received': 'Partly received',
  'received': 'Received',
  'closed': 'Closed',
  'cancelled': 'Cancelled',
};

class PurchaseOrder {
  const PurchaseOrder({
    required this.id,
    required this.poNo,
    required this.supplierId,
    required this.supplierName,
    required this.branchId,
    required this.branchName,
    required this.status,
    required this.orderDate,
    required this.subtotal,
    required this.discount,
    required this.taxAmount,
    required this.otherCharges,
    required this.total,
    required this.orderedQty,
    required this.receivedQty,
    required this.lineCount,
    required this.isOverdue,
    this.expectedDate,
    this.paymentTerms,
    this.shipTo,
    this.note,
    this.internalNote,
    this.cancelReason,
    this.sentAt,
  });

  final String id;
  final String poNo;
  final String supplierId;
  final String supplierName;
  final String branchId;
  final String branchName;
  final String status;
  final DateTime? orderDate;
  final DateTime? expectedDate;
  final double subtotal;
  final double discount;
  final double taxAmount;
  final double otherCharges;
  final double total;
  final String? paymentTerms;
  final String? shipTo;
  final String? note;
  final String? internalNote;
  final String? cancelReason;
  final DateTime? sentAt;
  final double orderedQty;
  final double receivedQty;
  final int lineCount;
  final bool isOverdue;

  String get statusLabel => poStatusLabels[status] ?? status;
  bool get isOpenForReceiving => status == 'approved' || status == 'sent' || status == 'partially_received';
  bool get isClosedOut => status == 'received' || status == 'closed' || status == 'cancelled';

  factory PurchaseOrder.fromJson(Map<String, dynamic> j) => PurchaseOrder(
        id: j['id'] as String,
        poNo: j['po_no'] as String,
        supplierId: j['supplier_id'] as String,
        supplierName: (j['supplier_name'] as String?) ?? '',
        branchId: j['branch_id'] as String,
        branchName: (j['branch_name'] as String?) ?? '',
        status: j['status'] as String,
        orderDate: parseDate(j['order_date']),
        expectedDate: parseDate(j['expected_date']),
        subtotal: dbl(j['subtotal']),
        discount: dbl(j['discount']),
        taxAmount: dbl(j['tax_amount']),
        otherCharges: dbl(j['other_charges']),
        total: dbl(j['total']),
        paymentTerms: j['payment_terms'] as String?,
        shipTo: j['ship_to'] as String?,
        note: j['note'] as String?,
        internalNote: j['internal_note'] as String?,
        cancelReason: j['cancel_reason'] as String?,
        sentAt: parseDate(j['sent_at']),
        orderedQty: dbl(j['ordered_qty']),
        receivedQty: dbl(j['received_qty']),
        lineCount: intOf(j['line_count']),
        isOverdue: j['is_overdue'] == true,
      );
}

class PoLine {
  const PoLine({
    required this.id,
    required this.productId,
    required this.name,
    required this.quantity,
    required this.receivedQuantity,
    required this.unitCost,
    required this.discount,
    required this.lineTotal,
    this.supplierSku,
    this.note,
    this.tracking = 'none',
  });

  final String id;
  final String productId;
  final String name;
  final String? supplierSku;
  final double quantity;
  final double receivedQuantity;
  final double unitCost;
  final double discount;
  final double lineTotal;
  final String? note;

  /// none, serial, imei, batch (needed when goods are received)
  final String tracking;

  double get remaining => (quantity - receivedQuantity) < 0 ? 0 : quantity - receivedQuantity;
  bool get usesSerials => tracking == 'serial' || tracking == 'imei';

  factory PoLine.fromJson(Map<String, dynamic> j) => PoLine(
        id: j['id'] as String,
        productId: j['product_id'] as String,
        name: j['product_name'] as String,
        supplierSku: j['supplier_sku'] as String?,
        quantity: dbl(j['quantity']),
        receivedQuantity: dbl(j['received_quantity']),
        unitCost: dbl(j['unit_cost']),
        discount: dbl(j['discount']),
        lineTotal: dbl(j['line_total']),
        note: j['note'] as String?,
        tracking: ((j['products'] as Map?)?['tracking_type'] as String?) ?? 'none',
      );
}

class SupplierProduct {
  const SupplierProduct({
    required this.id,
    required this.supplierId,
    required this.supplierName,
    required this.productId,
    required this.productName,
    required this.unitCost,
    required this.minOrderQty,
    required this.isPreferred,
    required this.isActive,
    required this.isLowestCost,
    this.supplierSku,
    this.supplierProductName,
    this.lastCost,
    this.lastPurchasedOn,
    this.packSize,
    this.leadTimeDays,
    this.notes,
    this.productSku,
    this.stockOnHand = 0,
  });

  final String id;
  final String supplierId;
  final String supplierName;
  final String productId;
  final String productName;
  final String? productSku;
  final String? supplierSku;
  final String? supplierProductName;
  final double unitCost;
  final double? lastCost;
  final DateTime? lastPurchasedOn;
  final double minOrderQty;
  final double? packSize;
  final int? leadTimeDays;
  final bool isPreferred;
  final bool isActive;
  final bool isLowestCost;
  final String? notes;
  final double stockOnHand;

  factory SupplierProduct.fromJson(Map<String, dynamic> j) => SupplierProduct(
        id: j['id'] as String,
        supplierId: j['supplier_id'] as String,
        supplierName: (j['supplier_name'] as String?) ?? '',
        productId: j['product_id'] as String,
        productName: (j['product_name'] as String?) ?? '',
        productSku: j['product_sku'] as String?,
        supplierSku: j['supplier_sku'] as String?,
        supplierProductName: j['supplier_product_name'] as String?,
        unitCost: dbl(j['unit_cost']),
        lastCost: dblOrNull(j['last_cost']),
        lastPurchasedOn: parseDate(j['last_purchased_on']),
        minOrderQty: j['min_order_qty'] == null ? 1 : dbl(j['min_order_qty']),
        packSize: dblOrNull(j['pack_size']),
        leadTimeDays: j['lead_time_days'] == null ? null : intOf(j['lead_time_days']),
        isPreferred: j['is_preferred'] == true,
        isActive: j['is_active'] != false,
        isLowestCost: j['is_lowest_cost'] == true,
        notes: j['notes'] as String?,
        stockOnHand: dbl(j['stock_on_hand']),
      );
}

typedef PoQuery = ({String status, String search});

final purchaseOrdersProvider = FutureProvider.autoDispose.family<List<PurchaseOrder>, PoQuery>((ref, q) async {
  var query = ref.watch(supabaseProvider).from('purchase_orders_view').select();
  if (q.status == 'open') {
    query = query.inFilter('status', ['draft', 'pending_approval', 'approved', 'sent', 'partially_received']);
  } else if (q.status != 'all') {
    query = query.eq('status', q.status);
  }
  final s = safeSearch(q.search);
  if (s.isNotEmpty) query = query.or('po_no.ilike.%$s%,supplier_name.ilike.%$s%');
  final rows = await query.order('order_date', ascending: false).order('created_at', ascending: false).limit(200);
  return [for (final r in rows) PurchaseOrder.fromJson(r)];
});

final purchaseOrderProvider = FutureProvider.autoDispose.family<PurchaseOrder?, String>((ref, id) async {
  final row = await ref.watch(supabaseProvider).from('purchase_orders_view').select().eq('id', id).maybeSingle();
  return row == null ? null : PurchaseOrder.fromJson(row);
});

final poLinesProvider = FutureProvider.autoDispose.family<List<PoLine>, String>((ref, id) async {
  final rows = await ref.watch(supabaseProvider).from('purchase_order_items').select('*, products(tracking_type)').eq('po_id', id).order('line_no');
  return [for (final r in rows) PoLine.fromJson(r)];
});

final poEventsProvider = FutureProvider.autoDispose.family<List<Map<String, dynamic>>, String>((ref, id) async {
  final rows = await ref.watch(supabaseProvider).from('purchase_order_events').select().eq('po_id', id).order('created_at', ascending: false);
  return asRows(rows);
});

final poReceiptsProvider = FutureProvider.autoDispose.family<List<Map<String, dynamic>>, String>((ref, id) async {
  final rows = await ref.watch(supabaseProvider).from('purchase_order_receipts').select('received_on, purchase_id, purchases(purchase_no)').eq('po_id', id).order('created_at');
  return asRows(rows);
});

final poReportProvider = FutureProvider.autoDispose.family<Map<String, dynamic>, ({DateTime from, DateTime to})>((ref, r) async {
  final res = await ref.watch(supabaseProvider).rpc('purchase_order_report', params: {'p_from': Fmt.iso(r.from), 'p_to': Fmt.iso(r.to), 'p_supplier': null});
  return asMap(res);
});

final supplierCatalogProvider = FutureProvider.autoDispose.family<List<SupplierProduct>, String>((ref, supplierId) async {
  final rows = await ref.watch(supabaseProvider).from('supplier_products_view').select().eq('supplier_id', supplierId).order('product_name');
  return [for (final r in rows) SupplierProduct.fromJson(r)];
});

/// Every supplier that sells one product, with cost, lead time and the cheapest flagged.
final productSuppliersProvider = FutureProvider.autoDispose.family<List<SupplierProduct>, String>((ref, productId) async {
  final rows = await ref.watch(supabaseProvider).from('supplier_products_view').select().eq('product_id', productId).order('unit_cost');
  return [for (final r in rows) SupplierProduct.fromJson(r)];
});

final catalogCostHistoryProvider = FutureProvider.autoDispose.family<List<Map<String, dynamic>>, String>((ref, id) async {
  final rows = await ref.watch(supabaseProvider).from('supplier_cost_history').select().eq('supplier_product_id', id).order('changed_at', ascending: false).limit(30);
  return asRows(rows);
});

class OrdersRepository {
  OrdersRepository(this._ref);

  final Ref _ref;

  dynamic _rpc(String fn, Map<String, dynamic> params) => _ref.read(supabaseProvider).rpc(fn, params: params);

  Future<Map<String, dynamic>> saveOrder(Map<String, dynamic> p) async => asMap(await _rpc('save_purchase_order', {'p': p}));
  Future<String> submit(String id) async => (await _rpc('submit_purchase_order', {'p_id': id})).toString();
  Future<String> decide(String id, bool approve, String? note) async => (await _rpc('decide_purchase_order', {'p_id': id, 'p_approve': approve, 'p_note': note})).toString();
  Future<void> send(String id) async => await _rpc('send_purchase_order', {'p_id': id});
  Future<void> cancel(String id, String reason) async => await _rpc('cancel_purchase_order', {'p_id': id, 'p_reason': reason});
  Future<void> close(String id, String reason) async => await _rpc('close_purchase_order', {'p_id': id, 'p_reason': reason});
  Future<Map<String, dynamic>> receive(Map<String, dynamic> p) async => asMap(await _rpc('receive_purchase_order', {'p': p}));

  Future<String> saveCatalogItem(Map<String, dynamic> p) async => (await _rpc('save_supplier_product', {'p': p})).toString();
  Future<void> deleteCatalogItem(String id) async => await _rpc('delete_supplier_product', {'p_id': id});

  /// The catalogue entry for one supplier and product, or null.
  Future<SupplierProduct?> catalogEntry(String supplierId, String productId) async {
    final rows = await _ref.read(supabaseProvider).from('supplier_products_view').select().eq('supplier_id', supplierId).eq('product_id', productId).limit(1);
    return rows.isEmpty ? null : SupplierProduct.fromJson(rows.first);
  }
}

final ordersRepoProvider = Provider<OrdersRepository>(OrdersRepository.new);
