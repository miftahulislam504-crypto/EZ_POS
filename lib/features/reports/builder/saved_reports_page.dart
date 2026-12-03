import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/errors.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/utils/format.dart';
import '../../../core/widgets/feedback.dart';
import '../../../core/widgets/layout.dart';
import '../../../core/widgets/report_view.dart';
import '../../../core/widgets/surfaces.dart';
import '../../../core/export/report_export.dart';
import 'builder_data.dart';

/// Reports saved from the builder, and copies of figures kept as they were on a day.
class SavedReportsPage extends ConsumerWidget {
  const SavedReportsPage({super.key});

  Future<bool> _confirm(BuildContext context, String title, String message, String action) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Text(message),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Keep')), TextButton(onPressed: () => Navigator.pop(ctx, true), child: Text(action))],
      ),
    );
    return ok == true;
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final saved = ref.watch(savedReportsProvider);
    final copies = ref.watch(reportSnapshotsProvider);
    return DefaultTabController(
      length: 2,
      child: PageScaffold(
        title: 'Saved reports',
        maxWidth: 820,
        bottom: const TabBar(tabs: [Tab(text: 'Reports'), Tab(text: 'Saved copies')]),
        floatingActionButton: FloatingActionButton.extended(onPressed: () => context.push('/reports/builder'), icon: const Icon(Icons.add_rounded), label: const Text('New report')),
        body: TabBarView(
          children: [
            AsyncBody<List<SavedReport>>(
              value: saved,
              onRetry: () => ref.invalidate(savedReportsProvider),
              builder: (items) {
                if (items.isEmpty) return const EmptyState(icon: Icons.bookmarks_outlined, title: 'No saved reports', message: 'Build a report, then press Save report to run it again any time with new dates.');
                return ListView(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 100),
                  children: [
                    for (final r in items)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: AppCard(
                          onTap: () => context.push('/reports/builder', extra: r),
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                          child: Row(
                            children: [
                              IconBadge(Icons.insights_rounded, tone: Tone.brand, size: 40),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(children: [Flexible(child: Text(r.name, style: const TextStyle(fontWeight: FontWeight.w800), overflow: TextOverflow.ellipsis)), if (r.isShared) const Padding(padding: EdgeInsets.only(left: 8), child: StatusPill('Shared', tone: Tone.info, dense: true))]),
                                    Text(r.lastRunAt == null ? 'Not run yet' : 'Last run ${Fmt.dateTime(r.lastRunAt)}', style: context.text.bodySmall?.copyWith(color: c.textMuted)),
                                  ],
                                ),
                              ),
                              if (r.isMine)
                                IconButton(
                                  tooltip: 'Delete',
                                  icon: const Icon(Icons.delete_outline_rounded),
                                  onPressed: () async {
                                    if (!await _confirm(context, 'Delete ${r.name}?', 'Copies you kept from it stay.', 'Delete')) return;
                                    try {
                                      await ref.read(reportBuilderRepoProvider).delete(r.id);
                                      ref.invalidate(savedReportsProvider);
                                    } catch (e) {
                                      if (context.mounted) showToast(context, friendlyError(e), error: true);
                                    }
                                  },
                                ),
                            ],
                          ),
                        ),
                      ),
                  ],
                );
              },
            ),
            AsyncBody<List<ReportSnapshotInfo>>(
              value: copies,
              onRetry: () => ref.invalidate(reportSnapshotsProvider),
              builder: (items) {
                if (items.isEmpty) return const EmptyState(icon: Icons.inventory_outlined, title: 'No saved copies', message: 'Run a report and press Keep a copy to store its figures exactly as they are today.');
                return ListView(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 100),
                  children: [
                    for (final s in items)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: AppCard(
                          onTap: () => context.push('/reports/saved/${s.id}'),
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                          child: Row(
                            children: [
                              IconBadge(Icons.inventory_outlined, tone: Tone.info, size: 40),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(s.title, style: const TextStyle(fontWeight: FontWeight.w800), overflow: TextOverflow.ellipsis),
                                    Text([if (s.periodFrom != null && s.periodTo != null) '${Fmt.date(s.periodFrom)} to ${Fmt.date(s.periodTo)}', 'Kept ${Fmt.date(s.createdAt)}'].join('  |  '), style: context.text.bodySmall?.copyWith(color: c.textMuted)),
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
          ],
        ),
      ),
    );
  }
}

/// A copy of a report as it was when it was kept.
class SnapshotPage extends ConsumerWidget {
  const SnapshotPage({super.key, required this.snapshotId});

  final String snapshotId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final value = ref.watch(reportSnapshotProvider(snapshotId));
    return PageScaffold(
      title: value.valueOrNull?.title ?? 'Saved copy',
      subtitle: value.valueOrNull?.subtitle,
      maxWidth: 1000,
      actions: [
        IconButton(
          tooltip: 'Delete this copy',
          icon: const Icon(Icons.delete_outline_rounded),
          onPressed: () async {
            final ok = await showDialog<bool>(
              context: context,
              builder: (ctx) => AlertDialog(
                title: const Text('Delete this copy?'),
                content: const Text('The saved figures will be removed. The report itself is not affected.'),
                actions: [TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Keep')), TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Delete'))],
              ),
            );
            if (ok != true) return;
            try {
              await ref.read(reportBuilderRepoProvider).deleteSnapshot(snapshotId);
              ref.invalidate(reportSnapshotsProvider);
              if (context.mounted) context.pop();
            } catch (e) {
              if (context.mounted) showToast(context, friendlyError(e), error: true);
            }
          },
        ),
      ],
      body: AsyncBody<ExportTable>(
        value: value,
        onRetry: () => ref.invalidate(reportSnapshotProvider(snapshotId)),
        builder: (t) => ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 40),
          children: [ExportBar(table: t), const SizedBox(height: 12), ReportTable(table: t)],
        ),
      ),
    );
  }
}
