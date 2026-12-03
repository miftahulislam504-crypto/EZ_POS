import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/data/common_data.dart';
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
import '../customers/customers_data.dart';
import '../pos/customer_picker.dart';
import '../products/product_picker.dart';
import 'marketing_data.dart';
import 'p4_ui.dart';

const _groupLabels = {'regular': 'Regular', 'wholesale': 'Wholesale', 'vip': 'VIP', 'corporate': 'Corporate', 'custom': 'Custom'};
const _dayLabels = {1: 'Mon', 2: 'Tue', 3: 'Wed', 4: 'Thu', 5: 'Fri', 6: 'Sat', 7: 'Sun'};

/// Automatic promotions and coupon campaigns.
class PromotionsPage extends ConsumerWidget {
  const PromotionsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final value = ref.watch(promotionsProvider);
    final canManage = ref.watch(currentUserProvider).can(Perm.promotionsManage);

    Future<void> edit(Promotion? p) => showAppSheet<void>(context, title: p == null ? 'New promotion' : 'Edit promotion', maxWidth: 560, builder: (_) => _PromotionForm(existing: p));

    return PageScaffold(
      title: 'Promotions and coupons',
      subtitle: 'Offers that apply at the POS',
      maxWidth: 820,
      floatingActionButton: canManage ? FloatingActionButton.extended(onPressed: () => edit(null), icon: const Icon(Icons.add_rounded), label: const Text('New promotion')) : null,
      body: AsyncBody<List<Promotion>>(
        value: value,
        onRetry: () => ref.invalidate(promotionsProvider),
        builder: (items) {
          if (items.isEmpty) {
            return EmptyState(
              icon: Icons.local_offer_outlined,
              title: 'No promotions yet',
              message: 'Create a percentage or amount discount, or a buy-and-get offer. Automatic offers apply as soon as the cart qualifies. Coupon offers need a code.',
              actionLabel: canManage ? 'New promotion' : null,
              onAction: canManage ? () => edit(null) : null,
            );
          }
          return ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 100),
            children: [
              AppCard(
                color: c.surfaceMuted,
                child: Text(
                  'When several offers could apply, the one that saves the customer the most is used, plus any offer marked "stacks". '
                  'A cashier without the discount right can never take a price below the product\'s minimum price.',
                  style: context.text.bodySmall?.copyWith(color: c.textMuted),
                ),
              ),
              const SizedBox(height: 12),
              for (final p in items)
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: AppCard(
                    onTap: canManage ? () => edit(p) : null,
                    child: Row(
                      children: [
                        IconBadge(p.isCoupon ? Icons.confirmation_number_outlined : Icons.local_offer_outlined, tone: p.isRunning ? Tone.success : Tone.neutral, size: 42),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Wrap(
                                spacing: 8,
                                crossAxisAlignment: WrapCrossAlignment.center,
                                children: [
                                  Text(p.name, style: const TextStyle(fontWeight: FontWeight.w800)),
                                  if (!p.isActive) const StatusPill('Off', dense: true) else if (p.isRunning) const StatusPill('Running', tone: Tone.success, dense: true) else const StatusPill('Not running', tone: Tone.warning, dense: true),
                                  if (p.isCoupon) const StatusPill('Coupon', tone: Tone.info, dense: true),
                                  if (p.stackable) const StatusPill('Stacks', tone: Tone.brand, dense: true),
                                ],
                              ),
                              const SizedBox(height: 2),
                              Text(
                                [
                                  p.benefit,
                                  if (p.minSubtotal > 0) 'min ${Fmt.money(p.minSubtotal)}',
                                  if (p.startsOn != null || p.endsOn != null) '${Fmt.date(p.startsOn)} to ${Fmt.date(p.endsOn)}',
                                ].join('  |  '),
                                style: context.text.bodySmall?.copyWith(color: c.textMuted),
                              ),
                              Text('${p.uses} uses  |  ${Fmt.money(p.discountGiven)} given', style: context.text.bodySmall?.copyWith(color: c.textMuted)),
                            ],
                          ),
                        ),
                        if (p.isCoupon && canManage)
                          IconButton(
                            icon: const Icon(Icons.qr_code_2_rounded),
                            tooltip: 'Coupons',
                            onPressed: () => showAppSheet<void>(context, title: p.name, maxWidth: 560, builder: (_) => _CouponsSheet(promotion: p)),
                          ),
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

class _PromotionForm extends ConsumerStatefulWidget {
  const _PromotionForm({this.existing});

  final Promotion? existing;

  @override
  ConsumerState<_PromotionForm> createState() => _PromotionFormState();
}

class _PromotionFormState extends ConsumerState<_PromotionForm> {
  late final _name = TextEditingController(text: widget.existing?.name);
  late final _percent = TextEditingController(text: widget.existing?.percentOff == null ? '' : Fmt.qty(widget.existing!.percentOff));
  late final _amount = TextEditingController(text: widget.existing?.amountOff == null ? '' : widget.existing!.amountOff!.toStringAsFixed(2));
  late final _buy = TextEditingController(text: widget.existing?.buyQty == null ? '' : Fmt.qty(widget.existing!.buyQty));
  late final _get = TextEditingController(text: widget.existing?.getQty == null ? '' : Fmt.qty(widget.existing!.getQty));
  late final _getPct = TextEditingController(text: widget.existing?.getPercent == null ? '100' : Fmt.qty(widget.existing!.getPercent));
  late final _min = TextEditingController(text: (widget.existing?.minSubtotal ?? 0) > 0 ? widget.existing!.minSubtotal.toStringAsFixed(2) : '');
  late final _max = TextEditingController(text: widget.existing?.maxDiscount == null ? '' : widget.existing!.maxDiscount!.toStringAsFixed(2));
  late final _usage = TextEditingController(text: widget.existing?.usageLimit?.toString() ?? '');
  late final _perCustomer = TextEditingController(text: widget.existing?.perCustomerLimit?.toString() ?? '');
  late String _kind = widget.existing?.kind ?? 'percent';
  late String _trigger = widget.existing?.trigger ?? 'auto';
  late String _scope = widget.existing?.scope ?? 'all';
  late bool _stackable = widget.existing?.stackable ?? false;
  late bool _exclMember = widget.existing?.excludesMembership ?? false;
  late bool _requiresCustomer = widget.existing?.requiresCustomer ?? false;
  late bool _active = widget.existing?.isActive ?? true;
  late DateTime? _from = widget.existing?.startsOn;
  late DateTime? _to = widget.existing?.endsOn;
  late final Set<String> _groups = {...?widget.existing?.customerGroups};
  late final Set<int> _days = {...?widget.existing?.weekdays};
  final List<(String type, String id, String label)> _targets = [];
  bool _loadedTargets = false;
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    for (final c in [_name, _percent, _amount, _buy, _get, _getPct, _min, _max, _usage, _perCustomer]) {
      c.dispose();
    }
    super.dispose();
  }

  String _labelFor(String type, String id) {
    if (type == 'category') return ref.read(categoriesProvider).valueOrNull?.where((c) => c.id == id).firstOrNull?.name ?? 'Category';
    if (type == 'brand') return ref.read(brandsProvider).valueOrNull?.where((b) => b.id == id).firstOrNull?.name ?? 'Brand';
    return 'Product';
  }

  Future<void> _addTarget() async {
    if (_scope == 'products') {
      final p = await showProductPicker(context, title: 'Add product to the offer');
      if (p != null && !_targets.any((t) => t.$2 == p.id)) setState(() => _targets.add(('product', p.id, p.name)));
    } else {
      final isCat = _scope == 'categories';
      final options = isCat
          ? [for (final c in ref.read(categoriesProvider).valueOrNull ?? const <Category>[]) PickerOption(c.id, c.name)]
          : [for (final b in ref.read(brandsProvider).valueOrNull ?? const <Brand>[]) PickerOption(b.id, b.name)];
      if (options.isEmpty) {
        setState(() => _error = isCat ? 'Add a category first (Settings, Catalog).' : 'Add a brand first (Settings, Catalog).');
        return;
      }
      final picked = await showAppSheet<String>(
        context,
        title: isCat ? 'Choose a category' : 'Choose a brand',
        builder: (ctx) => Column(
          mainAxisSize: MainAxisSize.min,
          children: [for (final o in options) ListTile(title: Text(o.label), onTap: () => Navigator.pop(ctx, o.value))],
        ),
      );
      if (picked != null && !_targets.any((t) => t.$2 == picked)) {
        setState(() => _targets.add((isCat ? 'category' : 'brand', picked, options.firstWhere((o) => o.value == picked).label)));
      }
    }
  }

  Future<void> _save() async {
    final name = _name.text.trim();
    if (name.isEmpty) return setState(() => _error = 'Enter a name for the promotion.');
    if (_kind == 'percent' && Fmt.parse(_percent.text) <= 0) return setState(() => _error = 'Enter the discount percent.');
    if (_kind == 'amount' && Fmt.parse(_amount.text) <= 0) return setState(() => _error = 'Enter the discount amount.');
    if (_kind == 'buy_get' && (Fmt.parse(_buy.text) <= 0 || Fmt.parse(_get.text) <= 0 || Fmt.parse(_getPct.text) <= 0)) {
      return setState(() => _error = 'Enter how many to buy, how many are discounted and the discount percent.');
    }
    if (_scope != 'all' && _targets.isEmpty) return setState(() => _error = 'Add the products, categories or brands this offer covers.');
    if (_from != null && _to != null && _to!.isBefore(_from!)) return setState(() => _error = 'The end date is before the start date.');
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await ref.read(marketingRepoProvider).savePromotion({
        if (widget.existing != null) 'id': widget.existing!.id,
        'name': name,
        'kind': _kind,
        'trigger': _trigger,
        'scope': _scope,
        'targets': [for (final t in _targets) {'type': t.$1, 'id': t.$2}],
        'percent_off': _kind == 'percent' ? Fmt.parse(_percent.text) : null,
        'amount_off': _kind == 'amount' ? Fmt.parse(_amount.text) : null,
        'buy_qty': _kind == 'buy_get' ? Fmt.parse(_buy.text) : null,
        'get_qty': _kind == 'buy_get' ? Fmt.parse(_get.text) : null,
        'get_percent': _kind == 'buy_get' ? Fmt.parse(_getPct.text) : null,
        'min_subtotal': Fmt.parse(_min.text),
        'max_discount': _max.text.trim().isEmpty ? null : Fmt.parse(_max.text),
        'customer_groups': _groups.toList(),
        'weekdays': _days.toList()..sort(),
        'requires_customer': _requiresCustomer,
        'starts_on': _from == null ? null : Fmt.iso(_from!),
        'ends_on': _to == null ? null : Fmt.iso(_to!),
        'stackable': _stackable,
        'excludes_membership': _exclMember,
        'usage_limit': _usage.text.trim().isEmpty ? null : int.tryParse(_usage.text.trim()),
        'per_customer_limit': _perCustomer.text.trim().isEmpty ? null : int.tryParse(_perCustomer.text.trim()),
        'is_active': _active,
      });
      ref.invalidate(promotionsProvider);
      if (widget.existing != null) ref.invalidate(promotionTargetsProvider(widget.existing!.id));
      if (mounted) {
        Navigator.pop(context);
        showToast(context, 'Promotion saved');
      }
    } catch (e) {
      if (mounted) setState(() {
        _saving = false;
        _error = friendlyError(e);
      });
    }
  }

  Future<void> _delete() async {
    final ok = await confirmDialog(context, title: 'Delete this promotion?', message: 'Its coupons are deleted too. A promotion that has been used on a sale cannot be deleted. Switch it off instead.', confirmLabel: 'Delete', danger: true);
    if (!ok || !mounted) return;
    final done = await runAction(context, () => ref.read(marketingRepoProvider).deletePromotion(widget.existing!.id), done: 'Promotion deleted');
    if (done) {
      ref.invalidate(promotionsProvider);
      if (mounted) Navigator.pop(context);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    if (!_loadedTargets && widget.existing != null && widget.existing!.scope != 'all') {
      _loadedTargets = true;
      ref.read(promotionTargetsProvider(widget.existing!.id).future).then((list) async {
        if (!mounted) return;
        final products = <String, String>{};
        final ids = [for (final t in list) if (t.type == 'product') t.id];
        if (ids.isNotEmpty) {
          final rows = await ref.read(supabaseProvider).from('products').select('id, name').inFilter('id', ids);
          for (final r in rows) {
            products[r['id'] as String] = r['name'] as String;
          }
        }
        if (!mounted) return;
        setState(() {
          for (final t in list) {
            _targets.add((t.type, t.id, t.type == 'product' ? (products[t.id] ?? 'Product') : _labelFor(t.type, t.id)));
          }
        });
      });
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AppTextField(controller: _name, label: 'Name', hint: 'Eid weekend 10% off', textCapitalization: TextCapitalization.sentences),
        const SizedBox(height: 14),
        SegmentedButton<String>(
          showSelectedIcon: false,
          segments: const [
            ButtonSegment(value: 'percent', label: Text('Percent')),
            ButtonSegment(value: 'amount', label: Text('Amount')),
            ButtonSegment(value: 'buy_get', label: Text('Buy and get')),
          ],
          selected: {_kind},
          onSelectionChanged: (v) => setState(() => _kind = v.first),
        ),
        const SizedBox(height: 14),
        if (_kind == 'percent') AppTextField(controller: _percent, label: 'Discount percent', keyboardType: const TextInputType.numberWithOptions(decimal: true), suffix: const Text('%')),
        if (_kind == 'amount') MoneyField(controller: _amount, label: 'Discount amount (shared across the qualifying items)'),
        if (_kind == 'buy_get')
          FieldRow([
            AppTextField(controller: _buy, label: 'Buy', keyboardType: const TextInputType.numberWithOptions(decimal: true)),
            AppTextField(controller: _get, label: 'Get', keyboardType: const TextInputType.numberWithOptions(decimal: true)),
            AppTextField(controller: _getPct, label: 'Off (%)', keyboardType: const TextInputType.numberWithOptions(decimal: true)),
          ]),
        const SizedBox(height: 14),
        PickerField<String>(
          label: 'How it starts',
          value: _trigger,
          options: const [PickerOption('auto', 'Automatically at the POS'), PickerOption('coupon', 'Only with a coupon code')],
          onChanged: (v) => setState(() => _trigger = v ?? 'auto'),
        ),
        const SizedBox(height: 14),
        PickerField<String>(
          label: 'Applies to',
          value: _scope,
          options: const [PickerOption('all', 'Everything in the cart'), PickerOption('products', 'Selected products'), PickerOption('categories', 'Selected categories'), PickerOption('brands', 'Selected brands')],
          onChanged: (v) => setState(() {
            _scope = v ?? 'all';
            _targets.clear();
          }),
        ),
        if (_scope != 'all') ...[
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final t in _targets) InputChip(label: Text(t.$3), onDeleted: () => setState(() => _targets.remove(t))),
              ActionChip(avatar: const Icon(Icons.add_rounded, size: 16), label: const Text('Add'), onPressed: _addTarget),
            ],
          ),
        ],
        const SizedBox(height: 14),
        FieldRow([
          MoneyField(controller: _min, label: 'Minimum spend (optional)'),
          MoneyField(controller: _max, label: 'Largest discount (optional)'),
        ]),
        const SizedBox(height: 14),
        FieldRow([
          DateField(label: 'Starts', value: _from, allowClear: true, onChanged: (d) => setState(() => _from = d), firstDate: DateTime(2020), lastDate: DateTime(2100)),
          DateField(label: 'Ends', value: _to, allowClear: true, onChanged: (d) => setState(() => _to = d), firstDate: DateTime(2020), lastDate: DateTime(2100)),
        ]),
        const SizedBox(height: 14),
        Text('Days of the week (none selected means every day)', style: context.text.labelMedium?.copyWith(color: c.textMuted, fontWeight: FontWeight.w700)),
        const SizedBox(height: 6),
        Wrap(
          spacing: 6,
          children: [
            for (final e in _dayLabels.entries)
              FilterChip(label: Text(e.value), selected: _days.contains(e.key), onSelected: (v) => setState(() => v ? _days.add(e.key) : _days.remove(e.key))),
          ],
        ),
        const SizedBox(height: 10),
        Text('Customer groups (none selected means everyone)', style: context.text.labelMedium?.copyWith(color: c.textMuted, fontWeight: FontWeight.w700)),
        const SizedBox(height: 6),
        Wrap(
          spacing: 6,
          children: [
            for (final e in _groupLabels.entries)
              FilterChip(label: Text(e.value), selected: _groups.contains(e.key), onSelected: (v) => setState(() => v ? _groups.add(e.key) : _groups.remove(e.key))),
          ],
        ),
        const SizedBox(height: 14),
        FieldRow([
          AppTextField(controller: _usage, label: 'Total uses (optional)', keyboardType: TextInputType.number, inputFormatters: [FilteringTextInputFormatter.digitsOnly]),
          AppTextField(controller: _perCustomer, label: 'Per customer (optional)', keyboardType: TextInputType.number, inputFormatters: [FilteringTextInputFormatter.digitsOnly]),
        ]),
        SwitchListTile(contentPadding: EdgeInsets.zero, value: _stackable, onChanged: (v) => setState(() => _stackable = v), title: const Text('Stacks with other offers', style: TextStyle(fontWeight: FontWeight.w700))),
        SwitchListTile(contentPadding: EdgeInsets.zero, value: _exclMember, onChanged: (v) => setState(() => _exclMember = v), title: const Text('No membership discount on top', style: TextStyle(fontWeight: FontWeight.w700))),
        SwitchListTile(contentPadding: EdgeInsets.zero, value: _requiresCustomer, onChanged: (v) => setState(() => _requiresCustomer = v), title: const Text('Needs a customer on the sale', style: TextStyle(fontWeight: FontWeight.w700))),
        SwitchListTile(contentPadding: EdgeInsets.zero, value: _active, onChanged: (v) => setState(() => _active = v), title: const Text('Active', style: TextStyle(fontWeight: FontWeight.w700))),
        if (_error != null) ErrorBox(_error!),
        AppButton('Save promotion', icon: Icons.check_rounded, loading: _saving, expand: true, onPressed: _save),
        if (widget.existing != null) ...[
          const SizedBox(height: 8),
          AppButton('Delete promotion', kind: ButtonKind.text, expand: true, onPressed: _delete),
        ],
      ],
    );
  }
}

class _CouponsSheet extends ConsumerStatefulWidget {
  const _CouponsSheet({required this.promotion});

  final Promotion promotion;

  @override
  ConsumerState<_CouponsSheet> createState() => _CouponsSheetState();
}

class _CouponsSheetState extends ConsumerState<_CouponsSheet> {
  final _code = TextEditingController();
  final _prefix = TextEditingController();
  final _count = TextEditingController(text: '10');
  final _limit = TextEditingController(text: '1');
  Customer? _customer;
  bool _custom = false;
  bool _busy = false;
  String? _error;
  List<String> _made = const [];

  @override
  void dispose() {
    _code.dispose();
    _prefix.dispose();
    _count.dispose();
    _limit.dispose();
    super.dispose();
  }

  Future<void> _generate() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final codes = await ref.read(marketingRepoProvider).generateCoupons({
        'promotion_id': widget.promotion.id,
        if (_custom) 'code': _code.text.trim() else ...{'count': int.tryParse(_count.text.trim()) ?? 1, 'prefix': _prefix.text.trim()},
        'usage_limit': int.tryParse(_limit.text.trim()),
        'customer_id': _customer?.id,
      });
      ref.invalidate(couponsProvider(widget.promotion.id));
      ref.invalidate(promotionsProvider);
      if (mounted) setState(() {
        _busy = false;
        _made = codes;
      });
    } catch (e) {
      if (mounted) setState(() {
        _busy = false;
        _error = friendlyError(e);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final coupons = ref.watch(couponsProvider(widget.promotion.id));
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SegmentedButton<bool>(
          showSelectedIcon: false,
          segments: const [ButtonSegment(value: false, label: Text('Many codes')), ButtonSegment(value: true, label: Text('One code'))],
          selected: {_custom},
          onSelectionChanged: (v) => setState(() => _custom = v.first),
        ),
        const SizedBox(height: 12),
        if (_custom)
          AppTextField(controller: _code, label: 'Code', hint: 'WELCOME15', textCapitalization: TextCapitalization.characters)
        else
          FieldRow([
            AppTextField(controller: _count, label: 'How many', keyboardType: TextInputType.number, inputFormatters: [FilteringTextInputFormatter.digitsOnly]),
            AppTextField(controller: _prefix, label: 'Prefix (optional)', hint: 'EID', textCapitalization: TextCapitalization.characters),
          ]),
        const SizedBox(height: 12),
        FieldRow([
          AppTextField(controller: _limit, label: 'Uses per code', keyboardType: TextInputType.number, inputFormatters: [FilteringTextInputFormatter.digitsOnly]),
          InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: () async {
              final pick = await showCustomerPicker(context);
              if (pick != null) setState(() => _customer = pick.customer);
            },
            child: InputDecorator(
              decoration: const InputDecoration(labelText: 'Only for (optional)'),
              child: Text(_customer?.name ?? 'Anyone', overflow: TextOverflow.ellipsis),
            ),
          ),
        ]),
        const SizedBox(height: 12),
        if (_error != null) ErrorBox(_error!),
        AppButton('Create coupons', icon: Icons.add_rounded, loading: _busy, expand: true, onPressed: _generate),
        if (_made.isNotEmpty) ...[
          const SizedBox(height: 12),
          AppCard(
            color: c.successSoft,
            borderColor: Colors.transparent,
            child: Row(
              children: [
                Expanded(child: Text(_made.length == 1 ? _made.first : '${_made.length} codes created. First: ${_made.first}', style: const TextStyle(fontWeight: FontWeight.w800))),
                IconButton(
                  icon: const Icon(Icons.copy_rounded),
                  tooltip: 'Copy all',
                  onPressed: () async {
                    await Clipboard.setData(ClipboardData(text: _made.join('\n')));
                    if (context.mounted) showToast(context, 'Codes copied');
                  },
                ),
              ],
            ),
          ),
        ],
        const SizedBox(height: 16),
        const SectionHeader('Codes'),
        coupons.when(
          loading: () => const Padding(padding: EdgeInsets.all(20), child: Center(child: CircularProgressIndicator())),
          error: (e, _) => ErrorState(message: friendlyError(e), onRetry: () => ref.invalidate(couponsProvider(widget.promotion.id))),
          data: (list) {
            if (list.isEmpty) return const Padding(padding: EdgeInsets.all(12), child: Text('No codes yet.'));
            return Column(
              children: [
                for (final cp in list.take(60))
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(cp.code, style: const TextStyle(fontWeight: FontWeight.w800, letterSpacing: 0.6)),
                    subtitle: Text([
                      '${cp.uses}${cp.usageLimit == null ? '' : ' of ${cp.usageLimit}'} used',
                      if (cp.customerName != null) cp.customerName!,
                      if (cp.endsOn != null) 'until ${Fmt.date(cp.endsOn)}',
                    ].join('  |  ')),
                    trailing: Switch(
                      value: cp.isActive,
                      onChanged: (v) async {
                        final ok = await runAction(context, () => ref.read(marketingRepoProvider).setCouponActive(cp.id, v));
                        if (ok) ref.invalidate(couponsProvider(widget.promotion.id));
                      },
                    ),
                  ),
                if (list.length > 60) Padding(padding: const EdgeInsets.all(8), child: Text('Showing 60 of ${list.length}', style: context.text.bodySmall?.copyWith(color: c.textMuted))),
              ],
            );
          },
        ),
      ],
    );
  }
}
