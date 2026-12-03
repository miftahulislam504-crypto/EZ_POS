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
import '../../core/widgets/inputs.dart';
import '../../core/widgets/layout.dart';
import '../../core/widgets/surfaces.dart';
import '../pos/customer_picker.dart';
import '../products/product_picker.dart';
import 'marketing_data.dart';
import 'p4_ui.dart';

const _groups = {'regular': 'Regular', 'wholesale': 'Wholesale', 'vip': 'VIP', 'corporate': 'Corporate', 'custom': 'Custom'};

/// Wholesale, VIP and other price lists. A list applies to customers in its groups and to customers named on it.
class PriceListsPage extends ConsumerWidget {
  const PriceListsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final lists = ref.watch(priceListsProvider);
    final canManage = ref.watch(currentUserProvider).can(Perm.pricelistsManage);

    Future<void> create() async {
      final id = await showAppSheet<String>(context, title: 'New price list', maxWidth: 560, builder: (_) => const _ListForm());
      if (id != null && context.mounted) context.push('/price-lists/$id');
    }

    return PageScaffold(
      title: 'Price lists',
      subtitle: 'Wholesale and group prices',
      maxWidth: 820,
      floatingActionButton: canManage ? FloatingActionButton.extended(onPressed: create, icon: const Icon(Icons.add_rounded), label: const Text('New list')) : null,
      body: AsyncBody<List<PriceList>>(
        value: lists,
        onRetry: () => ref.invalidate(priceListsProvider),
        builder: (items) {
          if (items.isEmpty) {
            return EmptyState(
              icon: Icons.request_quote_outlined,
              title: 'No price lists',
              message: 'Give wholesale or VIP customers their own prices, with lower prices for larger quantities. The POS picks the right price when the customer is selected.',
              actionLabel: canManage ? 'New price list' : null,
              onAction: canManage ? create : null,
            );
          }
          return ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 100),
            children: [
              AppCard(
                color: c.surfaceMuted,
                child: Text('A price list price is final: promotions and membership discounts are not added on top of it. If a customer is on several lists, the lowest price wins.', style: context.text.bodySmall?.copyWith(color: c.textMuted)),
              ),
              const SizedBox(height: 12),
              for (final l in items)
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: AppCard(
                    onTap: () => context.push('/price-lists/${l.id}'),
                    child: Row(
                      children: [
                        IconBadge(Icons.request_quote_outlined, tone: l.isActive ? Tone.brand : Tone.neutral, size: 44),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Wrap(
                                spacing: 8,
                                crossAxisAlignment: WrapCrossAlignment.center,
                                children: [
                                  Text(l.name, style: const TextStyle(fontWeight: FontWeight.w800)),
                                  if (!l.isActive) const StatusPill('Off', dense: true),
                                ],
                              ),
                              const SizedBox(height: 2),
                              Text(
                                [
                                  if (l.customerGroups.isNotEmpty) l.customerGroups.map((g) => _groups[g] ?? g).join(', ') else 'Named customers',
                                  if (l.discountPercent > 0) '${Fmt.qty(l.discountPercent)}% off the list price',
                                  if (l.startsOn != null || l.endsOn != null) '${Fmt.date(l.startsOn)} to ${Fmt.date(l.endsOn)}',
                                ].join('  |  '),
                                style: context.text.bodySmall?.copyWith(color: c.textMuted),
                              ),
                            ],
                          ),
                        ),
                        Icon(Icons.chevron_right_rounded, color: c.textMuted),
                      ],
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}

class _ListForm extends ConsumerStatefulWidget {
  const _ListForm({this.existing});

  final PriceList? existing;

  @override
  ConsumerState<_ListForm> createState() => _ListFormState();
}

class _ListFormState extends ConsumerState<_ListForm> {
  late final _name = TextEditingController(text: widget.existing?.name);
  late final _desc = TextEditingController(text: widget.existing?.description);
  late final _discount = TextEditingController(text: (widget.existing?.discountPercent ?? 0) > 0 ? Fmt.qty(widget.existing!.discountPercent) : '');
  late String _kind = widget.existing?.kind ?? 'wholesale';
  late final Set<String> _selected = {...?widget.existing?.customerGroups};
  late DateTime? _from = widget.existing?.startsOn;
  late DateTime? _to = widget.existing?.endsOn;
  late bool _active = widget.existing?.isActive ?? true;
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    _desc.dispose();
    _discount.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_name.text.trim().isEmpty) return setState(() => _error = 'Enter a name for the price list.');
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final id = await ref.read(marketingRepoProvider).savePriceList({
        if (widget.existing != null) 'id': widget.existing!.id,
        'name': _name.text.trim(),
        'description': _desc.text.trim(),
        'kind': _kind,
        'customer_groups': _selected.toList(),
        'discount_percent': Fmt.parse(_discount.text),
        'starts_on': _from == null ? null : Fmt.iso(_from!),
        'ends_on': _to == null ? null : Fmt.iso(_to!),
        'is_active': _active,
      });
      ref.invalidate(priceListsProvider);
      if (mounted) Navigator.pop(context, id);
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
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AppTextField(controller: _name, label: 'Name', hint: 'Wholesale', textCapitalization: TextCapitalization.words),
        const SizedBox(height: 12),
        AppTextField(controller: _desc, label: 'Description (optional)', maxLines: 2),
        const SizedBox(height: 12),
        PickerField<String>(
          label: 'Type',
          value: _kind,
          options: const [PickerOption('wholesale', 'Wholesale'), PickerOption('group', 'Customer group'), PickerOption('custom', 'Custom')],
          onChanged: (v) => setState(() => _kind = v ?? 'wholesale'),
        ),
        const SizedBox(height: 12),
        Text('Customer groups it applies to', style: context.text.labelMedium?.copyWith(color: c.textMuted, fontWeight: FontWeight.w700)),
        const SizedBox(height: 6),
        Wrap(
          spacing: 6,
          children: [
            for (final e in _groups.entries) FilterChip(label: Text(e.value), selected: _selected.contains(e.key), onSelected: (v) => setState(() => v ? _selected.add(e.key) : _selected.remove(e.key))),
          ],
        ),
        const SizedBox(height: 12),
        AppTextField(controller: _discount, label: 'Discount off the list price for items not priced below (optional)', keyboardType: const TextInputType.numberWithOptions(decimal: true), suffix: const Text('%')),
        const SizedBox(height: 12),
        FieldRow([
          DateField(label: 'Starts', value: _from, allowClear: true, onChanged: (d) => setState(() => _from = d), firstDate: DateTime(2020), lastDate: DateTime(2100)),
          DateField(label: 'Ends', value: _to, allowClear: true, onChanged: (d) => setState(() => _to = d), firstDate: DateTime(2020), lastDate: DateTime(2100)),
        ]),
        SwitchListTile(contentPadding: EdgeInsets.zero, value: _active, onChanged: (v) => setState(() => _active = v), title: const Text('Active', style: TextStyle(fontWeight: FontWeight.w700))),
        if (_error != null) ErrorBox(_error!),
        AppButton('Save price list', icon: Icons.check_rounded, loading: _saving, expand: true, onPressed: _save),
      ],
    );
  }
}

/// One price list: its settings, the prices and the customers named on it.
class PriceListDetailPage extends ConsumerWidget {
  const PriceListDetailPage({super.key, required this.listId});

  final String listId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final canManage = ref.watch(currentUserProvider).can(Perm.pricelistsManage);
    final lists = ref.watch(priceListsProvider);
    final list = lists.valueOrNull?.where((l) => l.id == listId).firstOrNull;
    final items = ref.watch(priceListItemsProvider(listId));
    final customers = ref.watch(priceListCustomersProvider(listId));

    Future<void> addItem() async {
      final p = await showProductPicker(context, title: 'Choose a product');
      if (p == null || !context.mounted) return;
      final done = await showAppSheet<bool>(context, title: p.name, builder: (_) => _ItemForm(listId: listId, productId: p.id, listPrice: p.sellingPrice));
      if (done == true) ref.invalidate(priceListItemsProvider(listId));
    }

    Future<void> editCustomers() async {
      final current = customers.valueOrNull ?? const <({String id, String name})>[];
      final done = await showAppSheet<bool>(context, title: 'Customers on this list', builder: (_) => _CustomersForm(listId: listId, current: current));
      if (done == true) ref.invalidate(priceListCustomersProvider(listId));
    }

    return PageScaffold(
      title: list?.name ?? 'Price list',
      subtitle: 'Prices by customer group and quantity',
      maxWidth: 820,
      actions: [
        if (canManage && list != null) IconButton(icon: const Icon(Icons.edit_outlined), tooltip: 'Edit', onPressed: () => showAppSheet<void>(context, title: 'Edit price list', maxWidth: 560, builder: (_) => _ListForm(existing: list))),
        if (canManage && list != null)
          IconButton(
            icon: const Icon(Icons.delete_outline_rounded),
            tooltip: 'Delete',
            onPressed: () async {
              final ok = await confirmDialog(context, title: 'Delete this price list?', message: 'Customers go back to normal prices straight away.', confirmLabel: 'Delete', danger: true);
              if (!ok || !context.mounted) return;
              final done = await runAction(context, () => ref.read(marketingRepoProvider).deletePriceList(listId), done: 'Price list deleted');
              if (done) {
                ref.invalidate(priceListsProvider);
                if (context.mounted) context.pop();
              }
            },
          ),
      ],
      floatingActionButton: canManage ? FloatingActionButton.extended(onPressed: addItem, icon: const Icon(Icons.add_rounded), label: const Text('Add price')) : null,
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 100),
        children: [
          if (list != null)
            AppCard(
              color: c.surfaceMuted,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 20,
                    runSpacing: 8,
                    children: [
                      Fact('Groups', list.customerGroups.isEmpty ? 'None' : list.customerGroups.map((g) => _groups[g] ?? g).join(', ')),
                      Fact('Other items', list.discountPercent > 0 ? '${Fmt.qty(list.discountPercent)}% off' : 'List price'),
                      Fact('Status', list.isActive ? 'Active' : 'Off'),
                    ],
                  ),
                ],
              ),
            ),
          const SizedBox(height: 14),
          SectionHeader('Customers named on this list', trailing: canManage ? TextButton(onPressed: editCustomers, child: const Text('Edit')) : null),
          customers.when(
            loading: () => const Padding(padding: EdgeInsets.all(12), child: LinearProgressIndicator()),
            error: (e, _) => ErrorState(message: friendlyError(e), onRetry: () => ref.invalidate(priceListCustomersProvider(listId))),
            data: (rows) => rows.isEmpty
                ? Text('Nobody is named. The list applies to the customer groups above.', style: context.text.bodySmall?.copyWith(color: c.textMuted))
                : Wrap(spacing: 8, runSpacing: 8, children: [for (final r in rows) Chip(label: Text(r.name))]),
          ),
          const SizedBox(height: 18),
          const SectionHeader('Prices', subtitle: 'A product can have several rows: the row with the largest minimum quantity that the sale reaches applies.'),
          AsyncBody<List<PriceListItem>>(
            value: items,
            onRetry: () => ref.invalidate(priceListItemsProvider(listId)),
            loading: const Padding(padding: EdgeInsets.all(20), child: Center(child: CircularProgressIndicator())),
            builder: (rows) {
              if (rows.isEmpty) return const EmptyState(icon: Icons.sell_outlined, title: 'No prices yet', message: 'Add a product and its price for this list.');
              return Column(
                children: [
                  for (final r in rows)
                    AppCard(
                      margin: const EdgeInsets.only(bottom: 8),
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(r.productName, style: const TextStyle(fontWeight: FontWeight.w800)),
                                Text(r.minQty > 1 ? 'From ${Fmt.qty(r.minQty)} units' : 'Any quantity', style: context.text.bodySmall?.copyWith(color: c.textMuted)),
                              ],
                            ),
                          ),
                          MoneyText(r.price, style: context.text.titleSmall?.copyWith(fontWeight: FontWeight.w800)),
                          if (canManage)
                            IconButton(
                              icon: const Icon(Icons.close_rounded),
                              tooltip: 'Remove',
                              onPressed: () async {
                                final ok = await runAction(context, () => ref.read(marketingRepoProvider).removePriceListItem(r.id));
                                if (ok) ref.invalidate(priceListItemsProvider(listId));
                              },
                            ),
                        ],
                      ),
                    ),
                ],
              );
            },
          ),
        ],
      ),
    );
  }
}

class _ItemForm extends ConsumerStatefulWidget {
  const _ItemForm({required this.listId, required this.productId, required this.listPrice});

  final String listId;
  final String productId;
  final double listPrice;

  @override
  ConsumerState<_ItemForm> createState() => _ItemFormState();
}

class _ItemFormState extends ConsumerState<_ItemForm> {
  final _price = TextEditingController();
  final _min = TextEditingController(text: '1');
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _price.dispose();
    _min.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_price.text.trim().isEmpty) return setState(() => _error = 'Enter the price.');
    if (Fmt.parse(_min.text) <= 0) return setState(() => _error = 'The minimum quantity must be more than zero.');
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await ref.read(marketingRepoProvider).setPriceListItems(widget.listId, [
        {'product_id': widget.productId, 'min_qty': Fmt.parse(_min.text), 'price': Fmt.parse(_price.text)}
      ]);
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
        Text('List price ${Fmt.money(widget.listPrice)}', style: context.text.bodyMedium?.copyWith(color: context.colors.textMuted)),
        const SizedBox(height: 12),
        FieldRow([
          MoneyField(controller: _price, label: 'Price on this list', autofocus: true),
          AppTextField(controller: _min, label: 'From quantity', keyboardType: const TextInputType.numberWithOptions(decimal: true)),
        ]),
        const SizedBox(height: 14),
        if (_error != null) ErrorBox(_error!),
        AppButton('Save price', icon: Icons.check_rounded, loading: _saving, expand: true, onPressed: _save),
      ],
    );
  }
}

class _CustomersForm extends ConsumerStatefulWidget {
  const _CustomersForm({required this.listId, required this.current});

  final String listId;
  final List<({String id, String name})> current;

  @override
  ConsumerState<_CustomersForm> createState() => _CustomersFormState();
}

class _CustomersFormState extends ConsumerState<_CustomersForm> {
  late final List<({String id, String name})> _rows = [...widget.current];
  bool _saving = false;
  String? _error;

  Future<void> _save() async {
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await ref.read(marketingRepoProvider).setPriceListCustomers(widget.listId, [for (final r in _rows) r.id]);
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
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final r in _rows) InputChip(label: Text(r.name), onDeleted: () => setState(() => _rows.remove(r))),
            ActionChip(
              avatar: const Icon(Icons.add_rounded, size: 16),
              label: const Text('Add customer'),
              onPressed: () async {
                final pick = await showCustomerPicker(context);
                final cu = pick?.customer;
                if (cu != null && !_rows.any((r) => r.id == cu.id)) setState(() => _rows.add((id: cu.id, name: cu.name)));
              },
            ),
          ],
        ),
        const SizedBox(height: 14),
        if (_error != null) ErrorBox(_error!),
        AppButton('Save customers', icon: Icons.check_rounded, loading: _saving, expand: true, onPressed: _save),
      ],
    );
  }
}
