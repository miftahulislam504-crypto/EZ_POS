import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/data/refresh.dart';
import '../../core/offline/offline_queue.dart';
import '../../core/theme/app_colors.dart';
import '../../core/widgets/feedback.dart';

/// A thin bar that appears only when something made without a connection is waiting, sending or needs attention.
class OfflineBanner extends ConsumerWidget {
  const OfflineBanner({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.listen<int>(offlineQueueProvider.select((s) => s.syncedTotal), (prev, next) {
      if (next > (prev ?? 0)) {
        refreshAfterTransaction(ref);
        showToast(context, '${next - (prev ?? 0)} saved item(s) sent to the server');
      }
    });
    final s = ref.watch(offlineQueueProvider);
    if (s.ops.isEmpty) return const SizedBox.shrink();
    final c = context.colors;
    final attention = s.needAttention > 0;
    final label = s.syncing
        ? 'Sending ${s.pending} saved item(s)'
        : attention
            ? '${s.needAttention} item(s) need your attention${s.pending > 0 ? ', ${s.pending} waiting' : ''}'
            : '${s.pending} item(s) saved on this device, waiting for a connection';
    return Material(
      color: attention ? c.dangerSoft : c.warningSoft,
      child: InkWell(
        onTap: () => context.push('/sync'),
        child: SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            child: Row(
              children: [
                if (s.syncing)
                  const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2.2))
                else
                  Icon(attention ? Icons.error_outline_rounded : Icons.cloud_off_rounded, size: 20, color: attention ? c.danger : c.warning),
                const SizedBox(width: 10),
                Expanded(child: Text(label, style: TextStyle(color: c.text, fontWeight: FontWeight.w700, fontSize: 13))),
                Icon(Icons.chevron_right_rounded, color: c.textMuted),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
