import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/data/providers.dart';
import '../../core/errors.dart';
import '../../core/models/app_user.dart';
import '../../core/theme/app_colors.dart';
import '../../core/utils/format.dart';
import '../../core/widgets/buttons.dart';
import '../../core/widgets/feedback.dart';
import '../../core/widgets/inputs.dart';
import '../../core/widgets/layout.dart';
import '../../core/widgets/report_view.dart';
import '../../core/widgets/surfaces.dart';
import 'approvals_data.dart';

/// Approval requests: the ones waiting for a decision, the ones you made, and the history.
class ApprovalsPage extends ConsumerStatefulWidget {
  const ApprovalsPage({super.key});

  @override
  ConsumerState<ApprovalsPage> createState() => _ApprovalsPageState();
}

class _ApprovalsPageState extends ConsumerState<ApprovalsPage> {
  late int _tab = ref.read(currentUserProvider).can(Perm.approvalsDecide) ? 0 : 1;
  String? _busy;

  void _refresh() {
    ref.invalidate(pendingApprovalsProvider);
    ref.invalidate(myApprovalsProvider);
    ref.invalidate(decidedApprovalsProvider);
  }

  Future<void> _decide(ApprovalRequest r, bool approve) async {
    String? note;
    if (!approve) {
      note = await reasonDialog(context, title: 'Reject request', message: 'Tell ${r.requestNo} why it is rejected.', confirmLabel: 'Reject');
      if (note == null) return;
    }
    setState(() => _busy = r.id);
    try {
      await ref.read(approvalsRepoProvider).decide(r.id, approve, note: note);
      _refresh();
      if (mounted) showToast(context, approve ? 'Approved' : 'Rejected');
    } catch (e) {
      if (mounted) showToast(context, friendlyError(e), error: true);
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  Future<void> _cancel(ApprovalRequest r) async {
    final ok = await confirmDialog(context, title: 'Cancel request', message: 'Cancel ${r.requestNo}?', confirmLabel: 'Cancel request');
    if (!ok) return;
    try {
      await ref.read(approvalsRepoProvider).cancel(r.id);
      _refresh();
    } catch (e) {
      if (mounted) showToast(context, friendlyError(e), error: true);
    }
  }

  String _amountText(ApprovalRequest r) => r.amount <= 0 ? '' : (r.type == 'sale_discount' ? '${Fmt.qty(r.amount)} percent' : Fmt.money(r.amount));

  Widget _card(ApprovalRequest r, Map<String, String> names, {required bool decide, required bool mine}) {
    final c = context.colors;
    final (label, tone) = switch (r.status) {
      'pending' => ('Waiting', Tone.warning),
      'approved' => (r.expiresAt.isAfter(DateTime.now()) ? 'Approved, ready to use' : 'Approved, expired', r.expiresAt.isAfter(DateTime.now()) ? Tone.success : Tone.neutral),
      'used' => ('Used', Tone.info),
      'rejected' => ('Rejected', Tone.danger),
      'cancelled' => ('Cancelled', Tone.neutral),
      _ => ('Expired', Tone.neutral),
    };
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: AppCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(child: Text(approvalTypes[r.type] ?? r.type, style: context.text.labelMedium?.copyWith(color: c.textMuted, fontWeight: FontWeight.w800))),
                StatusPill(label, tone: tone, dense: true),
              ],
            ),
            const SizedBox(height: 6),
            Text(r.summary, style: context.text.titleSmall?.copyWith(fontWeight: FontWeight.w800)),
            if (_amountText(r).isNotEmpty) Text(_amountText(r), style: context.text.bodyMedium),
            const SizedBox(height: 4),
            Text(
              '${r.requestNo}  |  ${mine ? 'You' : (names[r.requestedBy] ?? 'Someone')}  |  ${Fmt.dateTime(r.requestedAt)}',
              style: context.text.bodySmall?.copyWith(color: c.textMuted),
            ),
            if ((r.reason ?? '').isNotEmpty) Padding(padding: const EdgeInsets.only(top: 6), child: Text('Reason: ${r.reason}', style: context.text.bodySmall)),
            if (r.decidedBy != null)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  '${r.status == 'rejected' ? 'Rejected' : 'Approved'} by ${names[r.decidedBy] ?? 'a manager'}${r.decidedAt != null ? ' on ${Fmt.dateTime(r.decidedAt)}' : ''}${(r.decisionNote ?? '').isNotEmpty ? ': ${r.decisionNote}' : ''}',
                  style: context.text.bodySmall?.copyWith(color: c.textMuted),
                ),
              ),
            if (r.status == 'approved' && r.expiresAt.isAfter(DateTime.now()))
              Padding(padding: const EdgeInsets.only(top: 6), child: Text('Valid until ${Fmt.dateTime(r.expiresAt)}. Repeat the action to use it once.', style: context.text.bodySmall?.copyWith(color: c.success))),
            if (decide && r.isPending) ...[
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(child: AppButton('Reject', kind: ButtonKind.secondary, dense: true, onPressed: _busy == null ? () => _decide(r, false) : null)),
                  const SizedBox(width: 10),
                  Expanded(child: AppButton('Approve', icon: Icons.check_rounded, dense: true, loading: _busy == r.id, onPressed: _busy == null ? () => _decide(r, true) : null)),
                ],
              ),
            ],
            if (mine && (r.isPending || r.isUsable)) ...[
              const SizedBox(height: 8),
              Align(alignment: Alignment.centerRight, child: AppButton('Cancel request', kind: ButtonKind.text, dense: true, onPressed: () => _cancel(r))),
            ],
          ],
        ),
      ),
    );
  }

  Widget _list(AsyncValue<List<ApprovalRequest>> value, Map<String, String> names, {required bool decide, required bool mine, required String empty}) {
    return AsyncBody<List<ApprovalRequest>>(
      value: value,
      onRetry: _refresh,
      builder: (list) => list.isEmpty
          ? EmptyState(icon: Icons.verified_outlined, title: empty)
          : Column(children: [for (final r in list) _card(r, names, decide: decide, mine: mine)]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final user = ref.watch(currentUserProvider);
    final canDecide = user.can(Perm.approvalsDecide);
    final names = ref.watch(memberNamesProvider).valueOrNull ?? const <String, String>{};
    final options = <(int, String)>[
      if (canDecide) (0, 'To decide'),
      (1, 'My requests'),
      if (canDecide) (2, 'History'),
    ];
    if (!options.any((o) => o.$1 == _tab)) _tab = options.first.$1;
    return PageScaffold(
      title: 'Approvals',
      maxWidth: 760,
      actions: [IconButton(onPressed: _refresh, icon: const Icon(Icons.refresh_rounded), tooltip: 'Refresh')],
      body: RefreshIndicator(
        onRefresh: () async => _refresh(),
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 40),
          children: [
            ChoiceBar<int>(options: options, value: _tab, onChanged: (v) => setState(() => _tab = v)),
            const SizedBox(height: 14),
            if (_tab == 0) _list(ref.watch(pendingApprovalsProvider), names, decide: true, mine: false, empty: 'Nothing is waiting for you'),
            if (_tab == 1) _list(ref.watch(myApprovalsProvider), names, decide: false, mine: true, empty: 'You have not asked for any approval'),
            if (_tab == 2) _list(ref.watch(decidedApprovalsProvider), names, decide: false, mine: false, empty: 'No decisions yet'),
          ],
        ),
      ),
    );
  }
}

/// Settings > Approvals: which actions need a manager and above what amount.
class ApprovalRulesPage extends ConsumerWidget {
  const ApprovalRulesPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final rules = ref.watch(approvalRulesProvider);
    return PageScaffold(
      title: 'Approval rules',
      maxWidth: 760,
      body: AsyncBody<Map<String, ApprovalRule>>(
        value: rules,
        onRetry: () => ref.invalidate(approvalRulesProvider),
        builder: (saved) => ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 40),
          children: [
            Padding(
              padding: const EdgeInsets.only(bottom: 14),
              child: Text(
                'Turn a rule on and the people who cannot approve must ask a manager first. Owners and anyone with the approval permission are never stopped. '
                'An approval works once, for that record, and expires after 24 hours. Correcting a customer payment always needs approval unless you turn it off here.',
                style: context.text.bodyMedium?.copyWith(color: context.colors.textMuted),
              ),
            ),
            for (final e in approvalTypes.entries)
              _RuleCard(
                key: ValueKey(e.key),
                type: e.key,
                title: e.value,
                rule: saved[e.key] ?? ApprovalRule(type: e.key, enabled: e.key == 'payment_correction', threshold: e.key == 'payment_correction' ? 0 : null),
              ),
          ],
        ),
      ),
    );
  }
}

class _RuleCard extends ConsumerStatefulWidget {
  const _RuleCard({super.key, required this.type, required this.title, required this.rule});
  final String type;
  final String title;
  final ApprovalRule rule;

  @override
  ConsumerState<_RuleCard> createState() => _RuleCardState();
}

class _RuleCardState extends ConsumerState<_RuleCard> {
  late bool _enabled = widget.rule.enabled;
  late final _limit = TextEditingController(text: widget.rule.threshold == null || widget.rule.threshold == 0 ? '' : Fmt.qty(widget.rule.threshold));
  bool _saving = false;

  @override
  void dispose() {
    _limit.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final text = _limit.text.trim();
    final limit = text.isEmpty ? null : Fmt.parse(text);
    setState(() => _saving = true);
    try {
      await ref.read(approvalsRepoProvider).saveRule(widget.type, enabled: _enabled, threshold: limit);
      ref.invalidate(approvalRulesProvider);
      if (mounted) showToast(context, 'Saved');
    } catch (e) {
      if (mounted) showToast(context, friendlyError(e), error: true);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: AppCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(child: Text(widget.title, style: context.text.titleSmall?.copyWith(fontWeight: FontWeight.w800))),
                Switch(value: _enabled, onChanged: (v) => setState(() => _enabled = v)),
              ],
            ),
            if (_enabled) ...[
              const SizedBox(height: 6),
              AppTextField(
                controller: _limit,
                label: approvalLimitHint[widget.type] ?? 'Limit',
                hint: 'Leave empty to ask every time',
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                suffix: widget.type == 'sale_discount' ? Text('%', style: TextStyle(color: c.textMuted)) : null,
              ),
            ],
            const SizedBox(height: 12),
            Align(alignment: Alignment.centerRight, child: AppButton('Save', dense: true, loading: _saving, onPressed: _save)),
          ],
        ),
      ),
    );
  }
}
