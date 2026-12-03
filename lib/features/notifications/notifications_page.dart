import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/errors.dart';
import '../../core/theme/app_colors.dart';
import '../../core/utils/format.dart';
import '../../core/widgets/feedback.dart';
import '../../core/widgets/layout.dart';
import '../../core/widgets/surfaces.dart';
import 'notifications_data.dart';

/// Every alert for the signed-in person, newest first. Opening the page also checks for new stock, installment and supplier alerts.
class NotificationsPage extends ConsumerStatefulWidget {
  const NotificationsPage({super.key});

  @override
  ConsumerState<NotificationsPage> createState() => _NotificationsPageState();
}

class _NotificationsPageState extends ConsumerState<NotificationsPage> {
  bool _unreadOnly = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _refresh(quiet: true));
  }

  Future<void> _refresh({bool quiet = false}) async {
    try {
      await ref.read(notificationsRepoProvider).refreshAlerts();
    } catch (e) {
      if (!quiet && mounted) showToast(context, friendlyError(e), error: true);
    }
    ref.invalidate(notificationsProvider);
    ref.invalidate(unreadCountProvider);
  }

  Future<void> _markAll() async {
    try {
      await ref.read(notificationsRepoProvider).markRead();
      ref.invalidate(notificationsProvider);
      ref.invalidate(unreadCountProvider);
    } catch (e) {
      if (mounted) showToast(context, friendlyError(e), error: true);
    }
  }

  Future<void> _open(AppNotification n) async {
    if (!n.isRead) {
      try {
        await ref.read(notificationsRepoProvider).markRead([n.id]);
        ref.invalidate(notificationsProvider);
        ref.invalidate(unreadCountProvider);
      } catch (_) {}
    }
    final route = n.route;
    if (route != null && mounted) context.push(route);
  }

  static String _ago(DateTime t) {
    final d = DateTime.now().difference(t);
    if (d.inMinutes < 1) return 'Just now';
    if (d.inMinutes < 60) return '${d.inMinutes} min ago';
    if (d.inHours < 24) return '${d.inHours} h ago';
    if (d.inDays < 7) return '${d.inDays} d ago';
    return Fmt.date(t);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final value = ref.watch(notificationsProvider(_unreadOnly));
    final hasUnread = (ref.watch(unreadCountProvider).valueOrNull ?? 0) > 0;
    return PageScaffold(
      title: 'Notifications',
      maxWidth: 760,
      actions: [
        if (hasUnread) TextButton(onPressed: _markAll, child: const Text('Mark all read')),
        IconButton(tooltip: 'Check for new alerts', icon: const Icon(Icons.refresh_rounded), onPressed: () => _refresh()),
      ],
      body: RefreshIndicator(
        onRefresh: _refresh,
        child: AsyncBody<List<AppNotification>>(
          value: value,
          onRetry: () => ref.invalidate(notificationsProvider),
          builder: (items) => ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 40),
            physics: const AlwaysScrollableScrollPhysics(),
            children: [
              SegmentedButton<bool>(
                showSelectedIcon: false,
                segments: const [ButtonSegment(value: false, label: Text('All')), ButtonSegment(value: true, label: Text('Unread'))],
                selected: {_unreadOnly},
                onSelectionChanged: (v) => setState(() => _unreadOnly = v.first),
              ),
              const SizedBox(height: 14),
              if (items.isEmpty)
                EmptyState(
                  icon: Icons.notifications_none_rounded,
                  title: _unreadOnly ? 'You are all caught up' : 'No notifications yet',
                  message: 'Low stock, overdue installments, supplier bills and approvals will show up here.',
                )
              else
                for (final n in items)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: AppCard(
                      onTap: () => _open(n),
                      color: n.isRead ? null : c.primarySoft.withValues(alpha: 0.45),
                      padding: const EdgeInsets.all(14),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          IconBadge(
                            switch (n.severity) {
                              'critical' => Icons.priority_high_rounded,
                              'warning' => Icons.warning_amber_rounded,
                              _ => Icons.info_outline_rounded,
                            },
                            tone: switch (n.severity) {
                              'critical' => Tone.danger,
                              'warning' => Tone.warning,
                              _ => Tone.info,
                            },
                            size: 40,
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Expanded(child: Text(n.title, style: TextStyle(fontWeight: n.isRead ? FontWeight.w600 : FontWeight.w800))),
                                    if (!n.isRead) Container(width: 8, height: 8, decoration: BoxDecoration(color: c.primary, shape: BoxShape.circle)),
                                  ],
                                ),
                                if ((n.body ?? '').isNotEmpty) Padding(padding: const EdgeInsets.only(top: 2), child: Text(n.body!, style: context.text.bodySmall?.copyWith(color: c.textMuted))),
                                const SizedBox(height: 6),
                                Text(_ago(n.createdAt), style: context.text.labelSmall?.copyWith(color: c.textMuted)),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
            ],
          ),
        ),
      ),
    );
  }
}
