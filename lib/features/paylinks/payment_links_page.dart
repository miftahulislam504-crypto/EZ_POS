import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/data/common_data.dart';
import '../../core/data/refresh.dart';
import '../../core/errors.dart';
import '../../core/theme/app_colors.dart';
import '../../core/utils/format.dart';
import '../../core/widgets/buttons.dart';
import '../../core/widgets/feedback.dart';
import '../../core/widgets/inputs.dart';
import '../../core/widgets/layout.dart';
import '../../core/widgets/reason_sheet.dart';
import '../../core/widgets/surfaces.dart';
import 'paylinks_data.dart';

/// Online payment links: who was asked to pay, what a customer has said they paid, and what is confirmed.
class PaymentLinksPage extends ConsumerStatefulWidget {
  const PaymentLinksPage({super.key});

  @override
  ConsumerState<PaymentLinksPage> createState() => _PaymentLinksPageState();
}

class _PaymentLinksPageState extends ConsumerState<PaymentLinksPage> {
  String _status = 'claimed';

  @override
  Widget build(BuildContext context) {
    final value = ref.watch(paymentLinksProvider((status: _status)));
    return PageScaffold(
      title: 'Online payment links',
      subtitle: 'Confirm what customers say they paid',
      maxWidth: 860,
      actions: [IconButton(tooltip: 'Online payment settings', icon: const Icon(Icons.settings_outlined), onPressed: () => context.push('/settings/online-payments'))],
      body: Column(
        children: [
          SizedBox(
            height: 52,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
              children: [
                for (final f in const [('claimed', 'To confirm'), ('active', 'Waiting'), ('paid', 'Paid'), ('expired', 'Expired'), ('cancelled', 'Cancelled'), ('all', 'All')])
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ChoiceChip(label: Text(f.$2), selected: _status == f.$1, onSelected: (_) => setState(() => _status = f.$1)),
                  ),
              ],
            ),
          ),
          Expanded(
            child: AsyncBody<List<PaymentLinkRow>>(
              value: value,
              onRetry: () => ref.invalidate(paymentLinksProvider),
              builder: (rows) {
                if (rows.isEmpty) {
                  return const EmptyState(
                    icon: Icons.account_balance_wallet_outlined,
                    title: 'No links here',
                    message: 'Create a payment link from a customer, an invoice or an installment plan.',
                  );
                }
                return ListView.builder(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 40),
                  itemCount: rows.length,
                  itemBuilder: (_, i) => _LinkCard(row: rows[i]),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _LinkCard extends ConsumerWidget {
  const _LinkCard({required this.row});

  final PaymentLinkRow row;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final (label, tone) = switch (row.status) {
      'paid' => ('Paid', Tone.success),
      'claimed' => ('To confirm', Tone.warning),
      'cancelled' => ('Cancelled', Tone.neutral),
      'expired' => ('Expired', Tone.neutral),
      _ => ('Waiting', Tone.info),
    };
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: AppCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(child: Text(row.customerName, style: context.text.titleSmall?.copyWith(fontWeight: FontWeight.w800))),
                MoneyText(row.amount, style: context.text.titleSmall?.copyWith(fontWeight: FontWeight.w800)),
              ],
            ),
            const SizedBox(height: 2),
            Row(
              children: [
                Expanded(child: Text(row.description ?? row.invoiceNo ?? row.planNo ?? 'Payment', style: context.text.bodySmall?.copyWith(color: c.textMuted))),
                StatusPill(label, tone: tone, dense: true),
              ],
            ),
            if (row.claimRef != null) ...[
              const SizedBox(height: 8),
              Text(
                'Customer sent transaction ID ${row.claimRef}${row.claimName == null ? '' : ' from ${row.claimName}'}${row.claimPhone == null ? '' : ' (${row.claimPhone})'}',
                style: context.text.bodyMedium,
              ),
            ],
            if (row.providerRef != null && row.claimRef == null) Padding(padding: const EdgeInsets.only(top: 8), child: Text('Gateway reference ${row.providerRef}', style: context.text.bodyMedium)),
            if (row.reviewNote != null) Padding(padding: const EdgeInsets.only(top: 6), child: Text(row.reviewNote!, style: context.text.bodySmall?.copyWith(color: c.warning))),
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                row.status == 'paid' ? 'Paid ${Fmt.dateTime(row.paidAt)}${row.receiptNo == null ? '' : '  |  ${row.receiptNo}'}' : 'Created ${Fmt.dateTime(row.createdAt)}  |  until ${Fmt.dateTime(row.expiresAt)}',
                style: context.text.bodySmall?.copyWith(color: c.textMuted),
              ),
            ),
            if (row.canConfirm) ...[
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                children: [
                  AppButton('Confirm payment', dense: true, icon: Icons.check_rounded, onPressed: () => _confirm(context, ref)),
                  AppButton('Cancel link', dense: true, kind: ButtonKind.secondary, icon: Icons.close_rounded, onPressed: () => _cancel(context, ref)),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  Future<void> _confirm(BuildContext context, WidgetRef ref) async {
    final done = await showAppSheet<bool>(context, title: 'Confirm payment', builder: (ctx) => _ConfirmBody(row: row));
    if (done == true) {
      ref.invalidate(paymentLinksProvider);
      refreshAfterTransaction(ref);
    }
  }

  Future<void> _cancel(BuildContext context, WidgetRef ref) async {
    final reason = await showReasonSheet(context, title: 'Cancel this link', label: 'Reason', confirmLabel: 'Cancel link', required: false);
    if (reason == null) return;
    try {
      await ref.read(paylinksRepoProvider).cancelPaymentLink(row.id, reason.isEmpty ? null : reason);
      ref.invalidate(paymentLinksProvider);
    } catch (e) {
      if (context.mounted) showToast(context, friendlyError(e), error: true);
    }
  }
}

class _ConfirmBody extends ConsumerStatefulWidget {
  const _ConfirmBody({required this.row});

  final PaymentLinkRow row;

  @override
  ConsumerState<_ConfirmBody> createState() => _ConfirmBodyState();
}

class _ConfirmBodyState extends ConsumerState<_ConfirmBody> {
  late final _ref = TextEditingController(text: widget.row.claimRef ?? widget.row.providerRef ?? '');
  String? _accountId;
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _ref.dispose();
    super.dispose();
  }

  Future<void> _go() async {
    if (_accountId == null) {
      setState(() => _error = 'Choose where the money arrived.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final res = await ref.read(paylinksRepoProvider).confirmPaymentLink(id: widget.row.id, accountId: _accountId!, reference: _ref.text.trim().isEmpty ? null : _ref.text.trim());
      if (mounted) {
        Navigator.pop(context, true);
        showToast(context, 'Payment recorded (${res['receipt_no'] ?? ''})');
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
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AppCard(color: c.surfaceMuted, child: Column(children: [InfoRow('Customer', widget.row.customerName), InfoRow('Amount', Fmt.money(widget.row.amount), bold: true)])),
          const SizedBox(height: 14),
          Text('Check that the money has really arrived before you confirm. It is then recorded as a customer payment.', style: context.text.bodySmall?.copyWith(color: c.textMuted)),
          const SizedBox(height: 14),
          PickerField<String>(label: 'Money arrived in', value: _accountId, options: [for (final a in accounts) PickerOption(a.id, a.name)], onChanged: (v) => setState(() => _accountId = v)),
          const SizedBox(height: 12),
          AppTextField(controller: _ref, label: 'Transaction ID'),
          if (_error != null) Padding(padding: const EdgeInsets.only(top: 10), child: Text(_error!, style: TextStyle(color: c.danger))),
          const SizedBox(height: 16),
          AppButton('Record payment', expand: true, loading: _saving, onPressed: _go),
        ],
      ),
    );
  }
}
