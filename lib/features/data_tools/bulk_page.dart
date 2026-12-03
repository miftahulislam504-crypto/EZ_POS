import 'dart:convert';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/data/refresh.dart';
import '../../core/data/providers.dart';
import '../../core/errors.dart';
import '../../core/export/report_export.dart';
import '../../core/models/app_user.dart';
import '../../core/theme/app_colors.dart';
import '../../core/utils/csv_reader.dart';
import '../../core/utils/format.dart';
import '../../core/widgets/buttons.dart';
import '../../core/widgets/feedback.dart';
import '../../core/widgets/inputs.dart';
import '../../core/widgets/layout.dart';
import '../../core/widgets/surfaces.dart';
import 'bulk_data.dart';

/// Bulk import from CSV files and export of lists and all business data.
class BulkPage extends ConsumerWidget {
  const BulkPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final user = ref.watch(currentUserProvider);
    final canImport = user.can(Perm.bulkImport);
    final canExport = user.canAny([Perm.dataExport, Perm.bulkImport]);
    final tabs = <(String, Widget)>[
      if (canImport) ('Import', const _ImportTab()),
      if (canExport) ('Export', const _ExportTab()),
    ];
    if (tabs.isEmpty) {
      return const PageScaffold(title: 'Import and export', body: EmptyState(icon: Icons.lock_outline_rounded, title: 'Not available', message: 'Your role does not include importing or exporting data.'));
    }
    return DefaultTabController(
      length: tabs.length,
      child: PageScaffold(
        title: 'Import and export',
        subtitle: 'Move data in and out of EZ POS',
        maxWidth: 860,
        bottom: TabBar(tabs: [for (final t in tabs) Tab(text: t.$1)]),
        body: TabBarView(children: [for (final t in tabs) t.$2]),
      ),
    );
  }
}

class _ImportTab extends ConsumerStatefulWidget {
  const _ImportTab();

  @override
  ConsumerState<_ImportTab> createState() => _ImportTabState();
}

class _ImportTabState extends ConsumerState<_ImportTab> {
  ImportSpec _spec = productImport;
  String? _fileName;
  List<Map<String, String>> _rows = const [];
  List<String> _ignored = const [];
  List<String> _missing = const [];
  List<String> _mappedLabels = const [];
  bool _update = false;
  bool _busy = false;
  ImportResult? _result;
  String? _error;

  void _reset() {
    _fileName = null;
    _rows = const [];
    _ignored = const [];
    _missing = const [];
    _mappedLabels = const [];
    _result = null;
    _error = null;
  }

  Future<void> _downloadTemplate() async {
    try {
      await FilePicker.platform.saveFile(
        dialogTitle: 'Save the template',
        fileName: '${_spec.fileBase}.csv',
        bytes: Uint8List.fromList(utf8.encode(_spec.templateCsv())),
        type: FileType.custom,
        allowedExtensions: const ['csv'],
      );
    } catch (e) {
      if (mounted) showToast(context, friendlyError(e), error: true);
    }
  }

  Future<void> _pickFile() async {
    try {
      final picked = await FilePicker.platform.pickFiles(type: FileType.custom, allowedExtensions: const ['csv', 'txt'], withData: true);
      final file = picked?.files.single;
      if (file == null) return;
      final bytes = file.bytes;
      if (bytes == null) throw 'The file could not be read.';
      final text = utf8.decode(bytes, allowMalformed: true);
      final table = CsvReader.parse(text);
      if (table.length < 2) throw 'The file has no data rows. Row one must be the column names.';
      final header = _spec.readHeader(table.first);
      final rows = _spec.readRows(table, header.mapped);
      setState(() {
        _reset();
        _fileName = file.name;
        _rows = rows;
        _ignored = header.ignored;
        _missing = header.missing;
        _mappedLabels = [for (final k in header.mapped.values) _spec.columns.firstWhere((c) => c.key == k).label];
        if (rows.length > 5000) _error = 'This file has ${Fmt.whole(rows.length)} rows. Import up to 5,000 at a time, so split it into parts.';
      });
    } catch (e) {
      if (mounted) setState(() => _error = e is String ? e : friendlyError(e));
    }
  }

  Future<void> _run({required bool dry}) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final res = await ref.read(bulkRepoProvider).import(_spec, _rows, dryRun: dry, updateExisting: _update, fileName: _fileName);
      if (!dry) refreshAfterTransaction(ref);
      if (mounted) {
        setState(() {
          _result = res;
          _busy = false;
        });
        if (!dry) showToast(context, '${res.ok} row(s) imported');
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = friendlyError(e);
        });
      }
    }
  }

  Future<void> _saveErrors() async {
    final r = _result;
    if (r == null) return;
    final b = StringBuffer('\uFEFFrow,problem\r\n');
    for (final e in r.errors) {
      b.write('${e.row},"${e.message.replaceAll('"', '""')}"\r\n');
    }
    await FilePicker.platform.saveFile(dialogTitle: 'Save the problem list', fileName: '${_spec.kind.name}_import_problems.csv', bytes: Uint8List.fromList(utf8.encode(b.toString())), type: FileType.custom, allowedExtensions: const ['csv']);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final ready = _rows.isNotEmpty && _missing.isEmpty && _rows.length <= 5000;
    final result = _result;
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 40),
      children: [
        const SectionHeader('1. What do you want to import?'),
        SegmentedButton<ImportKind>(
          showSelectedIcon: false,
          segments: [for (final s in importSpecs) ButtonSegment(value: s.kind, label: Text(s.title))],
          selected: {_spec.kind},
          onSelectionChanged: (v) => setState(() {
            _spec = importSpecs.firstWhere((s) => s.kind == v.first);
            _update = false;
            _reset();
          }),
        ),
        const SizedBox(height: 10),
        Text(_spec.description, style: context.text.bodySmall?.copyWith(color: c.textMuted)),
        const SizedBox(height: 8),
        Align(alignment: Alignment.centerLeft, child: TextButton.icon(onPressed: _downloadTemplate, icon: const Icon(Icons.download_rounded, size: 18), label: const Text('Download a template file'))),
        const SizedBox(height: 8),
        const SectionHeader('2. Choose your file', subtitle: 'A CSV file with the column names in row one. From Excel use Save as, CSV UTF-8.'),
        AppButton(_fileName == null ? 'Choose CSV file' : 'Choose a different file', icon: Icons.upload_file_rounded, kind: ButtonKind.secondary, expand: true, onPressed: _busy ? null : _pickFile),
        if (_error != null) Padding(padding: const EdgeInsets.only(top: 10), child: Text(_error!, style: TextStyle(color: c.danger, fontWeight: FontWeight.w600))),
        if (_fileName != null) ...[
          const SizedBox(height: 14),
          AppCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(children: [Icon(Icons.description_outlined, color: c.primary), const SizedBox(width: 10), Expanded(child: Text(_fileName!, style: const TextStyle(fontWeight: FontWeight.w800))), Text('${Fmt.whole(_rows.length)} rows', style: context.text.bodySmall?.copyWith(color: c.textMuted))]),
                const SizedBox(height: 10),
                if (_mappedLabels.isNotEmpty) Text('Columns found: ${_mappedLabels.join(', ')}', style: context.text.bodySmall),
                if (_ignored.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 6), child: Text('Ignored columns: ${_ignored.join(', ')}', style: context.text.bodySmall?.copyWith(color: c.textMuted))),
                if (_missing.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 6), child: Text('This column is missing: ${_missing.join(', ')}', style: TextStyle(color: c.danger, fontWeight: FontWeight.w700))),
              ],
            ),
          ),
        ],
        if (ready) ...[
          const SizedBox(height: 18),
          const SectionHeader('3. Check, then import'),
          if (_spec.supportsUpdate)
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              value: _update,
              onChanged: (v) => setState(() => _update = v),
              title: const Text('Update existing records', style: TextStyle(fontWeight: FontWeight.w700)),
              subtitle: const Text('Rows that match something you already have change only the cells that are filled in. Otherwise they are reported as problems.'),
            ),
          Row(
            children: [
              Expanded(child: AppButton('Check the file', icon: Icons.fact_check_outlined, kind: ButtonKind.secondary, loading: _busy, onPressed: () => _run(dry: true))),
              const SizedBox(width: 10),
              Expanded(child: AppButton('Import', icon: Icons.check_rounded, loading: _busy, onPressed: () => _run(dry: false))),
            ],
          ),
          const SizedBox(height: 6),
          Text('Checking changes nothing. It shows what would happen row by row.', style: context.text.bodySmall?.copyWith(color: c.textMuted)),
        ],
        if (result != null) ...[
          const SizedBox(height: 18),
          SectionHeader(result.dryRun ? 'Check result' : 'Import result'),
          AppCard(
            color: result.errors.isEmpty ? c.successSoft : c.warningSoft,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  result.dryRun ? '${Fmt.whole(result.ok)} of ${Fmt.whole(result.total)} rows are ready to import.' : '${Fmt.whole(result.ok)} of ${Fmt.whole(result.total)} rows were imported.',
                  style: const TextStyle(fontWeight: FontWeight.w800),
                ),
                const SizedBox(height: 4),
                Text('${Fmt.whole(result.created)} new, ${Fmt.whole(result.updated)} updated, ${Fmt.whole(result.errors.length)} with problems.', style: context.text.bodySmall),
                if (result.dryRun && result.errors.isEmpty) const Padding(padding: EdgeInsets.only(top: 6), child: Text('Nothing was changed. Press Import to bring the data in.')),
              ],
            ),
          ),
          if (result.errors.isNotEmpty) ...[
            const SizedBox(height: 10),
            Row(
              children: [
                const Expanded(child: Text('Rows with problems', style: TextStyle(fontWeight: FontWeight.w800))),
                TextButton.icon(onPressed: _saveErrors, icon: const Icon(Icons.download_rounded, size: 18), label: const Text('Save list')),
              ],
            ),
            for (final e in result.errors.take(100))
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: AppCard(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SizedBox(width: 64, child: Text('Row ${e.row}', style: const TextStyle(fontWeight: FontWeight.w800))),
                      Expanded(child: Text(e.message, style: context.text.bodySmall)),
                    ],
                  ),
                ),
              ),
            if (result.errors.length > 100) Text('Showing the first 100. Save the list to see them all.', style: context.text.bodySmall?.copyWith(color: c.textMuted)),
          ],
        ],
      ],
    );
  }
}

class _ExportTab extends ConsumerStatefulWidget {
  const _ExportTab();

  @override
  ConsumerState<_ExportTab> createState() => _ExportTabState();
}

class _ExportTabState extends ConsumerState<_ExportTab> {
  String? _busyKey;
  String _progress = '';
  String _table = 'sales';

  Future<void> _list(ImportKind kind, ExportFormat format) async {
    setState(() => _busyKey = kind.name);
    try {
      final t = await ref.read(bulkRepoProvider).exportList(kind);
      if (!mounted) return;
      if (t.rows.isEmpty) {
        showToast(context, 'There is nothing to export yet', error: true);
      } else {
        await runExport(context, ref, t, format);
      }
    } catch (e) {
      if (mounted) showToast(context, friendlyError(e), error: true);
    } finally {
      if (mounted) setState(() => _busyKey = null);
    }
  }

  Future<void> _whole(ExportFormat format) async {
    setState(() {
      _busyKey = 'table';
      _progress = 'Reading';
    });
    try {
      final t = await ref.read(bulkRepoProvider).exportWholeTable(_table, onProgress: (d, total) {
        if (mounted) setState(() => _progress = 'Read ${Fmt.whole(d)} of ${Fmt.whole(total)} rows');
      });
      if (!mounted) return;
      if (t.rows.isEmpty) {
        showToast(context, 'This table has no rows', error: true);
      } else {
        await runExport(context, ref, t, format);
      }
    } catch (e) {
      if (mounted) showToast(context, friendlyError(e), error: true);
    } finally {
      if (mounted) setState(() => _busyKey = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final lists = <(ImportKind, String, IconData)>[
      (ImportKind.products, 'Products', Icons.inventory_2_outlined),
      (ImportKind.customers, 'Customers', Icons.people_alt_outlined),
      (ImportKind.suppliers, 'Suppliers', Icons.local_shipping_outlined),
    ];
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 40),
      children: [
        const SectionHeader('Lists', subtitle: 'Opens in Excel. Products come back in the same layout the importer reads.'),
        for (final l in lists)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: AppCard(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              child: Row(
                children: [
                  IconBadge(l.$3, tone: Tone.brand, size: 40),
                  const SizedBox(width: 12),
                  Expanded(child: Text(l.$2, style: const TextStyle(fontWeight: FontWeight.w800))),
                  if (_busyKey == l.$1.name)
                    const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.4))
                  else ...[
                    AppButton('Excel', kind: ButtonKind.secondary, dense: true, onPressed: _busyKey != null ? null : () => _list(l.$1, ExportFormat.excel)),
                    const SizedBox(width: 8),
                    AppButton('CSV', kind: ButtonKind.secondary, dense: true, onPressed: _busyKey != null ? null : () => _list(l.$1, ExportFormat.csv)),
                  ],
                ],
              ),
            ),
          ),
        if (ref.watch(currentUserProvider).can(Perm.dataExport)) ...[
          const SizedBox(height: 14),
          const SectionHeader('Full data export', subtitle: 'One table at a time. Use this for a backup or to move to other software.'),
          AppCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                PickerField<String>(
                  label: 'Table',
                  value: _table,
                  searchable: true,
                  options: [for (final t in exportableTables) PickerOption(t.$1, t.$2)],
                  onChanged: (v) => setState(() => _table = v ?? _table),
                ),
                const SizedBox(height: 12),
                if (_busyKey == 'table')
                  Row(children: [const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2.4)), const SizedBox(width: 12), Text(_progress, style: context.text.bodySmall?.copyWith(color: c.textMuted))])
                else
                  Row(
                    children: [
                      Expanded(child: AppButton('Save as CSV', icon: Icons.description_outlined, onPressed: _busyKey != null ? null : () => _whole(ExportFormat.csv))),
                      const SizedBox(width: 10),
                      Expanded(child: AppButton('Save as Excel', icon: Icons.grid_on_rounded, kind: ButtonKind.secondary, onPressed: _busyKey != null ? null : () => _whole(ExportFormat.excel))),
                    ],
                  ),
                const SizedBox(height: 8),
                Text('Every export is recorded in the activity log. National ID numbers are left out unless you may see customer documents.', style: context.text.bodySmall?.copyWith(color: c.textMuted)),
              ],
            ),
          ),
        ],
      ],
    );
  }
}
