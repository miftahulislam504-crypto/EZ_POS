import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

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
import '../approvals/approvals_data.dart';
import '../marketing/p4_ui.dart';
import '../products/product_picker.dart';
import 'service_data.dart';
import 'service_page.dart';

const _next = {
  'received': ['diagnosing', 'rejected', 'cancelled'],
  'diagnosing': ['waiting_approval', 'waiting_parts', 'in_repair', 'sent_to_supplier', 'ready', 'rejected', 'cancelled'],
  'waiting_approval': ['in_repair', 'waiting_parts', 'rejected', 'cancelled'],
  'waiting_parts': ['in_repair', 'cancelled'],
  'in_repair': ['waiting_parts', 'sent_to_supplier', 'ready', 'cancelled'],
  'sent_to_supplier': ['in_repair', 'ready', 'cancelled'],
  'ready': ['in_repair', 'cancelled'],
};

class ServiceTicketPage extends ConsumerWidget {
  const ServiceTicketPage({super.key, required this.ticketId});

  final String ticketId;

  void _refresh(WidgetRef ref) {
    ref.invalidate(serviceTicketProvider(ticketId));
    ref.invalidate(ticketPartsProvider(ticketId));
    ref.invalidate(ticketEventsProvider(ticketId));
    ref.invalidate(serviceTicketsProvider);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final user = ref.watch(currentUserProvider);
    final ticket = ref.watch(serviceTicketProvider(ticketId));
    final parts = ref.watch(ticketPartsProvider(ticketId));
    final events = ref.watch(ticketEventsProvider(ticketId));
    final repo = ref.read(serviceRepoProvider);

    return PageScaffold(
      title: ticket.valueOrNull?.ticketNo ?? 'Service ticket',
      subtitle: ticket.valueOrNull?.productName,
      maxWidth: 900,
      body: AsyncBody<ServiceTicket?>(
        value: ticket,
        onRetry: () => _refresh(ref),
        builder: (t) {
          if (t == null) return const EmptyState(icon: Icons.search_off_rounded, title: 'Ticket not found');
          final canManage = user.can(Perm.serviceManage) && !t.isClosed;
          final canBill = user.can(Perm.serviceBill) && user.can(Perm.salesCreate);
          final partRows = parts.valueOrNull ?? const <TicketPart>[];

          Future<void> act(Future<void> Function() fn, {String? done}) async {
            final ok = await runAction(context, fn, done: done);
            if (ok) _refresh(ref);
          }

          Future<void> moveTo() async {
            final options = _next[t.status] ?? const <String>[];
            final to = await showAppSheet<String>(
              context,
              title: 'Move this ticket to',
              builder: (ctx) => Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final s in options)
                    ListTile(
                      leading: IconBadge(Icons.arrow_forward_rounded, tone: ticketTone(s), size: 36),
                      title: Text(ticketStatusLabels[s] ?? s, style: const TextStyle(fontWeight: FontWeight.w700)),
                      onTap: () => Navigator.pop(ctx, s),
                    ),
                ],
              ),
            );
            if (to == null || !context.mounted) return;
            String? note;
            if (to == 'rejected' || to == 'cancelled') {
              note = await reasonDialog(context, title: 'Why is this ticket ${to == 'rejected' ? 'rejected' : 'cancelled'}?', message: 'The reason is kept on the ticket.', confirmLabel: 'Confirm');
              if (note == null) return;
            }
            if (!context.mounted) return;
            await act(() => repo.setStatus(t.id, to, note), done: 'Ticket is now ${(ticketStatusLabels[to] ?? to).toLowerCase()}');
          }

          Future<void> addPart() async {
            final p = await showProductPicker(context, title: 'Add a part');
            if (p == null || !context.mounted) return;
            final done = await showAppSheet<bool>(context, title: p.name, builder: (_) => _PartForm(ticket: t, productId: p.id, price: p.sellingPrice));
            if (done == true) _refresh(ref);
          }

          Future<void> edit() async {
            final done = await showAppSheet<bool>(context, title: 'Edit ticket', maxWidth: 560, builder: (_) => _EditForm(ticket: t));
            if (done == true) _refresh(ref);
          }

          Future<void> bill() async {
            final res = await showAppSheet<Map<String, dynamic>>(context, title: 'Bill this ticket', builder: (_) => _BillForm(ticket: t));
            if (res != null) {
              _refresh(ref);
              refreshAfterTransaction(ref);
              if (context.mounted) showToast(context, 'Invoice ${res['invoice_no']} created');
            }
          }

          final actions = <Widget>[
            if (canManage && t.status != 'ready') AppButton('Move to...', icon: Icons.swap_horiz_rounded, dense: true, onPressed: moveTo),
            if (canManage && t.status == 'ready') AppButton('Move to...', icon: Icons.swap_horiz_rounded, dense: true, kind: ButtonKind.secondary, onPressed: moveTo),
            if (canManage) AppButton('Edit', icon: Icons.edit_outlined, dense: true, kind: ButtonKind.secondary, onPressed: edit),
            if (canManage && t.warrantyId != null && t.warrantyDecision == 'pending') ...[
              AppButton('Warranty covers it', icon: Icons.verified_rounded, dense: true, onPressed: () => act(() => repo.decideWarranty(t.id, true, null), done: 'Covered by warranty')),
              AppButton('Not covered', icon: Icons.gpp_bad_outlined, dense: true, kind: ButtonKind.secondary, onPressed: () async {
                final reason = await reasonDialog(context, title: 'Why is it not covered?', message: 'For example: damage by the customer, or outside the warranty terms.', confirmLabel: 'Not covered');
                if (reason != null && context.mounted) await act(() => repo.decideWarranty(t.id, false, reason), done: 'Marked as not covered');
              }),
            ],
            if (canManage && t.status == 'ready' && !t.isBilled && (partRows.isNotEmpty || (t.labourCharge > 0 && !t.isCovered)) && canBill)
              AppButton('Bill the customer', icon: Icons.receipt_long_rounded, dense: true, onPressed: bill),
            if (canManage && t.status == 'ready' && (t.isBilled || (partRows.isEmpty && (t.labourCharge <= 0 || t.isCovered))))
              AppButton('Hand over', icon: Icons.done_all_rounded, dense: true, onPressed: () => act(() => repo.deliver(t.id, null), done: 'Delivered')),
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
                      runSpacing: 6,
                      children: [
                        StatusPill(t.statusLabel, tone: ticketTone(t.status)),
                        StatusPill(t.kindLabel, tone: Tone.info),
                        if (t.priority != 'normal') StatusPill(titleCase(t.priority), tone: priorityTone(t.priority)),
                        if (t.isOverdue) const StatusPill('Overdue', tone: Tone.danger),
                        if (t.warrantyDecision == 'covered') const StatusPill('Covered by warranty', tone: Tone.success),
                        if (t.warrantyDecision == 'not_covered') const StatusPill('Not covered', tone: Tone.warning),
                        if (t.warrantyDecision == 'pending') const StatusPill('Warranty undecided', tone: Tone.warning),
                      ],
                    ),
                    const SizedBox(height: 12),
                    InfoRow('Customer', '${t.customerName ?? '-'}${t.phone == null ? '' : '  |  ${t.phone}'}'),
                    InfoRow('Item', '${t.productName}${t.serialNo == null ? '' : '  |  ${t.serialNo}'}'),
                    if (t.accessories != null) InfoRow('Accessories', t.accessories!),
                    InfoRow('Problem', t.issue),
                    if (t.diagnosis != null) InfoRow('Diagnosis', t.diagnosis!),
                    if (t.resolution != null) InfoRow('Resolution', t.resolution!),
                    InfoRow('Received', Fmt.date(t.receivedOn)),
                    if (t.promisedOn != null) InfoRow('Promised', Fmt.date(t.promisedOn)),
                    if (t.technicianName != null) InfoRow('Technician', t.technicianName!),
                    if (t.warrantyEndsOn != null) InfoRow('Warranty ends', Fmt.date(t.warrantyEndsOn)),
                    if (t.supplierRef != null) InfoRow('Supplier reference', t.supplierRef!),
                    if (t.cancelReason != null) InfoRow('Reason', t.cancelReason!),
                    if (t.billInvoiceNo != null) InfoRow('Invoice', t.billInvoiceNo!),
                  ],
                ),
              ),
              if (actions.isNotEmpty) ...[const SizedBox(height: 12), Wrap(spacing: 10, runSpacing: 10, children: actions)],
              const SizedBox(height: 18),
              SectionHeader('Parts', trailing: canManage && !t.isBilled ? TextButton.icon(onPressed: addPart, icon: const Icon(Icons.add_rounded, size: 18), label: const Text('Add part')) : null),
              if (t.status != 'ready' && !t.isBilled) Text('Stock is taken when the ticket is billed.', style: context.text.bodySmall?.copyWith(color: c.textMuted)),
              parts.when(
                loading: () => const Padding(padding: EdgeInsets.all(16), child: LinearProgressIndicator()),
                error: (e, _) => ErrorState(message: friendlyError(e), onRetry: () => ref.invalidate(ticketPartsProvider(ticketId))),
                data: (rows) => rows.isEmpty
                    ? Padding(padding: const EdgeInsets.symmetric(vertical: 10), child: Text('No parts used.', style: context.text.bodyMedium?.copyWith(color: c.textMuted)))
                    : Column(
                        children: [
                          for (final p in rows)
                            ListTile(
                              contentPadding: EdgeInsets.zero,
                              title: Text(p.name, style: const TextStyle(fontWeight: FontWeight.w700)),
                              subtitle: Text('${Fmt.qty(p.quantity)} x ${Fmt.money(p.unitPrice)}${p.covered ? '  |  covered by warranty' : ''}'),
                              trailing: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  MoneyText(p.covered ? 0 : p.lineTotal, style: const TextStyle(fontWeight: FontWeight.w800)),
                                  if (canManage && !t.isBilled) IconButton(icon: const Icon(Icons.close_rounded), onPressed: () => act(() => repo.removePart(p.id))),
                                ],
                              ),
                            ),
                        ],
                      ),
              ),
              const SizedBox(height: 10),
              AppCard(
                color: c.surfaceMuted,
                child: Column(
                  children: [
                    InfoRow('Labour', t.isCovered ? 'Covered' : Fmt.money(t.labourCharge)),
                    InfoRow('Parts charged', Fmt.money(t.billableParts)),
                    if (t.discount > 0) InfoRow('Discount', '-${Fmt.money(t.discount)}'),
                    InfoRow('Total to charge', Fmt.money(t.chargeTotal), bold: true),
                  ],
                ),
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
                            Expanded(
                              child: Text(
                                '${e['event_type'] == 'status' ? '${ticketStatusLabels[e['from_status']] ?? '-'} to ${ticketStatusLabels[e['to_status']] ?? '-'}' : titleCase(e['event_type'] as String)}${(e['note'] as String?) == null ? '' : '  |  ${e['note']}'}',
                                style: context.text.bodyMedium,
                              ),
                            ),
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

class _PartForm extends ConsumerStatefulWidget {
  const _PartForm({required this.ticket, required this.productId, required this.price});

  final ServiceTicket ticket;
  final String productId;
  final double price;

  @override
  ConsumerState<_PartForm> createState() => _PartFormState();
}

class _PartFormState extends ConsumerState<_PartForm> {
  final _qty = TextEditingController(text: '1');
  late final _price = TextEditingController(text: widget.price.toStringAsFixed(2));
  late bool _covered = widget.ticket.isCovered;
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _qty.dispose();
    _price.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (Fmt.parse(_qty.text) <= 0) return setState(() => _error = 'Enter a quantity.');
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await ref.read(serviceRepoProvider).addPart({'ticket_id': widget.ticket.id, 'product_id': widget.productId, 'quantity': Fmt.parse(_qty.text), 'unit_price': Fmt.parse(_price.text), 'covered': _covered});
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
        FieldRow([
          AppTextField(controller: _qty, label: 'Quantity', keyboardType: const TextInputType.numberWithOptions(decimal: true), autofocus: true),
          MoneyField(controller: _price, label: 'Price each'),
        ]),
        if (widget.ticket.warrantyId != null) SwitchListTile(contentPadding: EdgeInsets.zero, value: _covered, onChanged: (v) => setState(() => _covered = v), title: const Text('Covered by warranty (no charge)', style: TextStyle(fontWeight: FontWeight.w700))),
        const SizedBox(height: 8),
        if (_error != null) ErrorBox(_error!),
        AppButton('Add part', icon: Icons.check_rounded, loading: _saving, expand: true, onPressed: _save),
      ],
    );
  }
}

class _EditForm extends ConsumerStatefulWidget {
  const _EditForm({required this.ticket});

  final ServiceTicket ticket;

  @override
  ConsumerState<_EditForm> createState() => _EditFormState();
}

class _EditFormState extends ConsumerState<_EditForm> {
  late final _diagnosis = TextEditingController(text: widget.ticket.diagnosis);
  late final _resolution = TextEditingController(text: widget.ticket.resolution);
  late final _labour = TextEditingController(text: widget.ticket.labourCharge > 0 ? widget.ticket.labourCharge.toStringAsFixed(2) : '');
  late final _discount = TextEditingController(text: widget.ticket.discount > 0 ? widget.ticket.discount.toStringAsFixed(2) : '');
  late final _estimate = TextEditingController(text: widget.ticket.estimateAmount > 0 ? widget.ticket.estimateAmount.toStringAsFixed(2) : '');
  late final _supplierRef = TextEditingController(text: widget.ticket.supplierRef);
  late String _priority = widget.ticket.priority;
  late DateTime? _promised = widget.ticket.promisedOn;
  late String? _technicianId = widget.ticket.technicianId;
  late String? _supplierId = widget.ticket.supplierId;
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    for (final c in [_diagnosis, _resolution, _labour, _discount, _estimate, _supplierRef]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await ref.read(serviceRepoProvider).updateTicket({
        'id': widget.ticket.id,
        'diagnosis': _diagnosis.text.trim(),
        'resolution': _resolution.text.trim(),
        'priority': _priority,
        'promised_on': _promised == null ? null : Fmt.iso(_promised!),
        'technician_id': _technicianId,
        'supplier_id': _supplierId,
        'supplier_ref': _supplierRef.text.trim(),
        'estimate_amount': _estimate.text.trim().isEmpty ? 0 : Fmt.parse(_estimate.text),
        if (!widget.ticket.isBilled) ...{'labour_charge': _labour.text.trim().isEmpty ? 0 : Fmt.parse(_labour.text), 'discount': _discount.text.trim().isEmpty ? 0 : Fmt.parse(_discount.text)},
      });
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
    final names = ref.watch(memberNamesProvider).valueOrNull ?? const <String, String>{};
    final suppliers = ref.watch(supplierOptionsProvider).valueOrNull ?? const <PartyOption>[];
    final canDiscount = ref.watch(currentUserProvider).can(Perm.salesDiscount);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AppTextField(controller: _diagnosis, label: 'Diagnosis', maxLines: 2, textCapitalization: TextCapitalization.sentences),
        const SizedBox(height: 12),
        AppTextField(controller: _resolution, label: 'What was done', maxLines: 2, textCapitalization: TextCapitalization.sentences),
        const SizedBox(height: 12),
        FieldRow([
          MoneyField(controller: _labour, label: 'Labour charge', enabled: !widget.ticket.isBilled),
          MoneyField(controller: _estimate, label: 'Estimate'),
        ]),
        if (canDiscount) ...[const SizedBox(height: 12), MoneyField(controller: _discount, label: 'Discount', enabled: !widget.ticket.isBilled)],
        const SizedBox(height: 12),
        FieldRow([
          DateField(label: 'Promised for', value: _promised, allowClear: true, onChanged: (d) => setState(() => _promised = d), firstDate: DateTime.now().subtract(const Duration(days: 1)), lastDate: DateTime(2100)),
          PickerField<String>(
            label: 'Priority',
            value: _priority,
            options: const [PickerOption('low', 'Low'), PickerOption('normal', 'Normal'), PickerOption('high', 'High'), PickerOption('urgent', 'Urgent')],
            onChanged: (v) => setState(() => _priority = v ?? 'normal'),
          ),
        ]),
        const SizedBox(height: 12),
        PickerField<String>(label: 'Technician', value: _technicianId, options: [for (final e in names.entries) PickerOption(e.key, e.value)], onChanged: (v) => setState(() => _technicianId = v)),
        const SizedBox(height: 12),
        FieldRow([
          PickerField<String>(label: 'Supplier (if sent away)', value: _supplierId, searchable: true, options: [for (final s in suppliers) PickerOption(s.id, s.name)], onChanged: (v) => setState(() => _supplierId = v)),
          AppTextField(controller: _supplierRef, label: 'Supplier reference'),
        ]),
        const SizedBox(height: 14),
        if (_error != null) ErrorBox(_error!),
        AppButton('Save', icon: Icons.check_rounded, loading: _saving, expand: true, onPressed: _save),
      ],
    );
  }
}

class _BillForm extends ConsumerStatefulWidget {
  const _BillForm({required this.ticket});

  final ServiceTicket ticket;

  @override
  ConsumerState<_BillForm> createState() => _BillFormState();
}

class _BillFormState extends ConsumerState<_BillForm> {
  late final _paid = TextEditingController(text: widget.ticket.chargeTotal.toStringAsFixed(2));
  String? _accountId;
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _paid.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final paid = Fmt.parse(_paid.text);
    final total = widget.ticket.chargeTotal;
    if (paid > 0 && _accountId == null) return setState(() => _error = 'Choose how the customer pays.');
    if (widget.ticket.customerId == null && paid + 0.004 < total) return setState(() => _error = 'A walk-in customer must pay in full.');
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final r = await ref.read(serviceRepoProvider).bill({
        'ticket_id': widget.ticket.id,
        if (paid > 0) 'payments': [{'account_id': _accountId, 'amount': paid}],
      });
      if (mounted) Navigator.pop(context, r);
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
    if (_accountId == null && accounts.isNotEmpty) _accountId = accounts.firstWhere((a) => a.isCash, orElse: () => accounts.first).id;
    final t = widget.ticket;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AppCard(
          color: c.surfaceMuted,
          child: Column(
            children: [
              InfoRow('Labour', t.isCovered ? 'Covered' : Fmt.money(t.labourCharge)),
              InfoRow('Parts', Fmt.money(t.billableParts)),
              if (t.discount > 0) InfoRow('Discount', '-${Fmt.money(t.discount)}'),
              InfoRow('Total', Fmt.money(t.chargeTotal), bold: true),
            ],
          ),
        ),
        if (t.chargeTotal <= 0) Padding(padding: const EdgeInsets.only(top: 10), child: Text('Nothing to collect. An invoice for the warranty parts is still made so stock and cost are recorded.', style: context.text.bodySmall?.copyWith(color: c.textMuted))),
        if (t.chargeTotal > 0) ...[
          const SizedBox(height: 12),
          FieldRow([
            MoneyField(controller: _paid, label: 'Paid now'),
            PickerField<String>(label: 'Paid by', value: _accountId, options: [for (final a in accounts) PickerOption(a.id, a.name)], onChanged: (v) => setState(() => _accountId = v)),
          ]),
        ],
        const SizedBox(height: 14),
        if (_error != null) ErrorBox(_error!),
        AppButton('Create invoice', icon: Icons.check_rounded, loading: _saving, expand: true, onPressed: _save),
      ],
    );
  }
}
