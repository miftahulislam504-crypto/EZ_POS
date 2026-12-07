import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/data/providers.dart';
import '../../core/errors.dart';
import '../../core/models/app_user.dart';
import '../../core/theme/app_colors.dart';
import '../../core/utils/format.dart';
import '../../core/widgets/buttons.dart';
import '../../core/widgets/feedback.dart';
import '../../core/widgets/glass.dart';
import '../../core/widgets/inputs.dart';
import '../../core/widgets/layout.dart';
import '../../core/widgets/surfaces.dart';
import 'reservations_page.dart';
import 'stock_gap_data.dart';

/// On hand, held for customers, and still available to sell, with the low and maximum limits of each product.
class AvailabilityTab extends ConsumerStatefulWidget {
  const AvailabilityTab({super.key});

  @override
  ConsumerState<AvailabilityTab> createState() => _AvailabilityTabState();
}

class _AvailabilityTabState extends ConsumerState<AvailabilityTab> {
  String _q = '';
  String? _status;

  @override
  Widget build(BuildContext context) {
    final user = ref.watch(currentUserProvider);
    final value = ref.watch(availabilityProvider((search: _q, status: _status, branchId: user.branchId)));
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: Row(
            children: [
              Expanded(child: SearchField(hint: 'Search products', onChanged: (v) => setState(() => _q = v))),
              if (user.can(Perm.inventoryReserve)) ...[
                const SizedBox(width: 8),
                IconButton.filledTonal(tooltip: 'Reserved stock', onPressed: () => context.push('/inventory/reservations'), icon: const Icon(Icons.bookmark_added_outlined)),
              ],
              if (user.canAny([Perm.inventoryView, Perm.purchasesView])) ...[
                const SizedBox(width: 4),
                IconButton.filledTonal(tooltip: 'Reorder suggestions', onPressed: () => context.push('/inventory/reorder'), icon: const Icon(Icons.shopping_cart_checkout_rounded)),
              ],
            ],
          ),
        ),
        SizedBox(
          height: 44,
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            children: [
              for (final f in const [(null, 'All'), ('out', 'Nothing to sell'), ('low', 'Low'), ('over', 'Too much'), ('ok', 'Healthy')])
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: ChoiceChip(label: Text(f.$2), selected: _status == f.$1, onSelected: (_) => setState(() => _status = f.$1)),
                ),
            ],
          ),
        ),
        Expanded(
          child: AsyncBody<List<AvailabilityRow>>(
            value: value,
            onRetry: () => ref.invalidate(availabilityProvider),
            builder: (rows) {
              if (rows.isEmpty) {
                return const EmptyState(icon: Icons.inventory_2_outlined, title: 'Nothing here', message: 'Try another filter or search.');
              }
              return RefreshIndicator(
                onRefresh: () async => ref.invalidate(availabilityProvider),
                child: ListView.builder(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 40),
                  itemCount: rows.length,
                  itemBuilder: (_, i) => _AvailabilityCard(row: rows[i]),
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

class _AvailabilityCard extends ConsumerWidget {
  const _AvailabilityCard({required this.row});

  final AvailabilityRow row;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final user = ref.watch(currentUserProvider);
    final (label, tone) = switch (row.status) {
      'out' => ('Nothing to sell', Tone.danger),
      'low' => ('Low', Tone.warning),
      'over' => ('Over by ${Fmt.qty(row.overBy)}', Tone.info),
      _ => ('Healthy', Tone.success),
    };
    Widget stat(String title, String value, {Color? color}) => Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: context.text.labelSmall?.copyWith(color: c.textMuted)),
              const SizedBox(height: 2),
              Text(value, style: context.text.titleSmall?.copyWith(fontWeight: FontWeight.w800, color: color)),
            ],
          ),
        );
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: AppCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(child: Text(row.name, style: context.text.titleSmall?.copyWith(fontWeight: FontWeight.w800))),
                StatusPill(label, tone: tone, dense: true),
              ],
            ),
            if (row.sku != null) Text(row.sku!, style: context.text.bodySmall?.copyWith(color: c.textMuted)),
            const SizedBox(height: 10),
            Row(
              children: [
                stat('On hand', Fmt.qty(row.onHand)),
                stat('Reserved', Fmt.qty(row.reserved), color: row.reserved > 0 ? c.primary : null),
                stat('Available', Fmt.qty(row.available), color: row.available <= 0 ? c.danger : null),
              ],
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: Text(
                    'Low alert ${row.lowLimit > 0 ? Fmt.qty(row.lowLimit) : 'off'}  |  Maximum ${row.maxLimit == null ? 'no limit' : Fmt.qty(row.maxLimit)}'
                    '${row.damaged > 0 ? '  |  ${Fmt.qty(row.damaged)} damaged' : ''}',
                    style: context.text.bodySmall?.copyWith(color: c.textMuted),
                  ),
                ),
                if (user.can(Perm.inventoryReserve) && row.available > 0)
                  AppButton('Reserve', dense: true, kind: ButtonKind.secondary, icon: Icons.bookmark_add_outlined, onPressed: () async {
                    final done = await showReserveSheet(context, ref, productId: row.productId, productName: row.name);
                    if (done) ref.invalidate(availabilityProvider);
                  }),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// What to buy: products that are out, below their minimum, or about to run out, with a quantity that reaches the target.
class ReorderPage extends ConsumerStatefulWidget {
  const ReorderPage({super.key});

  @override
  ConsumerState<ReorderPage> createState() => _ReorderPageState();
}

class _ReorderPageState extends ConsumerState<ReorderPage> {
  int _days = 30;
  int _cover = 14;
  final Map<String, double> _qty = {};
  final Set<String> _skipped = {};
  bool _saving = false;

  @override
  Widget build(BuildContext context) {
    final user = ref.watch(currentUserProvider);
    final c = context.colors;
    final value = ref.watch(reorderProvider((days: _days, cover: _cover, supplierId: null, branchId: user.branchId)));
    return PageScaffold(
      title: 'Reorder suggestions',
      subtitle: 'Based on sales of the last $_days days',
      maxWidth: 900,
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
            child: FieldRow([
              PickerField<int>(
                label: 'Sales speed measured over',
                value: _days,
                options: const [PickerOption(7, 'Last 7 days'), PickerOption(14, 'Last 14 days'), PickerOption(30, 'Last 30 days'), PickerOption(60, 'Last 60 days'), PickerOption(90, 'Last 90 days')],
                onChanged: (v) => setState(() => _days = v ?? 30),
              ),
              PickerField<int>(
                label: 'Stock to cover',
                value: _cover,
                options: const [PickerOption(7, '7 days of sales'), PickerOption(14, '14 days of sales'), PickerOption(30, '30 days of sales'), PickerOption(45, '45 days of sales')],
                onChanged: (v) => setState(() => _cover = v ?? 14),
              ),
            ]),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
            child: Text(
              'The target is the maximum stock of a product when it has one, otherwise its low-stock level plus the days of sales chosen above. '
              'Stock already on open purchase orders is counted.',
              style: context.text.bodySmall?.copyWith(color: c.textMuted),
            ),
          ),
          Expanded(
            child: AsyncBody<List<ReorderRow>>(
              value: value,
              onRetry: () => ref.invalidate(reorderProvider),
              builder: (rows) {
                if (rows.isEmpty) {
                  return const EmptyState(icon: Icons.check_circle_outline_rounded, title: 'Nothing to reorder', message: 'Every product has enough stock for now.');
                }
                final groups = <String, List<ReorderRow>>{};
                for (final r in rows) {
                  groups.putIfAbsent(r.supplierId ?? '', () => []).add(r);
                }
                return ListView(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 110),
                  children: [
                    for (final e in groups.entries) ...[
                      SectionHeader(
                        e.value.first.supplierName ?? 'No supplier set',
                        subtitle: e.key.isEmpty ? 'Set a preferred supplier on these products to create an order' : null,
                      ),
                      for (final r in e.value) _row(r, canOrder: e.key.isNotEmpty),
                    ],
                  ],
                );
              },
            ),
          ),
        ],
      ),
      bottomBar: value.maybeWhen(
        data: (rows) {
          final picked = [for (final r in rows) if (r.supplierId != null && !_skipped.contains(r.productId)) r];
          if (picked.isEmpty || !user.can(Perm.poManage)) return null;
          final total = picked.fold<double>(0, (s, r) => s + (_qty[r.productId] ?? r.suggestedQty) * r.unitCost);
          final suppliers = {for (final r in picked) r.supplierId};
          return Container(
            decoration: BoxDecoration(color: Glass.surface(context, c.surface, alpha: 0.72), border: Border(top: BorderSide(color: GlassScope.of(context) ? Glass.cardEdge : c.border))),
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
            child: SafeArea(
              top: false,
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text('${picked.length} product(s), ${suppliers.length} supplier(s)', style: context.text.bodySmall?.copyWith(color: c.textMuted)),
                        MoneyText(total, style: context.text.titleMedium?.copyWith(fontWeight: FontWeight.w800)),
                      ],
                    ),
                  ),
                  AppButton('Create draft orders', icon: Icons.receipt_long_outlined, loading: _saving, onPressed: () => _create(picked)),
                ],
              ),
            ),
          );
        },
        orElse: () => null,
      ),
    );
  }

  Widget _row(ReorderRow r, {required bool canOrder}) {
    final c = context.colors;
    final qty = _qty[r.productId] ?? r.suggestedQty;
    final tone = switch (r.reason) {
      'out_of_stock' => Tone.danger,
      'below_minimum' => Tone.warning,
      _ => Tone.info,
    };
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: AppCard(
        padding: const EdgeInsets.all(14),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (canOrder)
              Checkbox(value: !_skipped.contains(r.productId), onChanged: (v) => setState(() => v == true ? _skipped.remove(r.productId) : _skipped.add(r.productId))),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(child: Text(r.name, style: context.text.titleSmall?.copyWith(fontWeight: FontWeight.w800))),
                      StatusPill(r.reasonLabel, tone: tone, dense: true),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Available ${Fmt.qty(r.available)}'
                    '${r.onOrder > 0 ? ', ${Fmt.qty(r.onOrder)} on order' : ''}'
                    '  |  Sells ${Fmt.qty(r.dailySales)} a day'
                    '${r.daysLeft == null ? '' : ', ${Fmt.qty(r.daysLeft)} days left'}'
                    '  |  Target ${Fmt.qty(r.target)}',
                    style: context.text.bodySmall?.copyWith(color: c.textMuted),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      SizedBox(
                        width: 120,
                        child: TextFormField(
                          key: ValueKey('${r.productId}-${r.suggestedQty}'),
                          initialValue: Fmt.qty(qty),
                          keyboardType: const TextInputType.numberWithOptions(decimal: true),
                          decoration: const InputDecoration(labelText: 'Order quantity', isDense: true),
                          onChanged: (v) => setState(() => _qty[r.productId] = Fmt.parse(v)),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(child: Text('at ${Fmt.money(r.unitCost)} = ${Fmt.money(qty * r.unitCost)}', style: context.text.bodyMedium)),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _create(List<ReorderRow> picked) async {
    final bySupplier = <String, List<ReorderRow>>{};
    for (final r in picked) {
      if ((_qty[r.productId] ?? r.suggestedQty) > 0) bySupplier.putIfAbsent(r.supplierId!, () => []).add(r);
    }
    if (bySupplier.isEmpty) {
      showToast(context, 'Enter a quantity for at least one product.', error: true);
      return;
    }
    setState(() => _saving = true);
    var made = 0;
    try {
      for (final e in bySupplier.entries) {
        await ref.read(stockGapRepoProvider).createPurchaseOrder(
              supplierId: e.key,
              branchId: ref.read(currentUserProvider).branchId,
              items: [for (final r in e.value) (productId: r.productId, quantity: _qty[r.productId] ?? r.suggestedQty, unitCost: r.unitCost)],
            );
        made++;
      }
      ref.invalidate(reorderProvider);
      if (mounted) {
        setState(() => _saving = false);
        showToast(context, '$made draft order(s) created');
        context.push('/purchase-orders');
      }
    } catch (e) {
      if (mounted) {
        setState(() => _saving = false);
        showToast(context, made == 0 ? friendlyError(e) : '$made order(s) created, then: ${friendlyError(e)}', error: true);
      }
    }
  }
}
