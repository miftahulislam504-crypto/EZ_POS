import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/data/providers.dart';
import '../../../core/errors.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/utils/format.dart';
import '../../../core/widgets/buttons.dart';
import '../../../core/widgets/date_range_bar.dart';
import '../../../core/widgets/feedback.dart';
import '../../../core/widgets/inputs.dart';
import '../../../core/widgets/layout.dart';
import '../../../core/widgets/report_view.dart';
import '../../../core/widgets/surfaces.dart';
import 'builder_data.dart';

/// Pick what to report on, how to group it and which numbers to show. Save the settings or keep a copy of the figures.
class ReportBuilderPage extends ConsumerStatefulWidget {
  const ReportBuilderPage({super.key, this.initial});

  /// A saved report to open. Its dates are chosen again each time it is run.
  final SavedReport? initial;

  @override
  ConsumerState<ReportBuilderPage> createState() => _ReportBuilderPageState();
}

class _ReportBuilderPageState extends ConsumerState<ReportBuilderPage> {
  SavedReport? _saved;
  String _dataset = 'sales';
  List<String> _dims = [];
  List<String> _measures = [];
  List<BuilderFilter> _filters = [];
  String? _sortKey;
  bool _sortDesc = true;
  int _limit = 500;
  DateRange _range = DateRange.of(RangePreset.last30);
  bool _dirty = false;
  bool _running = false;
  String? _error;
  BuilderResult? _result;
  DateTime? _resultFrom;
  DateTime? _resultTo;

  @override
  void initState() {
    super.initState();
    final s = widget.initial;
    if (s != null) {
      _saved = s;
      _dataset = s.definition.dataset;
      _dims = [...s.definition.dims];
      _measures = [...s.definition.measures];
      _filters = [...s.definition.filters];
      _sortKey = s.definition.sortKey;
      _sortDesc = s.definition.sortDesc;
      _limit = s.definition.limit;
    } else {
      _measures = const [];
    }
  }

  ReportDefinition get _definition => ReportDefinition(dataset: _dataset, dims: _dims, measures: _measures, filters: _filters, sortKey: _sortKey, sortDesc: _sortDesc, limit: _limit);

  void _touch(VoidCallback change) => setState(() {
        change();
        _dirty = true;
        _result = null;
        _error = null;
      });

  Future<void> _run(BuilderDataset ds) async {
    if (_measures.isEmpty) return setState(() => _error = 'Choose at least one number to show.');
    setState(() {
      _running = true;
      _error = null;
    });
    try {
      final repo = ref.read(reportBuilderRepoProvider);
      final branch = ref.read(reportBranchProvider);
      final from = ds.dated ? _range.from : null;
      final to = ds.dated ? _range.to : null;
      final res = (_saved != null && !_dirty)
          ? await repo.runSaved(_saved!, from: from, to: to, branchId: branch)
          : await repo.run(_definition, from: from, to: to, branchId: branch, title: _saved?.name ?? ds.label);
      if (mounted) {
        setState(() {
          _result = res;
          _resultFrom = from;
          _resultTo = to;
          _running = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _running = false;
          _error = friendlyError(e);
        });
      }
    }
  }

  Future<void> _saveReport() async {
    final user = ref.read(currentUserProvider);
    await showAppSheet<void>(
      context,
      title: _saved != null && _saved!.isMine ? 'Update saved report' : 'Save report',
      builder: (_) => _NameSheet(
        label: 'Report name',
        initial: _saved?.name ?? '',
        showShare: true,
        initialShared: _saved?.isShared ?? false,
        confirm: 'Save report',
        onSave: (name, shared) async {
          await ref.read(reportBuilderRepoProvider).save(id: _saved != null && (_saved!.isMine || user.role == 'owner') ? _saved!.id : null, name: name, definition: _definition, shared: shared);
          ref.invalidate(savedReportsProvider);
        },
        doneMessage: 'Report saved. Find it under Saved reports.',
      ),
    );
  }

  Future<void> _saveCopy() async {
    final r = _result;
    if (r == null) return;
    await showAppSheet<void>(
      context,
      title: 'Keep a copy of these figures',
      builder: (_) => _NameSheet(
        label: 'Title',
        initial: '${r.table.title} ${Fmt.date(DateTime.now())}',
        confirm: 'Save copy',
        helper: 'The figures stay exactly as they are now, even if the data changes later.',
        onSave: (name, _) async {
          await ref.read(reportBuilderRepoProvider).saveSnapshot(savedReportId: _saved?.id, title: name, from: _resultFrom, to: _resultTo, result: r);
          ref.invalidate(reportSnapshotsProvider);
        },
        doneMessage: 'Copy saved. Find it under Saved reports.',
      ),
    );
  }

  Future<void> _addFilter(BuilderDataset ds) async {
    final f = await showAppSheet<BuilderFilter>(context, title: 'Add a filter', builder: (_) => _FilterSheet(dims: ds.dims));
    if (f != null) _touch(() => _filters = [..._filters, f]);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final catalog = ref.watch(builderCatalogProvider);
    return PageScaffold(
      title: _saved?.name ?? 'Report builder',
      subtitle: _saved == null ? 'Build your own report' : 'Saved report',
      maxWidth: 920,
      actions: [IconButton(tooltip: 'Saved reports', icon: const Icon(Icons.bookmarks_outlined), onPressed: () => context.push('/reports/saved'))],
      body: catalog.when(
        loading: () => const ListSkeleton(),
        error: (e, _) => ErrorState(message: friendlyError(e), onRetry: () => ref.invalidate(builderCatalogProvider)),
        data: (datasets) {
          final ds = datasets.firstWhere((d) => d.key == _dataset, orElse: () => datasets.first);
          final sortOptions = <BuilderField>[
            for (final k in _dims) ...ds.dims.where((d) => d.key == k),
            for (final k in _measures) ...ds.measures.where((m) => m.key == k),
          ];
          final result = _result;
          return ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 60),
            children: [
              const SectionHeader('What to report on'),
              ChoiceBar<String>(
                options: [for (final d in datasets) (d.key, d.label)],
                value: ds.key,
                onChanged: (v) => _touch(() {
                  if (v == _dataset) return;
                  _dataset = v;
                  _dims = [];
                  _measures = [];
                  _filters = [];
                  _sortKey = null;
                  _saved = null;
                }),
              ),
              const SizedBox(height: 16),
              SectionHeader('Group by', subtitle: 'Up to three. Leave empty for one total row.', trailing: Text('${_dims.length} / 3', style: context.text.labelSmall?.copyWith(color: c.textMuted))),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final d in ds.dims)
                    FilterChip(
                      label: Text(d.label),
                      selected: _dims.contains(d.key),
                      onSelected: (on) => _touch(() {
                        if (on && _dims.length < 3) {
                          _dims = [..._dims, d.key];
                        } else if (!on) {
                          _dims = _dims.where((k) => k != d.key).toList();
                          if (_sortKey == d.key) _sortKey = null;
                        }
                      }),
                    ),
                ],
              ),
              const SizedBox(height: 16),
              SectionHeader('Numbers to show', subtitle: 'Choose at least one, up to eight.', trailing: Text('${_measures.length} / 8', style: context.text.labelSmall?.copyWith(color: c.textMuted))),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final m in ds.measures)
                    FilterChip(
                      label: Text(m.label),
                      selected: _measures.contains(m.key),
                      onSelected: (on) => _touch(() {
                        if (on && _measures.length < 8) {
                          _measures = [..._measures, m.key];
                        } else if (!on) {
                          _measures = _measures.where((k) => k != m.key).toList();
                          if (_sortKey == m.key) _sortKey = null;
                        }
                      }),
                    ),
                ],
              ),
              if (ds.dated) ...[
                const SizedBox(height: 16),
                const SectionHeader('Dates'),
                DateRangeBar(value: _range, onChanged: (r) => setState(() {
                      _range = r;
                      _result = null;
                    })),
              ],
              const SizedBox(height: 10),
              const BranchFilter(),
              const SizedBox(height: 16),
              SectionHeader('Filters', trailing: TextButton.icon(onPressed: _filters.length >= 5 ? null : () => _addFilter(ds), icon: const Icon(Icons.add_rounded, size: 18), label: const Text('Add'))),
              if (_filters.isEmpty)
                Text('No filters. Every row in the date range is included.', style: context.text.bodySmall?.copyWith(color: c.textMuted))
              else
                for (var i = 0; i < _filters.length; i++)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: AppCard(
                      padding: const EdgeInsets.fromLTRB(14, 4, 4, 4),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              '${ds.dims.where((d) => d.key == _filters[i].dim).map((d) => d.label).firstOrNull ?? _filters[i].dim} ${BuilderFilter.opLabel(_filters[i].op)} "${_filters[i].value}"',
                              style: const TextStyle(fontWeight: FontWeight.w700),
                            ),
                          ),
                          IconButton(icon: const Icon(Icons.close_rounded), tooltip: 'Remove', onPressed: () => _touch(() => _filters = [..._filters]..removeAt(i))),
                        ],
                      ),
                    ),
                  ),
              const SizedBox(height: 16),
              const SectionHeader('Order and size'),
              FieldRow([
                PickerField<String>(
                  label: 'Sort by',
                  hint: 'Biggest first number',
                  value: _sortKey,
                  allowClear: true,
                  options: [for (final f in sortOptions) PickerOption(f.key, f.label)],
                  onChanged: (v) => _touch(() => _sortKey = v),
                ),
                PickerField<int>(
                  label: 'Rows at most',
                  value: _limit,
                  options: const [PickerOption(100, '100'), PickerOption(500, '500'), PickerOption(1000, '1,000'), PickerOption(5000, '5,000')],
                  onChanged: (v) => _touch(() => _limit = v ?? 500),
                ),
              ]),
              if (_sortKey != null)
                SwitchListTile(contentPadding: EdgeInsets.zero, value: _sortDesc, onChanged: (v) => _touch(() => _sortDesc = v), title: const Text('Largest first', style: TextStyle(fontWeight: FontWeight.w700))),
              const SizedBox(height: 14),
              AppButton('Run report', icon: Icons.play_arrow_rounded, loading: _running, expand: true, onPressed: _measures.isEmpty ? null : () => _run(ds)),
              if (_error != null) Padding(padding: const EdgeInsets.only(top: 10), child: Text(_error!, style: TextStyle(color: c.danger, fontWeight: FontWeight.w600))),
              if (result != null) ...[
                const SizedBox(height: 22),
                Row(
                  children: [
                    Expanded(child: Text('${Fmt.whole(result.table.rows.length)} rows${result.from == null ? '' : '  |  ${Fmt.date(result.from)} to ${Fmt.date(result.to)}'}', style: context.text.bodySmall?.copyWith(color: c.textMuted))),
                  ],
                ),
                if (result.truncated)
                  Padding(padding: const EdgeInsets.only(top: 6), child: Text('Only the first ${Fmt.whole(_limit)} rows are shown. Raise the row limit or add a filter to see the rest.', style: TextStyle(color: c.warning, fontWeight: FontWeight.w600))),
                const SizedBox(height: 10),
                ExportBar(table: result.table),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    AppButton('Save report', icon: Icons.bookmark_add_outlined, kind: ButtonKind.secondary, dense: true, onPressed: _saveReport),
                    AppButton('Keep a copy', icon: Icons.inventory_outlined, kind: ButtonKind.secondary, dense: true, onPressed: _saveCopy),
                  ],
                ),
                const SizedBox(height: 12),
                ReportTable(table: result.table, emptyMessage: 'No rows match these settings.'),
              ],
            ],
          );
        },
      ),
    );
  }
}

class _FilterSheet extends StatefulWidget {
  const _FilterSheet({required this.dims});

  final List<BuilderField> dims;

  @override
  State<_FilterSheet> createState() => _FilterSheetState();
}

class _FilterSheetState extends State<_FilterSheet> {
  String? _dim;
  String _op = 'eq';
  final _value = TextEditingController();

  @override
  void dispose() {
    _value.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        PickerField<String>(label: 'Column', hint: 'Choose a column', value: _dim, options: [for (final d in widget.dims) PickerOption(d.key, d.label)], onChanged: (v) => setState(() => _dim = v)),
        const SizedBox(height: 14),
        PickerField<String>(
          label: 'Condition',
          value: _op,
          options: [for (final o in const ['eq', 'ne', 'contains', 'starts']) PickerOption(o, BuilderFilter.opLabel(o))],
          onChanged: (v) => setState(() => _op = v ?? 'eq'),
        ),
        const SizedBox(height: 14),
        AppTextField(controller: _value, label: 'Value', onChanged: (_) => setState(() {})),
        const SizedBox(height: 16),
        AppButton('Add filter', icon: Icons.check_rounded, expand: true, onPressed: _dim == null || _value.text.trim().isEmpty ? null : () => Navigator.pop(context, BuilderFilter(dim: _dim!, op: _op, value: _value.text.trim()))),
      ],
    );
  }
}

/// A small form that asks for a name (and optionally whether to share) and saves through a callback.
class _NameSheet extends StatefulWidget {
  const _NameSheet({required this.label, required this.initial, required this.confirm, required this.onSave, required this.doneMessage, this.showShare = false, this.initialShared = false, this.helper});

  final String label;
  final String initial;
  final String confirm;
  final String? helper;
  final bool showShare;
  final bool initialShared;
  final Future<void> Function(String name, bool shared) onSave;
  final String doneMessage;

  @override
  State<_NameSheet> createState() => _NameSheetState();
}

class _NameSheetState extends State<_NameSheet> {
  late final _name = TextEditingController(text: widget.initial);
  late bool _shared = widget.initialShared;
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_name.text.trim().isEmpty) return setState(() => _error = 'Enter a name.');
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.onSave(_name.text.trim(), _shared);
      if (mounted) {
        Navigator.pop(context);
        showToast(context, widget.doneMessage);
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
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AppTextField(controller: _name, label: widget.label, helper: widget.helper, autofocus: true),
        if (widget.showShare)
          SwitchListTile(contentPadding: EdgeInsets.zero, value: _shared, onChanged: (v) => setState(() => _shared = v), title: const Text('Share with the team', style: TextStyle(fontWeight: FontWeight.w700)), subtitle: const Text('Others can run it, only you can change it.')),
        if (_error != null) Padding(padding: const EdgeInsets.only(bottom: 10), child: Text(_error!, style: TextStyle(color: context.colors.danger, fontWeight: FontWeight.w600))),
        const SizedBox(height: 8),
        AppButton(widget.confirm, icon: Icons.check_rounded, loading: _saving, expand: true, onPressed: _save),
      ],
    );
  }
}
