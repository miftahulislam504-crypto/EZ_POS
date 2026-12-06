import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/data/common_data.dart';
import '../../core/errors.dart';
import '../../core/theme/app_colors.dart';
import '../../core/utils/format.dart';
import '../../core/widgets/buttons.dart';
import '../../core/widgets/feedback.dart';
import '../../core/widgets/inputs.dart';
import '../../core/widgets/layout.dart';
import '../../core/widgets/surfaces.dart';
import '../products/product_picker.dart';
import '../settings/settings_data.dart';
import 'commission_data.dart';

/// Rules that decide how much commission a sale earns. The most specific rule wins: a product, then a brand, then a category,
/// then all products. At the same level a rule for one person beats a rule for everyone.
class CommissionRulesPage extends ConsumerWidget {
  const CommissionRulesPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final value = ref.watch(commissionRulesProvider);
    final members = ref.watch(membersProvider).valueOrNull ?? const <Member>[];
    final categories = ref.watch(categoriesProvider).valueOrNull ?? const <Category>[];
    final brands = ref.watch(brandsProvider).valueOrNull ?? const <Brand>[];
    final c = context.colors;
    String target(CommissionRule r) => switch (r.scope) {
          'category' => categories.where((x) => x.id == r.scopeId).firstOrNull?.name ?? 'A category',
          'brand' => brands.where((x) => x.id == r.scopeId).firstOrNull?.name ?? 'A brand',
          'product' => 'One product',
          _ => 'All products',
        };
    return PageScaffold(
      title: 'Commission rules',
      subtitle: 'Who earns what on a sale',
      maxWidth: 820,
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _edit(context, ref, null),
        icon: const Icon(Icons.add_rounded),
        label: const Text('New rule'),
      ),
      body: AsyncBody<List<CommissionRule>>(
        value: value,
        onRetry: () => ref.invalidate(commissionRulesProvider),
        builder: (rules) {
          if (rules.isEmpty) {
            return EmptyState(
              icon: Icons.rule_rounded,
              title: 'No commission rules',
              message: 'Nobody earns commission until you add a rule.',
              actionLabel: 'Add a rule',
              onAction: () => _edit(context, ref, null),
            );
          }
          return ListView.builder(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 96),
            itemCount: rules.length,
            itemBuilder: (_, i) {
              final r = rules[i];
              final who = r.userId == null ? 'Everyone' : members.where((m) => m.userId == r.userId).firstOrNull?.name ?? 'One person';
              return Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: AppCard(
                  onTap: () => _edit(context, ref, r),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Expanded(child: Text(r.name, style: context.text.titleSmall?.copyWith(fontWeight: FontWeight.w800))),
                                if (!r.isActive) const StatusPill('Off', dense: true),
                              ],
                            ),
                            const SizedBox(height: 4),
                            Text('${Fmt.qty(r.ratePercent)}% ${r.basisLabel}', style: context.text.bodyMedium),
                            Text('${target(r)}  |  $who', style: context.text.bodySmall?.copyWith(color: c.textMuted)),
                          ],
                        ),
                      ),
                      Icon(Icons.chevron_right_rounded, color: c.textMuted),
                    ],
                  ),
                ),
              );
            },
          );
        },
      ),
    );
  }

  Future<void> _edit(BuildContext context, WidgetRef ref, CommissionRule? rule) async {
    final done = await showAppSheet<bool>(context, title: rule == null ? 'New commission rule' : 'Edit rule', builder: (ctx) => _RuleBody(rule: rule));
    if (done == true) ref.invalidate(commissionRulesProvider);
  }
}

class _RuleBody extends ConsumerStatefulWidget {
  const _RuleBody({this.rule});

  final CommissionRule? rule;

  @override
  ConsumerState<_RuleBody> createState() => _RuleBodyState();
}

class _RuleBodyState extends ConsumerState<_RuleBody> {
  late final _name = TextEditingController(text: widget.rule?.name ?? '');
  late final _rate = TextEditingController(text: widget.rule == null ? '' : Fmt.qty(widget.rule!.ratePercent));
  late String _scope = widget.rule?.scope ?? 'all';
  late String? _scopeId = widget.rule?.scopeId;
  late String? _userId = widget.rule?.userId;
  late String _basis = widget.rule?.basis ?? 'net_sales';
  late bool _active = widget.rule?.isActive ?? true;
  String? _productName;
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    _rate.dispose();
    super.dispose();
  }

  Future<void> _pickProduct() async {
    final p = await showProductPicker(context, title: 'Product for this rule');
    if (p != null) {
      setState(() {
        _scopeId = p.isVariant ? p.parentId : p.id;
        _productName = p.name;
      });
    }
  }

  Future<void> _save() async {
    final rate = Fmt.parse(_rate.text);
    if (_name.text.trim().isEmpty) {
      setState(() => _error = 'Give the rule a name.');
      return;
    }
    if (rate < 0 || rate > 100 || _rate.text.trim().isEmpty) {
      setState(() => _error = 'The rate is a percentage from 0 to 100.');
      return;
    }
    if (_scope != 'all' && _scopeId == null) {
      setState(() => _error = 'Choose what this rule is for.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await ref.read(commissionRepoProvider).saveRule({
        if (widget.rule != null) 'id': widget.rule!.id,
        'name': _name.text.trim(),
        'scope': _scope,
        'scope_id': _scope == 'all' ? null : _scopeId,
        'user_id': _userId,
        'basis': _basis,
        'rate_percent': rate,
        'is_active': _active,
      });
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

  Future<void> _delete() async {
    final ok = await confirmDialog(context, title: 'Delete this rule?', message: 'Sales already made keep the commission they earned.', confirmLabel: 'Delete');
    if (!ok) return;
    try {
      await ref.read(commissionRepoProvider).deleteRule(widget.rule!.id);
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) setState(() => _error = friendlyError(e));
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final members = (ref.watch(membersProvider).valueOrNull ?? const <Member>[]).where((m) => m.isActive).toList();
    final categories = ref.watch(categoriesProvider).valueOrNull ?? const <Category>[];
    final brands = ref.watch(brandsProvider).valueOrNull ?? const <Brand>[];
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            AppTextField(controller: _name, label: 'Rule name', hint: 'For example Phones 2 percent', textCapitalization: TextCapitalization.sentences),
            const SizedBox(height: 12),
            FieldRow([
              MoneyField(controller: _rate, label: 'Rate (%)', showSymbol: false),
              PickerField<String>(
                label: 'Earned on',
                value: _basis,
                options: const [PickerOption('net_sales', 'Net sales'), PickerOption('gross_profit', 'Gross profit')],
                onChanged: (v) => setState(() => _basis = v ?? 'net_sales'),
              ),
            ]),
            const SizedBox(height: 12),
            PickerField<String>(
              label: 'Applies to',
              value: _scope,
              options: const [PickerOption('all', 'All products'), PickerOption('category', 'A category'), PickerOption('brand', 'A brand'), PickerOption('product', 'One product')],
              onChanged: (v) => setState(() {
                _scope = v ?? 'all';
                _scopeId = null;
                _productName = null;
              }),
            ),
            if (_scope == 'category') ...[
              const SizedBox(height: 12),
              PickerField<String>(
                label: 'Category',
                value: _scopeId,
                searchable: true,
                options: [for (final cl in categoryLabels(categories)) PickerOption(cl.id, cl.label)],
                onChanged: (v) => setState(() => _scopeId = v),
              ),
            ],
            if (_scope == 'brand') ...[
              const SizedBox(height: 12),
              PickerField<String>(label: 'Brand', value: _scopeId, searchable: true, options: [for (final b in brands) PickerOption(b.id, b.name)], onChanged: (v) => setState(() => _scopeId = v)),
            ],
            if (_scope == 'product') ...[
              const SizedBox(height: 12),
              AppCard(
                onTap: _pickProduct,
                color: c.surfaceMuted,
                child: Row(
                  children: [
                    Icon(Icons.inventory_2_outlined, color: c.textMuted),
                    const SizedBox(width: 12),
                    Expanded(child: Text(_productName ?? (_scopeId == null ? 'Choose product' : 'Product chosen'), style: context.text.titleSmall?.copyWith(fontWeight: FontWeight.w700))),
                    Icon(Icons.chevron_right_rounded, color: c.textMuted),
                  ],
                ),
              ),
              const SizedBox(height: 4),
              Text('Choosing a variant applies the rule to every variant of that product.', style: context.text.bodySmall?.copyWith(color: c.textMuted)),
            ],
            const SizedBox(height: 12),
            PickerField<String>(
              label: 'Earned by',
              value: _userId ?? '',
              options: [const PickerOption('', 'Everyone'), for (final m in members) PickerOption(m.userId, m.name)],
              onChanged: (v) => setState(() => _userId = (v == null || v.isEmpty) ? null : v),
            ),
            SwitchListTile(contentPadding: EdgeInsets.zero, value: _active, onChanged: (v) => setState(() => _active = v), title: const Text('Rule is on', style: TextStyle(fontWeight: FontWeight.w700))),
            if (_error != null) Padding(padding: const EdgeInsets.only(bottom: 8), child: Text(_error!, style: TextStyle(color: c.danger))),
            AppButton('Save rule', expand: true, loading: _saving, onPressed: _save),
            if (widget.rule != null) ...[
              const SizedBox(height: 8),
              AppButton('Delete rule', expand: true, kind: ButtonKind.danger, onPressed: _delete),
            ],
          ],
        ),
      ),
    );
  }
}
