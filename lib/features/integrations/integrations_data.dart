import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/data/providers.dart';
import '../../core/utils/format.dart';
import '../../core/utils/json.dart';

class SalesChannel {
  const SalesChannel({required this.id, required this.name, required this.kind, required this.keyPrefix, required this.branchId, required this.isActive, this.accountId, this.lastUsedAt});

  final String id;
  final String name;
  final String kind;
  final String keyPrefix;
  final String branchId;
  final String? accountId;
  final bool isActive;
  final DateTime? lastUsedAt;

  factory SalesChannel.fromJson(Map<String, dynamic> j) => SalesChannel(
        id: j['id'] as String,
        name: j['name'] as String,
        kind: j['kind'] as String,
        keyPrefix: j['key_prefix'] as String,
        branchId: j['branch_id'] as String,
        accountId: j['account_id'] as String?,
        isActive: j['is_active'] != false,
        lastUsedAt: parseDate(j['last_used_at']),
      );
}

class ChannelOrder {
  const ChannelOrder({required this.id, required this.channelId, required this.externalId, required this.status, required this.createdAt, this.customerName, this.total, this.error});

  final String id;
  final String channelId;
  final String externalId;

  /// imported or failed
  final String status;
  final String? customerName;
  final double? total;
  final String? error;
  final DateTime createdAt;

  factory ChannelOrder.fromJson(Map<String, dynamic> j) => ChannelOrder(
        id: j['id'] as String,
        channelId: j['channel_id'] as String,
        externalId: j['external_id'] as String,
        status: j['status'] as String,
        customerName: j['customer_name'] as String?,
        total: dblOrNull(j['total']),
        error: j['error'] as String?,
        createdAt: parseDate(j['created_at']) ?? DateTime.now(),
      );
}

/// One posting line of the accounting export.
class VoucherLine {
  const VoucherLine({
    required this.date,
    required this.voucherNo,
    required this.voucherType,
    required this.lineNo,
    required this.accountKey,
    required this.accountName,
    required this.debit,
    required this.credit,
    required this.narration,
    required this.mapped,
    this.accountCode,
  });

  final DateTime? date;
  final String voucherNo;
  final String voucherType;
  final int lineNo;
  final String accountKey;
  final String? accountCode;
  final String accountName;
  final double debit;
  final double credit;
  final String narration;
  final bool mapped;

  factory VoucherLine.fromJson(Map<String, dynamic> j) => VoucherLine(
        date: parseDate(j['voucher_date']),
        voucherNo: (j['voucher_no'] as String?) ?? '',
        voucherType: (j['voucher_type'] as String?) ?? '',
        lineNo: intOf(j['line_no']),
        accountKey: (j['account_key'] as String?) ?? '',
        accountCode: j['account_code'] as String?,
        accountName: (j['account_name'] as String?) ?? '',
        debit: dbl(j['debit']),
        credit: dbl(j['credit']),
        narration: (j['narration'] as String?) ?? '',
        mapped: j['mapped'] == true,
      );
}

class ExportCheck {
  const ExportCheck({required this.vouchers, required this.totalDebit, required this.totalCredit, required this.unbalanced, required this.unmappedKeys});

  final int vouchers;
  final double totalDebit;
  final double totalCredit;
  final int unbalanced;
  final List<String> unmappedKeys;

  factory ExportCheck.fromJson(Map<String, dynamic> j) => ExportCheck(
        vouchers: intOf(j['vouchers']),
        totalDebit: dbl(j['total_debit']),
        totalCredit: dbl(j['total_credit']),
        unbalanced: intOf(j['unbalanced_vouchers']),
        unmappedKeys: [for (final k in (j['unmapped_keys'] as List? ?? const [])) k.toString()],
      );
}

class SchedulerStatus {
  const SchedulerStatus({required this.pgCronInstalled, required this.failures, this.lastDaily, this.lastHourly});

  final bool pgCronInstalled;
  final DateTime? lastDaily;
  final DateTime? lastHourly;
  final List<Map<String, dynamic>> failures;

  factory SchedulerStatus.fromJson(Map<String, dynamic> j) => SchedulerStatus(
        pgCronInstalled: j['pg_cron_installed'] == true,
        lastDaily: parseDate(j['last_daily']),
        lastHourly: parseDate(j['last_hourly']),
        failures: asRows(j['failures']),
      );
}

class IntegrationsRepository {
  IntegrationsRepository(this._ref);
  final Ref _ref;

  Future<List<SalesChannel>> channels() async {
    final rows = await _ref.read(supabaseProvider).from('sales_channels').select().order('created_at');
    return [for (final r in rows) SalesChannel.fromJson(r)];
  }

  Future<List<ChannelOrder>> channelOrders({int limit = 60}) async {
    final rows = await _ref.read(supabaseProvider).from('channel_orders').select('id, channel_id, external_id, status, customer_name, total, error, created_at').order('created_at', ascending: false).limit(limit);
    return [for (final r in rows) ChannelOrder.fromJson(r)];
  }

  /// Returns {id, api_key}. The key is shown once.
  Future<Map<String, dynamic>> createChannel({required String name, required String kind, String? accountId, String? branchId}) async {
    final res = await _ref.read(supabaseProvider).rpc('create_sales_channel', params: {
      'p': {'name': name, 'kind': kind, 'account_id': accountId, 'branch_id': branchId},
    });
    return asMap(res);
  }

  Future<String> rotateChannelKey(String id) async {
    final res = await _ref.read(supabaseProvider).rpc('rotate_channel_key', params: {'p_id': id});
    return res.toString();
  }

  Future<void> setChannelActive(String id, bool active) async {
    await _ref.read(supabaseProvider).rpc('set_channel_active', params: {'p_id': id, 'p_active': active});
  }

  Future<Map<String, String>> accountingMap() async {
    final rows = await _ref.read(supabaseProvider).from('accounting_map').select();
    return {for (final r in rows) r['key'] as String: '${r['code'] ?? ''}|${r['name'] ?? ''}'};
  }

  Future<void> saveAccountingMap(List<Map<String, String>> items) async {
    await _ref.read(supabaseProvider).rpc('save_accounting_map', params: {'p': {'items': items}});
  }

  Future<ExportCheck> exportCheck(DateTime from, DateTime to) async {
    final res = await _ref.read(supabaseProvider).rpc('accounting_export_check', params: {'p_from': Fmt.iso(from), 'p_to': Fmt.iso(to)});
    return ExportCheck.fromJson(asMap(res));
  }

  Future<List<VoucherLine>> exportVouchers(DateTime from, DateTime to) async {
    final rows = await _ref.read(supabaseProvider).rpc('accounting_export', params: {'p_from': Fmt.iso(from), 'p_to': Fmt.iso(to)});
    return [for (final r in asRows(rows)) VoucherLine.fromJson(r)];
  }

  Future<SchedulerStatus> schedulerStatus() async {
    final res = await _ref.read(supabaseProvider).rpc('scheduler_status');
    return SchedulerStatus.fromJson(asMap(res));
  }

  Future<List<Map<String, dynamic>>> runScheduledNow() async {
    final res = await _ref.read(supabaseProvider).rpc('run_scheduled_now');
    return asRows(asMap(res)['log']);
  }
}

final integrationsRepoProvider = Provider<IntegrationsRepository>((ref) => IntegrationsRepository(ref));

final channelsProvider = FutureProvider.autoDispose<List<SalesChannel>>((ref) => ref.watch(integrationsRepoProvider).channels());
final channelOrdersProvider = FutureProvider.autoDispose<List<ChannelOrder>>((ref) => ref.watch(integrationsRepoProvider).channelOrders());
final accountingMapProvider = FutureProvider.autoDispose<Map<String, String>>((ref) => ref.watch(integrationsRepoProvider).accountingMap());
final schedulerStatusProvider = FutureProvider.autoDispose<SchedulerStatus>((ref) => ref.watch(integrationsRepoProvider).schedulerStatus());
