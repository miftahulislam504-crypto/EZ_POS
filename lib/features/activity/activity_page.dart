import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/errors.dart';
import '../../core/export/report_export.dart';
import '../../core/theme/app_colors.dart';
import '../../core/utils/format.dart';
import '../../core/widgets/date_range_bar.dart';
import '../../core/widgets/feedback.dart';
import '../../core/widgets/inputs.dart';
import '../../core/widgets/layout.dart';
import '../../core/widgets/report_view.dart';
import '../../core/widgets/surfaces.dart';
import 'activity_data.dart';

/// Who did what and when: sign-ins, sales, voids, discounts, payments, stock changes and exports.
class ActivityPageScreen extends ConsumerStatefulWidget {
  const ActivityPageScreen({super.key});

  @override
  ConsumerState<ActivityPageScreen> createState() => _ActivityPageScreenState();
}

class _ActivityPageScreenState extends ConsumerState<ActivityPageScreen> {
  DateRange _range = DateRange.of(RangePreset.last7);
  String? _userId;
  String? _group;
  String _search = '';
  final List<ActivityEntry> _rows = [];
  int _total = 0;
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load(reset: true);
  }

  Future<void> _load({bool reset = false}) async {
    if (reset) {
      setState(() {
        _loading = true;
        _error = null;
        _rows.clear();
      });
    }
    try {
      final page = await ref.read(activityRepoProvider).feed(from: _range.from, to: _range.to, userId: _userId, action: _group, search: _search, offset: reset ? 0 : _rows.length);
      if (!mounted) return;
      setState(() {
        _rows.addAll(page.rows);
        _total = page.total;
        _loading = false;
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = friendlyError(e);
        });
      }
    }
  }

  ExportTable get _table => ExportTable(
        title: 'Activity log',
        subtitle: '${Fmt.date(_range.from)} to ${Fmt.date(_range.to)}',
        columns: const [ExportColumn('when', 'When'), ExportColumn('who', 'Who'), ExportColumn('role', 'Role'), ExportColumn('what', 'What'), ExportColumn('details', 'Details')],
        rows: [
          for (final r in _rows)
            {'when': Fmt.dateTime(r.at), 'who': r.userName, 'role': r.role ?? '', 'what': r.label, 'details': r.details.isEmpty ? '' : jsonEncode(r.details)}
        ],
      );

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final people = ref.watch(activityFiltersProvider).valueOrNull?.users ?? const [];
    return PageScaffold(
      title: 'Activity log',
      subtitle: 'Who did what and when',
      maxWidth: 900,
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 40),
        children: [
          DateRangeBar(
            value: _range,
            onChanged: (r) {
              _range = r;
              _load(reset: true);
            },
          ),
          const SizedBox(height: 12),
          SearchField(hint: 'Search the log', onChanged: (v) {
            _search = v;
            _load(reset: true);
          }),
          const SizedBox(height: 12),
          FieldRow([
            PickerField<String>(
              label: 'Person',
              hint: 'Everyone',
              value: _userId,
              allowClear: true,
              searchable: true,
              options: [for (final u in people) PickerOption(u.id, u.name, subtitle: u.role)],
              onChanged: (v) {
                _userId = v;
                _load(reset: true);
              },
            ),
            PickerField<String>(
              label: 'What',
              hint: 'All activity',
              value: _group,
              allowClear: true,
              options: [for (final g in ActivityLabels.groups) PickerOption(g.$1, g.$2)],
              onChanged: (v) {
                _group = v;
                _load(reset: true);
              },
            ),
          ]),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(child: Text(_loading ? 'Loading' : '$_total entries', style: context.text.bodySmall?.copyWith(color: c.textMuted))),
              ExportBar(table: _rows.isEmpty ? null : _table),
            ],
          ),
          const SizedBox(height: 12),
          if (_loading)
            const ListSkeleton()
          else if (_error != null)
            ErrorState(message: _error!, onRetry: () => _load(reset: true))
          else if (_rows.isEmpty)
            const EmptyState(icon: Icons.history_rounded, title: 'Nothing recorded', message: 'No activity matches these filters.')
          else ...[
            for (final r in _rows)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: AppCard(
                  onTap: () => showAppSheet<void>(context, title: r.label, builder: (_) => _EntryDetail(entry: r)),
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                  child: Row(
                    children: [
                      Avatar(r.userName, size: 36),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(r.label, style: const TextStyle(fontWeight: FontWeight.w800)),
                            Text('${r.userName}${r.role == null ? '' : '  |  ${roleName(r.role!)}'}', style: context.text.bodySmall?.copyWith(color: c.textMuted)),
                          ],
                        ),
                      ),
                      Text(Fmt.dateTime(r.at), style: context.text.labelSmall?.copyWith(color: c.textMuted)),
                    ],
                  ),
                ),
              ),
            if (_rows.length < _total) LoadMoreFooter(onPressed: () => _load()),
          ],
        ],
      ),
    );
  }

  static String roleName(String role) => role.isEmpty ? role : role[0].toUpperCase() + role.substring(1).replaceAll('_', ' ');
}

class _EntryDetail extends StatelessWidget {
  const _EntryDetail({required this.entry});

  final ActivityEntry entry;

  static String _text(dynamic v) => v is Map || v is List ? jsonEncode(v) : '${v ?? ''}';

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        InfoRow('When', Fmt.dateTime(entry.at)),
        InfoRow('Who', entry.userName),
        if (entry.role != null) InfoRow('Role', _ActivityPageScreenState.roleName(entry.role!)),
        InfoRow('Action', entry.action),
        if (entry.entityType != null) InfoRow('Record', entry.entityType!),
        if (entry.details.isNotEmpty) ...[
          const SizedBox(height: 10),
          const Text('Details', style: TextStyle(fontWeight: FontWeight.w800)),
          const SizedBox(height: 4),
          for (final e in entry.details.entries) InfoRow(e.key.replaceAll('_', ' '), _text(e.value)),
        ],
      ],
    );
  }
}
