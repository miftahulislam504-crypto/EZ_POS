import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/data/providers.dart';
import '../../core/models/app_user.dart';
import '../../core/theme/app_colors.dart';
import '../../core/utils/format.dart';
import '../../core/widgets/feedback.dart';
import '../../core/widgets/inputs.dart';
import '../../core/widgets/layout.dart';
import '../../core/widgets/surfaces.dart';
import '../marketing/p4_ui.dart';
import 'orders_data.dart';

Tone poTone(String status) => switch (status) {
      'draft' => Tone.neutral,
      'pending_approval' => Tone.warning,
      'approved' => Tone.info,
      'sent' => Tone.brand,
      'partially_received' => Tone.warning,
      'received' => Tone.success,
      'closed' => Tone.neutral,
      _ => Tone.danger,
    };

/// Purchase orders: what was ordered from suppliers and what has arrived.
class OrdersPage extends ConsumerStatefulWidget {
  const OrdersPage({super.key});

  @override
  ConsumerState<OrdersPage> createState() => _OrdersPageState();
}

class _OrdersPageState extends ConsumerState<OrdersPage> {
  String _status = 'open';
  String _search = '';

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final canManage = ref.watch(currentUserProvider).can(Perm.poManage);
    final value = ref.watch(purchaseOrdersProvider((status: _status, search: _search)));

    return PageScaffold(
      title: 'Purchase orders',
      subtitle: 'Order from suppliers and track delivery',
      maxWidth: 900,
      floatingActionButton: canManage ? FloatingActionButton.extended(onPressed: () => context.push('/purchase-orders/new'), icon: const Icon(Icons.add_rounded), label: const Text('New order')) : null,
      body: Column(
        children: [
          Padding(padding: const EdgeInsets.fromLTRB(16, 4, 16, 8), child: SearchField(hint: 'Order number or supplier', onChanged: (v) => setState(() => _search = v))),
          ChipFilter<String>(
            options: const {
              'open': 'Open',
              'draft': 'Draft',
              'pending_approval': 'Waiting for approval',
              'sent': 'Sent',
              'partially_received': 'Partly received',
              'received': 'Received',
              'cancelled': 'Cancelled',
              'all': 'All',
            },
            value: _status,
            onChanged: (v) => setState(() => _status = v),
          ),
          const SizedBox(height: 8),
          Expanded(
            child: AsyncBody<List<PurchaseOrder>>(
              value: value,
              onRetry: () => ref.invalidate(purchaseOrdersProvider),
              builder: (items) {
                if (items.isEmpty) {
                  return EmptyState(
                    icon: Icons.receipt_long_outlined,
                    title: 'No orders here',
                    message: 'Create an order, send it to the supplier, then receive the goods against it. Partial deliveries are fine.',
                    actionLabel: canManage ? 'New order' : null,
                    onAction: canManage ? () => context.push('/purchase-orders/new') : null,
                  );
                }
                return ListView.separated(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 100),
                  itemCount: items.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 10),
                  itemBuilder: (_, i) {
                    final o = items[i];
                    return AppCard(
                      onTap: () => context.push('/purchase-orders/${o.id}'),
                      child: Row(
                        children: [
                          IconBadge(Icons.receipt_long_outlined, tone: poTone(o.status), size: 44),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Wrap(
                                  spacing: 8,
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  children: [
                                    Text(o.poNo, style: const TextStyle(fontWeight: FontWeight.w800)),
                                    StatusPill(o.statusLabel, tone: poTone(o.status), dense: true),
                                    if (o.isOverdue) const StatusPill('Overdue', tone: Tone.danger, dense: true),
                                  ],
                                ),
                                const SizedBox(height: 2),
                                Text(o.supplierName, style: context.text.bodyMedium),
                                Text(
                                  [
                                    Fmt.date(o.orderDate),
                                    if (o.expectedDate != null) 'expected ${Fmt.date(o.expectedDate)}',
                                    if (o.orderedQty > 0 && o.status != 'draft') '${Fmt.qty(o.receivedQty)} of ${Fmt.qty(o.orderedQty)} received',
                                  ].join('  |  '),
                                  style: context.text.bodySmall?.copyWith(color: c.textMuted),
                                ),
                              ],
                            ),
                          ),
                          MoneyText(o.total, style: context.text.titleSmall?.copyWith(fontWeight: FontWeight.w800)),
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
