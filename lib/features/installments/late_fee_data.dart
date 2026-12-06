import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/data/providers.dart';
import '../../core/utils/format.dart';
import '../../core/utils/json.dart';

/// The late fee rule the owner saved in Settings. Nothing is charged until it is switched on.
class LateFeeConfig {
  const LateFeeConfig({
    this.enabled = false,
    this.type = 'flat',
    this.rate = 0,
    this.graceDays = 0,
    this.period = 'once',
    this.cap,
    this.capPercent,
  });

  final bool enabled;

  /// flat or percent
  final String type;
  final double rate;
  final int graceDays;

  /// once, weekly or monthly
  final String period;
  final double? cap;
  final double? capPercent;

  factory LateFeeConfig.fromSettings(Map<String, dynamic> s) => LateFeeConfig(
        enabled: s['late_fee_enabled'] == true,
        type: (s['late_fee_type'] as String?) ?? 'flat',
        rate: dbl(s['late_fee_rate']),
        graceDays: intOf(s['late_fee_grace_days']),
        period: (s['late_fee_period'] as String?) ?? 'once',
        cap: dblOrNull(s['late_fee_cap']),
        capPercent: dblOrNull(s['late_fee_cap_percent']),
      );

  /// One sentence for the owner and for the plan screen.
  String describe() {
    if (!enabled) return 'Late fees are off.';
    final amount = type == 'flat' ? Fmt.money(rate) : '${Fmt.qty(rate)}% of the unpaid installment';
    final when = graceDays > 0 ? 'after $graceDays day(s) past the due date' : 'from the day after the due date';
    final repeat = switch (period) {
      'weekly' => ', repeated every week',
      'monthly' => ', repeated every month',
      _ => ', charged once per installment',
    };
    final caps = [if (cap != null) 'at most ${Fmt.money(cap)}', if (capPercent != null) 'at most ${Fmt.qty(capPercent)}% of the installment'];
    return '$amount $when$repeat${caps.isEmpty ? '' : ' (${caps.join(', ')} per installment)'}.';
  }
}

class LateFeeEntry {
  const LateFeeEntry({
    required this.id,
    required this.installmentNo,
    required this.dueDate,
    required this.chargedOn,
    required this.periodNo,
    required this.amount,
    required this.paid,
    required this.status,
    this.reason,
  });

  final String id;
  final int installmentNo;
  final DateTime? dueDate;
  final DateTime? chargedOn;
  final int periodNo;
  final double amount;
  final double paid;
  final String status;
  final String? reason;

  double get remaining => amount - paid;

  factory LateFeeEntry.fromJson(Map<String, dynamic> j) => LateFeeEntry(
        id: j['id'] as String,
        installmentNo: intOf(j['installment_no']),
        dueDate: parseDate(j['due_date']),
        chargedOn: parseDate(j['charged_on']),
        periodNo: intOf(j['period_no']),
        amount: dbl(j['amount']),
        paid: dbl(j['paid']),
        status: (j['status'] as String?) ?? 'open',
        reason: j['reason'] as String?,
      );
}

class PlanLateFees {
  const PlanLateFees({required this.open, required this.charged, required this.exempt, required this.fees});

  final double open;
  final double charged;
  final bool exempt;
  final List<LateFeeEntry> fees;

  factory PlanLateFees.fromJson(Map<String, dynamic> j) => PlanLateFees(
        open: dbl(j['open']),
        charged: dbl(j['charged']),
        exempt: j['exempt'] == true,
        fees: [for (final r in asRows(j['fees'])) LateFeeEntry.fromJson(r)],
      );
}

class LateFeeReport {
  const LateFeeReport({required this.charged, required this.collected, required this.waived, required this.open, required this.byCustomer});

  final double charged;
  final double collected;
  final double waived;
  final double open;
  final List<Map<String, dynamic>> byCustomer;

  factory LateFeeReport.fromJson(Map<String, dynamic> j) => LateFeeReport(
        charged: dbl(j['charged']),
        collected: dbl(j['collected']),
        waived: dbl(j['waived']),
        open: dbl(j['open']),
        byCustomer: asRows(j['by_customer']),
      );
}

class LateFeeRepository {
  LateFeeRepository(this._ref);
  final Ref _ref;

  Future<PlanLateFees> forPlan(String planId) async {
    final res = await _ref.read(supabaseProvider).rpc('plan_late_fees', params: {'p_plan': planId});
    return PlanLateFees.fromJson(asMap(res));
  }

  Future<void> saveSettings(Map<String, dynamic> settings) async {
    await _ref.read(supabaseProvider).rpc('save_late_fee_settings', params: {'p': settings});
  }

  Future<Map<String, dynamic>> collect({required String planId, required double amount, required String accountId, required String clientRef, String? reference}) async {
    final res = await _ref.read(supabaseProvider).rpc('collect_late_fee', params: {
      'p': {'plan_id': planId, 'amount': amount, 'account_id': accountId, 'client_ref': clientRef, 'reference': reference},
    });
    return asMap(res);
  }

  Future<void> waive(String feeId, String reason) async {
    await _ref.read(supabaseProvider).rpc('waive_late_fee', params: {'p_id': feeId, 'p_reason': reason});
  }

  Future<void> setExempt(String planId, bool exempt) async {
    await _ref.read(supabaseProvider).rpc('set_plan_late_fee_exempt', params: {'p_plan': planId, 'p_exempt': exempt});
  }

  /// Charges what has come due now, for people who do not want to wait for the daily job. Returns how many fees were added.
  Future<int> runNow() async {
    final res = await _ref.read(supabaseProvider).rpc('run_late_fees');
    return intOf(res);
  }

  Future<LateFeeReport> report(DateTime? from, DateTime? to) async {
    final res = await _ref.read(supabaseProvider).rpc('late_fee_report', params: {
      'p_from': from == null ? null : Fmt.iso(from),
      'p_to': to == null ? null : Fmt.iso(to),
    });
    return LateFeeReport.fromJson(asMap(res));
  }
}

final lateFeeRepoProvider = Provider<LateFeeRepository>((ref) => LateFeeRepository(ref));

final planLateFeesProvider = FutureProvider.autoDispose.family<PlanLateFees, String>((ref, planId) {
  return ref.watch(lateFeeRepoProvider).forPlan(planId);
});

final lateFeeReportProvider = FutureProvider.autoDispose.family<LateFeeReport, ({DateTime from, DateTime to})>((ref, r) {
  return ref.watch(lateFeeRepoProvider).report(r.from, r.to);
});
