import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/data/providers.dart';
import '../../core/utils/format.dart';
import '../../core/utils/json.dart';

// ---------------------------------------------------------------- service tickets

const ticketStatusLabels = {
  'received': 'Received',
  'diagnosing': 'Diagnosing',
  'waiting_approval': 'Waiting for customer',
  'waiting_parts': 'Waiting for parts',
  'in_repair': 'In repair',
  'sent_to_supplier': 'With supplier',
  'ready': 'Ready',
  'delivered': 'Delivered',
  'rejected': 'Rejected',
  'cancelled': 'Cancelled',
};

const ticketKindLabels = {
  'repair': 'Repair',
  'warranty_claim': 'Warranty claim',
  'replacement': 'Replacement',
  'installation': 'Installation',
  'inspection': 'Inspection',
};

class ServiceTicket {
  const ServiceTicket({
    required this.id,
    required this.ticketNo,
    required this.kind,
    required this.priority,
    required this.status,
    required this.productName,
    required this.issue,
    required this.receivedOn,
    required this.warrantyDecision,
    required this.labourCharge,
    required this.discount,
    required this.estimateAmount,
    required this.partsValue,
    required this.billableParts,
    required this.isOverdue,
    required this.ageDays,
    this.customerId,
    this.customerName,
    this.phone,
    this.saleId,
    this.warrantyId,
    this.productId,
    this.serialNo,
    this.accessories,
    this.diagnosis,
    this.resolution,
    this.promisedOn,
    this.completedOn,
    this.deliveredOn,
    this.technicianId,
    this.technicianName,
    this.warrantyEndsOn,
    this.supplierId,
    this.supplierRef,
    this.billSaleId,
    this.billInvoiceNo,
    this.exchangeRequestId,
    this.cancelReason,
    this.branchName,
  });

  final String id;
  final String ticketNo;
  final String kind;
  final String priority;
  final String status;
  final String? customerId;
  final String? customerName;
  final String? phone;
  final String? saleId;
  final String? warrantyId;
  final String? productId;
  final String productName;
  final String? serialNo;
  final String? accessories;
  final String issue;
  final String? diagnosis;
  final String? resolution;
  final DateTime? receivedOn;
  final DateTime? promisedOn;
  final DateTime? completedOn;
  final DateTime? deliveredOn;
  final String? technicianId;
  final String? technicianName;

  /// pending, covered, not_covered or not_applicable
  final String warrantyDecision;
  final DateTime? warrantyEndsOn;
  final double estimateAmount;
  final double labourCharge;
  final double discount;
  final double partsValue;
  final double billableParts;
  final String? supplierId;
  final String? supplierRef;
  final String? billSaleId;
  final String? billInvoiceNo;
  final String? exchangeRequestId;
  final String? cancelReason;
  final String? branchName;
  final bool isOverdue;
  final int ageDays;

  String get statusLabel => ticketStatusLabels[status] ?? status;
  String get kindLabel => ticketKindLabels[kind] ?? kind;
  bool get isClosed => status == 'delivered' || status == 'rejected' || status == 'cancelled';
  bool get isBilled => billSaleId != null;
  bool get isCovered => warrantyDecision == 'covered';

  /// What the customer will be charged: labour and uncovered parts less the ticket discount. Covered jobs cost nothing.
  double get chargeTotal {
    final labour = isCovered ? 0.0 : labourCharge;
    final t = labour + billableParts - discount;
    return t < 0 ? 0 : t;
  }

  factory ServiceTicket.fromJson(Map<String, dynamic> j) => ServiceTicket(
        id: j['id'] as String,
        ticketNo: j['ticket_no'] as String,
        kind: j['kind'] as String,
        priority: j['priority'] as String,
        status: j['status'] as String,
        customerId: j['customer_id'] as String?,
        customerName: j['customer_display'] as String?,
        phone: j['phone_display'] as String?,
        saleId: j['sale_id'] as String?,
        warrantyId: j['warranty_id'] as String?,
        productId: j['product_id'] as String?,
        productName: j['product_name'] as String,
        serialNo: j['serial_no'] as String?,
        accessories: j['accessories'] as String?,
        issue: j['issue'] as String,
        diagnosis: j['diagnosis'] as String?,
        resolution: j['resolution'] as String?,
        receivedOn: parseDate(j['received_on']),
        promisedOn: parseDate(j['promised_on']),
        completedOn: parseDate(j['completed_on']),
        deliveredOn: parseDate(j['delivered_on']),
        technicianId: j['technician_id'] as String?,
        technicianName: j['technician_name'] as String?,
        warrantyDecision: (j['warranty_decision'] as String?) ?? 'pending',
        warrantyEndsOn: parseDate(j['warranty_ends_on']),
        estimateAmount: dbl(j['estimate_amount']),
        labourCharge: dbl(j['labour_charge']),
        discount: dbl(j['discount']),
        partsValue: dbl(j['parts_value']),
        billableParts: dbl(j['billable_parts']),
        supplierId: j['supplier_id'] as String?,
        supplierRef: j['supplier_ref'] as String?,
        billSaleId: j['bill_sale_id'] as String?,
        billInvoiceNo: j['bill_invoice_no'] as String?,
        exchangeRequestId: j['exchange_request_id'] as String?,
        cancelReason: j['cancel_reason'] as String?,
        branchName: j['branch_name'] as String?,
        isOverdue: j['is_overdue'] == true,
        ageDays: intOf(j['age_days']),
      );
}

class TicketPart {
  const TicketPart({required this.id, required this.productId, required this.name, required this.quantity, required this.unitPrice, required this.covered, this.serials = const []});

  final String id;
  final String productId;
  final String name;
  final double quantity;
  final double unitPrice;
  final bool covered;
  final List<String> serials;

  double get lineTotal => quantity * unitPrice;

  factory TicketPart.fromJson(Map<String, dynamic> j) => TicketPart(
        id: j['id'] as String,
        productId: j['product_id'] as String,
        name: j['product_name'] as String,
        quantity: dbl(j['quantity']),
        unitPrice: dbl(j['unit_price']),
        covered: j['covered'] == true,
        serials: [for (final s in (j['serials'] as List? ?? const [])) s.toString()],
      );
}

typedef TicketQuery = ({String status, String search});

final serviceTicketsProvider = FutureProvider.autoDispose.family<List<ServiceTicket>, TicketQuery>((ref, q) async {
  var query = ref.watch(supabaseProvider).from('service_tickets_view').select();
  if (q.status == 'open') {
    query = query.not('status', 'in', '(delivered,rejected,cancelled)');
  } else if (q.status == 'overdue') {
    query = query.eq('is_overdue', true);
  } else if (q.status != 'all') {
    query = query.eq('status', q.status);
  }
  final s = safeSearch(q.search);
  if (s.isNotEmpty) query = query.or('ticket_no.ilike.%$s%,customer_display.ilike.%$s%,phone_display.ilike.%$s%,serial_no.ilike.%$s%,product_name.ilike.%$s%');
  final rows = await query.order('received_on', ascending: false).order('created_at', ascending: false).limit(200);
  return [for (final r in rows) ServiceTicket.fromJson(r)];
});

final serviceTicketProvider = FutureProvider.autoDispose.family<ServiceTicket?, String>((ref, id) async {
  final row = await ref.watch(supabaseProvider).from('service_tickets_view').select().eq('id', id).maybeSingle();
  return row == null ? null : ServiceTicket.fromJson(row);
});

final ticketPartsProvider = FutureProvider.autoDispose.family<List<TicketPart>, String>((ref, id) async {
  final rows = await ref.watch(supabaseProvider).from('service_ticket_parts').select().eq('ticket_id', id).order('created_at');
  return [for (final r in rows) TicketPart.fromJson(r)];
});

final ticketEventsProvider = FutureProvider.autoDispose.family<List<Map<String, dynamic>>, String>((ref, id) async {
  final rows = await ref.watch(supabaseProvider).from('service_ticket_events').select().eq('ticket_id', id).order('created_at', ascending: false);
  return asRows(rows);
});

final serviceReportProvider = FutureProvider.autoDispose.family<Map<String, dynamic>, ({DateTime from, DateTime to})>((ref, r) async {
  final res = await ref.watch(supabaseProvider).rpc('service_report', params: {'p_from': Fmt.iso(r.from), 'p_to': Fmt.iso(r.to)});
  return asMap(res);
});

// ---------------------------------------------------------------- warranty

/// Search by serial or IMEI, invoice number, phone or customer name.
final warrantyLookupProvider = FutureProvider.autoDispose.family<List<Map<String, dynamic>>, String>((ref, query) async {
  if (query.trim().length < 3) return const [];
  final res = await ref.watch(supabaseProvider).rpc('warranty_lookup', params: {'p_query': query.trim()});
  return asRows(res);
});

final customerWarrantiesProvider = FutureProvider.autoDispose.family<List<Map<String, dynamic>>, String>((ref, customerId) async {
  final rows = await ref.watch(supabaseProvider).from('warranties_view').select().eq('customer_id', customerId).order('ends_on', ascending: false).limit(50);
  return asRows(rows);
});

final warrantyEventsProvider = FutureProvider.autoDispose.family<List<Map<String, dynamic>>, String>((ref, id) async {
  final rows = await ref.watch(supabaseProvider).from('warranty_events').select().eq('warranty_id', id).order('created_at', ascending: false);
  return asRows(rows);
});

// ---------------------------------------------------------------- exchange requests

const exchangeStatusLabels = {
  'requested': 'Requested',
  'approved': 'Approved',
  'rejected': 'Rejected',
  'received': 'Goods received',
  'inspected': 'Inspected',
  'completed': 'Completed',
  'cancelled': 'Cancelled',
};

const exchangeReasonLabels = {
  'defective': 'Defective',
  'wrong_item': 'Wrong item',
  'not_needed': 'No longer needed',
  'size_fit': 'Size or fit',
  'warranty_replacement': 'Warranty replacement',
  'other': 'Other',
};

class ExchangeRequest {
  const ExchangeRequest({
    required this.id,
    required this.requestNo,
    required this.saleId,
    required this.invoiceNo,
    required this.status,
    required this.reasonCode,
    required this.requestedAt,
    required this.returnUnits,
    required this.newUnits,
    this.reason,
    this.customerName,
    this.customerPhone,
    this.requestedByName,
    this.decidedByName,
    this.decisionNote,
    this.inspectionNote,
    this.newInvoiceNo,
    this.newSaleId,
    this.serviceTicketId,
  });

  final String id;
  final String requestNo;
  final String saleId;
  final String invoiceNo;
  final String status;
  final String reasonCode;
  final String? reason;
  final DateTime? requestedAt;
  final String? customerName;
  final String? customerPhone;
  final String? requestedByName;
  final String? decidedByName;
  final String? decisionNote;
  final String? inspectionNote;
  final String? newInvoiceNo;
  final String? newSaleId;
  final String? serviceTicketId;
  final double returnUnits;
  final double newUnits;

  String get statusLabel => exchangeStatusLabels[status] ?? status;
  String get reasonLabel => exchangeReasonLabels[reasonCode] ?? reasonCode;
  bool get isOpen => status == 'requested' || status == 'approved' || status == 'received' || status == 'inspected';

  factory ExchangeRequest.fromJson(Map<String, dynamic> j) => ExchangeRequest(
        id: j['id'] as String,
        requestNo: j['request_no'] as String,
        saleId: j['sale_id'] as String,
        invoiceNo: (j['invoice_no'] as String?) ?? '',
        status: j['status'] as String,
        reasonCode: j['reason_code'] as String,
        reason: j['reason'] as String?,
        requestedAt: parseDate(j['requested_at']),
        customerName: j['customer_name'] as String?,
        customerPhone: j['customer_phone'] as String?,
        requestedByName: j['requested_by_name'] as String?,
        decidedByName: j['decided_by_name'] as String?,
        decisionNote: j['decision_note'] as String?,
        inspectionNote: j['inspection_note'] as String?,
        newInvoiceNo: j['new_invoice_no'] as String?,
        newSaleId: j['new_sale_id'] as String?,
        serviceTicketId: j['service_ticket_id'] as String?,
        returnUnits: dbl(j['return_units']),
        newUnits: dbl(j['new_units']),
      );
}

typedef ExchangeQuery = ({String status, String search});

final exchangeRequestsProvider = FutureProvider.autoDispose.family<List<ExchangeRequest>, ExchangeQuery>((ref, q) async {
  var query = ref.watch(supabaseProvider).from('exchange_requests_view').select();
  if (q.status == 'open') {
    query = query.inFilter('status', ['requested', 'approved', 'received', 'inspected']);
  } else if (q.status != 'all') {
    query = query.eq('status', q.status);
  }
  final s = safeSearch(q.search);
  if (s.isNotEmpty) query = query.or('request_no.ilike.%$s%,invoice_no.ilike.%$s%,customer_name.ilike.%$s%,customer_phone.ilike.%$s%');
  final rows = await query.order('requested_at', ascending: false).limit(200);
  return [for (final r in rows) ExchangeRequest.fromJson(r)];
});

final exchangeRequestProvider = FutureProvider.autoDispose.family<ExchangeRequest?, String>((ref, id) async {
  final row = await ref.watch(supabaseProvider).from('exchange_requests_view').select().eq('id', id).maybeSingle();
  return row == null ? null : ExchangeRequest.fromJson(row);
});

final exchangeReturnItemsProvider = FutureProvider.autoDispose.family<List<Map<String, dynamic>>, String>((ref, id) async {
  final rows = await ref.watch(supabaseProvider).from('exchange_request_items').select().eq('request_id', id).order('product_name');
  return asRows(rows);
});

final exchangeNewItemsProvider = FutureProvider.autoDispose.family<List<Map<String, dynamic>>, String>((ref, id) async {
  final rows = await ref.watch(supabaseProvider).from('exchange_request_new_items').select().eq('request_id', id).order('product_name');
  return asRows(rows);
});

final exchangeEventsProvider = FutureProvider.autoDispose.family<List<Map<String, dynamic>>, String>((ref, id) async {
  final rows = await ref.watch(supabaseProvider).from('exchange_request_events').select().eq('request_id', id).order('created_at', ascending: false);
  return asRows(rows);
});

final exchangeReportProvider = FutureProvider.autoDispose.family<Map<String, dynamic>, ({DateTime from, DateTime to})>((ref, r) async {
  final res = await ref.watch(supabaseProvider).rpc('exchange_report', params: {'p_from': Fmt.iso(r.from), 'p_to': Fmt.iso(r.to)});
  return asMap(res);
});

// ---------------------------------------------------------------- repository

class ServiceRepository {
  ServiceRepository(this._ref);

  final Ref _ref;

  dynamic _rpc(String fn, Map<String, dynamic> params) => _ref.read(supabaseProvider).rpc(fn, params: params);

  // warranty
  Future<String> extendWarranty(String id, int months, String reason) async => (await _rpc('extend_warranty', {'p_id': id, 'p_months': months, 'p_reason': reason})).toString();
  Future<void> voidWarranty(String id, String reason) async => await _rpc('void_warranty', {'p_id': id, 'p_reason': reason});

  // tickets
  Future<Map<String, dynamic>> createTicket(Map<String, dynamic> p) async => asMap(await _rpc('create_service_ticket', {'p': p}));
  Future<void> updateTicket(Map<String, dynamic> p) async => await _rpc('update_service_ticket', {'p': p});
  Future<void> setStatus(String id, String status, String? note) async => await _rpc('set_service_status', {'p_id': id, 'p_status': status, 'p_note': note});
  Future<void> decideWarranty(String id, bool covered, String? note) async => await _rpc('decide_warranty_claim', {'p_id': id, 'p_covered': covered, 'p_note': note});
  Future<String> addPart(Map<String, dynamic> p) async => (await _rpc('add_service_part', {'p': p})).toString();
  Future<void> removePart(String id) async => await _rpc('remove_service_part', {'p_part': id});
  Future<Map<String, dynamic>> bill(Map<String, dynamic> p) async => asMap(await _rpc('bill_service_ticket', {'p': p}));
  Future<void> deliver(String id, String? note) async => await _rpc('deliver_service_ticket', {'p_id': id, 'p_note': note});

  // exchanges
  Future<Map<String, dynamic>> requestExchange(Map<String, dynamic> p) async => asMap(await _rpc('request_exchange', {'p': p}));
  Future<void> decideExchange(String id, bool approve, String? note) async => await _rpc('decide_exchange', {'p_id': id, 'p_approve': approve, 'p_note': note});
  Future<void> receiveExchange(String id, String? note) async => await _rpc('receive_exchange_goods', {'p_id': id, 'p_note': note});
  Future<void> inspectExchange(Map<String, dynamic> p) async => await _rpc('inspect_exchange', {'p': p});
  Future<void> cancelExchange(String id, String note) async => await _rpc('cancel_exchange_request', {'p_id': id, 'p_note': note});
  Future<Map<String, dynamic>> completeExchange(Map<String, dynamic> p) async => asMap(await _rpc('complete_exchange_request', {'p': p}));
}

final serviceRepoProvider = Provider<ServiceRepository>(ServiceRepository.new);
