import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/data/providers.dart';
import '../../core/errors.dart';
import '../../core/models/app_user.dart';
import '../../core/theme/app_colors.dart';
import '../../core/utils/format.dart';
import '../../core/utils/json.dart';
import '../../core/utils/validators.dart';
import '../../core/widgets/buttons.dart';
import '../../core/widgets/feedback.dart';
import '../../core/widgets/inputs.dart';
import '../../core/widgets/layout.dart';
import '../../core/widgets/surfaces.dart';
import '../approvals/approvals_data.dart';
import '../products/products_data.dart';
import 'pricing_data.dart';

/// Branch prices, promotions and the price history of one product.
class ProductPricesPage extends ConsumerWidget {
  const ProductPricesPage({super.key, required this.productId});

  final String productId;

  Future<void> _edit(BuildContext context, ProductPrice? existing) => showAppSheet<void>(
        context,
        title: existing == null ? 'New price' : 'Edit price',
        builder: (_) => _PriceForm(productId: productId, existing: existing),
      );

  Future<void> _delete(BuildContext context, WidgetRef ref, ProductPrice p) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete this price?'),
        content: const Text('Sales will use the next price that applies, or the list price.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Keep')),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Delete')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await ref.read(pricingRepoProvider).delete(p.id);
      ref.invalidate(productPricesProvider(productId));
      ref.invalidate(effectivePricesProvider);
      if (context.mounted) showToast(context, 'Price deleted');
    } catch (e) {
      if (context.mounted) showToast(context, friendlyError(e), error: true);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final user = ref.watch(currentUserProvider);
    final canManage = user.can(Perm.pricingManage);
    final product = ref.watch(productByIdProvider(productId));
    final prices = ref.watch(productPricesProvider(productId));
    final history = ref.watch(priceHistoryProvider(productId));
    final names = ref.watch(memberNamesProvider).valueOrNull ?? const <String, String>{};

    return PageScaffold(
      title: 'Prices',
      subtitle: product.valueOrNull?.name,
      maxWidth: 820,
      floatingActionButton: canManage ? FloatingActionButton.extended(onPressed: () => _edit(context, null), icon: const Icon(Icons.add_rounded), label: const Text('Add price')) : null,
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 100),
        children: [
          if (product.valueOrNull != null)
            AppCard(
              color: c.surfaceMuted,
              child: Row(
                children: [
                  Expanded(child: _Fact('List price', Fmt.money(product.value!.sellingPrice))),
                  Expanded(child: _Fact('Wholesale', product.value!.wholesalePrice == null ? '-' : Fmt.money(product.value!.wholesalePrice))),
                  Expanded(child: _Fact('Minimum', product.value!.minSellingPrice == null ? '-' : Fmt.money(product.value!.minSellingPrice))),
                ],
              ),
            ),
          const SizedBox(height: 18),
          const SectionHeader('Branch prices and promotions', subtitle: 'A promotion beats a branch price. A price for one branch beats a price for all.'),
          prices.when(
            loading: () => const Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator())),
            error: (e, _) => ErrorState(message: friendlyError(e), onRetry: () => ref.invalidate(productPricesProvider(productId))),
            data: (items) {
              if (items.isEmpty) {
                return const EmptyState(
                  icon: Icons.sell_outlined,
                  title: 'No special prices',
                  message: 'Every branch sells this product at the list price. Add a branch price or a promotion when you need one.',
                );
              }
              return Column(
                children: [
                  for (final p in items)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: AppCard(
                        onTap: canManage ? () => _edit(context, p) : null,
                        child: Row(
                          children: [
                            IconBadge(p.isPromo ? Icons.local_offer_outlined : Icons.storefront_outlined, tone: p.isRunning ? Tone.success : Tone.neutral, size: 40),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Wrap(
                                    spacing: 8,
                                    crossAxisAlignment: WrapCrossAlignment.center,
                                    children: [
                                      Text(p.label?.isNotEmpty == true ? p.label! : (p.isPromo ? 'Promotion' : 'Branch price'), style: const TextStyle(fontWeight: FontWeight.w800)),
                                      if (!p.isActive) const StatusPill('Off', dense: true) else if (p.isRunning) const StatusPill('Active', tone: Tone.success, dense: true) else const StatusPill('Not running', tone: Tone.warning, dense: true),
                                    ],
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    [
                                      p.branchName ?? 'All branches',
                                      if (p.isPromo) '${Fmt.date(p.startsOn)} to ${Fmt.date(p.endsOn)}',
                                      if (p.wholesalePrice != null) 'Wholesale ${Fmt.money(p.wholesalePrice)}',
                                    ].join('  |  '),
                                    style: context.text.bodySmall?.copyWith(color: c.textMuted),
                                  ),
                                ],
                              ),
                            ),
                            MoneyText(p.sellingPrice, style: context.text.titleSmall?.copyWith(fontWeight: FontWeight.w800)),
                            if (canManage) IconButton(icon: const Icon(Icons.delete_outline_rounded), tooltip: 'Delete', onPressed: () => _delete(context, ref, p)),
                          ],
                        ),
                      ),
                    ),
                ],
              );
            },
          ),
          const SizedBox(height: 22),
          const SectionHeader('Price history', subtitle: 'Every change to the list prices, with who made it'),
          history.when(
            loading: () => const Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator())),
            error: (e, _) => ErrorState(message: friendlyError(e), onRetry: () => ref.invalidate(priceHistoryProvider(productId))),
            data: (items) {
              if (items.isEmpty) return const EmptyState(icon: Icons.history_rounded, title: 'No changes yet', message: 'Changes to the list prices will be recorded here.');
              return AppCard(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Column(
                  children: [
                    for (var i = 0; i < items.length; i++) ...[
                      if (i > 0) Divider(height: 1, color: c.border),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                        child: Row(
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(items[i].fieldLabel, style: const TextStyle(fontWeight: FontWeight.w700)),
                                  Text('${Fmt.dateTime(items[i].at)}${items[i].by != null && names[items[i].by] != null ? '  |  ${names[items[i].by]}' : ''}', style: context.text.bodySmall?.copyWith(color: c.textMuted)),
                                ],
                              ),
                            ),
                            Text('${items[i].oldValue == null ? '-' : Fmt.money(items[i].oldValue)}  to  ${items[i].newValue == null ? '-' : Fmt.money(items[i].newValue)}', style: const TextStyle(fontWeight: FontWeight.w700)),
                          ],
                        ),
                      ),
                    ],
                  ],
                ),
              );
            },
          ),
        ],
      ),
    );
  }
}

class _Fact extends StatelessWidget {
  const _Fact(this.label, this.value);

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: context.text.labelSmall?.copyWith(color: context.colors.textMuted, fontWeight: FontWeight.w700)),
        const SizedBox(height: 2),
        Text(value, style: context.text.titleSmall?.copyWith(fontWeight: FontWeight.w800)),
      ],
    );
  }
}

class _PriceForm extends ConsumerStatefulWidget {
  const _PriceForm({required this.productId, this.existing});

  final String productId;
  final ProductPrice? existing;

  @override
  ConsumerState<_PriceForm> createState() => _PriceFormState();
}

class _PriceFormState extends ConsumerState<_PriceForm> {
  late String _type = widget.existing?.type ?? 'branch';
  late String? _branch = widget.existing?.branchId;
  late final _label = TextEditingController(text: widget.existing?.label);
  late final _price = TextEditingController(text: widget.existing == null ? '' : widget.existing!.sellingPrice.toStringAsFixed(2));
  late final _wholesale = TextEditingController(text: widget.existing?.wholesalePrice == null ? '' : widget.existing!.wholesalePrice!.toStringAsFixed(2));
  late DateTime? _from = widget.existing?.startsOn;
  late DateTime? _to = widget.existing?.endsOn;
  late bool _active = widget.existing?.isActive ?? true;
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _label.dispose();
    _price.dispose();
    _wholesale.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_price.text.trim().isEmpty) return setState(() => _error = 'Enter the selling price.');
    if (_type == 'branch' && _branch == null) return setState(() => _error = 'Choose the branch for this price.');
    if (_type == 'promo' && (_from == null || _to == null)) return setState(() => _error = 'Choose when the promotion starts and ends.');
    if (_type == 'promo' && _to!.isBefore(_from!)) return setState(() => _error = 'The end date is before the start date.');
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await ref.read(pricingRepoProvider).save({
        if (widget.existing != null) 'id': widget.existing!.id,
        'product_id': widget.productId,
        'price_type': _type,
        'branch_id': _branch,
        'label': _label.text.trim(),
        'selling_price': Fmt.parse(_price.text),
        'wholesale_price': _wholesale.text.trim().isEmpty ? null : Fmt.parse(_wholesale.text),
        'starts_on': _type == 'promo' ? Fmt.iso(_from!) : null,
        'ends_on': _type == 'promo' ? Fmt.iso(_to!) : null,
        'is_active': _active,
      });
      ref.invalidate(productPricesProvider(widget.productId));
      ref.invalidate(effectivePricesProvider);
      if (mounted) {
        Navigator.pop(context);
        showToast(context, 'Price saved');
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
    final locations = ref.watch(locationsProvider).valueOrNull ?? const [];
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SegmentedButton<String>(
          showSelectedIcon: false,
          segments: const [ButtonSegment(value: 'branch', label: Text('Branch price')), ButtonSegment(value: 'promo', label: Text('Promotion'))],
          selected: {_type},
          onSelectionChanged: (v) => setState(() => _type = v.first),
        ),
        const SizedBox(height: 14),
        PickerField<String>(
          label: _type == 'promo' ? 'Branch (leave empty for all)' : 'Branch',
          hint: _type == 'promo' ? 'All branches' : 'Select a branch',
          value: _branch,
          allowClear: _type == 'promo',
          options: [for (final l in locations) PickerOption(l.id, l.name)],
          onChanged: (v) => setState(() => _branch = v),
        ),
        const SizedBox(height: 14),
        AppTextField(controller: _label, label: 'Label (optional)', hint: _type == 'promo' ? 'Eid offer' : 'Mirpur shop price'),
        const SizedBox(height: 14),
        FieldRow([
          MoneyField(controller: _price, label: 'Selling price', validator: Validators.nonNegative('Selling price')),
          MoneyField(controller: _wholesale, label: 'Wholesale price', validator: Validators.nonNegative('Wholesale price')),
        ]),
        if (_type == 'promo') ...[
          const SizedBox(height: 14),
          FieldRow([
            DateField(label: 'Starts', value: _from, onChanged: (d) => setState(() => _from = d), firstDate: DateTime(2020), lastDate: DateTime(2100)),
            DateField(label: 'Ends', value: _to, onChanged: (d) => setState(() => _to = d), firstDate: DateTime(2020), lastDate: DateTime(2100)),
          ]),
        ],
        SwitchListTile(contentPadding: EdgeInsets.zero, value: _active, onChanged: (v) => setState(() => _active = v), title: const Text('Active', style: TextStyle(fontWeight: FontWeight.w700))),
        if (_error != null) Padding(padding: const EdgeInsets.only(bottom: 10), child: Text(_error!, style: TextStyle(color: context.colors.danger, fontWeight: FontWeight.w600))),
        AppButton('Save price', icon: Icons.check_rounded, loading: _saving, expand: true, onPressed: _save),
      ],
    );
  }
}
