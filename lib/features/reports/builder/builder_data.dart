import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/data/providers.dart';
import '../../../core/export/report_export.dart';
import '../../../core/utils/json.dart';

class BuilderField {
  const BuilderField(this.key, this.label, {this.type = 'text'});

  final String key;
  final String label;

  /// text, number, money or percent
  final String type;

  ColType get colType => switch (type) {
        'money' => ColType.money,
        'number' => ColType.number,
        'percent' => ColType.percent,
        _ => ColType.text,
      };
}

class BuilderDataset {
  const BuilderDataset({required this.key, required this.label, required this.dated, required this.dims, required this.measures});

  final String key;
  final String label;
  final bool dated;
  final List<BuilderField> dims;
  final List<BuilderField> measures;

  factory BuilderDataset.fromJson(Map<String, dynamic> j) => BuilderDataset(
        key: j['dataset'] as String,
        label: j['label'] as String,
        dated: j['dated'] == true,
        dims: [for (final d in asRows(j['dims'])) BuilderField(d['key'] as String, d['label'] as String)],
        measures: [for (final m in asRows(j['measures'])) BuilderField(m['key'] as String, m['label'] as String, type: (m['type'] as String?) ?? 'number')],
      );
}

class BuilderFilter {
  const BuilderFilter({required this.dim, required this.op, required this.value});

  final String dim;

  /// eq, ne, contains or starts
  final String op;
  final String value;

  Map<String, dynamic> toJson() => {'dim': dim, 'op': op, 'value': value};

  static String opLabel(String op) => switch (op) {
        'eq' => 'is',
        'ne' => 'is not',
        'contains' => 'contains',
        'starts' => 'starts with',
        _ => op,
      };
}

/// The settings of a custom report. Dates are not kept, so each run uses the dates chosen on the screen.
class ReportDefinition {
  const ReportDefinition({required this.dataset, required this.dims, required this.measures, this.filters = const [], this.sortKey, this.sortDesc = true, this.limit = 500});

  final String dataset;
  final List<String> dims;
  final List<String> measures;
  final List<BuilderFilter> filters;
  final String? sortKey;
  final bool sortDesc;
  final int limit;

  Map<String, dynamic> toJson() => {
        'dataset': dataset,
        'dims': dims,
        'measures': measures,
        'filters': [for (final f in filters) f.toJson()],
        if (sortKey != null) 'sort': {'key': sortKey, 'dir': sortDesc ? 'desc' : 'asc'},
        'limit': limit,
      };

  factory ReportDefinition.fromJson(Map<String, dynamic> j) {
    final sort = j['sort'] is Map ? asMap(j['sort']) : const <String, dynamic>{};
    return ReportDefinition(
      dataset: (j['dataset'] as String?) ?? 'sales',
      dims: [for (final d in (j['dims'] as List? ?? const [])) d.toString()],
      measures: [for (final m in (j['measures'] as List? ?? const [])) m.toString()],
      filters: [
        for (final f in asRows(j['filters'])) BuilderFilter(dim: f['dim'] as String, op: (f['op'] as String?) ?? 'eq', value: (f['value'] as String?) ?? ''),
      ],
      sortKey: sort['key'] as String?,
      sortDesc: sort['dir'] != 'asc',
      limit: j['limit'] == null ? 500 : intOf(j['limit']),
    );
  }
}

class SavedReport {
  const SavedReport({required this.id, required this.name, required this.kind, required this.definition, required this.isShared, required this.isMine, this.updatedAt, this.lastRunAt});

  final String id;
  final String name;

  /// builder or standard
  final String kind;
  final ReportDefinition definition;
  final bool isShared;
  final bool isMine;
  final DateTime? updatedAt;
  final DateTime? lastRunAt;

  factory SavedReport.fromJson(Map<String, dynamic> j, String? myId) => SavedReport(
        id: j['id'] as String,
        name: j['name'] as String,
        kind: (j['kind'] as String?) ?? 'builder',
        definition: ReportDefinition.fromJson(j['definition'] is Map ? asMap(j['definition']) : const {}),
        isShared: j['is_shared'] == true,
        isMine: j['created_by'] == myId,
        updatedAt: parseDate(j['updated_at']),
        lastRunAt: parseDate(j['last_run_at']),
      );
}

class ReportSnapshotInfo {
  const ReportSnapshotInfo({required this.id, required this.title, required this.createdAt, this.periodFrom, this.periodTo});

  final String id;
  final String title;
  final DateTime createdAt;
  final DateTime? periodFrom;
  final DateTime? periodTo;

  factory ReportSnapshotInfo.fromJson(Map<String, dynamic> j) => ReportSnapshotInfo(
        id: j['id'] as String,
        title: j['title'] as String,
        createdAt: parseDate(j['created_at']) ?? DateTime.now(),
        periodFrom: parseDate(j['period_from']),
        periodTo: parseDate(j['period_to']),
      );
}

/// What a custom report returned: the table plus the settings that produced it.
class BuilderResult {
  const BuilderResult({required this.table, required this.columnsJson, required this.truncated, this.from, this.to});

  final ExportTable table;
  final List<Map<String, dynamic>> columnsJson;
  final bool truncated;
  final DateTime? from;
  final DateTime? to;

  static ExportTable tableFrom(String title, List<Map<String, dynamic>> columns, List<Map<String, dynamic>> rows, Map<String, dynamic>? totals, {String? subtitle}) {
    return ExportTable(
      title: title,
      subtitle: subtitle,
      columns: [
        for (final c in columns) ExportColumn(c['key'] as String, c['label'] as String, type: BuilderField(c['key'] as String, c['label'] as String, type: (c['type'] as String?) ?? 'text').colType),
      ],
      rows: rows,
      totals: totals == null || totals.isEmpty ? null : totals,
    );
  }

  factory BuilderResult.fromJson(Map<String, dynamic> j, {String? title}) {
    final cols = asRows(j['columns']);
    final totals = j['totals'] is Map ? asMap(j['totals']) : null;
    final from = parseDate(j['from']);
    final to = parseDate(j['to']);
    return BuilderResult(
      table: tableFrom(title ?? (j['title'] as String?) ?? 'Custom report', cols, asRows(j['rows']), totals),
      columnsJson: cols,
      truncated: j['truncated'] == true,
      from: from,
      to: to,
    );
  }
}

final builderCatalogProvider = FutureProvider.autoDispose<List<BuilderDataset>>((ref) async {
  final res = await ref.watch(supabaseProvider).rpc('report_builder_catalog');
  return [for (final r in asRows(res)) BuilderDataset.fromJson(r)];
});

final savedReportsProvider = FutureProvider.autoDispose<List<SavedReport>>((ref) async {
  final me = ref.watch(userIdProvider);
  final rows = await ref.watch(supabaseProvider).from('saved_reports').select().eq('kind', 'builder').order('updated_at', ascending: false);
  return [for (final r in rows) SavedReport.fromJson(r, me)];
});

final reportSnapshotsProvider = FutureProvider.autoDispose<List<ReportSnapshotInfo>>((ref) async {
  final rows = await ref.watch(supabaseProvider).from('saved_report_snapshots').select('id, title, period_from, period_to, created_at').order('created_at', ascending: false).limit(100);
  return [for (final r in rows) ReportSnapshotInfo.fromJson(r)];
});

final reportSnapshotProvider = FutureProvider.autoDispose.family<ExportTable, String>((ref, id) async {
  final j = await ref.watch(supabaseProvider).from('saved_report_snapshots').select().eq('id', id).single();
  final totals = j['totals'] is Map ? asMap(j['totals']) : null;
  final from = parseDate(j['period_from']);
  final to = parseDate(j['period_to']);
  return BuilderResult.tableFrom(
    j['title'] as String,
    asRows(j['columns']),
    asRows(j['rows']),
    totals,
    subtitle: from == null || to == null ? null : '${_d(from)} to ${_d(to)}',
  );
});

String _d(DateTime d) => '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

class ReportBuilderRepository {
  ReportBuilderRepository(this._ref);

  final Ref _ref;

  dynamic get _db => _ref.read(supabaseProvider);

  Future<BuilderResult> run(ReportDefinition d, {DateTime? from, DateTime? to, String? branchId, String? title}) async {
    final res = await _db.rpc('run_custom_report', params: {
      'p': {
        ...d.toJson(),
        if (from != null) 'from': _d(from),
        if (to != null) 'to': _d(to),
        if (branchId != null) 'branch_id': branchId,
      }
    });
    return BuilderResult.fromJson(asMap(res), title: title);
  }

  /// Runs a saved report again. The database remembers when it was last run.
  Future<BuilderResult> runSaved(SavedReport r, {DateTime? from, DateTime? to, String? branchId}) async {
    final res = await _db.rpc('run_saved_report', params: {
      'p_id': r.id,
      'p_overrides': {
        if (from != null) 'from': _d(from),
        if (to != null) 'to': _d(to),
        if (branchId != null) 'branch_id': branchId,
      }
    });
    return BuilderResult.fromJson(asMap(res), title: r.name);
  }

  Future<void> save({String? id, required String name, required ReportDefinition definition, required bool shared}) => _db.rpc('save_report', params: {
        'p': {if (id != null) 'id': id, 'name': name, 'definition': definition.toJson(), 'is_shared': shared}
      });

  Future<void> delete(String id) => _db.rpc('delete_saved_report', params: {'p_id': id});

  Future<void> saveSnapshot({String? savedReportId, required String title, DateTime? from, DateTime? to, required BuilderResult result}) => _db.rpc('save_report_snapshot', params: {
        'p': {
          if (savedReportId != null) 'saved_report_id': savedReportId,
          'title': title,
          if (from != null) 'period_from': _d(from),
          if (to != null) 'period_to': _d(to),
          'columns': result.columnsJson,
          'rows': result.table.rows,
          'totals': result.table.totals ?? const {},
        }
      });

  Future<void> deleteSnapshot(String id) => _db.rpc('delete_report_snapshot', params: {'p_id': id});
}

final reportBuilderRepoProvider = Provider<ReportBuilderRepository>(ReportBuilderRepository.new);
