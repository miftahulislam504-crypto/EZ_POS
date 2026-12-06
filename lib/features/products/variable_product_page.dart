import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/data/common_data.dart';
import '../../core/errors.dart';
import '../../core/theme/app_colors.dart';
import '../../core/utils/format.dart';
import '../../core/utils/json.dart';
import '../../core/widgets/buttons.dart';
import '../../core/widgets/feedback.dart';
import '../../core/widgets/inputs.dart';
import '../../core/widgets/layout.dart';
import '../../core/widgets/surfaces.dart';
import 'products_data.dart';
import 'variants_data.dart';

/// A product that comes in sizes, colours or models. The product itself is only a group; each combination is a variant
/// with its own SKU, barcode, price and stock, and is what is sold and bought.
class VariableProductPage extends ConsumerWidget {
  const VariableProductPage({super.key, this.productId});

  final String? productId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (productId == null) return const _VariableForm();
    final value = ref.watch(productByIdProvider(productId!));
    return value.when(
      data: (p) => p == null || !p.isVariableParent
          ? Scaffold(appBar: AppBar(title: const Text('Variable product')), body: const EmptyState(icon: Icons.search_off_rounded, title: 'Variable product not found'))
          : _VariableForm(product: p),
      loading: () => Scaffold(appBar: AppBar(title: const Text('Variable product')), body: const ListSkeleton(rows: 5)),
      error: (e, _) => Scaffold(
        appBar: AppBar(title: const Text('Variable product')),
        body: ErrorState(message: friendlyError(e), onRetry: () => ref.invalidate(productByIdProvider)),
      ),
    );
  }
}

class _OptionDraft {
  _OptionDraft({String name = '', List<String>? values})
      : name = TextEditingController(text: name),
        values = [...?values],
        input = TextEditingController();

  final TextEditingController name;
  final TextEditingController input;
  final List<String> values;

  void dispose() {
    name.dispose();
    input.dispose();
  }

  /// Adds the typed values (several can be separated by commas) without duplicates.
  void commit() {
    for (final part in input.text.split(',')) {
      final v = part.trim();
      if (v.isNotEmpty && !values.any((x) => x.toLowerCase() == v.toLowerCase())) values.add(v);
    }
    input.clear();
  }
}

class _VariableForm extends ConsumerStatefulWidget {
  const _VariableForm({this.product});

  final Product? product;

  @override
  ConsumerState<_VariableForm> createState() => _VariableFormState();
}

class _VariableFormState extends ConsumerState<_VariableForm> {
  final _formKey = GlobalKey<FormState>();
  late final _name = TextEditingController(text: widget.product?.name ?? '');
  late final _sku = TextEditingController(text: widget.product?.sku ?? '');
  late final _model = TextEditingController(text: widget.product?.model ?? '');
  late final _purchase = TextEditingController(text: _n(widget.product?.purchasePrice));
  late final _selling = TextEditingController(text: _n(widget.product?.sellingPrice));
  late final _wholesale = TextEditingController(text: _n(widget.product?.wholesalePrice));
  late final _tax = TextEditingController(text: _n(widget.product?.taxRate));
  late final _low = TextEditingController(text: _n(widget.product?.lowStockLimit));
  late final _max = TextEditingController(text: _n(widget.product?.maxStockLimit));
  late String? _categoryId = widget.product?.categoryId;
  late String? _brandId = widget.product?.brandId;
  late String? _unitId = widget.product?.unitId;
  late bool _active = widget.product?.isActive ?? true;
  bool _applyToVariants = false;
  bool _saving = false;
  late final List<_OptionDraft> _options = [
    for (final o in widget.product?.variantOptions ?? const <Map<String, dynamic>>[])
      _OptionDraft(name: (o['name'] ?? '').toString(), values: [for (final v in (o['values'] as List? ?? const [])) v.toString()]),
  ];

  bool get _isEdit => widget.product != null;

  static String _n(double? v) => v == null || v == 0 ? '' : Fmt.qty(v);

  @override
  void initState() {
    super.initState();
    if (_options.isEmpty) _options.addAll([_OptionDraft(name: 'Size'), _OptionDraft(name: 'Color')]);
  }

  @override
  void dispose() {
    for (final c in [_name, _sku, _model, _purchase, _selling, _wholesale, _tax, _low, _max]) {
      c.dispose();
    }
    for (final o in _options) {
      o.dispose();
    }
    super.dispose();
  }

  int get _combinations {
    var n = 1;
    var any = false;
    for (final o in _options) {
      if (o.values.isEmpty) continue;
      any = true;
      n *= o.values.length;
    }
    return any ? n : 0;
  }

  Future<void> _save() async {
    if (!(_formKey.currentState?.validate() ?? false)) return;
    for (final o in _options) {
      o.commit();
    }
    final used = [for (final o in _options) if (o.name.text.trim().isNotEmpty || o.values.isNotEmpty) o];
    if (used.isEmpty) {
      showToast(context, 'Add at least one option such as Size or Color.', error: true);
      return;
    }
    if (used.any((o) => o.name.text.trim().isEmpty || o.values.isEmpty)) {
      showToast(context, 'Every option needs a name and at least one value.', error: true);
      return;
    }
    setState(() => _saving = true);
    try {
      final res = await ref.read(variantsRepoProvider).saveVariableProduct({
        if (_isEdit) 'id': widget.product!.id,
        'name': _name.text.trim(),
        'sku': nonEmpty(_sku.text),
        'model': nonEmpty(_model.text),
        'category_id': _categoryId,
        'brand_id': _brandId,
        'unit_id': _unitId,
        'tax_rate': Fmt.parse(_tax.text),
        'purchase_price': Fmt.parse(_purchase.text),
        'selling_price': Fmt.parse(_selling.text),
        'wholesale_price': _wholesale.text.trim().isEmpty ? null : Fmt.parse(_wholesale.text),
        'low_stock_limit': Fmt.parse(_low.text),
        'max_stock_limit': _max.text.trim().isEmpty ? null : Fmt.parse(_max.text),
        'is_active': _active,
        'apply_to_variants': _applyToVariants,
        'generate': true,
        'options': [for (final o in used) {'name': o.name.text.trim(), 'values': o.values}],
      });
      ref.invalidate(productsProvider);
      ref.invalidate(productByIdProvider);
      ref.invalidate(variantMatrixProvider);
      if (!mounted) return;
      final created = intOf(res['created']);
      showToast(context, created == 0 ? 'Saved' : '$created variant(s) added');
      if (_isEdit) {
        setState(() => _saving = false);
      } else {
        context.pushReplacement('/products/variable/${res['id']}');
      }
    } catch (e) {
      if (mounted) {
        setState(() => _saving = false);
        showToast(context, friendlyError(e), error: true);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final categories = ref.watch(categoriesProvider).valueOrNull ?? const <Category>[];
    final brands = ref.watch(brandsProvider).valueOrNull ?? const <Brand>[];
    final units = ref.watch(unitsProvider).valueOrNull ?? const <UnitModel>[];
    return FormScaffold(
      title: _isEdit ? 'Variable product' : 'New variable product',
      formKey: _formKey,
      saving: _saving,
      saveLabel: _isEdit ? 'Save and add new variants' : 'Create variants',
      onSave: _save,
      maxWidth: 860,
      children: [
        FormSection('Product', subtitle: 'The details every variant starts with. Each variant can have its own price later.', children: [
          AppTextField(
            controller: _name,
            label: 'Product name',
            hint: 'For example Polo shirt',
            textCapitalization: TextCapitalization.words,
            validator: (v) => (v ?? '').trim().isEmpty ? 'Enter the product name' : null,
          ),
          FieldRow([
            AppTextField(controller: _sku, label: 'SKU prefix', hint: 'Optional', helper: 'Variants get this prefix, such as POLO-M-RED'),
            AppTextField(controller: _model, label: 'Model', hint: 'Optional'),
          ]),
          FieldRow([
            PickerField<String>(
              label: 'Category',
              hint: 'Select category',
              value: _categoryId,
              allowClear: true,
              searchable: true,
              options: [for (final cl in categoryLabels(categories)) PickerOption(cl.id, cl.label)],
              onChanged: (v) => setState(() => _categoryId = v),
            ),
            PickerField<String>(
              label: 'Brand',
              hint: 'Select brand',
              value: _brandId,
              allowClear: true,
              searchable: true,
              options: [for (final b in brands) PickerOption(b.id, b.name)],
              onChanged: (v) => setState(() => _brandId = v),
            ),
          ]),
          PickerField<String>(
            label: 'Unit',
            hint: 'Select unit',
            value: _unitId,
            options: [for (final u in units) PickerOption(u.id, '${u.name} (${u.shortName})')],
            onChanged: (v) => setState(() => _unitId = v),
          ),
        ]),
        FormSection('Options', subtitle: 'Up to three, such as Size, Color or Model. Every combination becomes a variant.', children: [
          for (var i = 0; i < _options.length; i++) _optionCard(i),
          if (_options.length < 3)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: () => setState(() => _options.add(_OptionDraft())),
                icon: const Icon(Icons.add_rounded, size: 18),
                label: const Text('Add an option'),
              ),
            ),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(color: c.surfaceMuted, borderRadius: BorderRadius.circular(12)),
            child: Row(
              children: [
                Icon(Icons.style_outlined, size: 18, color: c.textMuted),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    _combinations == 0
                        ? 'Add values to see how many variants this makes.'
                        : _combinations > 300
                            ? '$_combinations variants. The limit is 300; remove some values.'
                            : '$_combinations variant(s) from these options.${_isEdit ? ' Existing variants are kept; only new combinations are added.' : ''}',
                    style: context.text.bodySmall?.copyWith(color: _combinations > 300 ? c.danger : c.textMuted),
                  ),
                ),
              ],
            ),
          ),
        ]),
        FormSection('Starting prices and stock limits', subtitle: 'Copied to each new variant. Change a single variant afterwards.', children: [
          FieldRow([
            MoneyField(controller: _purchase, label: 'Purchase price'),
            MoneyField(controller: _selling, label: 'Selling price', validator: (v) => Fmt.parse(v) <= 0 ? 'Enter the selling price' : null),
          ]),
          FieldRow([
            MoneyField(controller: _wholesale, label: 'Wholesale price'),
            AppTextField(
              controller: _tax,
              label: 'VAT / tax rate (%)',
              hint: '0',
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'^\d{0,3}\.?\d{0,2}'))],
            ),
          ]),
          FieldRow([
            AppTextField(controller: _low, label: 'Low stock alert at', hint: '0 = off', keyboardType: const TextInputType.numberWithOptions(decimal: true)),
            AppTextField(controller: _max, label: 'Maximum stock', hint: 'Empty = no limit', keyboardType: const TextInputType.numberWithOptions(decimal: true)),
          ]),
          if (_isEdit) ...[
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              value: _applyToVariants,
              onChanged: (v) => setState(() => _applyToVariants = v),
              title: const Text('Apply category, brand, unit and tax to all variants', style: TextStyle(fontWeight: FontWeight.w700)),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              value: _active,
              onChanged: (v) => setState(() => _active = v),
              title: const Text('Active', style: TextStyle(fontWeight: FontWeight.w700)),
              subtitle: const Text('Switching off also switches off every variant'),
            ),
          ],
        ]),
        if (_isEdit) _VariantList(parent: widget.product!),
      ],
    );
  }

  Widget _optionCard(int i) {
    final c = context.colors;
    final o = _options[i];
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(color: c.surface, borderRadius: BorderRadius.circular(14), border: Border.all(color: c.border)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(child: AppTextField(controller: o.name, label: 'Option name', hint: 'Size, Color, Model', textCapitalization: TextCapitalization.words)),
              if (_options.length > 1)
                IconButton(
                  tooltip: 'Remove option',
                  onPressed: () => setState(() => _options.removeAt(i).dispose()),
                  icon: Icon(Icons.close_rounded, color: c.textMuted),
                ),
            ],
          ),
          const SizedBox(height: 10),
          if (o.values.isNotEmpty)
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final v in o.values)
                  InputChip(
                    label: Text(v),
                    onDeleted: () => setState(() => o.values.remove(v)),
                  ),
              ],
            ),
          if (o.values.isNotEmpty) const SizedBox(height: 10),
          AppTextField(
            controller: o.input,
            label: 'Add values',
            hint: 'S, M, L',
            helper: 'Separate several values with commas, then press Add',
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => setState(o.commit),
            suffix: TextButton(onPressed: () => setState(o.commit), child: const Text('Add')),
          ),
        ],
      ),
    );
  }
}

/// The variants of a saved variable product with their stock, and a way to edit one or add a single one.
class _VariantList extends ConsumerWidget {
  const _VariantList({required this.parent});

  final Product parent;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final value = ref.watch(variantMatrixProvider(parent.id));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 8),
        SectionHeader(
          'Variants',
          subtitle: 'Tap a variant to change its price, barcode or limits.',
          trailing: TextButton.icon(
            onPressed: () => _addVariant(context, ref),
            icon: const Icon(Icons.add_rounded, size: 18),
            label: const Text('Add variant'),
          ),
        ),
        AsyncBody<List<VariantRow>>(
          value: value,
          onRetry: () => ref.invalidate(variantMatrixProvider(parent.id)),
          loading: const ListSkeleton(rows: 3),
          builder: (rows) {
            if (rows.isEmpty) {
              return const EmptyState(icon: Icons.style_outlined, title: 'No variants yet', message: 'Save the options above to create them.');
            }
            return Column(
              children: [
                for (final v in rows)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: AppCard(
                      onTap: () => _edit(context, ref, v),
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(v.label, style: context.text.titleSmall?.copyWith(fontWeight: FontWeight.w800)),
                                const SizedBox(height: 2),
                                Text(
                                  [if (v.sku != null) v.sku!, if (v.barcode != null) v.barcode!].join('  |  '),
                                  style: context.text.bodySmall?.copyWith(color: c.textMuted),
                                ),
                              ],
                            ),
                          ),
                          Column(
                            crossAxisAlignment: CrossAxisAlignment.end,
                            children: [
                              MoneyText(v.sellingPrice, style: context.text.titleSmall?.copyWith(fontWeight: FontWeight.w800)),
                              const SizedBox(height: 2),
                              Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  if (!v.isActive) const Padding(padding: EdgeInsets.only(right: 6), child: StatusPill('Inactive', dense: true)),
                                  Text(
                                    v.reserved > 0 ? '${Fmt.qty(v.onHand)} in stock, ${Fmt.qty(v.reserved)} reserved' : '${Fmt.qty(v.onHand)} in stock',
                                    style: context.text.bodySmall?.copyWith(color: v.available <= 0 ? c.danger : c.textMuted),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            );
          },
        ),
      ],
    );
  }

  Future<void> _edit(BuildContext context, WidgetRef ref, VariantRow v) async {
    final changed = await showAppSheet<bool>(context, title: v.label, builder: (ctx) => _VariantSheet(variant: v));
    if (changed == true) ref.invalidate(variantMatrixProvider(parent.id));
  }

  Future<void> _addVariant(BuildContext context, WidgetRef ref) async {
    final options = parent.variantOptions ?? const <Map<String, dynamic>>[];
    final changed = await showAppSheet<bool>(context, title: 'Add a variant', builder: (ctx) => _NewVariantSheet(parent: parent, options: options));
    if (changed == true) {
      ref.invalidate(variantMatrixProvider(parent.id));
      ref.invalidate(productByIdProvider(parent.id));
    }
  }
}

class _VariantSheet extends ConsumerStatefulWidget {
  const _VariantSheet({required this.variant});

  final VariantRow variant;

  @override
  ConsumerState<_VariantSheet> createState() => _VariantSheetState();
}

class _VariantSheetState extends ConsumerState<_VariantSheet> {
  late final _selling = TextEditingController(text: Fmt.qty(widget.variant.sellingPrice));
  late final _purchase = TextEditingController(text: Fmt.qty(widget.variant.purchasePrice));
  late final _wholesale = TextEditingController(text: widget.variant.wholesalePrice == null ? '' : Fmt.qty(widget.variant.wholesalePrice));
  late final _minPrice = TextEditingController(text: widget.variant.minSellingPrice == null ? '' : Fmt.qty(widget.variant.minSellingPrice));
  late final _sku = TextEditingController(text: widget.variant.sku ?? '');
  late final _barcode = TextEditingController(text: widget.variant.barcode ?? '');
  late final _low = TextEditingController(text: widget.variant.lowStockLimit == 0 ? '' : Fmt.qty(widget.variant.lowStockLimit));
  late final _max = TextEditingController(text: widget.variant.maxStockLimit == null ? '' : Fmt.qty(widget.variant.maxStockLimit));
  late bool _active = widget.variant.isActive;
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    for (final c in [_selling, _purchase, _wholesale, _minPrice, _sku, _barcode, _low, _max]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    if (Fmt.parse(_selling.text) <= 0) {
      setState(() => _error = 'Enter the selling price.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await ref.read(variantsRepoProvider).saveVariant({
        'id': widget.variant.id,
        'sku': nonEmpty(_sku.text),
        'barcode': nonEmpty(_barcode.text),
        'selling_price': Fmt.parse(_selling.text),
        'purchase_price': Fmt.parse(_purchase.text),
        'wholesale_price': _wholesale.text.trim().isEmpty ? null : Fmt.parse(_wholesale.text),
        'min_selling_price': _minPrice.text.trim().isEmpty ? null : Fmt.parse(_minPrice.text),
        'low_stock_limit': Fmt.parse(_low.text),
        'max_stock_limit': _max.text.trim().isEmpty ? null : Fmt.parse(_max.text),
        'is_active': _active,
      });
      ref.invalidate(productsProvider);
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
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            FieldRow([MoneyField(controller: _selling, label: 'Selling price'), MoneyField(controller: _purchase, label: 'Purchase price')]),
            const SizedBox(height: 12),
            FieldRow([MoneyField(controller: _wholesale, label: 'Wholesale price'), MoneyField(controller: _minPrice, label: 'Lowest selling price')]),
            const SizedBox(height: 12),
            FieldRow([AppTextField(controller: _sku, label: 'SKU'), AppTextField(controller: _barcode, label: 'Barcode')]),
            const SizedBox(height: 12),
            FieldRow([
              AppTextField(controller: _low, label: 'Low stock alert at', keyboardType: const TextInputType.numberWithOptions(decimal: true)),
              AppTextField(controller: _max, label: 'Maximum stock', keyboardType: const TextInputType.numberWithOptions(decimal: true)),
            ]),
            SwitchListTile(contentPadding: EdgeInsets.zero, value: _active, onChanged: (v) => setState(() => _active = v), title: const Text('Active', style: TextStyle(fontWeight: FontWeight.w700))),
            if (_error != null) Padding(padding: const EdgeInsets.only(bottom: 8), child: Text(_error!, style: TextStyle(color: c.danger))),
            AppButton('Save variant', onPressed: _save, loading: _saving, expand: true),
          ],
        ),
      ),
    );
  }
}

class _NewVariantSheet extends ConsumerStatefulWidget {
  const _NewVariantSheet({required this.parent, required this.options});

  final Product parent;
  final List<Map<String, dynamic>> options;

  @override
  ConsumerState<_NewVariantSheet> createState() => _NewVariantSheetState();
}

class _NewVariantSheetState extends ConsumerState<_NewVariantSheet> {
  late final Map<String, TextEditingController> _values = {
    for (final o in widget.options) (o['name'] ?? '').toString(): TextEditingController(),
  };
  late final _selling = TextEditingController(text: Fmt.qty(widget.parent.sellingPrice));
  late final _barcode = TextEditingController();
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    for (final c in _values.values) {
      c.dispose();
    }
    _selling.dispose();
    _barcode.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final attrs = {for (final e in _values.entries) e.key: e.value.text.trim()};
    if (attrs.values.any((v) => v.isEmpty)) {
      setState(() => _error = 'Choose or type a value for every option.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await ref.read(variantsRepoProvider).saveVariant({
        'parent_id': widget.parent.id,
        'attributes': attrs,
        'selling_price': Fmt.parse(_selling.text),
        'barcode': nonEmpty(_barcode.text),
      });
      ref.invalidate(productsProvider);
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
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final o in widget.options) ...[
              AppTextField(
                controller: _values[(o['name'] ?? '').toString()],
                label: (o['name'] ?? '').toString(),
                hint: [for (final v in (o['values'] as List? ?? const [])) v.toString()].take(4).join(', '),
                helper: 'Type an existing value, or a new one to add it',
              ),
              const SizedBox(height: 12),
            ],
            FieldRow([MoneyField(controller: _selling, label: 'Selling price'), AppTextField(controller: _barcode, label: 'Barcode')]),
            const SizedBox(height: 12),
            if (_error != null) Padding(padding: const EdgeInsets.only(bottom: 8), child: Text(_error!, style: TextStyle(color: c.danger))),
            AppButton('Add variant', onPressed: _save, loading: _saving, expand: true),
          ],
        ),
      ),
    );
  }
}
