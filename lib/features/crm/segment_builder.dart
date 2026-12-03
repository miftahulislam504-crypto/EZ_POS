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
import 'campaign_form.dart';
import 'crm_data.dart';

Tone segmentTone(String? segment) => switch (segment) {
      'Champions' || 'Loyal' => Tone.success,
      'New or recent' => Tone.info,
      'At risk' || 'Needs attention' => Tone.warning,
      'Lost' || 'Hibernating' => Tone.danger,
      _ => Tone.neutral,
    };

/// One customer from a segment result: who they are and how they buy.
class CrmCustomerRow extends StatelessWidget {
  const CrmCustomerRow({super.key, required this.row, this.onTap});

  final Map<String, dynamic> row;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final due = dbl(row['due']);
    return AppCard(
      onTap: onTap ?? () => context.push('/customers/${row['customer_id']}'),
      child: Row(
        children: [
          Avatar(row['name'] as String, size: 42),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(row['name'] as String, style: const TextStyle(fontWeight: FontWeight.w800)),
                    if (row['segment'] != null) StatusPill(row['segment'] as String, tone: segmentTone(row['segment'] as String?), dense: true),
                  ],
                ),
                Text(
                  '${intOf(row['orders'])} orders  |  ${Fmt.money(dbl(row['spend']))}${row['last_purchase'] == null ? '' : '  |  last ${Fmt.date(parseDate(row['last_purchase']))}'}',
                  style: context.text.bodySmall?.copyWith(color: c.textMuted),
                ),
                if (due > 0.004) Text('Due ${Fmt.money(due)}', style: context.text.bodySmall?.copyWith(color: c.danger, fontWeight: FontWeight.w700)),
              ],
            ),
          ),
          Icon(Icons.chevron_right_rounded, color: c.textMuted),
        ],
      ),
    );
  }
}

/// Customers who match the rules, with the total spend and the actions that act on all of them.
Future<void> showSegmentResults(BuildContext context, {required String title, required SegmentRules rules}) {
  return showAppSheet<void>(context, title: title, maxWidth: 640, builder: (_) => _Results(rules: rules));
}

class _Results extends ConsumerStatefulWidget {
  const _Results({required this.rules});

  final SegmentRules rules;

  @override
  ConsumerState<_Results> createState() => _ResultsState();
}

class _ResultsState extends ConsumerState<_Results> {
  String _sort = 'spend';

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final user = ref.watch(currentUserProvider);
    final value = ref.watch(segmentCustomersProvider(SegmentQuery(rules: widget.rules, sort: _sort, limit: 100)));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ChipFilter<String>(
          options: const {'spend': 'Top spend', 'recent': 'Most recent', 'orders': 'Most orders', 'due': 'Highest due', 'points': 'Most points', 'name': 'Name'},
          value: _sort,
          onChanged: (v) => setState(() => _sort = v),
        ),
        const SizedBox(height: 10),
        AsyncBody<Map<String, dynamic>>(
          value: value,
          onRetry: () => ref.invalidate(segmentCustomersProvider),
          builder: (r) {
            final rows = asRows(r['rows']);
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                AppCard(
                  color: c.surfaceMuted,
                  child: Row(
                    children: [
                      Expanded(child: Fact('Customers', '${intOf(r['total'])}')),
                      Expanded(child: Fact('Total spend', Fmt.money(dbl(r['total_spend'])))),
                    ],
                  ),
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    if (user.can(Perm.crmManage) && intOf(r['total']) > 0)
                      AppButton('Tag everyone', icon: Icons.sell_outlined, dense: true, kind: ButtonKind.secondary, onPressed: () => tagEveryone(context, ref, widget.rules, intOf(r['total']))),
                    if (user.can(Perm.crmCampaigns) && intOf(r['total']) > 0)
                      AppButton('Send a campaign', icon: Icons.campaign_outlined, dense: true, onPressed: () {
                        Navigator.pop(context);
                        showCampaignForm(context, rules: widget.rules);
                      }),
                  ],
                ),
                const SizedBox(height: 10),
                if (rows.isEmpty)
                  const EmptyState(icon: Icons.groups_outlined, title: 'No customers match', message: 'Loosen one of the rules.')
                else
                  for (final row in rows)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: CrmCustomerRow(
                        row: row,
                        onTap: () {
                          Navigator.pop(context);
                          context.push('/customers/${row['customer_id']}');
                        },
                      ),
                    ),
                if (intOf(r['total']) > rows.length)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text('Showing the first ${rows.length} of ${intOf(r['total'])}.', textAlign: TextAlign.center, style: context.text.bodySmall?.copyWith(color: c.textMuted)),
                  ),
              ],
            );
          },
        ),
      ],
    );
  }
}

/// Asks for a tag and gives it to everyone who matches the rules.
Future<void> tagEveryone(BuildContext context, WidgetRef ref, SegmentRules rules, int count) async {
  final controller = TextEditingController();
  final tag = await showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text('Tag $count customers'),
      content: AppTextField(controller: controller, label: 'Tag', hint: 'For example eid-offer', autofocus: true),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(ctx, controller.text.trim()), child: const Text('Add tag')),
      ],
    ),
  );
  controller.dispose();
  if (tag == null || tag.isEmpty || !context.mounted) return;
  try {
    final n = await ref.read(crmRepoProvider).tagCustomers(rules, tag);
    ref.invalidate(crmTagsProvider);
    if (context.mounted) showToast(context, 'Tagged $n customers with "$tag"');
  } catch (e) {
    if (context.mounted) showToast(context, friendlyError(e), error: true);
  }
}

/// Builds a segment from rules. Shows who matches as the rules change; can save, tag, or send a campaign.
Future<void> showSegmentBuilder(BuildContext context, {SavedSegment? initial}) {
  return showAppSheet<void>(context, title: initial == null ? 'New segment' : 'Edit segment', maxWidth: 640, builder: (_) => _Builder(initial: initial));
}

class _Builder extends ConsumerStatefulWidget {
  const _Builder({this.initial});

  final SavedSegment? initial;

  @override
  ConsumerState<_Builder> createState() => _BuilderState();
}

class _BuilderState extends ConsumerState<_Builder> {
  late final SegmentRules _start = widget.initial?.rules ?? const SegmentRules();
  late final _name = TextEditingController(text: widget.initial?.name ?? '');
  late final _description = TextEditingController(text: widget.initial?.description ?? '');
  late final _minSpend = TextEditingController(text: _start.minSpend?.toString() ?? '');
  late final _maxSpend = TextEditingController(text: _start.maxSpend?.toString() ?? '');
  late final _minOrders = TextEditingController(text: _start.minOrders?.toString() ?? '');
  late final _maxOrders = TextEditingController(text: _start.maxOrders?.toString() ?? '');
  late final _inactive = TextEditingController(text: _start.inactiveDays?.toString() ?? '');
  late final _active = TextEditingController(text: _start.activeDays?.toString() ?? '');
  late final _minPoints = TextEditingController(text: _start.minPoints?.toString() ?? '');
  late final _minDue = TextEditingController(text: _start.minDue?.toString() ?? '');
  late final _search = TextEditingController(text: _start.search ?? '');
  late bool _never = _start.neverPurchased;
  late bool _hasDue = _start.hasDue;
  late bool _optIn = _start.optInOnly;
  late bool? _member = _start.hasMembership;
  late int? _birthMonth = _start.birthdayMonth;
  late final Set<String> _groups = {..._start.groups};
  late final Set<String> _tags = {..._start.tags};
  late final Set<String> _segments = {..._start.segments};
  bool _preview = false;
  bool _saving = false;
  String? _error;

  List<TextEditingController> get _all => [_name, _description, _minSpend, _maxSpend, _minOrders, _maxOrders, _inactive, _active, _minPoints, _minDue, _search];

  @override
  void dispose() {
    for (final c in _all) {
      c.dispose();
    }
    super.dispose();
  }

  double? _d(TextEditingController c) => c.text.trim().isEmpty ? null : Fmt.parse(c.text);
  int? _i(TextEditingController c) => c.text.trim().isEmpty ? null : int.tryParse(c.text.trim());

  SegmentRules get _rules => SegmentRules(
        minSpend: _d(_minSpend),
        maxSpend: _d(_maxSpend),
        minOrders: _i(_minOrders),
        maxOrders: _i(_maxOrders),
        inactiveDays: _i(_inactive),
        activeDays: _i(_active),
        neverPurchased: _never,
        groups: _groups.toList(),
        tags: _tags.toList(),
        hasMembership: _member,
        minPoints: _i(_minPoints),
        hasDue: _hasDue,
        minDue: _d(_minDue),
        birthdayMonth: _birthMonth,
        segments: _segments.toList(),
        optInOnly: _optIn,
        search: _search.text.trim().isEmpty ? null : _search.text.trim(),
      );

  Future<void> _save() async {
    final rules = _rules;
    if (_name.text.trim().isEmpty) return setState(() => _error = 'Enter a name for the segment.');
    if (rules.isEmpty) return setState(() => _error = 'Add at least one rule.');
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await ref.read(crmRepoProvider).saveSegment({
        if (widget.initial != null) 'id': widget.initial!.id,
        'name': _name.text.trim(),
        'description': _description.text.trim().isEmpty ? null : _description.text.trim(),
        'rules': rules.toJson(),
      });
      ref.invalidate(savedSegmentsProvider);
      if (mounted) {
        Navigator.pop(context);
        showToast(context, 'Segment saved');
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

  Widget _pair(String a, TextEditingController ca, String b, TextEditingController cb, {bool money = false}) {
    final formatters = <TextInputFormatter>[FilteringTextInputFormatter.allow(money ? RegExp(r'^\d*\.?\d{0,2}') : RegExp(r'^\d*'))];
    return Row(
      children: [
        Expanded(child: AppTextField(controller: ca, label: a, keyboardType: TextInputType.number, inputFormatters: formatters, onChanged: (_) => setState(() {}))),
        const SizedBox(width: 10),
        Expanded(child: AppTextField(controller: cb, label: b, keyboardType: TextInputType.number, inputFormatters: formatters, onChanged: (_) => setState(() {}))),
      ],
    );
  }

  Widget _chips(String title, Iterable<String> options, Set<String> selected, {Map<String, String>? labels}) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title, style: context.text.labelLarge?.copyWith(fontWeight: FontWeight.w800)),
        const SizedBox(height: 6),
        Wrap(spacing: 8, runSpacing: 6, children: [
          for (final o in options)
            FilterChip(
              label: Text(labels?[o] ?? o),
              selected: selected.contains(o),
              onSelected: (v) => setState(() => v ? selected.add(o) : selected.remove(o)),
            ),
        ]),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final user = ref.watch(currentUserProvider);
    final tags = ref.watch(crmTagsProvider).valueOrNull ?? const <String>[];
    final rules = _rules;
    const gap = SizedBox(height: 14);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (user.can(Perm.crmManage)) ...[
          AppTextField(controller: _name, label: 'Segment name', textCapitalization: TextCapitalization.sentences),
          const SizedBox(height: 10),
          AppTextField(controller: _description, label: 'Description (optional)', maxLines: 2),
          gap,
        ],
        Text('Spending', style: context.text.titleSmall?.copyWith(fontWeight: FontWeight.w800)),
        const SizedBox(height: 8),
        _pair('Spent at least', _minSpend, 'Spent at most', _maxSpend, money: true),
        const SizedBox(height: 10),
        _pair('At least orders', _minOrders, 'At most orders', _maxOrders),
        gap,
        Text('Recent activity', style: context.text.titleSmall?.copyWith(fontWeight: FontWeight.w800)),
        const SizedBox(height: 8),
        _pair('No purchase for days', _inactive, 'Bought within days', _active),
        SwitchListTile(contentPadding: EdgeInsets.zero, title: const Text('Never purchased'), value: _never, onChanged: (v) => setState(() => _never = v)),
        gap,
        Text('Account', style: context.text.titleSmall?.copyWith(fontWeight: FontWeight.w800)),
        const SizedBox(height: 8),
        SegmentedButton<int>(
          showSelectedIcon: false,
          segments: const [ButtonSegment(value: 0, label: Text('Any')), ButtonSegment(value: 1, label: Text('Member')), ButtonSegment(value: 2, label: Text('No plan'))],
          selected: {_member == null ? 0 : (_member! ? 1 : 2)},
          onSelectionChanged: (v) => setState(() => _member = v.first == 0 ? null : v.first == 1),
        ),
        const SizedBox(height: 10),
        _pair('At least points', _minPoints, 'Due at least', _minDue),
        SwitchListTile(contentPadding: EdgeInsets.zero, title: const Text('Has a due balance'), value: _hasDue, onChanged: (v) => setState(() => _hasDue = v)),
        SwitchListTile(contentPadding: EdgeInsets.zero, title: const Text('Agreed to marketing messages'), value: _optIn, onChanged: (v) => setState(() => _optIn = v)),
        PickerField<int>(
          label: 'Birthday month',
          value: _birthMonth,
          options: [
            for (var m = 1; m <= 12; m++) PickerOption(m, const ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'][m - 1]),
          ],
          allowClear: true,
          onChanged: (v) => setState(() => _birthMonth = v),
        ),
        gap,
        _chips('Customer group', crmGroupLabels.keys, _groups, labels: crmGroupLabels),
        gap,
        _chips('Buying pattern', crmRfmSegments, _segments),
        if (tags.isNotEmpty) ...[gap, _chips('Tags', tags, _tags)],
        gap,
        AppTextField(controller: _search, label: 'Name or phone contains', onChanged: (_) => setState(() {})),
        gap,
        if (rules.describe().isNotEmpty)
          Wrap(spacing: 6, runSpacing: 6, children: [for (final d in rules.describe()) StatusPill(d, tone: Tone.brand, dense: true)]),
        const SizedBox(height: 10),
        AppButton(
          _preview ? 'Hide matching customers' : 'Show matching customers',
          icon: Icons.groups_outlined,
          kind: ButtonKind.secondary,
          expand: true,
          onPressed: () => setState(() => _preview = !_preview),
        ),
        if (_preview)
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: AsyncBody<Map<String, dynamic>>(
              value: ref.watch(segmentCustomersProvider(SegmentQuery(rules: rules, limit: 6))),
              builder: (r) => Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  AppCard(
                    color: c.surfaceMuted,
                    child: Row(children: [
                      Expanded(child: Fact('Customers', '${intOf(r['total'])}')),
                      Expanded(child: Fact('Total spend', Fmt.money(dbl(r['total_spend'])))),
                    ]),
                  ),
                  const SizedBox(height: 8),
                  for (final row in asRows(r['rows'])) Padding(padding: const EdgeInsets.only(bottom: 6), child: CrmCustomerRow(row: row, onTap: () {})),
                  if (intOf(r['total']) > 6) Text('and ${intOf(r['total']) - 6} more', textAlign: TextAlign.center, style: context.text.bodySmall?.copyWith(color: c.textMuted)),
                ],
              ),
            ),
          ),
        const SizedBox(height: 14),
        if (_error != null) ErrorBox(_error!),
        Wrap(
          spacing: 10,
          runSpacing: 10,
          children: [
            if (user.can(Perm.crmManage)) AppButton('Save segment', icon: Icons.check_rounded, loading: _saving, onPressed: _save),
            if (user.can(Perm.crmManage) && !rules.isEmpty)
              AppButton('Tag everyone', icon: Icons.sell_outlined, kind: ButtonKind.secondary, onPressed: () async {
                final r = await ref.read(segmentCustomersProvider(SegmentQuery(rules: rules, limit: 1)).future);
                if (context.mounted) await tagEveryone(context, ref, rules, intOf(r['total']));
              }),
            if (user.can(Perm.crmCampaigns) && !rules.isEmpty)
              AppButton('Send a campaign', icon: Icons.campaign_outlined, kind: ButtonKind.secondary, onPressed: () {
                Navigator.pop(context);
                showCampaignForm(context, rules: rules);
              }),
          ],
        ),
      ],
    );
  }
}
