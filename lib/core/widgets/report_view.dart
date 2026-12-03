import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/providers.dart';
import '../export/report_export.dart';
import '../models/app_user.dart';
import '../theme/app_colors.dart';
import '../utils/format.dart';
import 'buttons.dart';
import 'feedback.dart';
import 'surfaces.dart';

/// One figure above a report.
class SummaryItem {
  const SummaryItem(this.label, this.value, {this.type = ColType.money, this.tone = Tone.neutral});
  final String label;
  final dynamic value;
  final ColType type;
  final Tone tone;
}

Color toneColor(BuildContext context, Tone tone) {
  final c = context.colors;
  return switch (tone) {
    Tone.success => c.success,
    Tone.warning => c.warning,
    Tone.danger => c.danger,
    Tone.info => c.info,
    Tone.brand => c.primary,
    Tone.neutral => c.text,
  };
}

/// A wrapping strip of figures. On a phone two sit side by side.
class SummaryStrip extends StatelessWidget {
  const SummaryStrip(this.items, {super.key});
  final List<SummaryItem> items;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return LayoutBuilder(builder: (context, box) {
      final perRow = box.maxWidth >= 900 ? 4 : (box.maxWidth >= 560 ? 3 : 2);
      final w = (box.maxWidth - (perRow - 1) * 10) / perRow;
      return Wrap(
        spacing: 10,
        runSpacing: 10,
        children: [
          for (final i in items)
            SizedBox(
              width: w,
              child: AppCard(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(i.label, style: context.text.labelMedium?.copyWith(color: c.textMuted)),
                    const SizedBox(height: 6),
                    Text(
                      i.type == ColType.money ? Fmt.money(asNum(i.value)) : cellText(ExportColumn('v', i.label, type: i.type), i.value),
                      style: context.text.titleMedium?.copyWith(fontWeight: FontWeight.w800, color: toneColor(context, i.tone)),
                    ),
                  ],
                ),
              ),
            ),
        ],
      );
    });
  }
}

/// Rows and columns in a horizontally scrolling table with an optional totals row.
class ReportTable extends StatelessWidget {
  const ReportTable({super.key, required this.table, this.emptyMessage = 'Nothing to show for this period.', this.onRowTap});
  final ExportTable table;
  final String emptyMessage;
  final void Function(Map<String, dynamic> row)? onRowTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    if (table.rows.isEmpty) {
      return EmptyState(icon: Icons.table_rows_outlined, title: 'No data', message: emptyMessage);
    }
    final bold = context.text.bodyMedium?.copyWith(fontWeight: FontWeight.w800);
    DataCell cellFor(ExportColumn col, dynamic v, {bool strong = false}) => DataCell(
          Text(cellText(col, v), style: strong ? bold : context.text.bodyMedium),
        );
    var first = true;
    return AppCard(
      padding: EdgeInsets.zero,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: ConstrainedBox(
          constraints: BoxConstraints(minWidth: MediaQuery.sizeOf(context).width - 32),
          child: DataTable(
            headingRowHeight: 42,
            dataRowMinHeight: 40,
            dataRowMaxHeight: 56,
            columnSpacing: 22,
            horizontalMargin: 14,
            headingTextStyle: context.text.labelMedium?.copyWith(color: c.textMuted, fontWeight: FontWeight.w800),
            columns: [
              for (final col in table.columns) DataColumn(label: Text(col.label), numeric: col.numeric),
            ],
            rows: [
              for (final r in table.rows)
                DataRow(
                  onSelectChanged: onRowTap == null ? null : (_) => onRowTap!(r),
                  cells: [for (final col in table.columns) cellFor(col, r[col.key])],
                ),
              if (table.totals != null)
                DataRow(
                  color: WidgetStatePropertyAll(c.surfaceMuted),
                  cells: [
                    for (final col in table.columns)
                      () {
                        if (first && !col.numeric) {
                          first = false;
                          return DataCell(Text('Total', style: bold));
                        }
                        first = false;
                        return cellFor(col, table.totals![col.key], strong: true);
                      }(),
                  ],
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// PDF, Excel, CSV and print for the report on screen. Hidden for people without the export permission.
class ExportBar extends ConsumerWidget {
  const ExportBar({super.key, required this.table});
  final ExportTable? table;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final user = ref.watch(currentUserProvider);
    if (!user.can(Perm.reportsExport) && !user.can(Perm.dataExport)) return const SizedBox.shrink();
    final t = table;
    final enabled = t != null && t.rows.isNotEmpty;
    Widget b(String label, IconData icon, ExportFormat f) => AppButton(
          label,
          icon: icon,
          kind: ButtonKind.secondary,
          dense: true,
          onPressed: enabled ? () => runExport(context, ref, t, f) : null,
        );
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        b('PDF', Icons.picture_as_pdf_outlined, ExportFormat.pdf),
        b('Excel', Icons.grid_on_rounded, ExportFormat.excel),
        b('CSV', Icons.description_outlined, ExportFormat.csv),
        b('Print', Icons.print_outlined, ExportFormat.print),
      ],
    );
  }
}

/// Chips for choosing how a report is grouped.
class ChoiceBar<T> extends StatelessWidget {
  const ChoiceBar({super.key, required this.options, required this.value, required this.onChanged});
  final List<(T, String)> options;
  final T value;
  final ValueChanged<T> onChanged;

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          for (final o in options)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: ChoiceChip(label: Text(o.$2), selected: o.$1 == value, onSelected: (_) => onChanged(o.$1)),
            ),
        ],
      ),
    );
  }
}

/// All branches or one. Restricted users do not see it, the server holds them to their own branch.
class BranchFilter extends ConsumerWidget {
  const BranchFilter({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final user = ref.watch(currentUserProvider);
    if (user.branchRestricted) return const SizedBox.shrink();
    final locations = ref.watch(locationsProvider).valueOrNull ?? const [];
    if (locations.length < 2) return const SizedBox.shrink();
    final selected = ref.watch(reportBranchProvider);
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: ChoiceChip(label: const Text('All locations'), selected: selected == null, onSelected: (_) => ref.read(reportBranchProvider.notifier).state = null),
          ),
          for (final l in locations)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: ChoiceChip(label: Text(l.name), selected: selected == l.id, onSelected: (_) => ref.read(reportBranchProvider.notifier).state = l.id),
            ),
        ],
      ),
    );
  }
}
