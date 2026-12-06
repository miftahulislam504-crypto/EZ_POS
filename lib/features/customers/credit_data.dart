import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/data/providers.dart';
import '../../core/utils/json.dart';

/// A customer's credit position: the limit that applies, what is owed now and what is left to sell on credit.
class CreditStatus {
  const CreditStatus({required this.balance, required this.onHold, required this.canOverride, this.limit, this.ownLimit, this.available, this.note});

  /// The limit that applies (the customer's own, else the business default). Null means no limit.
  final double? limit;

  /// The limit saved on this customer. Null means they use the business default, or none.
  final double? ownLimit;
  final double balance;
  final double? available;
  final bool onHold;
  final String? note;
  final bool canOverride;

  bool get hasLimit => limit != null;
  bool get isOver => limit != null && balance > limit! + 0.004;

  factory CreditStatus.fromJson(Map<String, dynamic> j) => CreditStatus(
        limit: dblOrNull(j['limit']),
        ownLimit: dblOrNull(j['own_limit']),
        balance: dbl(j['balance']),
        available: dblOrNull(j['available']),
        onHold: j['on_hold'] == true,
        note: j['note'] as String?,
        canOverride: j['can_override'] == true,
      );
}

class CreditRepository {
  CreditRepository(this._ref);
  final Ref _ref;

  Future<CreditStatus> status(String customerId) async {
    final res = await _ref.read(supabaseProvider).rpc('customer_credit_status', params: {'p_customer': customerId});
    return CreditStatus.fromJson(asMap(res));
  }

  /// An empty limit removes the customer's own limit.
  Future<void> setLimit({required String customerId, double? limit, required bool hold, String? note}) async {
    await _ref.read(supabaseProvider).rpc('set_credit_limit', params: {
      'p': {'customer_id': customerId, 'credit_limit': limit, 'credit_hold': hold, 'credit_note': note ?? ''},
    });
  }
}

final creditRepoProvider = Provider<CreditRepository>((ref) => CreditRepository(ref));

final creditStatusProvider = FutureProvider.autoDispose.family<CreditStatus, String>((ref, customerId) {
  return ref.watch(creditRepoProvider).status(customerId);
});
