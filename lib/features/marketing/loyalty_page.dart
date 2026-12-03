import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/data/providers.dart';
import '../../core/errors.dart';
import '../../core/models/app_user.dart';
import '../../core/theme/app_colors.dart';
import '../../core/utils/format.dart';
import '../../core/utils/json.dart';
import '../../core/widgets/buttons.dart';
import '../../core/widgets/date_range_bar.dart';
import '../../core/widgets/feedback.dart';
import '../../core/widgets/inputs.dart';
import '../../core/widgets/layout.dart';
import '../../core/widgets/stat_card.dart';
import '../../core/widgets/surfaces.dart';
import '../customers/customers_data.dart';
import '../pos/customer_picker.dart';
import 'marketing_data.dart';
import 'p4_ui.dart';

/// Loyalty points: the rules the owner sets, a report, and any customer's points.
class LoyaltyPage extends ConsumerStatefulWidget {
  const LoyaltyPage({super.key});

  @override
  ConsumerState<LoyaltyPage> createState() => _LoyaltyPageState();
}

class _LoyaltyPageState extends ConsumerState<LoyaltyPage> {
  DateRange _range = DateRange.of(RangePreset.last30);
  Customer? _customer;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final user = ref.watch(currentUserProvider);
    final settings = ref.watch(loyaltySettingsProvider);
    final report = ref.watch(loyaltyReportProvider((from: _range.from, to: _range.to)));
    final canManage = user.can(Perm.loyaltyManage);

    return PageScaffold(
      title: 'Loyalty points',
      subtitle: 'Earn on purchases, spend at checkout',
      maxWidth: 820,
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 60),
        children: [
          settings.when(
            loading: () => const Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator())),
            error: (e, _) => ErrorState(message: friendlyError(e), onRetry: () => ref.invalidate(loyaltySettingsProvider)),
            data: (s) => AppCard(
              onTap: canManage ? () => showAppSheet<void>(context, title: 'Loyalty rules', maxWidth: 560, builder: (_) => _LoyaltyRulesForm(current: s)) : null,
              child: Row(
                children: [
                  IconBadge(Icons.stars_rounded, tone: s.isEnabled ? Tone.success : Tone.neutral, size: 46),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Text('Program', style: context.text.titleSmall?.copyWith(fontWeight: FontWeight.w800)),
                            const SizedBox(width: 8),
                            StatusPill(s.isEnabled ? 'On' : 'Off', tone: s.isEnabled ? Tone.success : Tone.neutral, dense: true),
                          ],
                        ),
                        const SizedBox(height: 2),
                        Text(
                          s.isConfigured
                              ? '${Fmt.qty(s.earnPoints)} point(s) for every ${Fmt.money(s.earnAmount)}  |  1 point = ${Fmt.money(s.redeemValue)}'
                              : 'Not set up. Choose how many points customers earn and what a point is worth.',
                          style: context.text.bodySmall?.copyWith(color: c.textMuted),
                        ),
                      ],
                    ),
                  ),
                  if (canManage) Icon(Icons.chevron_right_rounded, color: c.textMuted),
                ],
              ),
            ),
          ),
          const SizedBox(height: 18),
          const SectionHeader('Find a customer'),
          AppCard(
            onTap: () async {
              final pick = await showCustomerPicker(context);
              if (pick?.customer != null) setState(() => _customer = pick!.customer);
            },
            child: Row(
              children: [
                const IconBadge(Icons.person_search_outlined, tone: Tone.brand),
                const SizedBox(width: 12),
                Expanded(child: Text(_customer?.name ?? 'Choose a customer to see their points', style: const TextStyle(fontWeight: FontWeight.w700))),
                Icon(Icons.chevron_right_rounded, color: c.textMuted),
              ],
            ),
          ),
          if (_customer != null) CustomerPointsCard(customer: _customer!, canManage: canManage),
          const SizedBox(height: 18),
          const SectionHeader('Report'),
          DateRangeBar(value: _range, onChanged: (r) => setState(() => _range = r)),
          const SizedBox(height: 10),
          AsyncBody<Map<String, dynamic>>(
            value: report,
            onRetry: () => ref.invalidate(loyaltyReportProvider),
            loading: const Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator())),
            builder: (r) {
              final top = asRows(r['top_balances']);
              return Column(
                children: [
                  Row(
                    children: [
                      Expanded(child: StatCard(label: 'Points issued', value: dbl(r['issued']), icon: Icons.add_circle_outline_rounded, isMoney: false, tone: Tone.success)),
                      const SizedBox(width: 10),
                      Expanded(child: StatCard(label: 'Points spent', value: dbl(r['redeemed']), icon: Icons.shopping_bag_outlined, isMoney: false, tone: Tone.brand)),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(child: StatCard(label: 'Points expired', value: dbl(r['expired']), icon: Icons.hourglass_bottom_rounded, isMoney: false, tone: Tone.warning)),
                      const SizedBox(width: 10),
                      Expanded(child: StatCard(label: 'Owed to customers', value: dbl(r['outstanding_value']), icon: Icons.account_balance_wallet_outlined, tone: Tone.info, caption: '${Fmt.whole(dbl(r['outstanding_points']))} points')),
                    ],
                  ),
                  if (top.isNotEmpty) ...[
                    const SizedBox(height: 14),
                    const SectionHeader('Largest balances'),
                    for (final t in top)
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: Avatar(t['name'] as String, size: 36),
                        title: Text(t['name'] as String, style: const TextStyle(fontWeight: FontWeight.w700)),
                        subtitle: Text((t['phone'] as String?) ?? ''),
                        trailing: Text('${Fmt.whole(dbl(t['points']))} pts', style: const TextStyle(fontWeight: FontWeight.w800)),
                      ),
                  ],
                ],
              );
            },
          ),
        ],
      ),
    );
  }
}

class CustomerPointsCard extends ConsumerWidget {
  const CustomerPointsCard({super.key, required this.customer, required this.canManage});

  final Customer customer;
  final bool canManage;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final summary = ref.watch(loyaltySummaryProvider(customer.id));
    final ledger = ref.watch(loyaltyLedgerProvider(customer.id));

    Future<void> adjust() async {
      final done = await showAppSheet<bool>(context, title: 'Adjust points', builder: (_) => _AdjustForm(customerId: customer.id));
      if (done == true) {
        ref.invalidate(loyaltySummaryProvider(customer.id));
        ref.invalidate(loyaltyLedgerProvider(customer.id));
        ref.invalidate(loyaltyReportProvider);
      }
    }

    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: AsyncBody<Map<String, dynamic>>(
        value: summary,
        onRetry: () => ref.invalidate(loyaltySummaryProvider(customer.id)),
        loading: const Padding(padding: EdgeInsets.all(20), child: Center(child: CircularProgressIndicator())),
        builder: (s) {
          final plan = s['membership'] as Map?;
          return AppCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(child: Fact('Points', Fmt.whole(dbl(s['balance'])))),
                    Expanded(child: Fact('Worth', s['value'] == null ? '-' : Fmt.money(dbl(s['value'])))),
                    Expanded(child: Fact('Plan', plan == null ? 'None' : (plan['name'] as String))),
                  ],
                ),
                if (plan != null) ...[
                  const SizedBox(height: 10),
                  Wrap(spacing: 6, runSpacing: 6, children: [
                    if (dbl(plan['discount_percent']) > 0) StatusPill('${Fmt.qty(dbl(plan['discount_percent']))}% off every sale', tone: Tone.brand, dense: true),
                    if (dbl(plan['points_multiplier']) > 1) StatusPill('${Fmt.qty(dbl(plan['points_multiplier']))}x points', tone: Tone.brand, dense: true),
                    StatusPill(plan['ends_on'] == null ? 'No end date' : 'Valid until ${Fmt.date(parseDate(plan['ends_on']))}', tone: Tone.neutral, dense: true),
                  ]),
                ],
                if ((s['expiring'] as List? ?? const []).isNotEmpty) ...[
                  const SizedBox(height: 10),
                  for (final e in (s['expiring'] as List))
                    Text('${Fmt.whole(dbl((e as Map)['points']))} points expire on ${Fmt.date(parseDate(e['expires_on']))}', style: context.text.bodySmall?.copyWith(color: c.warning, fontWeight: FontWeight.w700)),
                ],
                if (canManage) ...[
                  const SizedBox(height: 12),
                  AppButton('Add or remove points', kind: ButtonKind.secondary, icon: Icons.tune_rounded, dense: true, onPressed: adjust),
                ],
                const SizedBox(height: 10),
                ledger.when(
                  loading: () => const SizedBox.shrink(),
                  error: (_, __) => const SizedBox.shrink(),
                  data: (rows) => Column(
                    children: [
                      for (final r in rows.take(12))
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 4),
                          child: Row(
                            children: [
                              Expanded(child: Text('${titleCase(r['entry_type'] as String)}${(r['reference'] as String?) == null ? '' : '  |  ${r['reference']}'}', style: context.text.bodySmall)),
                              Text(Fmt.date(parseDate(r['created_at'])), style: context.text.bodySmall?.copyWith(color: c.textMuted)),
                              const SizedBox(width: 12),
                              Text('${intOf(r['points']) > 0 ? '+' : ''}${intOf(r['points'])}', style: TextStyle(fontWeight: FontWeight.w800, color: intOf(r['points']) > 0 ? c.success : c.danger)),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

class _AdjustForm extends ConsumerStatefulWidget {
  const _AdjustForm({required this.customerId});

  final String customerId;

  @override
  ConsumerState<_AdjustForm> createState() => _AdjustFormState();
}

class _AdjustFormState extends ConsumerState<_AdjustForm> {
  final _points = TextEditingController();
  final _reason = TextEditingController();
  bool _remove = false;
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _points.dispose();
    _reason.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final n = int.tryParse(_points.text.trim()) ?? 0;
    if (n <= 0) return setState(() => _error = 'Enter the number of points.');
    if (_reason.text.trim().isEmpty) return setState(() => _error = 'A reason is required.');
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await ref.read(marketingRepoProvider).adjustPoints(widget.customerId, _remove ? -n : n, _reason.text.trim());
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) setState(() {
        _saving = false;
        _error = friendlyError(e);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SegmentedButton<bool>(
          showSelectedIcon: false,
          segments: const [ButtonSegment(value: false, label: Text('Add')), ButtonSegment(value: true, label: Text('Remove'))],
          selected: {_remove},
          onSelectionChanged: (v) => setState(() => _remove = v.first),
        ),
        const SizedBox(height: 12),
        AppTextField(controller: _points, label: 'Points', keyboardType: TextInputType.number, inputFormatters: [FilteringTextInputFormatter.digitsOnly]),
        const SizedBox(height: 12),
        AppTextField(controller: _reason, label: 'Reason', maxLines: 2, textCapitalization: TextCapitalization.sentences),
        const SizedBox(height: 12),
        if (_error != null) ErrorBox(_error!),
        AppButton('Save', icon: Icons.check_rounded, loading: _saving, expand: true, onPressed: _save),
      ],
    );
  }
}

class _LoyaltyRulesForm extends ConsumerStatefulWidget {
  const _LoyaltyRulesForm({required this.current});

  final LoyaltySettings current;

  @override
  ConsumerState<_LoyaltyRulesForm> createState() => _LoyaltyRulesFormState();
}

class _LoyaltyRulesFormState extends ConsumerState<_LoyaltyRulesForm> {
  late bool _on = widget.current.isEnabled;
  late String _basis = widget.current.earnBasis;
  late final _earnAmount = TextEditingController(text: widget.current.earnAmount == null ? '' : widget.current.earnAmount!.toStringAsFixed(2));
  late final _earnPoints = TextEditingController(text: widget.current.earnPoints == null ? '' : Fmt.qty(widget.current.earnPoints));
  late final _value = TextEditingController(text: widget.current.redeemValue == null ? '' : Fmt.qty(widget.current.redeemValue));
  late final _minRedeem = TextEditingController(text: widget.current.minRedeemPoints == 0 ? '' : '${widget.current.minRedeemPoints}');
  late final _maxPct = TextEditingController(text: Fmt.qty(widget.current.maxRedeemPercent));
  late final _expiry = TextEditingController(text: widget.current.expiryMonths?.toString() ?? '');
  late final _welcome = TextEditingController(text: widget.current.welcomeBonus == 0 ? '' : '${widget.current.welcomeBonus}');
  late final _birthday = TextEditingController(text: widget.current.birthdayBonus == 0 ? '' : '${widget.current.birthdayBonus}');
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    for (final c in [_earnAmount, _earnPoints, _value, _minRedeem, _maxPct, _expiry, _welcome, _birthday]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    if (_on && (Fmt.parse(_earnAmount.text) <= 0 || Fmt.parse(_earnPoints.text) <= 0 || Fmt.parse(_value.text) <= 0)) {
      return setState(() => _error = 'Enter how many points are earned per amount spent and what one point is worth.');
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await ref.read(marketingRepoProvider).saveLoyalty({
        'is_enabled': _on,
        'earn_amount': _earnAmount.text.trim().isEmpty ? null : Fmt.parse(_earnAmount.text),
        'earn_points': _earnPoints.text.trim().isEmpty ? null : Fmt.parse(_earnPoints.text),
        'earn_basis': _basis,
        'redeem_value': _value.text.trim().isEmpty ? null : Fmt.parse(_value.text),
        'min_redeem_points': int.tryParse(_minRedeem.text.trim()) ?? 0,
        'max_redeem_percent': _maxPct.text.trim().isEmpty ? 100 : Fmt.parse(_maxPct.text),
        'expiry_months': _expiry.text.trim().isEmpty ? null : int.tryParse(_expiry.text.trim()),
        'welcome_bonus_points': int.tryParse(_welcome.text.trim()) ?? 0,
        'birthday_bonus_points': int.tryParse(_birthday.text.trim()) ?? 0,
      });
      ref.invalidate(loyaltySettingsProvider);
      if (mounted) {
        Navigator.pop(context);
        showToast(context, 'Loyalty rules saved');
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
        SwitchListTile(contentPadding: EdgeInsets.zero, value: _on, onChanged: (v) => setState(() => _on = v), title: const Text('Loyalty program on', style: TextStyle(fontWeight: FontWeight.w800))),
        Text('Earning', style: context.text.titleSmall?.copyWith(fontWeight: FontWeight.w800)),
        const SizedBox(height: 8),
        FieldRow([
          AppTextField(controller: _earnPoints, label: 'Points', keyboardType: const TextInputType.numberWithOptions(decimal: true)),
          MoneyField(controller: _earnAmount, label: 'For every amount spent'),
        ]),
        const SizedBox(height: 12),
        PickerField<String>(
          label: 'Points are counted on',
          value: _basis,
          options: const [PickerOption('net', 'Sale amount after discounts, before tax'), PickerOption('total', 'Total including tax')],
          onChanged: (v) => setState(() => _basis = v ?? 'net'),
        ),
        const SizedBox(height: 4),
        Text('Points are earned on the part of the sale that is paid at the time of sale.', style: context.text.bodySmall?.copyWith(color: c.textMuted)),
        const SizedBox(height: 16),
        Text('Spending', style: context.text.titleSmall?.copyWith(fontWeight: FontWeight.w800)),
        const SizedBox(height: 8),
        FieldRow([
          MoneyField(controller: _value, label: 'One point is worth', decimals: 4),
          AppTextField(controller: _minRedeem, label: 'Least points to spend', keyboardType: TextInputType.number, inputFormatters: [FilteringTextInputFormatter.digitsOnly]),
        ]),
        const SizedBox(height: 12),
        FieldRow([
          AppTextField(controller: _maxPct, label: 'Most of a bill paid by points', keyboardType: const TextInputType.numberWithOptions(decimal: true), suffix: const Text('%')),
          AppTextField(controller: _expiry, label: 'Points expire after (months)', hint: 'Never', keyboardType: TextInputType.number, inputFormatters: [FilteringTextInputFormatter.digitsOnly]),
        ]),
        const SizedBox(height: 16),
        Text('Bonuses', style: context.text.titleSmall?.copyWith(fontWeight: FontWeight.w800)),
        const SizedBox(height: 8),
        FieldRow([
          AppTextField(controller: _welcome, label: 'Welcome bonus (points)', keyboardType: TextInputType.number, inputFormatters: [FilteringTextInputFormatter.digitsOnly]),
          AppTextField(controller: _birthday, label: 'Birthday bonus (points)', keyboardType: TextInputType.number, inputFormatters: [FilteringTextInputFormatter.digitsOnly]),
        ]),
        const SizedBox(height: 16),
        if (_error != null) ErrorBox(_error!),
        AppButton('Save rules', icon: Icons.check_rounded, loading: _saving, expand: true, onPressed: _save),
        const SizedBox(height: 8),
        AppButton(
          'Run daily upkeep now',
          kind: ButtonKind.text,
          expand: true,
          onPressed: () async {
            final ok = await confirmDialog(context, title: 'Run daily upkeep?', message: 'Removes expired points, gives birthday bonuses due today and ends memberships that have run out. This normally runs by itself every morning.', confirmLabel: 'Run now');
            if (!ok || !context.mounted) return;
            await runAction(context, () async {
              final r = await ref.read(marketingRepoProvider).runDaily();
              if (context.mounted) showToast(context, '${intOf(r['customers_expired'])} customers had points expire, ${intOf(r['birthday_bonuses'])} birthday bonuses, ${intOf(r['memberships_expired'])} memberships ended');
            });
          },
        ),
      ],
    );
  }
}
