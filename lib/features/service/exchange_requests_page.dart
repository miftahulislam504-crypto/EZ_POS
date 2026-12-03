import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/theme/app_colors.dart';
import '../../core/utils/format.dart';
import '../../core/widgets/feedback.dart';
import '../../core/widgets/inputs.dart';
import '../../core/widgets/layout.dart';
import '../../core/widgets/surfaces.dart';
import '../marketing/p4_ui.dart';
import 'service_data.dart';

Tone exchangeTone(String status) => switch (status) {
      'requested' => Tone.warning,
      'approved' || 'received' || 'inspected' => Tone.info,
      'completed' => Tone.success,
      'rejected' || 'cancelled' => Tone.danger,
      _ => Tone.neutral,
    };

/// Exchange requests: a customer asks to swap goods; the shop approves, receives, inspects and completes.
class ExchangeRequestsPage extends ConsumerStatefulWidget {
  const ExchangeRequestsPage({super.key});

  @override
  ConsumerState<ExchangeRequestsPage> createState() => _ExchangeRequestsPageState();
}

class _ExchangeRequestsPageState extends ConsumerState<ExchangeRequestsPage> {
  String _status = 'open';
  String _search = '';

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final value = ref.watch(exchangeRequestsProvider((status: _status, search: _search)));
    return PageScaffold(
      title: 'Exchange requests',
      subtitle: 'Request, approve, receive, inspect and complete',
      maxWidth: 900,
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
            child: SearchField(hint: 'Request, invoice, customer or phone', onChanged: (v) => setState(() => _search = v)),
          ),
          ChipFilter<String>(
            options: const {
              'open': 'Open',
              'requested': 'To approve',
              'approved': 'Waiting for goods',
              'received': 'To inspect',
              'inspected': 'To complete',
              'completed': 'Completed',
              'rejected': 'Rejected',
              'all': 'All',
            },
            value: _status,
            onChanged: (v) => setState(() => _status = v),
          ),
          const SizedBox(height: 8),
          Expanded(
            child: AsyncBody<List<ExchangeRequest>>(
              value: value,
              onRetry: () => ref.invalidate(exchangeRequestsProvider),
              builder: (items) {
                if (items.isEmpty) {
                  return const EmptyState(
                    icon: Icons.swap_horiz_rounded,
                    title: 'No exchange requests here',
                    message: 'Open a sale and choose Request exchange when a customer wants to swap goods.',
                  );
                }
                return ListView.separated(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 100),
                  itemCount: items.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 10),
                  itemBuilder: (_, i) {
                    final r = items[i];
                    return AppCard(
                      onTap: () => context.push('/exchanges/${r.id}'),
                      child: Row(
                        children: [
                          IconBadge(Icons.swap_horiz_rounded, tone: exchangeTone(r.status), size: 44),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Wrap(
                                  spacing: 8,
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  children: [
                                    Text(r.requestNo, style: const TextStyle(fontWeight: FontWeight.w800)),
                                    StatusPill(r.statusLabel, tone: exchangeTone(r.status), dense: true),
                                  ],
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  [r.customerName ?? 'Walk-in customer', 'Invoice ${r.invoiceNo}', r.reasonLabel].join('  |  '),
                                  style: context.text.bodyMedium,
                                ),
                                Text(
                                  '${Fmt.qty(r.returnUnits)} back, ${Fmt.qty(r.newUnits)} new  |  ${Fmt.date(r.requestedAt)}',
                                  style: context.text.bodySmall?.copyWith(color: c.textMuted),
                                ),
                              ],
                            ),
                          ),
                          Icon(Icons.chevron_right_rounded, color: c.textMuted),
                        ],
                      ),
                    );
                  },
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}
