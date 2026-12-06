import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/data/providers.dart';
import '../../core/utils/json.dart';

const approvalTypes = <String, String>{
  'sale_discount': 'Discounts',
  'sale_void': 'Voiding a sale',
  'sales_return': 'Sales returns and exchanges',
  'stock_adjustment': 'Stock adjustments and counts',
  'expense': 'Expenses',
  'payment_correction': 'Correcting a customer payment',
};

/// Name of any approval type, including the ones that have no editable limit (selling above a customer's credit limit).
String approvalTypeLabel(String type) => approvalTypes[type] ?? (type == 'credit_limit' ? 'Credit above the limit' : type);

/// What the limit means for each type.
const approvalLimitHint = <String, String>{
  'sale_discount': 'Discount percentage from which approval is needed',
  'sale_void': 'Sale value from which approval is needed',
  'sales_return': 'Return value from which approval is needed',
  'stock_adjustment': 'Value at cost from which approval is needed',
  'expense': 'Expense amount from which approval is needed',
  'payment_correction': 'Payment amount from which approval is needed',
};

class ApprovalRequest {
  const ApprovalRequest({
    required this.id,
    required this.requestNo,
    required this.type,
    required this.status,
    required this.summary,
    required this.amount,
    required this.requestedBy,
    required this.requestedAt,
    required this.expiresAt,
    this.reason,
    this.decidedBy,
    this.decidedAt,
    this.decisionNote,
    this.entityType,
    this.entityId,
  });

  final String id;
  final String requestNo;
  final String type;
  final String status;
  final String summary;
  final double amount;
  final String requestedBy;
  final DateTime requestedAt;
  final DateTime expiresAt;
  final String? reason;
  final String? decidedBy;
  final DateTime? decidedAt;
  final String? decisionNote;
  final String? entityType;
  final String? entityId;

  bool get isPending => status == 'pending';
  bool get isUsable => status == 'approved' && expiresAt.isAfter(DateTime.now());

  factory ApprovalRequest.fromJson(Map<String, dynamic> j) => ApprovalRequest(
        id: j['id'] as String,
        requestNo: j['request_no'] as String,
        type: j['action_type'] as String,
        status: j['status'] as String,
        summary: j['summary'] as String,
        amount: dbl(j['amount']),
        requestedBy: j['requested_by'] as String,
        requestedAt: parseDate(j['requested_at'])!,
        expiresAt: parseDate(j['expires_at'])!,
        reason: j['reason'] as String?,
        decidedBy: j['decided_by'] as String?,
        decidedAt: parseDate(j['decided_at']),
        decisionNote: j['decision_note'] as String?,
        entityType: j['entity_type'] as String?,
        entityId: j['entity_id'] as String?,
      );
}

class ApprovalRule {
  const ApprovalRule({required this.type, required this.enabled, this.threshold});
  final String type;
  final bool enabled;
  final double? threshold;
}

/// Names of the people in the business, by user id.
final memberNamesProvider = FutureProvider.autoDispose<Map<String, String>>((ref) async {
  final user = ref.watch(currentUserProvider);
  final rows = await ref.watch(supabaseProvider).from('business_members').select('user_id, full_name').eq('business_id', user.business.id);
  return {for (final r in rows) r['user_id'] as String: (r['full_name'] as String?) ?? 'Unknown'};
});

/// Requests waiting for this person to decide (everyone's, for people who may approve).
final pendingApprovalsProvider = FutureProvider.autoDispose<List<ApprovalRequest>>((ref) async {
  final user = ref.watch(currentUserProvider);
  final rows = await ref
      .watch(supabaseProvider)
      .from('approval_requests')
      .select()
      .eq('business_id', user.business.id)
      .eq('status', 'pending')
      .gt('expires_at', DateTime.now().toUtc().toIso8601String())
      .order('requested_at');
  return [for (final r in rows) ApprovalRequest.fromJson(r)];
});

/// Requests this person made, newest first.
final myApprovalsProvider = FutureProvider.autoDispose<List<ApprovalRequest>>((ref) async {
  final user = ref.watch(currentUserProvider);
  final rows = await ref
      .watch(supabaseProvider)
      .from('approval_requests')
      .select()
      .eq('business_id', user.business.id)
      .eq('requested_by', user.userId)
      .order('requested_at', ascending: false)
      .limit(60);
  return [for (final r in rows) ApprovalRequest.fromJson(r)];
});

/// Decided requests of everyone, for the people who may approve (history).
final decidedApprovalsProvider = FutureProvider.autoDispose<List<ApprovalRequest>>((ref) async {
  final user = ref.watch(currentUserProvider);
  final rows = await ref
      .watch(supabaseProvider)
      .from('approval_requests')
      .select()
      .eq('business_id', user.business.id)
      .neq('status', 'pending')
      .order('requested_at', ascending: false)
      .limit(60);
  return [for (final r in rows) ApprovalRequest.fromJson(r)];
});

final approvalRulesProvider = FutureProvider.autoDispose<Map<String, ApprovalRule>>((ref) async {
  final user = ref.watch(currentUserProvider);
  final rows = await ref.watch(supabaseProvider).from('approval_rules').select().eq('business_id', user.business.id);
  return {
    for (final r in rows) r['action_type'] as String: ApprovalRule(type: r['action_type'] as String, enabled: r['enabled'] == true, threshold: dblOrNull(r['threshold'])),
  };
});

class ApprovalsRepository {
  ApprovalsRepository(this._ref);
  final Ref _ref;

  Future<void> decide(String id, bool approve, {String? note}) async {
    await _ref.read(supabaseProvider).rpc('decide_approval', params: {'p_id': id, 'p_approve': approve, 'p_note': note});
  }

  Future<void> cancel(String id) async {
    await _ref.read(supabaseProvider).rpc('cancel_approval', params: {'p_id': id});
  }

  Future<Map<String, dynamic>> request({
    required String type,
    required String summary,
    double amount = 0,
    String? reason,
    String? entityType,
    String? entityId,
  }) async {
    final res = await _ref.read(supabaseProvider).rpc('request_approval', params: {
      'p': {'action_type': type, 'summary': summary, 'amount': amount, 'reason': reason, 'entity_type': entityType, 'entity_id': entityId},
    });
    return asMap(res);
  }

  Future<void> saveRule(String type, {required bool enabled, double? threshold}) async {
    await _ref.read(supabaseProvider).rpc('save_approval_rule', params: {
      'p': {'action_type': type, 'enabled': enabled, 'threshold': threshold},
    });
  }
}

final approvalsRepoProvider = Provider<ApprovalsRepository>((ref) => ApprovalsRepository(ref));
