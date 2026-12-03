import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/data/providers.dart';
import '../../core/data/refresh.dart';
import '../../core/models/app_user.dart';
import '../../core/security/password_confirm.dart';
import '../../core/theme/app_colors.dart';
import '../../core/utils/format.dart';
import '../../core/utils/json.dart';
import '../../core/widgets/buttons.dart';
import '../../core/widgets/feedback.dart';
import '../../core/widgets/surfaces.dart';
import '../approvals/approval_helper.dart';

class CustomerReceipt {
  const CustomerReceipt({
    required this.id,
    required this.receiptNo,
    required this.date,
    required this.amount,
    required this.accountName,
    required this.isVoid,
    this.reference,
    this.note,
    this.voidReason,
  });

  final String id;
  final String receiptNo;
  final DateTime date;
  final double amount;
  final String accountName;
  final bool isVoid;
  final String? reference;
  final String? note;
  final String? voidReason;
}

/// Payments received from one customer, newest first, including the ones that were reversed.
final customerReceiptsProvider = FutureProvider.autoDispose.family<List<CustomerReceipt>, String>((ref, customerId) async {
  final rows = await ref
      .watch(supabaseProvider)
      .from('customer_payments')
      .select('id, receipt_no, payment_date, amount, reference, note, status, void_reason, payment_accounts(name)')
      .eq('customer_id', customerId)
      .order('payment_date', ascending: false)
      .limit(100);
  return [
    for (final r in rows)
      CustomerReceipt(
        id: r['id'] as String,
        receiptNo: r['receipt_no'] as String,
        date: parseDate(r['payment_date']) ?? DateTime.now(),
        amount: dbl(r['amount']),
        accountName: (r['payment_accounts'] as Map?)?['name'] as String? ?? '',
        isVoid: r['status'] == 'void',
        reference: r['reference'] as String?,
        note: r['note'] as String?,
        voidReason: r['void_reason'] as String?,
      ),
  ];
});

/// Payments tab of the customer screen, with a Reverse payment action for people who may correct payments.
class CustomerPaymentsTab extends ConsumerWidget {
  const CustomerPaymentsTab({super.key, required this.customerId});

  final String customerId;

  Future<void> _reverse(BuildContext context, WidgetRef ref, CustomerReceipt p) async {
    final reason = await reasonDialog(
      context,
      title: 'Reverse ${p.receiptNo}?',
      message: 'The payment stays on record as reversed. The invoices it paid become due again and the money leaves the account it went into.',
      confirmLabel: 'Reverse payment',
    );
    if (reason == null || !context.mounted) return;
    if (!await confirmSensitive(context, ref)) return;
    if (!context.mounted) return;
    final done = await ApprovalHelper.guard(
      context,
      ref,
      type: 'payment_correction',
      summary: 'Reverse payment ${p.receiptNo} of ${Fmt.money(p.amount)}',
      entityType: 'customer_payment',
      entityId: p.id,
      amount: p.amount,
      reason: reason,
      action: (approvalId) => ref.read(supabaseProvider).rpc('reverse_customer_payment', params: {
        'p_payment': p.id,
        'p_reason': reason,
        if (approvalId != null) 'p_approval': approvalId,
      }),
    );
    if (done) {
      refreshAfterTransaction(ref);
      ref.invalidate(customerReceiptsProvider(customerId));
      if (context.mounted) showToast(context, 'Payment ${p.receiptNo} reversed');
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final user = ref.watch(currentUserProvider);
    final value = ref.watch(customerReceiptsProvider(customerId));
    return AsyncBody<List<CustomerReceipt>>(
      value: value,
      onRetry: () => ref.invalidate(customerReceiptsProvider(customerId)),
      builder: (items) {
        if (items.isEmpty) {
          return const EmptyState(icon: Icons.payments_outlined, title: 'No payments yet', message: 'Payments received from this customer will be listed here.');
        }
        return ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 40),
          children: [
            for (final p in items)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: AppCard(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(p.receiptNo, style: context.text.titleSmall?.copyWith(fontWeight: FontWeight.w800)),
                                Text('${Fmt.dateTime(p.date)}  |  ${p.accountName}', style: context.text.bodySmall?.copyWith(color: c.textMuted)),
                              ],
                            ),
                          ),
                          Column(
                            crossAxisAlignment: CrossAxisAlignment.end,
                            children: [
                              MoneyText(p.amount, style: context.text.titleSmall?.copyWith(fontWeight: FontWeight.w800, decoration: p.isVoid ? TextDecoration.lineThrough : null)),
                              if (p.isVoid) const Padding(padding: EdgeInsets.only(top: 4), child: StatusPill('Reversed', tone: Tone.danger, dense: true)),
                            ],
                          ),
                        ],
                      ),
                      if ((p.reference ?? '').isNotEmpty) Padding(padding: const EdgeInsets.only(top: 6), child: Text('Reference: ${p.reference}', style: context.text.bodySmall?.copyWith(color: c.textMuted))),
                      if (p.isVoid && (p.voidReason ?? '').isNotEmpty) Padding(padding: const EdgeInsets.only(top: 6), child: Text('Reason: ${p.voidReason}', style: context.text.bodySmall?.copyWith(color: c.textMuted))),
                      if (!p.isVoid && user.can(Perm.customersPayment))
                        Padding(
                          padding: const EdgeInsets.only(top: 10),
                          child: AppButton('Reverse payment', icon: Icons.undo_rounded, kind: ButtonKind.secondary, dense: true, onPressed: () => _reverse(context, ref, p)),
                        ),
                    ],
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}
