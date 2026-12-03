import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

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
import '../marketing/p4_ui.dart';
import 'service_data.dart';

Tone ticketTone(String status) => switch (status) {
      'received' => Tone.info,
      'diagnosing' => Tone.info,
      'waiting_approval' => Tone.warning,
      'waiting_parts' => Tone.warning,
      'in_repair' => Tone.brand,
      'sent_to_supplier' => Tone.brand,
      'ready' => Tone.success,
      'delivered' => Tone.neutral,
      _ => Tone.danger,
    };

Tone priorityTone(String p) => switch (p) {
      'urgent' => Tone.danger,
      'high' => Tone.warning,
      _ => Tone.neutral,
    };

/// Service tickets and warranty look-up.
class ServicePage extends ConsumerStatefulWidget {
  const ServicePage({super.key});

  @override
  ConsumerState<ServicePage> createState() => _ServicePageState();
}

class _ServicePageState extends ConsumerState<ServicePage> {
  bool _warranty = false;
  String _status = 'open';
  String _search = '';

  @override
  Widget build(BuildContext context) {
    final user = ref.watch(currentUserProvider);
    final canManage = user.can(Perm.serviceManage);

    return PageScaffold(
      title: 'Service and warranty',
      subtitle: 'Repairs, claims and warranty look-up',
      maxWidth: 900,
      floatingActionButton: canManage && !_warranty ? FloatingActionButton.extended(onPressed: () => context.push('/service/new'), icon: const Icon(Icons.add_rounded), label: const Text('New ticket')) : null,
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
            child: SegmentedButton<bool>(
              showSelectedIcon: false,
              segments: const [ButtonSegment(value: false, label: Text('Tickets'), icon: Icon(Icons.build_circle_outlined)), ButtonSegment(value: true, label: Text('Warranty look-up'), icon: Icon(Icons.verified_user_outlined))],
              selected: {_warranty},
              onSelectionChanged: (v) => setState(() => _warranty = v.first),
            ),
          ),
          Expanded(child: _warranty ? const _WarrantyLookup() : _tickets(context)),
        ],
      ),
    );
  }

  Widget _tickets(BuildContext context) {
    final c = context.colors;
    final canManage = ref.watch(currentUserProvider).can(Perm.serviceManage);
    final value = ref.watch(serviceTicketsProvider((status: _status, search: _search)));
    return Column(
      children: [
        Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 8), child: SearchField(hint: 'Ticket, customer, phone or serial', onChanged: (v) => setState(() => _search = v))),
        ChipFilter<String>(
          options: const {'open': 'Open', 'overdue': 'Overdue', 'ready': 'Ready', 'waiting_parts': 'Waiting for parts', 'delivered': 'Delivered', 'all': 'All'},
          value: _status,
          onChanged: (v) => setState(() => _status = v),
        ),
        const SizedBox(height: 8),
        Expanded(
          child: AsyncBody<List<ServiceTicket>>(
            value: value,
            onRetry: () => ref.invalidate(serviceTicketsProvider),
            builder: (items) {
              if (items.isEmpty) {
                return EmptyState(
                  icon: Icons.build_circle_outlined,
                  title: 'No tickets here',
                  message: 'Open a ticket when a customer brings an item for repair or a warranty claim.',
                  actionLabel: canManage ? 'New ticket' : null,
                  onAction: canManage ? () => context.push('/service/new') : null,
                );
              }
              return ListView.separated(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 100),
                itemCount: items.length,
                separatorBuilder: (_, __) => const SizedBox(height: 10),
                itemBuilder: (_, i) {
                  final t = items[i];
                  return AppCard(
                    onTap: () => context.push('/service/${t.id}'),
                    child: Row(
                      children: [
                        IconBadge(t.kind == 'warranty_claim' ? Icons.verified_user_outlined : Icons.build_outlined, tone: ticketTone(t.status), size: 44),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Wrap(
                                spacing: 8,
                                crossAxisAlignment: WrapCrossAlignment.center,
                                children: [
                                  Text(t.ticketNo, style: const TextStyle(fontWeight: FontWeight.w800)),
                                  StatusPill(t.statusLabel, tone: ticketTone(t.status), dense: true),
                                  if (t.priority == 'high' || t.priority == 'urgent') StatusPill(titleCase(t.priority), tone: priorityTone(t.priority), dense: true),
                                  if (t.isOverdue) const StatusPill('Overdue', tone: Tone.danger, dense: true),
                                ],
                              ),
                              const SizedBox(height: 2),
                              Text('${t.productName}${t.serialNo == null ? '' : '  |  ${t.serialNo}'}', style: context.text.bodyMedium),
                              Text(
                                [t.customerName ?? '', t.kindLabel, 'in ${Fmt.date(t.receivedOn)}'].where((e) => e.isNotEmpty).join('  |  '),
                                style: context.text.bodySmall?.copyWith(color: c.textMuted),
                              ),
                            ],
                          ),
                        ),
                        Icon(Icons.chevron_right_rounded, color: c.textMuted),
                      ],
                    ),
                  );
                },
              );
            },
          ),
        ),
      ],
    );
  }
}

class _WarrantyLookup extends ConsumerStatefulWidget {
  const _WarrantyLookup();

  @override
  ConsumerState<_WarrantyLookup> createState() => _WarrantyLookupState();
}

class _WarrantyLookupState extends ConsumerState<_WarrantyLookup> {
  String _q = '';

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final user = ref.watch(currentUserProvider);
    final value = ref.watch(warrantyLookupProvider(_q));
    return Column(
      children: [
        Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 8), child: SearchField(hint: 'Serial or IMEI, invoice, phone or name', autofocus: false, onChanged: (v) => setState(() => _q = v))),
        Expanded(
          child: _q.trim().length < 3
              ? const EmptyState(icon: Icons.verified_user_outlined, title: 'Check a warranty', message: 'Type at least 3 characters of a serial or IMEI number, an invoice number, a phone number or a name.')
              : AsyncBody<List<Map<String, dynamic>>>(
                  value: value,
                  onRetry: () => ref.invalidate(warrantyLookupProvider),
                  builder: (rows) {
                    if (rows.isEmpty) return const EmptyState(icon: Icons.search_off_rounded, title: 'No warranty found', message: 'Check the number, or look the customer up by phone.');
                    return ListView.separated(
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 60),
                      itemCount: rows.length,
                      separatorBuilder: (_, __) => const SizedBox(height: 10),
                      itemBuilder: (_, i) => WarrantyCard(row: rows[i]),
                    );
                  },
                ),
        ),
      ],
    );
  }
}

/// One warranty as a tappable card. Opens the detail sheet with extend, void and open-a-ticket. Used by the look-up and by
/// the warranty tab on the customer profile.
class WarrantyCard extends ConsumerWidget {
  const WarrantyCard({super.key, required this.row, this.onChanged});

  final Map<String, dynamic> row;

  /// Called after a change made from the detail sheet (extend or void), so the caller can reload its list.
  final VoidCallback? onChanged;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final user = ref.watch(currentUserProvider);
    final w = row;
    final status = w['status'] as String;
    final tone = status == 'active' ? Tone.success : (status == 'expired' ? Tone.warning : Tone.danger);
    return AppCard(
      onTap: () async {
        await showAppSheet<void>(
          context,
          title: w['product_name'] as String,
          maxWidth: 560,
          builder: (_) => _WarrantyDetail(row: w, canManage: user.can(Perm.warrantyManage), canTicket: user.can(Perm.serviceManage)),
        );
        onChanged?.call();
      },
      child: Row(
        children: [
          IconBadge(Icons.verified_user_outlined, tone: tone, size: 44),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(w['product_name'] as String, style: const TextStyle(fontWeight: FontWeight.w800)),
                    StatusPill(titleCase(status), tone: tone, dense: true),
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  [
                    if (w['serial_no'] != null) '${w['serial_no']}',
                    if (w['invoice_no'] != null) '${w['invoice_no']}',
                    if (w['customer_name'] != null) '${w['customer_name']}',
                  ].join('  |  '),
                  style: context.text.bodySmall?.copyWith(color: c.textMuted),
                ),
                Text(
                  status == 'active' ? 'Until ${Fmt.date(parseDate(w['ends_on']))}  |  ${intOf(w['days_left'])} days left' : 'Ended ${Fmt.date(parseDate(w['ends_on']))}',
                  style: context.text.bodySmall?.copyWith(color: c.textMuted),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _WarrantyDetail extends ConsumerWidget {
  const _WarrantyDetail({required this.row, required this.canManage, required this.canTicket});

  final Map<String, dynamic> row;
  final bool canManage;
  final bool canTicket;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final id = row['id'] as String;
    final status = row['status'] as String;
    final events = ref.watch(warrantyEventsProvider(id));

    Future<void> extend() async {
      final done = await showAppSheet<bool>(context, title: 'Extend warranty', builder: (_) => _ExtendForm(warrantyId: id));
      if (done == true) {
        ref.invalidate(warrantyLookupProvider);
        ref.invalidate(warrantyEventsProvider(id));
        if (context.mounted) Navigator.pop(context);
      }
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AppCard(
          color: c.surfaceMuted,
          child: Row(
            children: [
              Expanded(child: Fact('Status', titleCase(status))),
              Expanded(child: Fact('Starts', Fmt.date(parseDate(row['starts_on'])))),
              Expanded(child: Fact('Ends', Fmt.date(parseDate(row['ends_on'])))),
            ],
          ),
        ),
        const SizedBox(height: 10),
        if (row['serial_no'] != null) InfoRow('Serial / IMEI', row['serial_no'] as String),
        if (row['invoice_no'] != null) InfoRow('Invoice', row['invoice_no'] as String),
        if (row['customer_name'] != null) InfoRow('Customer', '${row['customer_name']}${row['customer_phone'] == null ? '' : '  |  ${row['customer_phone']}'}'),
        InfoRow('Claims so far', '${intOf(row['claims'])}'),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            if (canTicket && status != 'void')
              AppButton('Open a ticket', icon: Icons.build_outlined, dense: true, onPressed: () {
                Navigator.pop(context);
                context.push('/service/new?warranty=$id');
              }),
            if (canManage && status != 'void') AppButton('Extend', icon: Icons.add_circle_outline_rounded, dense: true, kind: ButtonKind.secondary, onPressed: extend),
            if (canManage && status == 'active')
              AppButton('Void', icon: Icons.block_rounded, dense: true, kind: ButtonKind.danger, onPressed: () async {
                final reason = await reasonDialog(context, title: 'Void this warranty?', message: 'The customer can no longer claim on it.', confirmLabel: 'Void warranty');
                if (reason == null || !context.mounted) return;
                final ok = await runAction(context, () => ref.read(serviceRepoProvider).voidWarranty(id, reason), done: 'Warranty voided');
                if (ok) {
                  ref.invalidate(warrantyLookupProvider);
                  if (context.mounted) Navigator.pop(context);
                }
              }),
          ],
        ),
        const SizedBox(height: 14),
        const SectionHeader('History'),
        events.maybeWhen(
          data: (rows) => rows.isEmpty
              ? Text('No changes yet.', style: context.text.bodySmall?.copyWith(color: c.textMuted))
              : Column(
                  children: [
                    for (final e in rows)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(child: Text('${titleCase(e['event_type'] as String)}${(e['note'] as String?) == null ? '' : '  |  ${e['note']}'}', style: context.text.bodySmall)),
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
  }
}

class _ExtendForm extends ConsumerStatefulWidget {
  const _ExtendForm({required this.warrantyId});

  final String warrantyId;

  @override
  ConsumerState<_ExtendForm> createState() => _ExtendFormState();
}

class _ExtendFormState extends ConsumerState<_ExtendForm> {
  final _months = TextEditingController(text: '6');
  final _reason = TextEditingController();
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _months.dispose();
    _reason.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final m = int.tryParse(_months.text.trim()) ?? 0;
    if (m < 1 || m > 60) return setState(() => _error = 'Extend by between 1 and 60 months.');
    if (_reason.text.trim().isEmpty) return setState(() => _error = 'A reason is required.');
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await ref.read(serviceRepoProvider).extendWarranty(widget.warrantyId, m, _reason.text.trim());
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
        AppTextField(controller: _months, label: 'Months to add', keyboardType: TextInputType.number),
        const SizedBox(height: 12),
        AppTextField(controller: _reason, label: 'Reason', maxLines: 2, textCapitalization: TextCapitalization.sentences),
        const SizedBox(height: 12),
        if (_error != null) ErrorBox(_error!),
        AppButton('Extend warranty', icon: Icons.check_rounded, loading: _saving, expand: true, onPressed: _save),
      ],
    );
  }
}
