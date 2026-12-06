import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/data/providers.dart';
import '../../core/utils/format.dart';
import '../../core/utils/json.dart';

class CommissionRule {
  const CommissionRule({
    required this.id,
    required this.name,
    required this.scope,
    required this.basis,
    required this.ratePercent,
    required this.isActive,
    this.scopeId,
    this.userId,
  });

  final String id;
  final String name;

  /// all, category, brand or product
  final String scope;
  final String? scopeId;
  final String? userId;

  /// net_sales or gross_profit
  final String basis;
  final double ratePercent;
  final bool isActive;

  String get basisLabel => basis == 'gross_profit' ? 'of gross profit' : 'of net sales';

  factory CommissionRule.fromJson(Map<String, dynamic> j) => CommissionRule(
        id: j['id'] as String,
        name: j['name'] as String,
        scope: j['scope'] as String,
        scopeId: j['scope_id'] as String?,
        userId: j['user_id'] as String?,
        basis: j['basis'] as String,
        ratePercent: dbl(j['rate_percent']),
        isActive: j['is_active'] != false,
      );
}

class CommissionPerson {
  const CommissionPerson({
    required this.userId,
    required this.name,
    required this.sales,
    required this.returned,
    required this.net,
    required this.paid,
    required this.open,
    required this.saleCount,
    this.role,
  });

  final String userId;
  final String name;
  final String? role;
  final double sales;
  final double returned;
  final double net;
  final double paid;
  final double open;
  final int saleCount;

  factory CommissionPerson.fromJson(Map<String, dynamic> j) => CommissionPerson(
        userId: j['user_id'] as String,
        name: (j['full_name'] as String?) ?? 'Unknown',
        role: j['role'] as String?,
        sales: dbl(j['sales_commission']),
        returned: dbl(j['returned_commission']),
        net: dbl(j['net_commission']),
        paid: dbl(j['paid_commission']),
        open: dbl(j['open_commission']),
        saleCount: intOf(j['sale_count']),
      );
}

/// Commission on sales the customer has not paid yet. It is earned as the money comes in.
class CommissionPending {
  const CommissionPending({required this.userId, required this.name, required this.amount, required this.saleCount});

  final String userId;
  final String name;
  final double amount;
  final int saleCount;

  factory CommissionPending.fromJson(Map<String, dynamic> j) => CommissionPending(
        userId: j['user_id'] as String,
        name: (j['full_name'] as String?) ?? 'Unknown',
        amount: dbl(j['pending_commission']),
        saleCount: intOf(j['sale_count']),
      );
}

class CommissionEntry {
  const CommissionEntry({required this.id, required this.type, required this.amount, required this.basisAmount, required this.createdAt, required this.paid, this.invoiceNo});

  final String id;

  /// sale (booked before commission followed payment), collection, return, void or correction
  final String type;
  final double amount;
  final double basisAmount;
  final DateTime createdAt;
  final bool paid;
  final String? invoiceNo;

  String get typeLabel => switch (type) {
        'collection' => 'Customer payment',
        'correction' => 'Payment reversed',
        'return' => 'Return',
        'void' => 'Voided sale',
        _ => 'Sale',
      };

  factory CommissionEntry.fromJson(Map<String, dynamic> j) => CommissionEntry(
        id: j['id'] as String,
        type: j['entry_type'] as String,
        amount: dbl(j['amount']),
        basisAmount: dbl(j['basis_amount']),
        createdAt: parseDate(j['created_at']) ?? DateTime.now(),
        paid: j['payout_id'] != null,
        invoiceNo: (j['sales'] as Map?)?['invoice_no'] as String?,
      );
}

typedef CommissionQuery = ({DateTime from, DateTime to});
typedef CommissionEntriesQuery = ({String userId, DateTime from, DateTime to});

class CommissionRepository {
  CommissionRepository(this._ref);
  final Ref _ref;

  Future<List<CommissionPerson>> summary(CommissionQuery q) async {
    final rows = await _ref.read(supabaseProvider).rpc('commission_summary', params: {'p_from': Fmt.iso(q.from), 'p_to': Fmt.iso(q.to), 'p_user': null});
    return [for (final r in asRows(rows)) CommissionPerson.fromJson(r)];
  }

  Future<List<CommissionPending>> pending() async {
    final rows = await _ref.read(supabaseProvider).rpc('commission_pending', params: {'p_user': null});
    return [for (final r in asRows(rows)) CommissionPending.fromJson(r)];
  }

  Future<List<CommissionEntry>> entries(CommissionEntriesQuery q) async {
    final rows = await _ref
        .read(supabaseProvider)
        .from('commission_entries')
        .select('id, entry_type, amount, basis_amount, created_at, payout_id, sales(invoice_no)')
        .eq('user_id', q.userId)
        .gte('created_at', DateTime(q.from.year, q.from.month, q.from.day).toUtc().toIso8601String())
        .lt('created_at', DateTime(q.to.year, q.to.month, q.to.day).add(const Duration(days: 1)).toUtc().toIso8601String())
        .order('created_at', ascending: false)
        .limit(300);
    return [for (final r in rows) CommissionEntry.fromJson(r)];
  }

  Future<List<CommissionRule>> rules() async {
    final rows = await _ref.read(supabaseProvider).from('commission_rules').select().order('created_at');
    return [for (final r in rows) CommissionRule.fromJson(r)];
  }

  Future<void> saveRule(Map<String, dynamic> payload) async {
    await _ref.read(supabaseProvider).rpc('save_commission_rule', params: {'p': payload});
  }

  Future<void> deleteRule(String id) async {
    await _ref.read(supabaseProvider).rpc('delete_commission_rule', params: {'p_id': id});
  }

  /// Pays out everything open for one person up to a date. Returns {payout_no, amount}.
  Future<Map<String, dynamic>> payOut({required String userId, required String accountId, DateTime? upTo, String? note}) async {
    final res = await _ref.read(supabaseProvider).rpc('pay_commission', params: {
      'p': {'user_id': userId, 'account_id': accountId, 'up_to': upTo == null ? null : Fmt.iso(upTo), 'note': note},
    });
    return asMap(res);
  }
}

final commissionRepoProvider = Provider<CommissionRepository>((ref) => CommissionRepository(ref));

final commissionSummaryProvider = FutureProvider.autoDispose.family<List<CommissionPerson>, CommissionQuery>((ref, q) {
  return ref.watch(commissionRepoProvider).summary(q);
});

final commissionPendingProvider = FutureProvider.autoDispose<List<CommissionPending>>((ref) {
  return ref.watch(commissionRepoProvider).pending();
});

final commissionEntriesProvider = FutureProvider.autoDispose.family<List<CommissionEntry>, CommissionEntriesQuery>((ref, q) {
  return ref.watch(commissionRepoProvider).entries(q);
});

final commissionRulesProvider = FutureProvider.autoDispose<List<CommissionRule>>((ref) {
  return ref.watch(commissionRepoProvider).rules();
});
