import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/data/common_data.dart';
import '../../core/data/providers.dart';
import '../../core/data/refresh.dart';
import '../../core/errors.dart';
import '../../core/models/app_user.dart';
import '../../core/theme/app_colors.dart';
import '../../core/utils/format.dart';
import '../../core/widgets/buttons.dart';
import '../../core/widgets/date_range_bar.dart';
import '../../core/widgets/feedback.dart';
import '../../core/widgets/inputs.dart';
import '../../core/widgets/layout.dart';
import '../../core/widgets/stat_card.dart';
import '../../core/widgets/surfaces.dart';
import '../settings/settings_data.dart';
import 'commission_data.dart';

/// Sales commission by person: earned when customers pay, taken back by returns, voids and reversed payments, paid out, still open,
/// and waiting for a customer to pay.
/// A person without the right to see everyone's commission sees only their own.
class CommissionPage extends ConsumerStatefulWidget {
  const CommissionPage({super.key});

  @override
  ConsumerState<CommissionPage> createState() => _CommissionPageState();
}

class _CommissionPageState extends ConsumerState<CommissionPage> {
  DateRange _range = DateRange.of(RangePreset.thisMonth);

  @override
  Widget build(BuildContext context) {
    final user = ref.watch(currentUserProvider);
    final c = context.colors;
    final value = ref.watch(commissionSummaryProvider((from: _range.from, to: _range.to)));
    final pending = ref.watch(commissionPendingProvider).valueOrNull ?? const <CommissionPending>[];
    final waiting = {for (final p in pending) p.userId: p.amount};
    final waitingTotal = pending.fold<double>(0, (s, p) => s + p.amount);
    return PageScaffold(
      title: user.can(Perm.commissionView) ? 'Sales commission' : 'My commission',
      subtitle: 'Earned when customers pay, less returns, voids and reversed payments',
      maxWidth: 900,
      actions: [
        if (user.can(Perm.commissionManage)) IconButton(tooltip: 'Commission rules', icon: const Icon(Icons.rule_rounded), onPressed: () => context.push('/commission/rules')),
      ],
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 40),
        children: [
          DateRangeBar(value: _range, onChanged: (r) => setState(() => _range = r)),
          const SizedBox(height: 12),
          AsyncBody<List<CommissionPerson>>(
            value: value,
            onRetry: () {
              ref.invalidate(commissionSummaryProvider);
              ref.invalidate(commissionPendingProvider);
            },
            builder: (rows) {
              if (rows.isEmpty) {
                return const EmptyState(
                  icon: Icons.percent_rounded,
                  title: 'No commission in this period',
                  message: 'Commission is earned when a customer pays for a sale, once a commission rule exists.',
                );
              }
              final net = rows.fold<double>(0, (s, r) => s + r.net);
              final open = rows.fold<double>(0, (s, r) => s + r.open);
              final paid = rows.fold<double>(0, (s, r) => s + r.paid);
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  GridView.count(
                    crossAxisCount: Breakpoints.isPhone(context) ? 2 : 4,
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    mainAxisSpacing: 10,
                    crossAxisSpacing: 10,
                    childAspectRatio: 1.7,
                    children: [
                      StatCard(label: 'Net commission', value: net, icon: Icons.percent_rounded),
                      StatCard(label: 'Paid out', value: paid, icon: Icons.check_circle_outline_rounded, tone: Tone.success),
                      StatCard(label: 'Still open', value: open, icon: Icons.hourglass_bottom_rounded, tone: Tone.warning),
                      StatCard(label: 'Waiting for payment', value: waitingTotal, icon: Icons.schedule_rounded),
                    ],
                  ),
                  const SizedBox(height: 16),
                  const SectionHeader('By person'),
                  for (final r in rows)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: AppCard(
                        onTap: () => _entries(context, r),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Avatar(r.name, size: 38),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(r.name, style: context.text.titleSmall?.copyWith(fontWeight: FontWeight.w800)),
                                      Text('${r.saleCount} sale(s)${r.role == null ? '' : '  |  ${roleLabel(r.role!)}'}', style: context.text.bodySmall?.copyWith(color: c.textMuted)),
                                    ],
                                  ),
                                ),
                                MoneyText(r.net, style: context.text.titleMedium?.copyWith(fontWeight: FontWeight.w800)),
                              ],
                            ),
                            const SizedBox(height: 10),
                            Text(
                              'Earned ${Fmt.money(r.sales)}  |  Taken back ${Fmt.money(r.returned)}  |  Paid ${Fmt.money(r.paid)}  |  Open ${Fmt.money(r.open)}'
                              '${(waiting[r.userId] ?? 0) > 0.004 ? '  |  Waiting for payment ${Fmt.money(waiting[r.userId]!)}' : ''}',
                              style: context.text.bodySmall?.copyWith(color: c.textMuted),
                            ),
                            if (user.can(Perm.commissionManage) && r.open > 0.004) ...[
                              const SizedBox(height: 10),
                              AppButton('Pay out ${Fmt.money(r.open)}', dense: true, icon: Icons.payments_outlined, onPressed: () => _pay(context, r)),
                            ],
                          ],
                        ),
                      ),
                    ),
                ],
              );
            },
          ),
        ],
      ),
    );
  }

  void _entries(BuildContext context, CommissionPerson r) {
    showAppSheet<void>(context, title: r.name, builder: (ctx) => _EntriesBody(person: r, range: _range));
  }

  Future<void> _pay(BuildContext context, CommissionPerson r) async {
    final done = await showAppSheet<bool>(context, title: 'Pay out commission', builder: (ctx) => _PayBody(person: r));
    if (done == true) {
      ref.invalidate(commissionSummaryProvider);
      ref.invalidate(commissionPendingProvider);
      refreshAfterTransaction(ref);
    }
  }
}

class _EntriesBody extends ConsumerWidget {
  const _EntriesBody({required this.person, required this.range});

  final CommissionPerson person;
  final DateRange range;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final value = ref.watch(commissionEntriesProvider((userId: person.userId, from: range.from, to: range.to)));
    return AsyncBody<List<CommissionEntry>>(
      value: value,
      onRetry: () => ref.invalidate(commissionEntriesProvider),
      builder: (rows) {
        if (rows.isEmpty) return const Padding(padding: EdgeInsets.all(24), child: EmptyState(icon: Icons.percent_rounded, title: 'No entries'));
        return ListView.separated(
          shrinkWrap: true,
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
          itemCount: rows.length,
          separatorBuilder: (_, __) => Divider(height: 1, color: c.border),
          itemBuilder: (_, i) {
            final e = rows[i];
            return Padding(
              padding: const EdgeInsets.symmetric(vertical: 10),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('${e.typeLabel}${e.invoiceNo == null ? '' : '  ${e.invoiceNo}'}', style: context.text.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
                        Text('${Fmt.dateTime(e.createdAt)}${e.paid ? '  |  paid out' : ''}', style: context.text.bodySmall?.copyWith(color: c.textMuted)),
                      ],
                    ),
                  ),
                  MoneyText(e.amount, signed: true, style: context.text.titleSmall?.copyWith(fontWeight: FontWeight.w800, color: e.amount < 0 ? c.danger : null)),
                ],
              ),
            );
          },
        );
      },
    );
  }
}

class _PayBody extends ConsumerStatefulWidget {
  const _PayBody({required this.person});

  final CommissionPerson person;

  @override
  ConsumerState<_PayBody> createState() => _PayBodyState();
}

class _PayBodyState extends ConsumerState<_PayBody> {
  String? _accountId;
  final _note = TextEditingController();
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  Future<void> _pay() async {
    if (_accountId == null) {
      setState(() => _error = 'Choose the account the money is paid from.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final res = await ref.read(commissionRepoProvider).payOut(userId: widget.person.userId, accountId: _accountId!, note: _note.text.trim().isEmpty ? null : _note.text.trim());
      if (mounted) {
        Navigator.pop(context, true);
        showToast(context, 'Paid out ${Fmt.money(res['amount'] is num ? (res['amount'] as num).toDouble() : 0)} (${res['payout_no']})');
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = friendlyError(e);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final accounts = (ref.watch(paymentAccountsProvider).valueOrNull ?? const <PaymentAccount>[]).where((a) => a.isActive).toList();
    if (_accountId == null && accounts.isNotEmpty) _accountId = (accounts.where((a) => a.isCash).firstOrNull ?? accounts.first).id;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AppCard(color: c.surfaceMuted, child: Column(children: [InfoRow('Person', widget.person.name), InfoRow('Open commission', Fmt.money(widget.person.open), bold: true)])),
          const SizedBox(height: 14),
          PickerField<String>(label: 'Paid from', value: _accountId, options: [for (final a in accounts) PickerOption(a.id, a.name)], onChanged: (v) => setState(() => _accountId = v)),
          const SizedBox(height: 12),
          AppTextField(controller: _note, label: 'Note', hint: 'Optional'),
          const SizedBox(height: 8),
          Text('The payout is recorded as an expense (Sales commission) and leaves the chosen account.', style: context.text.bodySmall?.copyWith(color: c.textMuted)),
          if (_error != null) Padding(padding: const EdgeInsets.only(top: 10), child: Text(_error!, style: TextStyle(color: c.danger))),
          const SizedBox(height: 16),
          AppButton('Pay out', expand: true, loading: _saving, onPressed: _pay),
        ],
      ),
    );
  }
}
