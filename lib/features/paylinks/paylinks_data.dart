import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/data/providers.dart';
import '../../core/utils/json.dart';

/// A link a customer can open without signing in. The address is shown once, when it is created.
class CreatedLink {
  const CreatedLink({required this.id, required this.token, required this.path, required this.expiresAt});

  final String id;
  final String token;
  final String path;
  final DateTime expiresAt;

  factory CreatedLink.fromJson(Map<String, dynamic> j) => CreatedLink(
        id: j['id'] as String,
        token: j['token'] as String,
        path: j['path'] as String,
        expiresAt: parseDate(j['expires_at']) ?? DateTime.now(),
      );
}

class PortalLinkRow {
  const PortalLinkRow({required this.id, required this.status, required this.expiresAt, required this.useCount, this.label, this.lastUsedAt});

  final String id;
  final String? label;

  /// active, expired or revoked
  final String status;
  final DateTime? expiresAt;
  final DateTime? lastUsedAt;
  final int useCount;

  factory PortalLinkRow.fromJson(Map<String, dynamic> j) => PortalLinkRow(
        id: j['id'] as String,
        label: j['label'] as String?,
        status: (j['status'] as String?) ?? 'active',
        expiresAt: parseDate(j['expires_at']),
        lastUsedAt: parseDate(j['last_used_at']),
        useCount: intOf(j['use_count']),
      );
}

class PaymentLinkRow {
  const PaymentLinkRow({
    required this.id,
    required this.customerId,
    required this.customerName,
    required this.linkType,
    required this.amount,
    required this.status,
    required this.createdAt,
    this.description,
    this.invoiceNo,
    this.planNo,
    this.expiresAt,
    this.claimRef,
    this.claimName,
    this.claimPhone,
    this.provider,
    this.providerRef,
    this.reviewNote,
    this.receiptNo,
    this.paidAt,
  });

  final String id;
  final String customerId;
  final String customerName;
  final String linkType;
  final double amount;

  /// active, claimed, paid, cancelled or expired
  final String status;
  final DateTime createdAt;
  final String? description;
  final String? invoiceNo;
  final String? planNo;
  final DateTime? expiresAt;
  final String? claimRef;
  final String? claimName;
  final String? claimPhone;
  final String? provider;
  final String? providerRef;
  final String? reviewNote;
  final String? receiptNo;
  final DateTime? paidAt;

  bool get canConfirm => status == 'active' || status == 'claimed';

  factory PaymentLinkRow.fromJson(Map<String, dynamic> j) => PaymentLinkRow(
        id: j['id'] as String,
        customerId: j['customer_id'] as String,
        customerName: (j['customer_name'] as String?) ?? '',
        linkType: j['link_type'] as String,
        amount: dbl(j['amount']),
        status: j['status'] as String,
        createdAt: parseDate(j['created_at']) ?? DateTime.now(),
        description: j['description'] as String?,
        invoiceNo: j['invoice_no'] as String?,
        planNo: j['plan_no'] as String?,
        expiresAt: parseDate(j['expires_at']),
        claimRef: j['claim_ref'] as String?,
        claimName: j['claim_name'] as String?,
        claimPhone: j['claim_phone'] as String?,
        provider: j['provider'] as String?,
        providerRef: j['provider_ref'] as String?,
        reviewNote: j['review_note'] as String?,
        receiptNo: j['receipt_no'] as String?,
        paidAt: parseDate(j['paid_at']),
      );
}

typedef PaymentLinkQuery = ({String status});

class PaylinksRepository {
  PaylinksRepository(this._ref);
  final Ref _ref;

  Future<CreatedLink> createPortalLink({required String customerId, int days = 30, String? label}) async {
    final res = await _ref.read(supabaseProvider).rpc('create_portal_link', params: {
      'p': {'customer_id': customerId, 'days': days, 'label': label},
    });
    return CreatedLink.fromJson(asMap(res));
  }

  Future<void> revokePortalLink(String id) async {
    await _ref.read(supabaseProvider).rpc('revoke_portal_link', params: {'p_id': id});
  }

  Future<List<PortalLinkRow>> portalLinks(String customerId) async {
    final rows = await _ref.read(supabaseProvider).rpc('portal_links_for', params: {'p_customer': customerId});
    return [for (final r in asRows(rows)) PortalLinkRow.fromJson(r)];
  }

  Future<CreatedLink> createPaymentLink({required String customerId, required double amount, String? saleId, String? planId, String? description, int days = 7}) async {
    final res = await _ref.read(supabaseProvider).rpc('create_payment_link', params: {
      'p': {'customer_id': customerId, 'amount': amount, 'sale_id': saleId, 'plan_id': planId, 'description': description, 'days': days},
    });
    return CreatedLink.fromJson(asMap(res));
  }

  Future<void> cancelPaymentLink(String id, String? reason) async {
    await _ref.read(supabaseProvider).rpc('cancel_payment_link', params: {'p_id': id, 'p_reason': reason});
  }

  Future<Map<String, dynamic>> confirmPaymentLink({required String id, required String accountId, String? reference}) async {
    final res = await _ref.read(supabaseProvider).rpc('confirm_payment_link', params: {'p_id': id, 'p_account': accountId, 'p_reference': reference});
    return asMap(res);
  }

  Future<List<PaymentLinkRow>> paymentLinks(PaymentLinkQuery q) async {
    var query = _ref.read(supabaseProvider).from('payment_links_view').select();
    if (q.status != 'all') query = query.eq('status', q.status);
    final rows = await query.order('created_at', ascending: false).limit(200);
    return [for (final r in rows) PaymentLinkRow.fromJson(r)];
  }

  /// Online payment settings: the account online money lands in, the instructions and the accounts customers pay to.
  Future<void> saveOnlinePaymentSettings({String? accountId, String? instructions, required List<Map<String, String>> accounts}) async {
    await _ref.read(supabaseProvider).rpc('save_online_payment_settings', params: {
      'p': {'account_id': accountId, 'instructions': instructions, 'accounts': accounts},
    });
  }

  /// The signing key a payment gateway uses when it calls the payment-webhook function. Shown once.
  Future<String> rotateWebhookSecret() async {
    final res = await _ref.read(supabaseProvider).rpc('rotate_webhook_secret', params: {'p_kind': 'payment'});
    return res.toString();
  }

  // Public pages: no sign-in. The token is the only key.
  Future<Map<String, dynamic>> portalData(String token) async {
    final res = await _ref.read(supabaseProvider).rpc('portal_data', params: {'p_token': token});
    return asMap(res);
  }

  Future<Map<String, dynamic>> paymentLinkPublic(String token) async {
    final res = await _ref.read(supabaseProvider).rpc('payment_link_public', params: {'p_token': token});
    return asMap(res);
  }

  Future<void> submitClaim({required String token, required String txnRef, String? phone, String? name}) async {
    await _ref.read(supabaseProvider).rpc('submit_payment_claim', params: {'p_token': token, 'p_txn_ref': txnRef, 'p_payer_phone': phone, 'p_payer_name': name});
  }
}

final paylinksRepoProvider = Provider<PaylinksRepository>((ref) => PaylinksRepository(ref));

final portalLinksProvider = FutureProvider.autoDispose.family<List<PortalLinkRow>, String>((ref, customerId) {
  return ref.watch(paylinksRepoProvider).portalLinks(customerId);
});

final paymentLinksProvider = FutureProvider.autoDispose.family<List<PaymentLinkRow>, PaymentLinkQuery>((ref, q) {
  return ref.watch(paylinksRepoProvider).paymentLinks(q);
});

final portalDataProvider = FutureProvider.autoDispose.family<Map<String, dynamic>, String>((ref, token) {
  return ref.watch(paylinksRepoProvider).portalData(token);
});

final paymentLinkPublicProvider = FutureProvider.autoDispose.family<Map<String, dynamic>, String>((ref, token) {
  return ref.watch(paylinksRepoProvider).paymentLinkPublic(token);
});
