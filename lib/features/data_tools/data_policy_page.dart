import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/data/providers.dart';
import '../../core/errors.dart';
import '../../core/security/password_confirm.dart';
import '../../core/theme/app_colors.dart';
import '../../core/utils/format.dart';
import '../../core/utils/json.dart';
import '../../core/widgets/buttons.dart';
import '../../core/widgets/feedback.dart';
import '../../core/widgets/inputs.dart';
import '../../core/widgets/layout.dart';
import '../../core/widgets/surfaces.dart';
import 'package:go_router/go_router.dart';

class DataPolicy {
  const DataPolicy({
    required this.retentionDays,
    required this.activityCount,
    required this.notificationCount,
    required this.messageCount,
    this.closureRequestedAt,
    this.closureReason,
    this.closureEffectiveOn,
    this.lastFullExport,
  });

  final int retentionDays;
  final int activityCount;
  final int notificationCount;
  final int messageCount;
  final DateTime? closureRequestedAt;
  final String? closureReason;
  final DateTime? closureEffectiveOn;
  final DateTime? lastFullExport;

  bool get closureOpen => closureRequestedAt != null;

  factory DataPolicy.fromJson(Map<String, dynamic> j) {
    final r = j['records'] is Map ? asMap(j['records']) : const <String, dynamic>{};
    return DataPolicy(
      retentionDays: intOf(j['activity_retention_days']),
      activityCount: intOf(r['activity_log']),
      notificationCount: intOf(r['notifications']),
      messageCount: intOf(r['messages']),
      closureRequestedAt: parseDate(j['closure_requested_at']),
      closureReason: j['closure_reason'] as String?,
      closureEffectiveOn: parseDate(j['closure_effective_on']),
      lastFullExport: parseDate(j['last_full_export']),
    );
  }
}

final dataPolicyProvider = FutureProvider.autoDispose<DataPolicy>((ref) async => DataPolicy.fromJson(asMap(await ref.watch(supabaseProvider).rpc('get_data_policy'))));

/// Backup, retention and closing the business. The owner changes these. Others with export rights can read them.
class DataPolicyPage extends ConsumerStatefulWidget {
  const DataPolicyPage({super.key});

  @override
  ConsumerState<DataPolicyPage> createState() => _DataPolicyPageState();
}

class _DataPolicyPageState extends ConsumerState<DataPolicyPage> {
  final _days = TextEditingController();
  bool _seeded = false;
  bool _busy = false;

  @override
  void dispose() {
    _days.dispose();
    super.dispose();
  }

  Future<void> _run(Future<void> Function() action, String done) async {
    setState(() => _busy = true);
    try {
      await action();
      ref.invalidate(dataPolicyProvider);
      if (mounted) showToast(context, done);
    } catch (e) {
      if (mounted) showToast(context, friendlyError(e), error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _saveDays() => _run(() => ref.read(supabaseProvider).rpc('save_data_policy', params: {'p': {'activity_retention_days': int.tryParse(_days.text.trim())}}), 'Retention saved');

  Future<void> _purge() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Clear old working data?'),
        content: const Text(
          'This removes old activity entries, read notifications, finished messages and old approval requests that are past their keeping period. '
          'Sales, payments, stock, ledgers and every other financial record stay.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Clear it')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    if (!await confirmSensitive(context, ref)) return;
    await _run(() async {
      final res = asMap(await ref.read(supabaseProvider).rpc('purge_old_operational_data'));
      final total = intOf(res['activity_log']) + intOf(res['notifications']) + intOf(res['messages']) + intOf(res['import_jobs']) + intOf(res['approvals']);
      if (mounted) showToast(context, total == 0 ? 'Nothing was old enough to clear' : '$total old records cleared');
    }, 'Done');
  }

  Future<void> _requestClosure() async {
    final reason = await reasonDialog(
      context,
      title: 'Close this business?',
      message: 'Nothing is deleted now. You have 30 days to export your data or change your mind, and the business keeps working during that time.',
      confirmLabel: 'Request closure',
    );
    if (reason == null || !mounted) return;
    if (!await confirmSensitive(context, ref)) return;
    await _run(() => ref.read(supabaseProvider).rpc('request_account_closure', params: {'p_reason': reason}), 'Closure requested');
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final isOwner = ref.watch(currentUserProvider).role == 'owner';
    final value = ref.watch(dataPolicyProvider);
    return PageScaffold(
      title: 'Data and backup',
      subtitle: 'Keeping, exporting and closing',
      maxWidth: 760,
      body: AsyncBody<DataPolicy>(
        value: value,
        onRetry: () => ref.invalidate(dataPolicyProvider),
        builder: (p) {
          if (!_seeded) {
            _days.text = '${p.retentionDays}';
            _seeded = true;
          }
          return ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 40),
            children: [
              if (p.closureOpen)
                Padding(
                  padding: const EdgeInsets.only(bottom: 14),
                  child: AppCard(
                    color: c.warningSoft,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(children: [Icon(Icons.hourglass_bottom_rounded, color: c.warning), const SizedBox(width: 10), const Expanded(child: Text('Closure requested', style: TextStyle(fontWeight: FontWeight.w800)))]),
                        const SizedBox(height: 6),
                        Text('The business is due to close on ${Fmt.date(p.closureEffectiveOn)}. It keeps working until then. Export your data before that date.', style: context.text.bodySmall),
                        if ((p.closureReason ?? '').isNotEmpty) Padding(padding: const EdgeInsets.only(top: 6), child: Text('Reason: ${p.closureReason}', style: context.text.bodySmall?.copyWith(color: c.textMuted))),
                        if (isOwner) Padding(padding: const EdgeInsets.only(top: 10), child: AppButton('Cancel the closure', icon: Icons.undo_rounded, kind: ButtonKind.secondary, dense: true, loading: _busy, onPressed: () => _run(() => ref.read(supabaseProvider).rpc('cancel_account_closure'), 'Closure cancelled'))),
                      ],
                    ),
                  ),
                ),
              const SectionHeader('Your data'),
              AppCard(
                child: Column(
                  children: [
                    InfoRow('Activity entries', Fmt.whole(p.activityCount)),
                    InfoRow('Notifications', Fmt.whole(p.notificationCount)),
                    InfoRow('Customer messages', Fmt.whole(p.messageCount)),
                    InfoRow('Last full export', p.lastFullExport == null ? 'Never' : Fmt.dateTime(p.lastFullExport)),
                  ],
                ),
              ),
              const SizedBox(height: 10),
              AppButton('Export all business data', icon: Icons.download_rounded, expand: true, kind: ButtonKind.secondary, onPressed: () => context.push('/data')),
              const SizedBox(height: 22),
              const SectionHeader('Keeping working data', subtitle: 'Financial records are never removed'),
              AppCard(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    AppTextField(controller: _days, label: 'Keep the activity log for (days)', helper: 'Between 365 and 3650 days.', keyboardType: TextInputType.number, enabled: isOwner),
                    if (isOwner) ...[
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Expanded(child: AppButton('Save', icon: Icons.check_rounded, loading: _busy, onPressed: _saveDays)),
                          const SizedBox(width: 10),
                          Expanded(child: AppButton('Clear old data', icon: Icons.cleaning_services_outlined, kind: ButtonKind.secondary, onPressed: _busy ? null : _purge)),
                        ],
                      ),
                    ] else
                      Padding(padding: const EdgeInsets.only(top: 8), child: Text('Only the owner can change this.', style: context.text.bodySmall?.copyWith(color: c.textMuted))),
                  ],
                ),
              ),
              if (isOwner && !p.closureOpen) ...[
                const SizedBox(height: 22),
                const SectionHeader('Close the business'),
                AppCard(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text('Closing starts a 30 day waiting period. Nothing is deleted straight away.', style: context.text.bodySmall?.copyWith(color: c.textMuted)),
                      const SizedBox(height: 10),
                      AppButton('Request closure', icon: Icons.power_settings_new_rounded, kind: ButtonKind.danger, onPressed: _busy ? null : _requestClosure),
                    ],
                  ),
                ),
              ],
            ],
          );
        },
      ),
    );
  }
}
