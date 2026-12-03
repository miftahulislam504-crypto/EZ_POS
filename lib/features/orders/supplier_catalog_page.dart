import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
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
import '../products/product_picker.dart';
import '../suppliers/suppliers_data.dart';
import 'orders_data.dart';

/// The products one supplier sells, with the cost, minimum order and lead time agreed with them.
class SupplierCatalogPage extends ConsumerStatefulWidget {
  const SupplierCatalogPage({super.key, required this.supplierId});

  final String supplierId;

  @override
  ConsumerState<SupplierCatalogPage> createState() => _SupplierCatalogPageState();
}

class _SupplierCatalogPageState extends ConsumerState<SupplierCatalogPage> {
  String _search = '';

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final canManage = ref.watch(currentUserProvider).can(Perm.suppliersManage);
    final canOrder = ref.watch(currentUserProvider).can(Perm.poManage);
    final supplier = ref.watch(supplierProvider(widget.supplierId)).valueOrNull;
    final catalog = ref.watch(supplierCatalogProvider(widget.supplierId));

    Future<void> edit({SupplierProduct? entry, String? productId, String? productName}) =>
        showAppSheet<void>(context, title: entry?.productName ?? productName ?? 'Catalogue item', maxWidth: 560, builder: (_) => _EntryForm(supplierId: widget.supplierId, entry: entry, productId: productId, productName: productName));

    Future<void> add() async {
      final p = await showProductPicker(context, title: 'Add a product this supplier sells');
      if (p != null && context.mounted) await edit(productId: p.id, productName: p.name);
    }

    return PageScaffold(
      title: 'Supplier catalogue',
      subtitle: supplier?.name,
      maxWidth: 900,
      actions: [
        if (canOrder) IconButton(icon: const Icon(Icons.receipt_long_outlined), tooltip: 'Purchase orders', onPressed: () => context.push('/purchase-orders')),
      ],
      floatingActionButton: canManage ? FloatingActionButton.extended(onPressed: add, icon: const Icon(Icons.add_rounded), label: const Text('Add product')) : null,
      body: Column(
        children: [
          Padding(padding: const EdgeInsets.fromLTRB(16, 4, 16, 8), child: SearchField(hint: 'Search products', onChanged: (v) => setState(() => _search = v.toLowerCase()))),
          Expanded(
            child: AsyncBody<List<SupplierProduct>>(
              value: catalog,
              onRetry: () => ref.invalidate(supplierCatalogProvider(widget.supplierId)),
              builder: (all) {
                final items = _search.isEmpty ? all : all.where((e) => e.productName.toLowerCase().contains(_search) || (e.supplierSku ?? '').toLowerCase().contains(_search)).toList();
                if (all.isEmpty) {
                  return EmptyState(
                    icon: Icons.menu_book_outlined,
                    title: 'The catalogue is empty',
                    message: 'It fills itself as you buy from this supplier. You can also add products and agreed costs by hand.',
                    actionLabel: canManage ? 'Add product' : null,
                    onAction: canManage ? add : null,
                  );
                }
                return ListView.separated(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 100),
                  itemCount: items.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 8),
                  itemBuilder: (_, i) {
                    final e = items[i];
                    return AppCard(
                      onTap: canManage ? () => edit(entry: e) : null,
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Wrap(
                                  spacing: 8,
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  children: [
                                    Text(e.productName, style: const TextStyle(fontWeight: FontWeight.w800)),
                                    if (e.isPreferred) const StatusPill('Preferred', tone: Tone.brand, dense: true),
                                    if (e.isLowestCost) const StatusPill('Lowest cost', tone: Tone.success, dense: true),
                                    if (!e.isActive) const StatusPill('Off', dense: true),
                                  ],
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  [
                                    if (e.supplierSku != null) 'Code ${e.supplierSku}',
                                    'Min order ${Fmt.qty(e.minOrderQty)}',
                                    if (e.leadTimeDays != null) '${e.leadTimeDays} day lead time',
                                    if (e.lastCost != null) 'last paid ${Fmt.money(e.lastCost)} on ${Fmt.date(e.lastPurchasedOn)}',
                                  ].join('  |  '),
                                  style: context.text.bodySmall?.copyWith(color: c.textMuted),
                                ),
                              ],
                            ),
                          ),
                          Column(
                            crossAxisAlignment: CrossAxisAlignment.end,
                            children: [
                              MoneyText(e.unitCost, style: context.text.titleSmall?.copyWith(fontWeight: FontWeight.w800)),
                              Text('agreed cost', style: context.text.labelSmall?.copyWith(color: c.textMuted)),
                            ],
                          ),
                        ],
                      ),
                    );
                  },
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _EntryForm extends ConsumerStatefulWidget {
  const _EntryForm({required this.supplierId, this.entry, this.productId, this.productName});

  final String supplierId;
  final SupplierProduct? entry;
  final String? productId;
  final String? productName;

  @override
  ConsumerState<_EntryForm> createState() => _EntryFormState();
}

class _EntryFormState extends ConsumerState<_EntryForm> {
  late final _sku = TextEditingController(text: widget.entry?.supplierSku);
  late final _name = TextEditingController(text: widget.entry?.supplierProductName);
  late final _cost = TextEditingController(text: widget.entry == null ? '' : widget.entry!.unitCost.toStringAsFixed(2));
  late final _min = TextEditingController(text: Fmt.qty(widget.entry?.minOrderQty ?? 1));
  late final _pack = TextEditingController(text: widget.entry?.packSize == null ? '' : Fmt.qty(widget.entry!.packSize));
  late final _lead = TextEditingController(text: widget.entry?.leadTimeDays?.toString() ?? '');
  late final _notes = TextEditingController(text: widget.entry?.notes);
  late bool _preferred = widget.entry?.isPreferred ?? false;
  late bool _active = widget.entry?.isActive ?? true;
  bool _saving = false;
  String? _error;

  String get _productId => widget.entry?.productId ?? widget.productId!;

  @override
  void dispose() {
    for (final c in [_sku, _name, _cost, _min, _pack, _lead, _notes]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    if (_cost.text.trim().isEmpty) return setState(() => _error = 'Enter the agreed cost.');
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await ref.read(ordersRepoProvider).saveCatalogItem({
        'supplier_id': widget.supplierId,
        'product_id': _productId,
        'supplier_sku': _sku.text.trim(),
        'supplier_product_name': _name.text.trim(),
        'unit_cost': Fmt.parse(_cost.text),
        'min_order_qty': _min.text.trim().isEmpty ? 1 : Fmt.parse(_min.text),
        'pack_size': _pack.text.trim().isEmpty ? null : Fmt.parse(_pack.text),
        'lead_time_days': _lead.text.trim().isEmpty ? null : int.tryParse(_lead.text.trim()),
        'is_preferred': _preferred,
        'is_active': _active,
        'notes': _notes.text.trim(),
      });
      ref.invalidate(supplierCatalogProvider(widget.supplierId));
      ref.invalidate(productSuppliersProvider(_productId));
      if (mounted) {
        Navigator.pop(context);
        showToast(context, 'Catalogue saved');
      }
    } catch (e) {
      if (mounted) setState(() {
        _saving = false;
        _error = friendlyError(e);
      });
    }
  }

  Future<void> _delete() async {
    final ok = await confirmDialog(context, title: 'Remove from the catalogue?', message: 'Past purchases are not affected.', confirmLabel: 'Remove', danger: true);
    if (!ok || !mounted) return;
    final done = await runAction(context, () => ref.read(ordersRepoProvider).deleteCatalogItem(widget.entry!.id), done: 'Removed');
    if (done) {
      ref.invalidate(supplierCatalogProvider(widget.supplierId));
      if (mounted) Navigator.pop(context);
    }
  }

  @override
  Widget build(BuildContext context) {
    final history = widget.entry == null ? null : ref.watch(catalogCostHistoryProvider(widget.entry!.id));
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        FieldRow([
          MoneyField(controller: _cost, label: 'Agreed unit cost', autofocus: widget.entry == null),
          AppTextField(controller: _min, label: 'Minimum order', keyboardType: const TextInputType.numberWithOptions(decimal: true)),
        ]),
        const SizedBox(height: 12),
        FieldRow([
          AppTextField(controller: _sku, label: 'Supplier code (optional)'),
          AppTextField(controller: _lead, label: 'Lead time (days)', keyboardType: TextInputType.number, inputFormatters: [FilteringTextInputFormatter.digitsOnly]),
        ]),
        const SizedBox(height: 12),
        FieldRow([
          AppTextField(controller: _name, label: 'Supplier\'s name for it (optional)'),
          AppTextField(controller: _pack, label: 'Pack size (optional)', keyboardType: const TextInputType.numberWithOptions(decimal: true)),
        ]),
        const SizedBox(height: 12),
        AppTextField(controller: _notes, label: 'Notes (optional)', maxLines: 2),
        SwitchListTile(contentPadding: EdgeInsets.zero, value: _preferred, onChanged: (v) => setState(() => _preferred = v), title: const Text('Preferred supplier for this product', style: TextStyle(fontWeight: FontWeight.w700))),
        SwitchListTile(contentPadding: EdgeInsets.zero, value: _active, onChanged: (v) => setState(() => _active = v), title: const Text('Active', style: TextStyle(fontWeight: FontWeight.w700))),
        if (history != null)
          history.maybeWhen(
            data: (rows) => rows.length < 2
                ? const SizedBox.shrink()
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const SectionHeader('Cost history'),
                      for (final r in rows.take(8))
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 3),
                          child: Row(
                            children: [
                              Expanded(child: Text('${titleCase(r['source'] as String)}${(r['reference'] as String?) == null ? '' : '  |  ${r['reference']}'}', style: context.text.bodySmall)),
                              Text(Fmt.date(parseDate(r['changed_at'])), style: context.text.bodySmall?.copyWith(color: context.colors.textMuted)),
                              const SizedBox(width: 12),
                              MoneyText(dbl(r['cost']), style: const TextStyle(fontWeight: FontWeight.w700)),
                            ],
                          ),
                        ),
                    ],
                  ),
            orElse: () => const SizedBox.shrink(),
          ),
        const SizedBox(height: 12),
        if (_error != null) ErrorBox(_error!),
        AppButton('Save', icon: Icons.check_rounded, loading: _saving, expand: true, onPressed: _save),
        if (widget.entry != null) ...[
          const SizedBox(height: 8),
          AppButton('Remove from catalogue', kind: ButtonKind.text, expand: true, onPressed: _delete),
        ],
      ],
    );
  }
}
