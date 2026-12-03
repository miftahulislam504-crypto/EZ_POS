import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:uuid/uuid.dart';

import '../../core/data/common_data.dart';
import '../../core/data/providers.dart';
import '../../core/data/refresh.dart';
import '../../core/errors.dart';
import '../../core/models/app_user.dart';
import '../../core/printing/pdf_builder.dart';
import '../../core/theme/app_colors.dart';
import '../../core/utils/format.dart';
import '../../core/utils/json.dart';
import '../../core/widgets/buttons.dart';
import '../../core/widgets/feedback.dart';
import '../../core/widgets/inputs.dart';
import '../../core/widgets/layout.dart';
import '../../core/widgets/surfaces.dart';
import '../inventory/serial_widgets.dart';
import '../marketing/p4_ui.dart';
import 'orders_data.dart';
import 'orders_page.dart';

PrintableDoc _orderDoc(PurchaseOrder o, List<PoLine> lines) {
  return PrintableDoc(
    title: 'Purchase order',
    number: o.poNo,
    date: o.orderDate ?? DateTime.now(),
    partyLabel: 'Supplier',
    partyName: o.supplierName,
    meta: [
      if (o.expectedDate != null) ('Expected', Fmt.date(o.expectedDate)),
      if (o.paymentTerms != null) ('Terms', o.paymentTerms!),
      if (o.shipTo != null) ('Deliver to', o.shipTo!),
    ],
    status: o.status == 'cancelled' ? 'CANCELLED' : null,
    lines: [
      for (final l in lines)
        PrintLine(
          name: l.name,
          sub: l.supplierSku == null ? null : 'Supplier code ${l.supplierSku}',
          qty: Fmt.qty(l.quantity),
          price: l.unitCost,
          discount: l.discount,
          total: l.lineTotal,
        ),
    ],
    totals: [
      ('Items total', Fmt.pdfMoney(o.subtotal), false),
      if (o.discount > 0) ('Discount', '-${Fmt.pdfMoney(o.discount)}', false),
      if (o.taxAmount > 0) ('Tax', Fmt.pdfMoney(o.taxAmount), false),
      if (o.otherCharges > 0) ('Other charges', Fmt.pdfMoney(o.otherCharges), false),
      ('Order total', Fmt.pdfMoney(o.total), true),
    ],
    note: o.note,
    qrData: o.poNo,
  );
}

class OrderDetailPage extends ConsumerWidget {
  const OrderDetailPage({super.key, required this.orderId});

  final String orderId;

  void _refresh(WidgetRef ref) {
    ref.invalidate(purchaseOrderProvider(orderId));
    ref.invalidate(poLinesProvider(orderId));
    ref.invalidate(poEventsProvider(orderId));
    ref.invalidate(poReceiptsProvider(orderId));
    ref.invalidate(purchaseOrdersProvider);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final user = ref.watch(currentUserProvider);
    final order = ref.watch(purchaseOrderProvider(orderId));
    final lines = ref.watch(poLinesProvider(orderId));
    final events = ref.watch(poEventsProvider(orderId));
    final receipts = ref.watch(poReceiptsProvider(orderId));
    final repo = ref.read(ordersRepoProvider);

    return PageScaffold(
      title: order.valueOrNull?.poNo ?? 'Purchase order',
      subtitle: order.valueOrNull?.supplierName,
      maxWidth: 900,
      actions: [
        if (order.valueOrNull != null && lines.valueOrNull != null) ...[
          IconButton(icon: const Icon(Icons.print_outlined), tooltip: 'Print', onPressed: () => PdfBuilder.printDoc(_orderDoc(order.value!, lines.value!), user.business, paper: PaperSize.a4)),
          IconButton(icon: const Icon(Icons.ios_share_rounded), tooltip: 'Share PDF', onPressed: () => PdfBuilder.shareDoc(_orderDoc(order.value!, lines.value!), user.business, paper: PaperSize.a4)),
        ],
      ],
      body: AsyncBody<PurchaseOrder?>(
        value: order,
        onRetry: () => _refresh(ref),
        builder: (o) {
          if (o == null) return const EmptyState(icon: Icons.search_off_rounded, title: 'Order not found');
          final canManage = user.can(Perm.poManage);
          final canApprove = user.can(Perm.poApprove);
          final canReceive = canManage && user.can(Perm.purchasesCreate);

          Future<void> act(Future<void> Function() fn, String done) async {
            final ok = await runAction(context, fn, done: done);
            if (ok) _refresh(ref);
          }

          final buttons = <Widget>[
            if (canManage && o.status == 'draft') AppButton('Edit', icon: Icons.edit_outlined, dense: true, kind: ButtonKind.secondary, onPressed: () => context.push('/purchase-orders/${o.id}/edit')),
            if (canManage && o.status == 'draft') AppButton('Submit', icon: Icons.send_rounded, dense: true, onPressed: () => act(() async {
                  final to = await repo.submit(o.id);
                  if (context.mounted) showToast(context, to == 'pending_approval' ? 'Sent for approval' : 'Order approved');
                }, '')),
            if (canApprove && o.status == 'pending_approval') AppButton('Approve', icon: Icons.check_rounded, dense: true, onPressed: () => act(() => repo.decide(o.id, true, null), 'Order approved')),
            if (canApprove && o.status == 'pending_approval')
              AppButton('Send back', icon: Icons.undo_rounded, dense: true, kind: ButtonKind.secondary, onPressed: () async {
                final reason = await reasonDialog(context, title: 'Send back to draft?', message: 'Say what needs to change.', confirmLabel: 'Send back');
                if (reason != null && context.mounted) await act(() => repo.decide(o.id, false, reason), 'Sent back to draft');
              }),
            if (canManage && o.status == 'approved') AppButton('Mark as sent', icon: Icons.outgoing_mail, dense: true, onPressed: () => act(() => repo.send(o.id), 'Marked as sent')),
            if (canReceive && o.isOpenForReceiving)
              AppButton('Receive goods', icon: Icons.move_to_inbox_rounded, dense: true, onPressed: () async {
                final done = await showAppSheet<bool>(context, title: 'Receive goods', maxWidth: 640, builder: (_) => _ReceiveForm(order: o, lines: lines.valueOrNull ?? const []));
                if (done == true) {
                  _refresh(ref);
                  refreshAfterTransaction(ref);
                }
              }),
            if (canManage && o.status == 'partially_received')
              AppButton('Close short', icon: Icons.flag_outlined, dense: true, kind: ButtonKind.secondary, onPressed: () async {
                final reason = await reasonDialog(context, title: 'Close this order?', message: 'The rest will not be delivered. What was received stays in stock.', confirmLabel: 'Close order');
                if (reason != null && context.mounted) await act(() => repo.close(o.id, reason), 'Order closed');
              }),
            if (canManage && !o.isClosedOut && o.receivedQty == 0)
              AppButton('Cancel order', icon: Icons.block_rounded, dense: true, kind: ButtonKind.danger, onPressed: () async {
                final reason = await reasonDialog(context, title: 'Cancel this order?', message: 'Nothing has been received on it.', confirmLabel: 'Cancel order');
                if (reason != null && context.mounted) await act(() => repo.cancel(o.id, reason), 'Order cancelled');
              }),
          ];

          return ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 60),
            children: [
              AppCard(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: 8,
                      children: [
                        StatusPill(o.statusLabel, tone: poTone(o.status)),
                        if (o.isOverdue) const StatusPill('Overdue', tone: Tone.danger),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 26,
                      runSpacing: 12,
                      children: [
                        Fact('Order date', Fmt.date(o.orderDate)),
                        Fact('Expected', o.expectedDate == null ? '-' : Fmt.date(o.expectedDate)),
                        Fact('Total', Fmt.money(o.total)),
                        Fact('Received', '${Fmt.qty(o.receivedQty)} of ${Fmt.qty(o.orderedQty)}'),
                        Fact('Location', o.branchName),
                      ],
                    ),
                    if (o.paymentTerms != null) ...[const SizedBox(height: 10), InfoRow('Payment terms', o.paymentTerms!)],
                    if (o.shipTo != null) InfoRow('Deliver to', o.shipTo!),
                    if (o.note != null) InfoRow('Note to supplier', o.note!),
                    if (o.internalNote != null) InfoRow('Internal note', o.internalNote!),
                    if (o.cancelReason != null) InfoRow('Reason', o.cancelReason!),
                  ],
                ),
              ),
              if (buttons.isNotEmpty) ...[
                const SizedBox(height: 12),
                Wrap(spacing: 10, runSpacing: 10, children: buttons),
              ],
              const SizedBox(height: 18),
              const SectionHeader('Items'),
              lines.when(
                loading: () => const Padding(padding: EdgeInsets.all(20), child: Center(child: CircularProgressIndicator())),
                error: (e, _) => ErrorState(message: friendlyError(e), onRetry: () => ref.invalidate(poLinesProvider(orderId))),
                data: (rows) => Column(
                  children: [
                    for (final l in rows)
                      AppCard(
                        margin: const EdgeInsets.only(bottom: 8),
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Expanded(child: Text(l.name, style: const TextStyle(fontWeight: FontWeight.w800))),
                                MoneyText(l.lineTotal, style: const TextStyle(fontWeight: FontWeight.w800)),
                              ],
                            ),
                            const SizedBox(height: 4),
                            Text(
                              '${Fmt.qty(l.quantity)} x ${Fmt.money(l.unitCost)}${l.discount > 0 ? '  |  discount ${Fmt.money(l.discount)}' : ''}${l.supplierSku == null ? '' : '  |  code ${l.supplierSku}'}',
                              style: context.text.bodySmall?.copyWith(color: c.textMuted),
                            ),
                            if (o.status != 'draft' && o.status != 'pending_approval') ...[
                              const SizedBox(height: 8),
                              LinearProgressIndicator(value: l.quantity <= 0 ? 0 : (l.receivedQuantity / l.quantity).clamp(0.0, 1.0), minHeight: 6, borderRadius: BorderRadius.circular(6)),
                              const SizedBox(height: 4),
                              Text(
                                l.receivedQuantity > l.quantity
                                    ? '${Fmt.qty(l.receivedQuantity)} received, ${Fmt.qty(l.receivedQuantity - l.quantity)} more than ordered'
                                    : '${Fmt.qty(l.receivedQuantity)} of ${Fmt.qty(l.quantity)} received',
                                style: context.text.bodySmall?.copyWith(color: l.receivedQuantity > l.quantity ? c.warning : c.textMuted, fontWeight: FontWeight.w700),
                              ),
                            ],
                          ],
                        ),
                      ),
                  ],
                ),
              ),
              receipts.maybeWhen(
                data: (rows) => rows.isEmpty
                    ? const SizedBox.shrink()
                    : Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const SizedBox(height: 14),
                          const SectionHeader('Deliveries'),
                          for (final r in rows)
                            ListTile(
                              contentPadding: EdgeInsets.zero,
                              leading: const IconBadge(Icons.local_shipping_outlined, tone: Tone.success),
                              title: Text(((r['purchases'] as Map?)?['purchase_no'] as String?) ?? 'Purchase', style: const TextStyle(fontWeight: FontWeight.w700)),
                              subtitle: Text('Received ${Fmt.date(parseDate(r['received_on']))}'),
                              trailing: Icon(Icons.chevron_right_rounded, color: c.textMuted),
                              onTap: () => context.push('/purchases/${r['purchase_id']}'),
                            ),
                        ],
                      ),
                orElse: () => const SizedBox.shrink(),
              ),
              const SizedBox(height: 18),
              const SectionHeader('History'),
              events.maybeWhen(
                data: (rows) => Column(
                  children: [
                    for (final e in rows)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 5),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(child: Text('${titleCase(e['event_type'] as String)}${(e['note'] as String?) == null ? '' : '  |  ${e['note']}'}', style: context.text.bodyMedium)),
                            const SizedBox(width: 12),
                            Text(Fmt.dateTime(parseDate(e['created_at'])), style: context.text.bodySmall?.copyWith(color: c.textMuted)),
                          ],
                        ),
                      ),
                  ],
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

class _RecvLine {
  _RecvLine(this.line) : qty = TextEditingController(text: Fmt.qty(line.remaining)), batch = TextEditingController();

  final PoLine line;
  final TextEditingController qty;
  final TextEditingController batch;
  List<String> serials = [];
  DateTime? expiry;

  void dispose() {
    qty.dispose();
    batch.dispose();
  }
}

class _ReceiveForm extends ConsumerStatefulWidget {
  const _ReceiveForm({required this.order, required this.lines});

  final PurchaseOrder order;
  final List<PoLine> lines;

  @override
  ConsumerState<_ReceiveForm> createState() => _ReceiveFormState();
}

class _ReceiveFormState extends ConsumerState<_ReceiveForm> {
  late final List<_RecvLine> _rows = [for (final l in widget.lines) _RecvLine(l)];
  final _invoice = TextEditingController();
  final _paid = TextEditingController();
  final _clientRef = const Uuid().v4();
  String? _accountId;
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _invoice.dispose();
    _paid.dispose();
    for (final r in _rows) {
      r.dispose();
    }
    super.dispose();
  }

  Future<void> _serials(_RecvLine r) async {
    final picked = await showSerialEntry(context, productName: r.line.name, kind: r.line.tracking, initial: r.serials);
    if (picked == null) return;
    setState(() {
      r.serials = picked;
      r.qty.text = Fmt.qty(picked.length);
    });
  }

  Future<void> _save() async {
    final items = <Map<String, dynamic>>[];
    for (final r in _rows) {
      final q = Fmt.parse(r.qty.text);
      if (q <= 0) continue;
      if (r.line.usesSerials && r.serials.length != q.round()) {
        return setState(() => _error = '${r.line.name} needs one serial/IMEI number for each unit received.');
      }
      if (r.line.tracking == 'batch' && r.batch.text.trim().isEmpty) return setState(() => _error = 'Enter the batch number for ${r.line.name}.');
      if (r.line.tracking == 'expiry' && r.expiry == null) return setState(() => _error = 'Enter the expiry date for ${r.line.name}.');
      items.add({
        'po_item_id': r.line.id,
        'quantity': q,
        if (r.line.usesSerials) 'serials': r.serials,
        if (r.batch.text.trim().isNotEmpty) 'batch_no': r.batch.text.trim(),
        if (r.expiry != null) 'expiry_date': Fmt.iso(r.expiry!),
      });
    }
    if (items.isEmpty) return setState(() => _error = 'Enter the quantity received for at least one item.');
    final paid = Fmt.parse(_paid.text);
    if (paid > 0 && _accountId == null) return setState(() => _error = 'Choose how the supplier is paid.');
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final r = await ref.read(ordersRepoProvider).receive({
        'po_id': widget.order.id,
        'items': items,
        'supplier_invoice_no': _invoice.text.trim().isEmpty ? null : _invoice.text.trim(),
        if (paid > 0) 'payments': [{'account_id': _accountId, 'amount': paid}],
        'client_ref': _clientRef,
      });
      if (mounted) {
        Navigator.pop(context, true);
        showToast(context, r['po_status'] == 'received' ? 'Order fully received' : 'Delivery recorded');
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
    final accounts = (ref.watch(paymentAccountsProvider).valueOrNull ?? const <PaymentAccount>[]).where((a) => a.isActive).toList();
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('Enter what arrived. Leave a line at zero if nothing came. You can receive more or less than ordered.', style: context.text.bodySmall?.copyWith(color: c.textMuted)),
        const SizedBox(height: 12),
        for (final r in _rows)
          AppCard(
            margin: const EdgeInsets.only(bottom: 10),
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(r.line.name, style: const TextStyle(fontWeight: FontWeight.w800)),
                Text('Ordered ${Fmt.qty(r.line.quantity)}, received so far ${Fmt.qty(r.line.receivedQuantity)}', style: context.text.bodySmall?.copyWith(color: c.textMuted)),
                const SizedBox(height: 8),
                if (r.line.usesSerials)
                  AppButton(
                    r.serials.isEmpty ? 'Enter ${r.line.tracking == 'imei' ? 'IMEI' : 'serial'} numbers' : '${r.serials.length} number(s) entered',
                    icon: Icons.pin_outlined,
                    kind: ButtonKind.secondary,
                    dense: true,
                    onPressed: () => _serials(r),
                  )
                else
                  AppTextField(controller: r.qty, label: 'Received now', keyboardType: const TextInputType.numberWithOptions(decimal: true)),
                if (r.line.tracking == 'batch' || r.line.tracking == 'expiry') ...[
                  const SizedBox(height: 8),
                  FieldRow([
                    AppTextField(controller: r.batch, label: r.line.tracking == 'batch' ? 'Batch number' : 'Batch number (optional)'),
                    if (r.line.tracking == 'expiry') DateField(label: 'Expiry date', value: r.expiry, onChanged: (d) => setState(() => r.expiry = d), firstDate: DateTime.now(), lastDate: DateTime(2100)),
                  ]),
                ],
              ],
            ),
          ),
        AppTextField(controller: _invoice, label: 'Supplier invoice number (optional)'),
        const SizedBox(height: 12),
        FieldRow([
          MoneyField(controller: _paid, label: 'Paid to the supplier now (optional)'),
          PickerField<String>(label: 'Paid by', value: _accountId, options: [for (final a in accounts) PickerOption(a.id, a.name)], onChanged: (v) => setState(() => _accountId = v)),
        ]),
        const SizedBox(height: 14),
        if (_error != null) ErrorBox(_error!),
        AppButton('Record delivery', icon: Icons.check_rounded, loading: _saving, expand: true, onPressed: _save),
      ],
    );
  }
}
