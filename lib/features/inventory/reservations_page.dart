import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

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
import '../customers/customers_data.dart';
import '../pos/customer_picker.dart';
import '../products/product_picker.dart';
import '../products/products_data.dart';
import 'stock_gap_data.dart';

/// Stock held for a customer. Held stock cannot be sold to anyone else until the hold is released, used up by that customer's
/// sale, or its end time passes.
class ReservationsPage extends ConsumerStatefulWidget {
  const ReservationsPage({super.key});

  @override
  ConsumerState<ReservationsPage> createState() => _ReservationsPageState();
}

class _ReservationsPageState extends ConsumerState<ReservationsPage> {
  String _status = 'active';

  @override
  Widget build(BuildContext context) {
    final user = ref.watch(currentUserProvider);
    final value = ref.watch(reservationsProvider((status: _status)));
    return PageScaffold(
      title: 'Reserved stock',
      subtitle: 'Held for customers',
      maxWidth: 820,
      floatingActionButton: user.can(Perm.inventoryReserve)
          ? FloatingActionButton.extended(
              onPressed: () async {
                final done = await showReserveSheet(context, ref);
                if (done) ref.invalidate(reservationsProvider);
              },
              icon: const Icon(Icons.add_rounded),
              label: const Text('Reserve stock'),
            )
          : null,
      body: Column(
        children: [
          SizedBox(
            height: 52,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
              children: [
                for (final f in const [('active', 'Active'), ('closed', 'Closed'), ('all', 'All')])
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ChoiceChip(label: Text(f.$2), selected: _status == f.$1, onSelected: (_) => setState(() => _status = f.$1)),
                  ),
              ],
            ),
          ),
          Expanded(
            child: AsyncBody<List<ReservationRow>>(
              value: value,
              onRetry: () => ref.invalidate(reservationsProvider),
              builder: (rows) {
                if (rows.isEmpty) {
                  return const EmptyState(icon: Icons.bookmark_border_rounded, title: 'No reservations', message: 'Reserve stock when a customer asks you to keep an item for them.');
                }
                return ListView.builder(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 96),
                  itemCount: rows.length,
                  itemBuilder: (_, i) => _ReservationCard(row: rows[i], canEdit: user.can(Perm.inventoryReserve)),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _ReservationCard extends ConsumerWidget {
  const _ReservationCard({required this.row, required this.canEdit});

  final ReservationRow row;
  final bool canEdit;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final (label, tone) = switch (row.status) {
      'active' when row.isLapsed => ('Time ended', Tone.warning),
      'active' => ('Held', Tone.brand),
      'fulfilled' => ('Sold', Tone.success),
      'released' => ('Released', Tone.neutral),
      _ => ('Expired', Tone.warning),
    };
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: AppCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(child: Text(row.productName, style: context.text.titleSmall?.copyWith(fontWeight: FontWeight.w800))),
                StatusPill(label, tone: tone, dense: true),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              '${Fmt.qty(row.quantity)} held${row.originalQuantity != row.quantity ? ' of ${Fmt.qty(row.originalQuantity)}' : ''} for ${row.holder}'
              '${row.customerPhone == null ? '' : '  |  ${row.customerPhone}'}',
              style: context.text.bodyMedium,
            ),
            const SizedBox(height: 2),
            Text(
              [
                if (row.reservedUntil != null) 'Until ${Fmt.dateTime(row.reservedUntil)}' else 'No end time',
                if (row.branchName != null) row.branchName!,
                if (row.note != null) row.note!,
                if (row.closeReason != null) row.closeReason!,
              ].join('  |  '),
              style: context.text.bodySmall?.copyWith(color: c.textMuted),
            ),
            if (canEdit && row.status == 'active') ...[
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                children: [
                  AppButton('Extend', dense: true, kind: ButtonKind.secondary, icon: Icons.schedule_rounded, onPressed: () => _extend(context, ref)),
                  AppButton('Release', dense: true, kind: ButtonKind.secondary, icon: Icons.lock_open_rounded, onPressed: () => _release(context, ref)),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  Future<void> _release(BuildContext context, WidgetRef ref) async {
    final ok = await confirmDialog(
      context,
      title: 'Release this stock?',
      message: '${Fmt.qty(row.quantity)} of ${row.productName} becomes available to everyone again.',
      confirmLabel: 'Release',
    );
    if (!ok) return;
    try {
      await ref.read(stockGapRepoProvider).release(row.id, null);
      ref.invalidate(reservationsProvider);
      ref.invalidate(availabilityProvider);
      if (context.mounted) showToast(context, 'Released');
    } catch (e) {
      if (context.mounted) showToast(context, friendlyError(e), error: true);
    }
  }

  Future<void> _extend(BuildContext context, WidgetRef ref) async {
    DateTime? picked = row.reservedUntil != null && row.reservedUntil!.isAfter(DateTime.now()) ? row.reservedUntil : DateTime.now().add(const Duration(days: 1));
    final go = await showAppSheet<bool>(
      context,
      title: 'Hold until',
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              DateField(
                label: 'New end date',
                value: picked,
                firstDate: DateTime.now(),
                lastDate: DateTime.now().add(const Duration(days: 365)),
                onChanged: (d) => setS(() => picked = d),
              ),
              const SizedBox(height: 16),
              AppButton('Extend hold', expand: true, onPressed: picked == null ? null : () => Navigator.pop(ctx, true)),
            ],
          ),
        ),
      ),
    );
    if (go != true || picked == null) return;
    // the hold ends at the close of the chosen day
    final end = DateTime(picked!.year, picked!.month, picked!.day, 23, 59);
    try {
      await ref.read(stockGapRepoProvider).extend(row.id, end);
      ref.invalidate(reservationsProvider);
      if (context.mounted) showToast(context, 'Hold extended');
    } catch (e) {
      if (context.mounted) showToast(context, friendlyError(e), error: true);
    }
  }
}

/// Reserve stock. Pass [product] to start with a product already chosen. Returns true when a reservation was made.
Future<bool> showReserveSheet(BuildContext context, WidgetRef ref, {Product? product, String? productName, String? productId}) async {
  final done = await showAppSheet<bool>(
    context,
    title: 'Reserve stock',
    builder: (ctx) => _ReserveSheet(productId: product?.id ?? productId, productName: product?.name ?? productName),
  );
  if (done == true) {
    ref.invalidate(availabilityProvider);
    return true;
  }
  return false;
}

class _ReserveSheet extends ConsumerStatefulWidget {
  const _ReserveSheet({this.productId, this.productName});

  final String? productId;
  final String? productName;

  @override
  ConsumerState<_ReserveSheet> createState() => _ReserveSheetState();
}

class _ReserveSheetState extends ConsumerState<_ReserveSheet> {
  late String? _productId = widget.productId;
  late String? _productName = widget.productName;
  Customer? _customer;
  final _qty = TextEditingController(text: '1');
  final _holder = TextEditingController();
  final _note = TextEditingController();
  DateTime? _until;
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _qty.dispose();
    _holder.dispose();
    _note.dispose();
    super.dispose();
  }

  Future<void> _pickProduct() async {
    final p = await showProductPicker(context, title: 'Product to reserve');
    if (p != null) {
      setState(() {
        _productId = p.id;
        _productName = p.name;
      });
    }
  }

  Future<void> _pickCustomer() async {
    final pick = await showCustomerPicker(context);
    if (pick != null) setState(() => _customer = pick.customer);
  }

  Future<void> _save() async {
    final qty = Fmt.parse(_qty.text);
    if (_productId == null) {
      setState(() => _error = 'Choose the product.');
      return;
    }
    if (qty <= 0) {
      setState(() => _error = 'Enter a quantity greater than zero.');
      return;
    }
    if (_customer == null && _holder.text.trim().isEmpty) {
      setState(() => _error = 'Choose a customer, or type who the stock is held for.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await ref.read(stockGapRepoProvider).reserve(
            productId: _productId!,
            quantity: qty,
            customerId: _customer?.id,
            holderName: _customer == null ? _holder.text.trim() : null,
            until: _until == null ? null : DateTime(_until!.year, _until!.month, _until!.day, 23, 59),
            note: nonEmpty(_note.text),
            branchId: ref.read(currentUserProvider).branchId,
          );
      ref.invalidate(reservationsProvider);
      if (mounted) {
        Navigator.pop(context, true);
        showToast(context, 'Stock reserved');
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
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            AppCard(
              onTap: widget.productId == null ? _pickProduct : null,
              color: c.surfaceMuted,
              child: Row(
                children: [
                  Icon(Icons.inventory_2_outlined, color: c.textMuted),
                  const SizedBox(width: 12),
                  Expanded(child: Text(_productName ?? 'Choose product', style: context.text.titleSmall?.copyWith(fontWeight: FontWeight.w700))),
                  if (widget.productId == null) Icon(Icons.chevron_right_rounded, color: c.textMuted),
                ],
              ),
            ),
            const SizedBox(height: 12),
            AppTextField(controller: _qty, label: 'Quantity', keyboardType: const TextInputType.numberWithOptions(decimal: true)),
            const SizedBox(height: 12),
            AppCard(
              onTap: _pickCustomer,
              color: c.surfaceMuted,
              child: Row(
                children: [
                  Icon(Icons.person_outline_rounded, color: c.textMuted),
                  const SizedBox(width: 12),
                  Expanded(child: Text(_customer?.name ?? 'Choose customer', style: context.text.titleSmall?.copyWith(fontWeight: FontWeight.w700))),
                  if (_customer != null) IconButton(onPressed: () => setState(() => _customer = null), icon: const Icon(Icons.close_rounded)) else Icon(Icons.chevron_right_rounded, color: c.textMuted),
                ],
              ),
            ),
            if (_customer == null) ...[
              const SizedBox(height: 12),
              AppTextField(controller: _holder, label: 'Or held for', hint: 'Name of the person', textCapitalization: TextCapitalization.words),
            ],
            const SizedBox(height: 12),
            DateField(
              label: 'Hold until',
              value: _until,
              allowClear: true,
              hint: 'No end time',
              firstDate: DateTime.now(),
              lastDate: DateTime.now().add(const Duration(days: 365)),
              onChanged: (d) => setState(() => _until = d),
            ),
            const SizedBox(height: 12),
            AppTextField(controller: _note, label: 'Note', hint: 'Optional', maxLines: 2),
            if (_error != null) Padding(padding: const EdgeInsets.only(top: 12), child: Text(_error!, style: TextStyle(color: c.danger))),
            const SizedBox(height: 16),
            AppButton('Reserve', onPressed: _save, loading: _saving, expand: true),
          ],
        ),
      ),
    );
  }
}
