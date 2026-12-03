import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/offline/offline_queue.dart';
import '../../core/theme/app_colors.dart';
import '../../core/utils/format.dart';
import '../../core/widgets/buttons.dart';
import '../../core/widgets/feedback.dart';
import '../../core/widgets/layout.dart';
import '../../core/widgets/surfaces.dart';

/// Everything saved on this device that has not reached the server yet.
class SyncPage extends ConsumerWidget {
  const SyncPage({super.key});

  Future<void> _discard(BuildContext context, WidgetRef ref, QueuedOp op) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Discard this ${op.kindLabel.toLowerCase()}?'),
        content: const Text('It was never recorded on the server. If you discard it, it is gone for good. Make sure the goods or money are accounted for another way.'),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Keep it')), TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Discard'))],
      ),
    );
    if (ok == true) await ref.read(offlineQueueProvider.notifier).discard(op.id);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final s = ref.watch(offlineQueueProvider);
    return PageScaffold(
      title: 'Saved on this device',
      subtitle: 'Sent automatically when you are online',
      maxWidth: 760,
      actions: [
        if (s.pending > 0) IconButton(tooltip: 'Send now', icon: s.syncing ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2.2)) : const Icon(Icons.sync_rounded), onPressed: s.syncing ? null : () => ref.read(offlineQueueProvider.notifier).sync()),
      ],
      body: s.ops.isEmpty
          ? const EmptyState(icon: Icons.cloud_done_outlined, title: 'Everything is sent', message: 'Sales and customer payments made without a connection will wait here until they reach the server.')
          : ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 40),
              children: [
                Text('Newest items go last. They are sent in the order they were made, and sending twice never records anything twice.', style: context.text.bodySmall?.copyWith(color: c.textMuted)),
                const SizedBox(height: 12),
                for (final op in s.ops)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: AppCard(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              IconBadge(op.kind == QueueKind.sale ? Icons.point_of_sale_rounded : Icons.payments_outlined, tone: op.failed ? Tone.danger : Tone.warning, size: 40),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(op.kindLabel, style: const TextStyle(fontWeight: FontWeight.w800)),
                                    Text('${Fmt.dateTime(op.createdAt)}  |  ${op.summary}', style: context.text.bodySmall?.copyWith(color: c.textMuted)),
                                  ],
                                ),
                              ),
                              MoneyText(op.amount, style: context.text.titleSmall?.copyWith(fontWeight: FontWeight.w800)),
                            ],
                          ),
                          const SizedBox(height: 8),
                          Row(children: [StatusPill(op.failed ? 'Needs attention' : 'Waiting', tone: op.failed ? Tone.danger : Tone.warning, dense: true), if (op.attempts > 0) Padding(padding: const EdgeInsets.only(left: 8), child: Text('${op.attempts} attempt(s)', style: context.text.labelSmall?.copyWith(color: c.textMuted)))]),
                          if ((op.error ?? '').isNotEmpty) Padding(padding: const EdgeInsets.only(top: 8), child: Text(op.error!, style: TextStyle(color: op.failed ? c.danger : c.textMuted, fontWeight: FontWeight.w600, fontSize: 13))),
                          if (op.failed)
                            Padding(
                              padding: const EdgeInsets.only(top: 10),
                              child: Row(
                                children: [
                                  Expanded(child: AppButton('Try again', icon: Icons.refresh_rounded, dense: true, onPressed: () => ref.read(offlineQueueProvider.notifier).retry(op.id))),
                                  const SizedBox(width: 10),
                                  Expanded(child: AppButton('Discard', icon: Icons.delete_outline_rounded, kind: ButtonKind.secondary, dense: true, onPressed: () => _discard(context, ref, op))),
                                ],
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
    );
  }
}
