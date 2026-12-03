import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/errors.dart';
import '../../core/theme/app_colors.dart';
import '../../core/utils/format.dart';
import '../../core/widgets/buttons.dart';
import '../../core/widgets/feedback.dart';
import '../../core/widgets/inputs.dart';
import '../../core/widgets/layout.dart';
import '../../core/widgets/surfaces.dart';
import '../products/product_picker.dart';
import '../products/products_data.dart';
import 'marketing_data.dart';
import 'p4_ui.dart';

class _Line {
  _Line({required this.productId, required this.name, required this.price, required double qty}) : qty = TextEditingController(text: Fmt.qty(qty));

  final String productId;
  final String name;
  final double price;
  final TextEditingController qty;
}

/// Create or edit a bundle: one selling price for a fixed set of products. A bundle holds no stock of its own. Selling one
/// takes its items from stock, and the bundle price is shared across them in proportion to their normal prices.
class BundleFormPage extends ConsumerWidget {
  const BundleFormPage({super.key, this.bundleId});

  final String? bundleId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (bundleId == null) return const _BundleForm();
    final product = ref.watch(productByIdProvider(bundleId!));
    final lines = ref.watch(comboLinesProvider(bundleId!));
    if (product.isLoading || lines.isLoading) return Scaffold(appBar: AppBar(title: const Text('Bundle')), body: const ListSkeleton(rows: 5));
    final err = product.error ?? lines.error;
    if (err != null) {
      return Scaffold(
        appBar: AppBar(title: const Text('Bundle')),
        body: ErrorState(message: friendlyError(err), onRetry: () {
          ref.invalidate(productByIdProvider(bundleId!));
          ref.invalidate(comboLinesProvider(bundleId!));
        }),
      );
    }
    final p = product.valueOrNull;
    if (p == null) return const Scaffold(body: EmptyState(icon: Icons.search_off_rounded, title: 'Bundle not found'));
    return _BundleForm(product: p, existingLines: lines.valueOrNull ?? const []);
  }
}

class _BundleForm extends ConsumerStatefulWidget {
  const _BundleForm({this.product, this.existingLines = const []});

  final Product? product;
  final List<ComboLine> existingLines;

  @override
  ConsumerState<_BundleForm> createState() => _BundleFormState();
}

class _BundleFormState extends ConsumerState<_BundleForm> {
  late final _name = TextEditingController(text: widget.product?.name);
  late final _sku = TextEditingController(text: widget.product?.sku);
  late final _barcode = TextEditingController(text: widget.product?.barcode);
  late final _price = TextEditingController(text: widget.product == null ? '' : widget.product!.sellingPrice.toStringAsFixed(2));
  late final _desc = TextEditingController(text: widget.product?.description);
  late bool _active = widget.product?.isActive ?? true;
  late final List<_Line> _lines = [
    for (final l in widget.existingLines) _Line(productId: l.productId, name: l.name, price: l.price, qty: l.quantity),
  ];
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    for (final c in [_name, _sku, _barcode, _price, _desc]) {
      c.dispose();
    }
    for (final l in _lines) {
      l.qty.dispose();
    }
    super.dispose();
  }

  double get _listTotal => _lines.fold(0.0, (sum, l) => sum + l.price * Fmt.parse(l.qty.text));

  Future<void> _addItem() async {
    final p = await showProductPicker(context, title: 'Add an item to the bundle');
    if (p == null) return;
    if (_lines.any((l) => l.productId == p.id)) {
      setState(() => _error = '"${p.name}" is already in the bundle.');
      return;
    }
    setState(() {
      _error = null;
      _lines.add(_Line(productId: p.id, name: p.name, price: p.sellingPrice, qty: 1));
    });
  }

  Future<void> _save() async {
    if (_name.text.trim().isEmpty) return setState(() => _error = 'Enter a name for the bundle.');
    if (_lines.isEmpty) return setState(() => _error = 'Add at least one item to the bundle.');
    if (_lines.any((l) => Fmt.parse(l.qty.text) <= 0)) return setState(() => _error = 'Enter a quantity for every item.');
    if (_price.text.trim().isEmpty) return setState(() => _error = 'Enter the bundle price.');
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final id = await ref.read(marketingRepoProvider).saveCombo({
        if (widget.product != null) 'id': widget.product!.id,
        'name': _name.text.trim(),
        'sku': _sku.text.trim(),
        'barcode': _barcode.text.trim(),
        'selling_price': Fmt.parse(_price.text),
        'description': _desc.text.trim(),
        'is_active': _active,
        'items': [for (final l in _lines) {'product_id': l.productId, 'quantity': Fmt.parse(l.qty.text)}],
      });
      ref.invalidate(productsProvider);
      ref.invalidate(productByIdProvider);
      ref.invalidate(comboLinesProvider(id));
      ref.invalidate(comboAvailabilityProvider);
      if (mounted) {
        showToast(context, 'Bundle saved');
        context.pop();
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
    final price = Fmt.parse(_price.text);
    final saving = _listTotal - price;
    return FormScaffold(
      title: widget.product == null ? 'New bundle' : 'Edit bundle',
      saving: _saving,
      saveLabel: 'Save bundle',
      onSave: _save,
      children: [
        FormSection('Bundle', children: [
          AppTextField(controller: _name, label: 'Name', hint: 'Starter kit', textCapitalization: TextCapitalization.sentences),
          FieldRow([
            AppTextField(controller: _sku, label: 'SKU (optional)', textCapitalization: TextCapitalization.characters),
            AppTextField(controller: _barcode, label: 'Barcode (optional)'),
          ]),
          AppTextField(controller: _desc, label: 'Description (optional)', maxLines: 2),
          SwitchListTile(contentPadding: EdgeInsets.zero, value: _active, onChanged: (v) => setState(() => _active = v), title: const Text('Active', style: TextStyle(fontWeight: FontWeight.w700))),
        ]),
        FormSection('Items', subtitle: 'What the customer gets. Each item is taken from stock when the bundle is sold.', children: [
          for (final l in _lines)
            AppCard(
              margin: const EdgeInsets.only(bottom: 8),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(l.name, style: const TextStyle(fontWeight: FontWeight.w800)),
                        Text('Normal price ${Fmt.money(l.price)}', style: context.text.bodySmall?.copyWith(color: c.textMuted)),
                      ],
                    ),
                  ),
                  SizedBox(
                    width: 84,
                    child: AppTextField(controller: l.qty, label: 'Qty', keyboardType: const TextInputType.numberWithOptions(decimal: true), onChanged: (_) => setState(() {})),
                  ),
                  IconButton(icon: const Icon(Icons.close_rounded), tooltip: 'Remove', onPressed: () => setState(() => _lines.remove(l))),
                ],
              ),
            ),
          AppButton('Add item', icon: Icons.add_rounded, kind: ButtonKind.secondary, expand: true, onPressed: _addItem),
        ]),
        FormSection('Price', children: [
          MoneyField(controller: _price, label: 'Bundle price', onChanged: (_) => setState(() {})),
          if (_lines.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                saving >= 0
                    ? 'Items cost ${Fmt.money(_listTotal)} separately. The customer saves ${Fmt.money(saving)}.'
                    : 'The bundle price is above the total of its items (${Fmt.money(_listTotal)}). Lower it to save.',
                style: context.text.bodySmall?.copyWith(color: saving >= 0 ? c.textMuted : c.danger, fontWeight: FontWeight.w700),
              ),
            ),
          if (_error != null) ...[const SizedBox(height: 12), ErrorBox(_error!)],
        ]),
      ],
    );
  }
}
