import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/errors.dart';
import '../../core/theme/app_colors.dart';
import '../../core/utils/format.dart';
import '../../core/widgets/buttons.dart';
import '../../core/widgets/feedback.dart';
import '../../core/widgets/layout.dart';
import '../../core/widgets/surfaces.dart';
import 'integrations_data.dart';

/// The jobs that run by themselves: recurring expenses, alerts, late fees, held stock and loyalty upkeep.
/// They run every morning (and alerts every hour) when pg_cron is switched on; here the owner can see whether they did,
/// and run them by hand.
class SchedulerPage extends ConsumerStatefulWidget {
  const SchedulerPage({super.key});

  @override
  ConsumerState<SchedulerPage> createState() => _SchedulerPageState();
}

class _SchedulerPageState extends ConsumerState<SchedulerPage> {
  bool _running = false;
  List<Map<String, dynamic>> _log = const [];

  Future<void> _run() async {
    setState(() => _running = true);
    try {
      final log = await ref.read(integrationsRepoProvider).runScheduledNow();
      ref.invalidate(schedulerStatusProvider);
      if (mounted) {
        setState(() => _log = log);
        showToast(context, 'Daily jobs ran');
      }
    } catch (e) {
      if (mounted) showToast(context, friendlyError(e), error: true);
    } finally {
      if (mounted) setState(() => _running = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final value = ref.watch(schedulerStatusProvider);
    const names = {
      'recurring_expenses': 'Recurring expenses',
      'alerts': 'Alert check',
      'late_fees': 'Late fees',
      'reservations': 'Reserved stock tidy-up',
      'loyalty_membership': 'Loyalty and membership',
    };
    return PageScaffold(
      title: 'Scheduled jobs',
      subtitle: 'What runs by itself',
      maxWidth: 760,
      body: AsyncBody<SchedulerStatus>(
        value: value,
        onRetry: () => ref.invalidate(schedulerStatusProvider),
        builder: (s) => ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 40),
          children: [
            AppCard(
              child: Column(
                children: [
                  InfoRow('Automatic scheduler (pg_cron)', s.pgCronInstalled ? 'On' : 'Not switched on', valueColor: s.pgCronInstalled ? c.success : c.warning, bold: true),
                  InfoRow('Daily jobs last ran', s.lastDaily == null ? 'Never' : Fmt.dateTime(s.lastDaily)),
                  InfoRow('Alerts last checked', s.lastHourly == null ? 'Never' : Fmt.dateTime(s.lastHourly)),
                ],
              ),
            ),
            if (!s.pgCronInstalled) ...[
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(color: c.warningSoft, borderRadius: BorderRadius.circular(14)),
                child: Text(
                  'Nothing runs by itself yet. In Supabase, open Database > Extensions, switch on pg_cron, then apply the database migration again so the schedule is created. '
                  'Until then, use the button below each morning.',
                  style: context.text.bodyMedium,
                ),
              ),
            ],
            const SizedBox(height: 16),
            AppButton('Run the daily jobs now', icon: Icons.play_arrow_rounded, expand: true, loading: _running, onPressed: _run),
            if (_log.isNotEmpty) ...[
              const SizedBox(height: 16),
              const SectionHeader('Result'),
              for (final l in _log)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: AppCard(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                    child: Row(
                      children: [
                        Icon(l['ok'] == true ? Icons.check_circle_rounded : Icons.error_rounded, color: l['ok'] == true ? c.success : c.danger, size: 20),
                        const SizedBox(width: 10),
                        Expanded(child: Text(names[l['job']] ?? '${l['job']}', style: context.text.titleSmall?.copyWith(fontWeight: FontWeight.w700))),
                        Flexible(child: Text('${l['message'] ?? ''}', style: context.text.bodySmall?.copyWith(color: c.textMuted), textAlign: TextAlign.end)),
                      ],
                    ),
                  ),
                ),
            ],
            if (s.failures.isNotEmpty) ...[
              const SizedBox(height: 16),
              const SectionHeader('Recent failures'),
              for (final f in s.failures)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: AppCard(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('${names[f['job']] ?? f['job']}  |  ${Fmt.dateTime(DateTime.tryParse('${f['ran_at']}')?.toLocal())}', style: context.text.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
                        Text('${f['message'] ?? ''}', style: context.text.bodySmall?.copyWith(color: c.danger)),
                      ],
                    ),
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }
}
