import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/data/common_data.dart';
import '../../core/data/providers.dart';
import '../../core/errors.dart';
import '../../core/theme/app_colors.dart';
import '../../core/utils/format.dart';
import '../../core/widgets/buttons.dart';
import '../../core/widgets/feedback.dart';
import '../../core/widgets/inputs.dart';
import '../../core/widgets/layout.dart';
import '../../core/widgets/surfaces.dart';
import '../marketing/p4_ui.dart';
import '../products/product_picker.dart';
import 'orders_data.dart';

class _OrderLine {
  _OrderLine({required this.productId, required this.name, required double qty, required double cost, double discount = 0, this.hint})
      : qty = TextEditingController(text: Fmt.qty(qty)),
        cost = TextEditingController(text: cost.toStringAsFixed(2)),
        discount = TextEditingController(text: discount > 0 ? discount.toStringAsFixed(2) : '');

  final String productId;
  final String name;
  final TextEditingController qty;
  final TextEditingController cost;
  final TextEditingController discount;

  /// Catalogue note shown under the product (minimum order, last cost).
  String? hint;

  void dispose() {
    qty.dispose();
    cost.dispose();
    discount.dispose();
  }

  double get total => (Fmt.parse(qty.text) * Fmt.parse(cost.text) - Fmt.parse(discount.text)).clamp(0, double.infinity);
}

/// Create a purchase order, or change a draft one.
class OrderFormPage extends ConsumerWidget {
  const OrderFormPage({super.key, this.orderId});

  final String? orderId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (orderId == null) return const _OrderForm();
    final order = ref.watch(purchaseOrderProvider(orderId!));
    final lines = ref.watch(poLinesProvider(orderId!));
    if (order.isLoading || lines.isLoading) return Scaffold(appBar: AppBar(title: const Text('Edit order')), body: const ListSkeleton(rows: 5));
    final err = order.error ?? lines.error;
    if (err != null) {
      return Scaffold(
        appBar: AppBar(title: const Text('Edit order')),
        body: ErrorState(message: friendlyError(err), onRetry: () {
          ref.invalidate(purchaseOrderProvider(orderId!));
          ref.invalidate(poLinesProvider(orderId!));
        }),
      );
    }
    final o = order.valueOrNull;
    if (o == null) return const Scaffold(body: EmptyState(icon: Icons.search_off_rounded, title: 'Order not found'));
    if (o.status != 'draft') {
      return Scaffold(
        appBar: AppBar(title: Text(o.poNo)),
        body: EmptyState(icon: Icons.lock_outline_rounded, title: 'This order can no longer be edited', message: 'Only a draft can change. Cancel this order and create a new one if something is wrong.', actionLabel: 'Back to the order', onAction: () => context.pop()),
      );
    }
    return _OrderForm(order: o, existingLines: lines.valueOrNull ?? const []);
  }
}

class _OrderForm extends ConsumerStatefulWidget {
  const _OrderForm({this.order, this.existingLines = const []});

  final PurchaseOrder? order;
  final List<PoLine> existingLines;

  @override
  ConsumerState<_OrderForm> createState() => _OrderFormState();
}

class _OrderFormState extends ConsumerState<_OrderForm> {
  late String? _supplierId = widget.order?.supplierId;
  late DateTime _date = widget.order?.orderDate ?? DateTime.now();
  late DateTime? _expected = widget.order?.expectedDate;
  late final _terms = TextEditingController(text: widget.order?.paymentTerms);
  late final _shipTo = TextEditingController(text: widget.order?.shipTo);
  late final _note = TextEditingController(text: widget.order?.note);
  late final _internal = TextEditingController(text: widget.order?.internalNote);
  late final _discount = TextEditingController(text: (widget.order?.discount ?? 0) > 0 ? widget.order!.discount.toStringAsFixed(2) : '');
  late final _tax = TextEditingController(text: (widget.order?.taxAmount ?? 0) > 0 ? widget.order!.taxAmount.toStringAsFixed(2) : '');
  late final _other = TextEditingController(text: (widget.order?.otherCharges ?? 0) > 0 ? widget.order!.otherCharges.toStringAsFixed(2) : '');
  late final List<_OrderLine> _lines = [
    for (final l in widget.existingLines) _OrderLine(productId: l.productId, name: l.name, qty: l.quantity, cost: l.unitCost, discount: l.discount),
  ];
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    for (final c in [_terms, _shipTo, _note, _internal, _discount, _tax, _other]) {
      c.dispose();
    }
    for (final l in _lines) {
      l.dispose();
    }
    super.dispose();
  }

  double get _subtotal => _lines.fold(0.0, (s, l) => s + l.total);
  double get _total => (_subtotal - Fmt.parse(_discount.text) + Fmt.parse(_tax.text) + Fmt.parse(_other.text)).clamp(0, double.infinity);

  Future<void> _addProduct() async {
    if (_supplierId == null) {
      setState(() => _error = 'Choose the supplier first.');
      return;
    }
    final p = await showProductPicker(context, title: 'Add a product to the order');
    if (p == null) return;
    if (_lines.any((l) => l.productId == p.id)) {
      setState(() => _error = '"${p.name}" is already on the order.');
      return;
    }
    final entry = await ref.read(ordersRepoProvider).catalogEntry(_supplierId!, p.id).catchError((_) => null);
    if (!mounted) return;
    setState(() {
      _error = null;
      _lines.add(_OrderLine(
        productId: p.id,
        name: p.name,
        qty: entry != null && entry.minOrderQty > 1 ? entry.minOrderQty : 1,
        cost: entry?.unitCost ?? p.purchasePrice,
        hint: entry == null
            ? 'Not in this supplier\'s catalogue yet. It is added when you receive goods.'
            : [
                'Minimum order ${Fmt.qty(entry.minOrderQty)}',
                if (entry.lastCost != null) 'last paid ${Fmt.money(entry.lastCost)}',
                if (entry.leadTimeDays != null) '${entry.leadTimeDays} day lead time',
              ].join('  |  '),
      ));
    });
  }

  Future<void> _save({required bool submit}) async {
    if (_supplierId == null) return setState(() => _error = 'Choose the supplier.');
    if (_lines.isEmpty) return setState(() => _error = 'Add at least one product.');
    if (_lines.any((l) => Fmt.parse(l.qty.text) <= 0)) return setState(() => _error = 'Enter a quantity for every product.');
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final repo = ref.read(ordersRepoProvider);
      final r = await repo.saveOrder({
        if (widget.order != null) 'id': widget.order!.id,
        'supplier_id': _supplierId,
        'branch_id': ref.read(currentUserProvider).branchId,
        'order_date': Fmt.iso(_date),
        'expected_date': _expected == null ? null : Fmt.iso(_expected!),
        'payment_terms': _terms.text.trim(),
        'ship_to': _shipTo.text.trim(),
        'note': _note.text.trim(),
        'internal_note': _internal.text.trim(),
        'discount': Fmt.parse(_discount.text),
        'tax_amount': Fmt.parse(_tax.text),
        'other_charges': Fmt.parse(_other.text),
        'items': [
          for (final l in _lines) {'product_id': l.productId, 'quantity': Fmt.parse(l.qty.text), 'unit_cost': Fmt.parse(l.cost.text), 'discount': Fmt.parse(l.discount.text)},
        ],
      });
      final id = r['id'] as String;
      String? note;
      final below = (r['below_minimum'] as List? ?? const []);
      if (below.isNotEmpty) note = '${below.length} item(s) are below the supplier\'s minimum order.';
      if (submit) {
        final to = await repo.submit(id);
        note = to == 'pending_approval' ? 'Sent for approval' : 'Order approved';
      }
      ref.invalidate(purchaseOrdersProvider);
      ref.invalidate(purchaseOrderProvider(id));
      ref.invalidate(poLinesProvider(id));
      if (mounted) {
        showToast(context, note ?? 'Draft saved');
        if (widget.order == null) {
          context.pushReplacement('/purchase-orders/$id');
        } else {
          context.pop();
        }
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
    final suppliers = ref.watch(supplierOptionsProvider).valueOrNull ?? const <PartyOption>[];
    return FormScaffold(
      title: widget.order == null ? 'New purchase order' : 'Edit ${widget.order!.poNo}',
      saveLabel: 'Save and submit',
      saving: _saving,
      onSave: () => _save(submit: true),
      maxWidth: 900,
      secondary: AppButton('Save draft', kind: ButtonKind.secondary, onPressed: _saving ? null : () => _save(submit: false)),
      children: [
        FormSection('Supplier', children: [
          FieldRow([
            PickerField<String>(
              label: 'Supplier',
              hint: 'Select supplier',
              value: _supplierId,
              searchable: true,
              options: [for (final s in suppliers) PickerOption(s.id, s.name)],
              onChanged: (v) => setState(() {
                if (_supplierId != v && _lines.isNotEmpty) {
                  for (final l in _lines) {
                    l.dispose();
                  }
                  _lines.clear();
                }
                _supplierId = v;
              }),
            ),
            DateField(label: 'Order date', value: _date, onChanged: (d) => setState(() => _date = d ?? _date), lastDate: DateTime.now().add(const Duration(days: 30))),
          ]),
          FieldRow([
            DateField(label: 'Expected delivery', value: _expected, allowClear: true, onChanged: (d) => setState(() => _expected = d), firstDate: DateTime.now().subtract(const Duration(days: 30)), lastDate: DateTime(2100)),
            AppTextField(controller: _terms, label: 'Payment terms (optional)', hint: 'Net 15'),
          ]),
          AppTextField(controller: _shipTo, label: 'Deliver to (optional)', maxLines: 2),
        ]),
        FormSection('Products', subtitle: 'Costs come from the supplier\'s catalogue, then the product cost.', children: [
          if (_lines.isEmpty) Text('No products added yet.', style: TextStyle(color: c.textMuted)),
          for (final l in _lines)
            AppCard(
              margin: const EdgeInsets.only(bottom: 10),
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(child: Text(l.name, style: context.text.titleSmall?.copyWith(fontWeight: FontWeight.w800))),
                      IconButton(
                        icon: const Icon(Icons.close_rounded),
                        tooltip: 'Remove',
                        onPressed: () => setState(() {
                          _lines.remove(l);
                          l.dispose();
                        }),
                      ),
                    ],
                  ),
                  if (l.hint != null) Text(l.hint!, style: context.text.bodySmall?.copyWith(color: c.textMuted)),
                  const SizedBox(height: 8),
                  FieldRow([
                    AppTextField(controller: l.qty, label: 'Quantity', keyboardType: const TextInputType.numberWithOptions(decimal: true), onChanged: (_) => setState(() {})),
                    MoneyField(controller: l.cost, label: 'Unit cost', onChanged: (_) => setState(() {})),
                    MoneyField(controller: l.discount, label: 'Discount', onChanged: (_) => setState(() {})),
                  ]),
                  Align(alignment: Alignment.centerRight, child: Padding(padding: const EdgeInsets.only(top: 6), child: MoneyText(l.total, style: const TextStyle(fontWeight: FontWeight.w800)))),
                ],
              ),
            ),
          AppButton('Add product', icon: Icons.add_rounded, kind: ButtonKind.secondary, expand: true, onPressed: _addProduct),
        ]),
        FormSection('Totals', children: [
          FieldRow([
            MoneyField(controller: _discount, label: 'Order discount', onChanged: (_) => setState(() {})),
            MoneyField(controller: _tax, label: 'Tax', onChanged: (_) => setState(() {})),
            MoneyField(controller: _other, label: 'Other charges', onChanged: (_) => setState(() {})),
          ]),
          const SizedBox(height: 8),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text('Order total', style: context.text.titleSmall?.copyWith(fontWeight: FontWeight.w800)),
              MoneyText(_total, style: context.text.titleMedium?.copyWith(fontWeight: FontWeight.w800)),
            ],
          ),
        ]),
        FormSection('Notes', children: [
          AppTextField(controller: _note, label: 'Note to the supplier (printed on the order)', maxLines: 2),
          AppTextField(controller: _internal, label: 'Internal note (not printed)', maxLines: 2),
          if (_error != null) ...[const SizedBox(height: 12), ErrorBox(_error!)],
        ]),
      ],
    );
  }
}
