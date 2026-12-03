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
import '../../core/utils/json.dart';
import '../../core/widgets/buttons.dart';
import '../../core/widgets/feedback.dart';
import '../../core/widgets/inputs.dart';
import '../../core/widgets/layout.dart';
import '../../core/widgets/surfaces.dart';
import '../approvals/approval_helper.dart';
import '../marketing/p4_ui.dart';
import '../pos/program_preview.dart';
import '../sales/sales_data.dart';
import 'exchange_requests_page.dart';
import 'service_data.dart';

/// What completing an exchange will come to, worked out before the cashier takes or gives back money.
typedef ExchangeSettlement = ({int returnC, int newC, bool exact, String? customerId});

final exchangeSettlementProvider = FutureProvider.autoDispose.family<ExchangeSettlement, String>((ref, requestId) async {
  final client = ref.watch(supabaseProvider);
  final user = ref.watch(currentUserProvider);
  final req = await ref.watch(exchangeRequestProvider(requestId).future);
  if (req == null) return (returnC: 0, newC: 0, exact: false, customerId: null);
  final sale = await ref.watch(saleDetailProvider(req.saleId).future);
  final backs = await ref.watch(exchangeReturnItemsProvider(requestId).future);
  final news = await ref.watch(exchangeNewItemsProvider(requestId).future);

  // value of what comes back: the share of each invoice line (net and tax) that is returned
  var returnC = 0;
  for (final b in backs) {
    final item = sale.items.where((i) => i.id == b['sale_item_id']).firstOrNull;
    if (item == null || item.qty <= 0) continue;
    final q = dbl(b['quantity']);
    returnC += (item.net * 100 * q / item.qty).round() + (item.tax * 100 * q / item.qty).round();
  }

  // value of the new goods: the database prices them the way a sale is priced, so offers and price lists count
  final ids = [for (final n in news) n['product_id'] as String];
  final prods = ids.isEmpty ? <Map<String, dynamic>>[] : asRows(await client.from('products').select('id, selling_price, tax_rate').inFilter('id', ids));
  final byId = {for (final p in prods) p['id'] as String: p};
  double price(Map<String, dynamic> n) => n['unit_price'] != null ? dbl(n['unit_price']) : dbl(byId[n['product_id']]?['selling_price']);

  var newC = 0;
  var exact = false;
  try {
    final preview = await ref.read(programServiceProvider).evaluate(ProgramRequest(
          lines: [for (final n in news) (productId: n['product_id'] as String, qty: dbl(n['quantity']), price: price(n), discount: 0, manual: n['unit_price'] != null, bundle: false)],
          customerId: sale.row.customerId,
          branchId: user.branchId,
          couponCodes: const [],
          redeemPoints: 0,
          invoiceDiscount: 0,
        ));
    newC = preview.totalC;
    exact = true;
  } catch (_) {
    for (final n in news) {
      final net = Cents.of(dbl(n['quantity']) * price(n));
      newC += net + (net * dbl(byId[n['product_id']]?['tax_rate']) / 100).round();
    }
  }
  return (returnC: returnC, newC: newC, exact: exact, customerId: sale.row.customerId);
});

class ExchangeRequestPage extends ConsumerWidget {
  const ExchangeRequestPage({super.key, required this.requestId});

  final String requestId;

  void _refresh(WidgetRef ref) {
    ref.invalidate(exchangeRequestProvider(requestId));
    ref.invalidate(exchangeReturnItemsProvider(requestId));
    ref.invalidate(exchangeNewItemsProvider(requestId));
    ref.invalidate(exchangeEventsProvider(requestId));
    ref.invalidate(exchangeSettlementProvider(requestId));
    ref.invalidate(exchangeRequestsProvider);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final user = ref.watch(currentUserProvider);
    final req = ref.watch(exchangeRequestProvider(requestId));
    final backs = ref.watch(exchangeReturnItemsProvider(requestId));
    final news = ref.watch(exchangeNewItemsProvider(requestId));
    final events = ref.watch(exchangeEventsProvider(requestId));
    final repo = ref.read(serviceRepoProvider);
    final canDecide = user.can(Perm.exchangesDecide);

    return PageScaffold(
      title: req.valueOrNull?.requestNo ?? 'Exchange request',
      subtitle: req.valueOrNull == null ? null : 'Invoice ${req.valueOrNull!.invoiceNo}',
      maxWidth: 900,
      body: AsyncBody<ExchangeRequest?>(
        value: req,
        onRetry: () => _refresh(ref),
        builder: (r) {
          if (r == null) return const EmptyState(icon: Icons.search_off_rounded, title: 'Request not found');
          final tone = exchangeTone(r.status);
          return ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 60),
            children: [
              AppCard(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(children: [
                      StatusPill(r.statusLabel, tone: tone),
                      const SizedBox(width: 8),
                      StatusPill(r.reasonLabel, tone: Tone.neutral, dense: true),
                    ]),
                    const SizedBox(height: 10),
                    InfoRow('Customer', r.customerName ?? 'Walk-in customer'),
                    if (r.customerPhone != null) InfoRow('Phone', r.customerPhone!),
                    InfoRow('Invoice', r.invoiceNo),
                    InfoRow('Requested', '${Fmt.dateTime(r.requestedAt)}${r.requestedByName == null ? '' : '  |  ${r.requestedByName}'}'),
                    if (r.reason != null) InfoRow('Note', r.reason!),
                    if (r.decidedByName != null) InfoRow('Decided by', r.decidedByName!),
                    if (r.decisionNote != null) InfoRow('Decision note', r.decisionNote!),
                    if (r.inspectionNote != null) InfoRow('Inspection note', r.inspectionNote!),
                    if (r.newSaleId != null)
                      InkWell(
                        onTap: () => context.push('/sales/${r.newSaleId}'),
                        child: InfoRow('New invoice', r.newInvoiceNo ?? 'Open', valueColor: c.primary),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 14),
              const SectionHeader('Items coming back'),
              AsyncBody<List<Map<String, dynamic>>>(
                value: backs,
                builder: (rows) => AppCard(
                  child: Column(
                    children: [
                      for (final b in rows)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 6),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(b['product_name'] as String, style: const TextStyle(fontWeight: FontWeight.w800)),
                                    if (((b['serials'] as List?) ?? const []).isNotEmpty)
                                      Text((b['serials'] as List).join(', '), style: context.text.bodySmall?.copyWith(color: c.textMuted)),
                                  ],
                                ),
                              ),
                              if (b['inspected_condition'] != null)
                                Padding(
                                  padding: const EdgeInsets.only(right: 8),
                                  child: StatusPill(_conditionLabel(b['inspected_condition'] as String), tone: b['inspected_condition'] == 'resellable' ? Tone.success : Tone.warning, dense: true),
                                ),
                              Text('x ${Fmt.qty(dbl(b['quantity']))}', style: const TextStyle(fontWeight: FontWeight.w800)),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 14),
              const SectionHeader('Items the customer wants instead'),
              AsyncBody<List<Map<String, dynamic>>>(
                value: news,
                builder: (rows) => AppCard(
                  child: Column(
                    children: [
                      for (final n in rows)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 6),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(n['product_name'] as String, style: const TextStyle(fontWeight: FontWeight.w800)),
                                    if (((n['serials'] as List?) ?? const []).isNotEmpty)
                                      Text((n['serials'] as List).join(', '), style: context.text.bodySmall?.copyWith(color: c.textMuted)),
                                  ],
                                ),
                              ),
                              Text('x ${Fmt.qty(dbl(n['quantity']))}', style: const TextStyle(fontWeight: FontWeight.w800)),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Wrap(
                spacing: 10,
                runSpacing: 10,
                children: [
                  if (r.status == 'requested' && canDecide) ...[
                    AppButton('Approve', icon: Icons.check_rounded, onPressed: () async {
                      if (await runAction(context, () => repo.decideExchange(r.id, true, null), done: 'Request approved')) _refresh(ref);
                    }),
                    AppButton('Reject', icon: Icons.close_rounded, kind: ButtonKind.danger, onPressed: () async {
                      final note = await reasonDialog(context, title: 'Reject this request?', message: 'Say why. The customer keeps the goods they bought.', confirmLabel: 'Reject');
                      if (note == null || !context.mounted) return;
                      if (await runAction(context, () => repo.decideExchange(r.id, false, note), done: 'Request rejected')) _refresh(ref);
                    }),
                  ],
                  if (r.status == 'approved' && canDecide)
                    AppButton('Goods received', icon: Icons.inventory_2_outlined, onPressed: () async {
                      if (await runAction(context, () => repo.receiveExchange(r.id, null), done: 'Marked as received')) _refresh(ref);
                    }),
                  if (r.status == 'received' && canDecide)
                    AppButton('Inspect goods', icon: Icons.fact_check_outlined, onPressed: () async {
                      final rows = backs.valueOrNull ?? const <Map<String, dynamic>>[];
                      final done = await showAppSheet<bool>(context, title: 'Inspect returned goods', builder: (_) => _InspectForm(requestId: r.id, items: rows));
                      if (done == true) _refresh(ref);
                    }),
                  if (r.status == 'inspected' && canDecide)
                    AppButton('Complete exchange', icon: Icons.swap_horiz_rounded, onPressed: () async {
                      final done = await showAppSheet<Map<String, dynamic>>(context, title: 'Complete exchange', builder: (_) => _CompleteForm(request: r));
                      if (done != null) {
                        _refresh(ref);
                        refreshAfterTransaction(ref);
                        if (context.mounted) showToast(context, 'Exchange done. New invoice ${done['invoice_no']}');
                      }
                    }),
                  if (r.isOpen && (canDecide || user.can(Perm.exchangesRequest)))
                    AppButton('Cancel request', icon: Icons.block_rounded, kind: ButtonKind.secondary, onPressed: () async {
                      final note = await reasonDialog(context, title: 'Cancel this request?', message: 'Nothing has moved yet, so no stock or money changes.', confirmLabel: 'Cancel request');
                      if (note == null || !context.mounted) return;
                      if (await runAction(context, () => repo.cancelExchange(r.id, note), done: 'Request cancelled')) _refresh(ref);
                    }),
                ],
              ),
              const SizedBox(height: 18),
              const SectionHeader('History'),
              events.maybeWhen(
                data: (rows) => AppCard(
                  child: Column(
                    children: [
                      for (final e in rows)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 5),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(child: Text('${titleCase(e['event_type'] as String)}${(e['note'] as String?) == null ? '' : '  |  ${e['note']}'}', style: context.text.bodyMedium)),
                              Text(Fmt.dateTime(parseDate(e['created_at'])), style: context.text.bodySmall?.copyWith(color: c.textMuted)),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
                orElse: () => const SizedBox.shrink(),
              ),
            ],
          );
        },
      ),
    );
  }
}

String _conditionLabel(String c) => switch (c) {
      'resellable' => 'Resellable',
      'damaged' => 'Damaged',
      _ => 'Needs inspection',
    };

class _InspectForm extends ConsumerStatefulWidget {
  const _InspectForm({required this.requestId, required this.items});

  final String requestId;
  final List<Map<String, dynamic>> items;

  @override
  ConsumerState<_InspectForm> createState() => _InspectFormState();
}

class _InspectFormState extends ConsumerState<_InspectForm> {
  late final Map<String, String> _condition = {for (final i in widget.items) i['id'] as String: (i['inspected_condition'] as String?) ?? 'resellable'};
  final _note = TextEditingController();
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await ref.read(serviceRepoProvider).inspectExchange({
        'id': widget.requestId,
        'items': [for (final e in _condition.entries) {'id': e.key, 'condition': e.value}],
        'note': _note.text.trim().isEmpty ? null : _note.text.trim(),
      });
      if (mounted) Navigator.pop(context, true);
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
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('Set the condition of every returned item. It decides whether the stock can be sold again.', style: context.text.bodySmall?.copyWith(color: c.textMuted)),
        const SizedBox(height: 12),
        for (final i in widget.items)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('${i['product_name']}  x ${Fmt.qty(dbl(i['quantity']))}', style: const TextStyle(fontWeight: FontWeight.w800)),
                const SizedBox(height: 6),
                Wrap(spacing: 8, children: [
                  for (final cnd in const ['resellable', 'damaged', 'inspection'])
                    ChoiceChip(
                      label: Text(_conditionLabel(cnd)),
                      selected: _condition[i['id'] as String] == cnd,
                      onSelected: (_) => setState(() => _condition[i['id'] as String] = cnd),
                    ),
                ]),
              ],
            ),
          ),
        AppTextField(controller: _note, label: 'Inspection note (optional)', maxLines: 2),
        const SizedBox(height: 12),
        if (_error != null) ErrorBox(_error!),
        AppButton('Save inspection', icon: Icons.check_rounded, loading: _saving, expand: true, onPressed: _save),
      ],
    );
  }
}

class _CompleteForm extends ConsumerStatefulWidget {
  const _CompleteForm({required this.request});

  final ExchangeRequest request;

  @override
  ConsumerState<_CompleteForm> createState() => _CompleteFormState();
}

class _CompleteFormState extends ConsumerState<_CompleteForm> {
  final _pay = TextEditingController();
  String _mode = 'cash';
  String? _accountId;
  bool _payTouched = false;
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _pay.dispose();
    super.dispose();
  }

  Future<void> _save(ExchangeSettlement s) async {
    final r = widget.request;
    final hasCustomer = s.customerId != null;
    final diffC = s.newC - s.returnC;
    final payC = diffC > 0 ? Cents.of(Fmt.parse(_pay.text)) : 0;
    if (diffC > 0 && !hasCustomer && payC < diffC) {
      return setState(() => _error = 'Walk-in customers must pay the full difference of ${Fmt.money(Cents.toDouble(diffC))}.');
    }
    if ((payC > 0 || (diffC < 0 && !(hasCustomer && _mode == 'credit'))) && _accountId == null) {
      return setState(() => _error = 'Choose the payment method.');
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    Map<String, dynamic>? res;
    final done = await ApprovalHelper.guard(
      context,
      ref,
      type: 'sales_return',
      summary: 'Exchange ${r.requestNo} on sale ${r.invoiceNo}',
      entityType: 'sale',
      entityId: r.saleId,
      amount: Cents.toDouble(s.returnC),
      reason: r.reason,
      onError: (e) => setState(() => _error = friendlyError(e)),
      action: (approvalId) async {
        res = await ref.read(serviceRepoProvider).completeExchange({
          'id': r.id,
          'approval_id': approvalId,
          'refund_mode': hasCustomer ? _mode : 'cash',
          'refund_account_id': _accountId,
          'payments': payC > 0 ? [{'account_id': _accountId, 'amount': Cents.toDouble(payC)}] : [],
        });
      },
    );
    if (!mounted) return;
    if (!done || res == null) {
      setState(() => _saving = false);
      return;
    }
    Navigator.pop(context, res);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final settle = ref.watch(exchangeSettlementProvider(widget.request.id));
    final accounts = (ref.watch(paymentAccountsProvider).valueOrNull ?? const <PaymentAccount>[]).where((a) => a.isActive).toList();
    if (_accountId == null && accounts.isNotEmpty) _accountId = accounts.firstWhere((a) => a.isCash, orElse: () => accounts.first).id;
    return AsyncBody<ExchangeSettlement>(
      value: settle,
      builder: (s) {
        final hasCustomer = s.customerId != null;
        final diffC = s.newC - s.returnC;
        if (!_payTouched) _pay.text = diffC > 0 ? (diffC / 100).toStringAsFixed(2) : '';
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            AppCard(
              color: c.surfaceMuted,
              child: Column(
                children: [
                  InfoRow('Value of goods coming back', Fmt.money(Cents.toDouble(s.returnC))),
                  InfoRow('New goods', Fmt.money(Cents.toDouble(s.newC))),
                  InfoRow(diffC >= 0 ? 'Customer pays' : 'Customer gets back', Fmt.money(Cents.toDouble(diffC.abs())), bold: true, valueColor: diffC >= 0 ? c.text : c.success),
                ],
              ),
            ),
            const SizedBox(height: 6),
            Text(
              s.exact ? 'The new goods are priced with today\'s offers and price lists. The system confirms the final amount when you complete.' : 'This is an estimate. The system confirms the final amount when you complete.',
              style: context.text.bodySmall?.copyWith(color: c.textMuted),
            ),
            const SizedBox(height: 12),
            if (diffC > 0) ...[
              MoneyField(controller: _pay, label: 'Paid now', onChanged: (_) => setState(() => _payTouched = true)),
              if (hasCustomer) Text('Anything not paid now stays as due on the customer account.', style: context.text.bodySmall?.copyWith(color: c.textMuted)),
              const SizedBox(height: 10),
            ],
            if (diffC < 0 && hasCustomer) ...[
              SegmentedButton<String>(
                segments: const [ButtonSegment(value: 'cash', label: Text('Refund money')), ButtonSegment(value: 'credit', label: Text('Keep as credit'))],
                selected: {_mode},
                onSelectionChanged: (v) => setState(() => _mode = v.first),
              ),
              const SizedBox(height: 10),
            ],
            if (diffC > 0 || (diffC < 0 && !(hasCustomer && _mode == 'credit')))
              PickerField<String>(
                label: diffC > 0 ? 'Received in' : 'Refund from',
                value: _accountId,
                options: [for (final a in accounts) PickerOption(a.id, a.name)],
                onChanged: (v) => setState(() => _accountId = v),
              ),
            const SizedBox(height: 12),
            if (_error != null) ErrorBox(_error!),
            AppButton('Complete exchange', icon: Icons.check_rounded, loading: _saving, expand: true, onPressed: () => _save(s)),
          ],
        );
      },
    );
  }
}
