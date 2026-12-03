import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/data/common_data.dart';
import '../../core/data/providers.dart';
import '../../core/errors.dart';
import '../../core/models/app_user.dart';
import '../../core/theme/app_colors.dart';
import '../../core/utils/format.dart';
import '../../core/utils/json.dart';
import '../../core/widgets/buttons.dart';
import '../../core/widgets/feedback.dart';
import '../../core/widgets/inputs.dart';
import '../../core/widgets/layout.dart';
import '../../core/widgets/surfaces.dart';
import '../pos/customer_picker.dart';
import 'marketing_data.dart';
import 'p4_ui.dart';

/// Membership plans (discount, points multiplier, optional fee) and who is on them.
class MembershipPage extends ConsumerWidget {
  const MembershipPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final plans = ref.watch(membershipPlansProvider);
    final report = ref.watch(membershipReportProvider).valueOrNull;
    final canManage = ref.watch(currentUserProvider).can(Perm.membershipManage);
    final members = <String, int>{for (final p in asRows(report?['plans'])) p['id'] as String: intOf(p['members'])};
    final expiring = asRows(report?['expiring']);

    Future<void> editPlan(MembershipPlan? p) => showAppSheet<void>(context, title: p == null ? 'New plan' : 'Edit plan', maxWidth: 560, builder: (_) => _PlanForm(existing: p));
    Future<void> enroll([MembershipPlan? plan]) => showAppSheet<void>(context, title: 'Enrol a customer', maxWidth: 560, builder: (_) => _EnrolForm(initial: plan));

    return PageScaffold(
      title: 'Membership',
      subtitle: 'Plans with a discount and bonus points',
      maxWidth: 820,
      floatingActionButton: canManage ? FloatingActionButton.extended(onPressed: () => editPlan(null), icon: const Icon(Icons.add_rounded), label: const Text('New plan')) : null,
      body: AsyncBody<List<MembershipPlan>>(
        value: plans,
        onRetry: () {
          ref.invalidate(membershipPlansProvider);
          ref.invalidate(membershipReportProvider);
        },
        builder: (items) {
          if (items.isEmpty) {
            return EmptyState(
              icon: Icons.card_membership_outlined,
              title: 'No membership plans',
              message: 'Create a plan such as Silver or Gold. Members get a discount on every sale and earn points faster. A plan can have a joining fee or be earned by spending.',
              actionLabel: canManage ? 'New plan' : null,
              onAction: canManage ? () => editPlan(null) : null,
            );
          }
          return ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 100),
            children: [
              if (canManage) ...[
                AppButton('Enrol a customer', icon: Icons.person_add_alt_1_rounded, kind: ButtonKind.secondary, expand: true, onPressed: enroll),
                const SizedBox(height: 12),
              ],
              for (final p in items)
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: AppCard(
                    onTap: canManage ? () => editPlan(p) : null,
                    child: Row(
                      children: [
                        IconBadge(Icons.workspace_premium_outlined, tone: p.isActive ? Tone.brand : Tone.neutral, size: 44),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Wrap(
                                spacing: 8,
                                crossAxisAlignment: WrapCrossAlignment.center,
                                children: [
                                  Text(p.name, style: const TextStyle(fontWeight: FontWeight.w800)),
                                  if (!p.isActive) const StatusPill('Off', dense: true),
                                  StatusPill('${members[p.id] ?? 0} members', tone: Tone.info, dense: true),
                                ],
                              ),
                              const SizedBox(height: 2),
                              Text(
                                [
                                  if (p.discountPercent > 0) '${Fmt.qty(p.discountPercent)}% off',
                                  if (p.pointsMultiplier != 1) '${Fmt.qty(p.pointsMultiplier)}x points',
                                  p.fee > 0 ? 'Fee ${Fmt.money(p.fee)}' : 'No fee',
                                  if (p.durationMonths != null) '${p.durationMonths} months',
                                  if (p.autoSpendThreshold != null) 'earned at ${Fmt.money(p.autoSpendThreshold)} in 12 months',
                                ].join('  |  '),
                                style: context.text.bodySmall?.copyWith(color: c.textMuted),
                              ),
                            ],
                          ),
                        ),
                        if (canManage) IconButton(icon: const Icon(Icons.person_add_alt_1_outlined), tooltip: 'Enrol', onPressed: () => enroll(p)),
                      ],
                    ),
                  ),
                ),
              if (expiring.isNotEmpty) ...[
                const SizedBox(height: 10),
                const SectionHeader('Ending in 30 days'),
                for (final e in expiring)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: Avatar(e['customer'] as String, size: 36),
                    title: Text(e['customer'] as String, style: const TextStyle(fontWeight: FontWeight.w700)),
                    subtitle: Text('${e['plan']}  |  ends ${Fmt.date(parseDate(e['ends_on']))}'),
                    trailing: canManage
                        ? TextButton(
                            onPressed: () async {
                              final reason = await reasonDialog(context, title: 'End this membership?', message: 'The customer loses the plan benefits straight away.', confirmLabel: 'End membership');
                              if (reason == null || !context.mounted) return;
                              final ok = await runAction(context, () => ref.read(marketingRepoProvider).cancelMembership(e['membership_id'] as String, reason), done: 'Membership ended');
                              if (ok) ref.invalidate(membershipReportProvider);
                            },
                            child: const Text('End'),
                          )
                        : null,
                  ),
              ],
            ],
          );
        },
      ),
    );
  }
}

class _PlanForm extends ConsumerStatefulWidget {
  const _PlanForm({this.existing});

  final MembershipPlan? existing;

  @override
  ConsumerState<_PlanForm> createState() => _PlanFormState();
}

class _PlanFormState extends ConsumerState<_PlanForm> {
  late final _name = TextEditingController(text: widget.existing?.name);
  late final _desc = TextEditingController(text: widget.existing?.description);
  late final _fee = TextEditingController(text: (widget.existing?.fee ?? 0) > 0 ? widget.existing!.fee.toStringAsFixed(2) : '');
  late final _months = TextEditingController(text: widget.existing?.durationMonths?.toString() ?? '');
  late final _discount = TextEditingController(text: (widget.existing?.discountPercent ?? 0) > 0 ? Fmt.qty(widget.existing!.discountPercent) : '');
  late final _mult = TextEditingController(text: Fmt.qty(widget.existing?.pointsMultiplier ?? 1));
  late final _auto = TextEditingController(text: widget.existing?.autoSpendThreshold == null ? '' : widget.existing!.autoSpendThreshold!.toStringAsFixed(2));
  late final _rank = TextEditingController(text: '${widget.existing?.rank ?? 1}');
  late bool _active = widget.existing?.isActive ?? true;
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    for (final c in [_name, _desc, _fee, _months, _discount, _mult, _auto, _rank]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    if (_name.text.trim().isEmpty) return setState(() => _error = 'Enter a name for the plan.');
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await ref.read(marketingRepoProvider).savePlan({
        if (widget.existing != null) 'id': widget.existing!.id,
        'name': _name.text.trim(),
        'description': _desc.text.trim(),
        'fee': Fmt.parse(_fee.text),
        'duration_months': _months.text.trim().isEmpty ? null : int.tryParse(_months.text.trim()),
        'discount_percent': Fmt.parse(_discount.text),
        'points_multiplier': _mult.text.trim().isEmpty ? 1 : Fmt.parse(_mult.text),
        'auto_spend_threshold': _auto.text.trim().isEmpty ? null : Fmt.parse(_auto.text),
        'rank': int.tryParse(_rank.text.trim()) ?? 1,
        'is_active': _active,
      });
      ref.invalidate(membershipPlansProvider);
      ref.invalidate(membershipReportProvider);
      if (mounted) {
        Navigator.pop(context);
        showToast(context, 'Plan saved');
      }
    } catch (e) {
      if (mounted) setState(() {
        _saving = false;
        _error = friendlyError(e);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AppTextField(controller: _name, label: 'Plan name', hint: 'Gold', textCapitalization: TextCapitalization.words),
        const SizedBox(height: 12),
        AppTextField(controller: _desc, label: 'Description (optional)', maxLines: 2),
        const SizedBox(height: 12),
        FieldRow([
          AppTextField(controller: _discount, label: 'Discount on every sale', keyboardType: const TextInputType.numberWithOptions(decimal: true), suffix: const Text('%')),
          AppTextField(controller: _mult, label: 'Points multiplier', keyboardType: const TextInputType.numberWithOptions(decimal: true), suffix: const Text('x')),
        ]),
        const SizedBox(height: 12),
        FieldRow([
          MoneyField(controller: _fee, label: 'Joining fee (optional)'),
          AppTextField(controller: _months, label: 'Lasts (months)', hint: 'No end', keyboardType: TextInputType.number, inputFormatters: [FilteringTextInputFormatter.digitsOnly]),
        ]),
        const SizedBox(height: 12),
        MoneyField(controller: _auto, label: 'Earned automatically at this spend in 12 months (optional)'),
        const SizedBox(height: 4),
        Text('A customer who reaches it is enrolled for free in the best plan they qualify for.', style: context.text.bodySmall?.copyWith(color: c.textMuted)),
        const SizedBox(height: 12),
        AppTextField(controller: _rank, label: 'Rank (higher is better)', keyboardType: TextInputType.number, inputFormatters: [FilteringTextInputFormatter.digitsOnly]),
        SwitchListTile(contentPadding: EdgeInsets.zero, value: _active, onChanged: (v) => setState(() => _active = v), title: const Text('Active', style: TextStyle(fontWeight: FontWeight.w700))),
        if (_error != null) ErrorBox(_error!),
        AppButton('Save plan', icon: Icons.check_rounded, loading: _saving, expand: true, onPressed: _save),
      ],
    );
  }
}

class _EnrolForm extends ConsumerStatefulWidget {
  const _EnrolForm({this.initial});

  final MembershipPlan? initial;

  @override
  ConsumerState<_EnrolForm> createState() => _EnrolFormState();
}

class _EnrolFormState extends ConsumerState<_EnrolForm> {
  String? _customerId;
  String? _customerName;
  late String? _planId = widget.initial?.id;
  String? _accountId;
  bool _saving = false;
  String? _error;

  Future<void> _save(List<MembershipPlan> plans) async {
    final plan = plans.where((p) => p.id == _planId).firstOrNull;
    if (_customerId == null) return setState(() => _error = 'Choose the customer.');
    if (plan == null) return setState(() => _error = 'Choose the plan.');
    if (plan.fee > 0 && _accountId == null) return setState(() => _error = 'Choose how the ${Fmt.money(plan.fee)} fee is paid.');
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final r = await ref.read(marketingRepoProvider).enroll({
        'customer_id': _customerId,
        'plan_id': plan.id,
        'branch_id': ref.read(currentUserProvider).branchId,
        if (plan.fee > 0) 'payments': [{'account_id': _accountId, 'amount': plan.fee}],
      });
      ref.invalidate(membershipReportProvider);
      ref.invalidate(customerMembershipsProvider(_customerId!));
      ref.invalidate(loyaltySummaryProvider(_customerId!));
      if (mounted) {
        Navigator.pop(context);
        showToast(context, plan.fee > 0 ? 'Enrolled. Fee invoice ${r['invoice_no']}' : 'Enrolled');
      }
    } catch (e) {
      if (mounted) setState(() {
        _saving = false;
        _error = friendlyError(e);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final plans = (ref.watch(membershipPlansProvider).valueOrNull ?? const <MembershipPlan>[]).where((p) => p.isActive).toList();
    final accounts = (ref.watch(paymentAccountsProvider).valueOrNull ?? const <PaymentAccount>[]).where((a) => a.isActive).toList();
    final plan = plans.where((p) => p.id == _planId).firstOrNull;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: () async {
            final pick = await showCustomerPicker(context);
            if (pick?.customer != null) {
              setState(() {
                _customerId = pick!.customer!.id;
                _customerName = pick.customer!.name;
              });
            }
          },
          child: InputDecorator(decoration: const InputDecoration(labelText: 'Customer'), child: Text(_customerName ?? 'Choose a customer')),
        ),
        const SizedBox(height: 12),
        PickerField<String>(label: 'Plan', value: _planId, options: [for (final p in plans) PickerOption(p.id, p.name, subtitle: p.fee > 0 ? 'Fee ${Fmt.money(p.fee)}' : 'No fee')], onChanged: (v) => setState(() => _planId = v)),
        if (plan != null && plan.fee > 0) ...[
          const SizedBox(height: 12),
          PickerField<String>(label: 'Fee paid by', value: _accountId, options: [for (final a in accounts) PickerOption(a.id, a.name)], onChanged: (v) => setState(() => _accountId = v)),
        ],
        const SizedBox(height: 12),
        if (_error != null) ErrorBox(_error!),
        AppButton(plan != null && plan.fee > 0 ? 'Enrol and take ${Fmt.money(plan.fee)}' : 'Enrol', icon: Icons.check_rounded, loading: _saving, expand: true, onPressed: () => _save(plans)),
        const SizedBox(height: 8),
        Text('Enrolling replaces any plan the customer is on now.', textAlign: TextAlign.center, style: context.text.bodySmall?.copyWith(color: context.colors.textMuted)),
      ],
    );
  }
}
