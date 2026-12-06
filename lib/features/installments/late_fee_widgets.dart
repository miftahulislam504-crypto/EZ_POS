import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../../core/data/common_data.dart';
import '../../core/data/providers.dart';
import '../../core/data/refresh.dart';
import '../../core/errors.dart';
import '../../core/models/app_user.dart';
import '../../core/theme/app_colors.dart';
import '../../core/utils/format.dart';
import '../../core/widgets/buttons.dart';
import '../../core/widgets/feedback.dart';
import '../../core/widgets/inputs.dart';
import '../../core/widgets/layout.dart';
import '../../core/widgets/reason_sheet.dart';
import '../../core/widgets/surfaces.dart';
import 'late_fee_data.dart';

/// Late fees on one installment plan: what is owed, the fees charged so far, collecting them, waiving them.
class LateFeeSection extends ConsumerWidget {
  const LateFeeSection({super.key, required this.planId});

  final String planId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final user = ref.watch(currentUserProvider);
    if (!user.canAny([Perm.latefeesView, Perm.installmentsView])) return const SizedBox.shrink();
    final config = LateFeeConfig.fromSettings(user.business.settings);
    final value = ref.watch(planLateFeesProvider(planId));
    final c = context.colors;
    return value.maybeWhen(
      data: (d) {
        if (!config.enabled && d.fees.isEmpty && !d.exempt) return const SizedBox.shrink();
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const SectionHeader('Late fees'),
            AppCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  InfoRow('Charged so far', Fmt.money(d.charged)),
                  InfoRow('Waiting to be paid', Fmt.money(d.open), bold: true, valueColor: d.open > 0.004 ? c.danger : null),
                  const SizedBox(height: 4),
                  Text(d.exempt ? 'This plan is exempt: no late fees are charged on it.' : config.describe(), style: context.text.bodySmall?.copyWith(color: c.textMuted)),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      if (d.open > 0.004 && user.can(Perm.installmentsCollect))
                        AppButton('Collect late fee', icon: Icons.payments_outlined, dense: true, onPressed: () => _collect(context, ref, d.open)),
                      if (user.can(Perm.latefeesManage))
                        AppButton(d.exempt ? 'Charge late fees again' : 'Exempt this plan', dense: true, kind: ButtonKind.secondary, icon: d.exempt ? Icons.undo_rounded : Icons.block_rounded, onPressed: () => _toggleExempt(context, ref, d.exempt)),
                    ],
                  ),
                ],
              ),
            ),
            for (final f in d.fees)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: AppCard(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('Installment ${f.installmentNo}, charge ${f.periodNo}', style: context.text.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
                            Text(
                              'Charged ${Fmt.date(f.chargedOn)}${f.reason == null ? '' : '  |  Waived: ${f.reason}'}',
                              style: context.text.bodySmall?.copyWith(color: c.textMuted),
                            ),
                          ],
                        ),
                      ),
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          MoneyText(f.amount, style: context.text.titleSmall?.copyWith(fontWeight: FontWeight.w800)),
                          StatusPill(
                            switch (f.status) { 'paid' => 'Paid', 'waived' => 'Waived', _ => f.paid > 0 ? 'Part paid' : 'Open' },
                            tone: switch (f.status) { 'paid' => Tone.success, 'waived' => Tone.neutral, _ => Tone.warning },
                            dense: true,
                          ),
                        ],
                      ),
                      if (f.status == 'open' && user.can(Perm.latefeesManage))
                        IconButton(tooltip: 'Waive', onPressed: () => _waive(context, ref, f), icon: const Icon(Icons.cancel_outlined)),
                    ],
                  ),
                ),
              ),
            const SizedBox(height: 12),
          ],
        );
      },
      orElse: () => const SizedBox.shrink(),
    );
  }

  Future<void> _collect(BuildContext context, WidgetRef ref, double open) async {
    final done = await showAppSheet<bool>(context, title: 'Collect late fee', builder: (ctx) => _CollectFeeSheet(planId: planId, open: open));
    if (done == true) {
      ref.invalidate(planLateFeesProvider(planId));
      refreshAfterTransaction(ref);
    }
  }

  Future<void> _toggleExempt(BuildContext context, WidgetRef ref, bool exempt) async {
    try {
      await ref.read(lateFeeRepoProvider).setExempt(planId, !exempt);
      ref.invalidate(planLateFeesProvider(planId));
    } catch (e) {
      if (context.mounted) showToast(context, friendlyError(e), error: true);
    }
  }

  Future<void> _waive(BuildContext context, WidgetRef ref, LateFeeEntry f) async {
    final reason = await showReasonSheet(
      context,
      title: 'Waive this late fee',
      message: '${Fmt.money(f.remaining)} will be taken off what the customer owes. This is recorded with your name.',
      label: 'Why is it waived?',
      confirmLabel: 'Waive fee',
    );
    if (reason == null) return;
    try {
      await ref.read(lateFeeRepoProvider).waive(f.id, reason);
      ref.invalidate(planLateFeesProvider(planId));
      refreshAfterTransaction(ref);
      if (context.mounted) showToast(context, 'Late fee waived');
    } catch (e) {
      if (context.mounted) showToast(context, friendlyError(e), error: true);
    }
  }
}

class _CollectFeeSheet extends ConsumerStatefulWidget {
  const _CollectFeeSheet({required this.planId, required this.open});

  final String planId;
  final double open;

  @override
  ConsumerState<_CollectFeeSheet> createState() => _CollectFeeSheetState();
}

class _CollectFeeSheetState extends ConsumerState<_CollectFeeSheet> {
  late final _amount = TextEditingController(text: widget.open.toStringAsFixed(2));
  final _reference = TextEditingController();
  final String _clientRef = const Uuid().v4();
  String? _accountId;
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _amount.dispose();
    _reference.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final amount = Fmt.parse(_amount.text);
    if (amount <= 0) {
      setState(() => _error = 'Enter an amount greater than zero.');
      return;
    }
    if (_accountId == null) {
      setState(() => _error = 'Choose where the money was received.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final res = await ref.read(lateFeeRepoProvider).collect(
            planId: widget.planId,
            amount: amount,
            accountId: _accountId!,
            clientRef: _clientRef,
            reference: _reference.text.trim().isEmpty ? null : _reference.text.trim(),
          );
      if (mounted) {
        Navigator.pop(context, true);
        showToast(context, 'Late fee received (${res['receipt_no']})');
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
          AppCard(color: c.surfaceMuted, child: InfoRow('Late fee waiting', Fmt.money(widget.open), bold: true)),
          const SizedBox(height: 14),
          MoneyField(controller: _amount, label: 'Amount received', autofocus: true),
          const SizedBox(height: 14),
          PickerField<String>(
            label: 'Received in',
            value: _accountId,
            options: [for (final a in accounts) PickerOption(a.id, a.name)],
            onChanged: (v) => setState(() => _accountId = v),
          ),
          const SizedBox(height: 14),
          AppTextField(controller: _reference, label: 'Reference', hint: 'Transaction ID, optional'),
          if (_error != null) Padding(padding: const EdgeInsets.only(top: 10), child: Text(_error!, style: TextStyle(color: c.danger))),
          const SizedBox(height: 16),
          AppButton('Receive late fee', expand: true, loading: _saving, onPressed: _submit),
        ],
      ),
    );
  }
}
