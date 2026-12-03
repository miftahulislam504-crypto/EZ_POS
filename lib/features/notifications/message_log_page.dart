import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/data/providers.dart';
import '../../core/errors.dart';
import '../../core/models/app_user.dart';
import '../../core/theme/app_colors.dart';
import '../../core/utils/format.dart';
import '../../core/widgets/buttons.dart';
import '../../core/widgets/feedback.dart';
import '../../core/widgets/layout.dart';
import '../../core/widgets/surfaces.dart';
import 'notifications_data.dart';

/// Every message queued for customers, with its delivery status. Failed messages can be retried.
class MessageLogPage extends ConsumerWidget {
  const MessageLogPage({super.key});

  Future<void> _queue(BuildContext context, WidgetRef ref, Future<int> Function() run, String what) async {
    try {
      final n = await run();
      ref.invalidate(outboxProvider);
      ref.invalidate(outboxSummaryProvider);
      if (context.mounted) showToast(context, n == 0 ? 'Nothing to send for $what right now' : '$n message(s) queued for $what');
    } catch (e) {
      if (context.mounted) showToast(context, friendlyError(e), error: true);
    }
  }

  static (String, Tone) _status(String s) => switch (s) {
        'queued' => ('Waiting', Tone.info),
        'sending' => ('Sending', Tone.info),
        'sent' => ('Sent', Tone.success),
        'delivered' => ('Delivered', Tone.success),
        'failed' => ('Failed', Tone.danger),
        'skipped' => ('Skipped', Tone.warning),
        'cancelled' => ('Cancelled', Tone.neutral),
        _ => (s, Tone.neutral),
      };

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final user = ref.watch(currentUserProvider);
    final filter = ref.watch(outboxFilterProvider);
    final summary = ref.watch(outboxSummaryProvider).valueOrNull ?? const OutboxSummary();
    final value = ref.watch(outboxProvider);
    final repo = ref.read(notificationsRepoProvider);

    Widget stat(String label, int n, Tone tone) => Expanded(
          child: AppCard(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label, style: context.text.labelSmall?.copyWith(color: c.textMuted, fontWeight: FontWeight.w700)),
                const SizedBox(height: 4),
                Text('$n', style: context.text.headlineSmall?.copyWith(fontWeight: FontWeight.w800, color: tone == Tone.danger && n > 0 ? c.danger : null)),
              ],
            ),
          ),
        );

    return PageScaffold(
      title: 'Message log',
      subtitle: 'Reminders and receipts sent to customers',
      maxWidth: 820,
      actions: [
        PopupMenuButton<String>(
          tooltip: 'Queue messages',
          icon: const Icon(Icons.send_outlined),
          onSelected: (v) {
            if (v == 'installments') _queue(context, ref, repo.queueInstallmentReminders, 'installment reminders');
            if (v == 'dues') _queue(context, ref, repo.queueDueReminders, 'due reminders');
          },
          itemBuilder: (_) => const [
            PopupMenuItem(value: 'installments', child: Text('Queue installment reminders')),
            PopupMenuItem(value: 'dues', child: Text('Queue due reminders (7 days or older)')),
          ],
        ),
      ],
      body: RefreshIndicator(
        onRefresh: () async {
          ref.invalidate(outboxProvider);
          ref.invalidate(outboxSummaryProvider);
        },
        child: AsyncBody<List<OutboxMessage>>(
          value: value,
          onRetry: () => ref.invalidate(outboxProvider),
          builder: (items) => ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 40),
            physics: const AlwaysScrollableScrollPhysics(),
            children: [
              Row(children: [stat('Waiting', summary.queued, Tone.info), const SizedBox(width: 10), stat('Sent today', summary.sentToday, Tone.success), const SizedBox(width: 10), stat('Failed', summary.failed, Tone.danger)]),
              const SizedBox(height: 14),
              SegmentedButton<String?>(
                showSelectedIcon: false,
                segments: const [
                  ButtonSegment(value: null, label: Text('All')),
                  ButtonSegment(value: 'queued', label: Text('Waiting')),
                  ButtonSegment(value: 'sent', label: Text('Sent')),
                  ButtonSegment(value: 'failed', label: Text('Problems')),
                ],
                selected: {filter},
                onSelectionChanged: (v) => ref.read(outboxFilterProvider.notifier).state = v.first,
              ),
              const SizedBox(height: 14),
              if (items.isEmpty)
                const EmptyState(icon: Icons.mark_email_read_outlined, title: 'No messages', message: 'Reminders and confirmations you queue for customers will be listed here.')
              else
                for (final m in items)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: AppCard(
                      onTap: () => showAppSheet<void>(context, title: m.eventLabel, builder: (_) => _MessageDetail(message: m, canManage: user.can(Perm.notificationsManage))),
                      padding: const EdgeInsets.all(14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Expanded(child: Text(m.customerName ?? m.recipient, style: const TextStyle(fontWeight: FontWeight.w800), maxLines: 1, overflow: TextOverflow.ellipsis)),
                              StatusPill(_status(m.status).$1, tone: _status(m.status).$2, dense: true),
                            ],
                          ),
                          const SizedBox(height: 2),
                          Text('${m.eventLabel}  |  ${MessageTemplate.channelLabel(m.channel)}  |  ${Fmt.dateTime(m.sentAt ?? m.scheduledAt)}', style: context.text.bodySmall?.copyWith(color: c.textMuted)),
                          const SizedBox(height: 6),
                          Text(m.body, maxLines: 2, overflow: TextOverflow.ellipsis, style: context.text.bodySmall),
                          if (m.status == 'failed' && (m.error ?? '').isNotEmpty) Padding(padding: const EdgeInsets.only(top: 6), child: Text(m.error!, style: context.text.bodySmall?.copyWith(color: c.danger))),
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

class _MessageDetail extends ConsumerStatefulWidget {
  const _MessageDetail({required this.message, required this.canManage});

  final OutboxMessage message;
  final bool canManage;

  @override
  ConsumerState<_MessageDetail> createState() => _MessageDetailState();
}

class _MessageDetailState extends ConsumerState<_MessageDetail> {
  bool _busy = false;

  Future<void> _run(Future<void> Function() action, String done) async {
    setState(() => _busy = true);
    try {
      await action();
      ref.invalidate(outboxProvider);
      ref.invalidate(outboxSummaryProvider);
      if (mounted) {
        Navigator.pop(context);
        showToast(context, done);
      }
    } catch (e) {
      if (mounted) {
        setState(() => _busy = false);
        showToast(context, friendlyError(e), error: true);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final m = widget.message;
    final repo = ref.read(notificationsRepoProvider);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        InfoRow('To', m.recipient),
        InfoRow('Channel', MessageTemplate.channelLabel(m.channel)),
        InfoRow('Status', MessageLogPage._status(m.status).$1),
        InfoRow('Scheduled', Fmt.dateTime(m.scheduledAt)),
        if (m.sentAt != null) InfoRow('Sent', Fmt.dateTime(m.sentAt)),
        if (m.attempts > 0) InfoRow('Attempts', '${m.attempts}'),
        const SizedBox(height: 10),
        if ((m.subject ?? '').isNotEmpty) Padding(padding: const EdgeInsets.only(bottom: 6), child: Text(m.subject!, style: const TextStyle(fontWeight: FontWeight.w800))),
        SelectableText(m.body),
        if ((m.error ?? '').isNotEmpty) Padding(padding: const EdgeInsets.only(top: 10), child: Text(m.error!, style: TextStyle(color: context.colors.danger, fontWeight: FontWeight.w600))),
        if (widget.canManage && (m.canRetry || m.canCancel)) ...[
          const SizedBox(height: 16),
          Row(
            children: [
              if (m.canRetry) Expanded(child: AppButton('Retry', icon: Icons.refresh_rounded, loading: _busy, onPressed: () => _run(() => repo.retryMessage(m.id), 'Message queued again'))),
              if (m.canRetry && m.canCancel) const SizedBox(width: 10),
              if (m.canCancel) Expanded(child: AppButton('Cancel message', icon: Icons.close_rounded, kind: ButtonKind.secondary, onPressed: _busy ? null : () => _run(() => repo.cancelMessage(m.id), 'Message cancelled'))),
            ],
          ),
        ],
      ],
    );
  }
}
