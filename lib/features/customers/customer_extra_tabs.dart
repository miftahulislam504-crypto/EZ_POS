import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/data/providers.dart';
import '../../core/models/app_user.dart';
import '../../core/widgets/feedback.dart';
import '../marketing/loyalty_page.dart';
import '../service/service_data.dart';
import '../service/service_page.dart';
import 'customers_data.dart';

/// Warranties on what this customer bought, newest end date first. Tap one to extend it, void it or open a service ticket.
class CustomerWarrantyTab extends ConsumerWidget {
  const CustomerWarrantyTab({super.key, required this.customerId});

  final String customerId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final value = ref.watch(customerWarrantiesProvider(customerId));
    return AsyncBody<List<Map<String, dynamic>>>(
      value: value,
      onRetry: () => ref.invalidate(customerWarrantiesProvider(customerId)),
      builder: (rows) {
        if (rows.isEmpty) {
          return const EmptyState(
            icon: Icons.verified_user_outlined,
            title: 'No warranties yet',
            message: 'A warranty is recorded when this customer buys a product that carries one.',
          );
        }
        return ListView.separated(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 60),
          itemCount: rows.length,
          separatorBuilder: (_, __) => const SizedBox(height: 10),
          itemBuilder: (_, i) {
            final w = rows[i];
            // the view keeps the stored status; the card needs whether it has run out today
            final shown = {...w, 'status': w['effective_status'] ?? w['status']};
            return WarrantyCard(row: shown, onChanged: () => ref.invalidate(customerWarrantiesProvider(customerId)));
          },
        );
      },
    );
  }
}

/// Loyalty points and membership for one customer, with the latest point movements.
class CustomerRewardsTab extends ConsumerWidget {
  const CustomerRewardsTab({super.key, required this.customer});

  final Customer customer;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final canManage = ref.watch(currentUserProvider).can(Perm.loyaltyManage);
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 60),
      children: [CustomerPointsCard(customer: customer, canManage: canManage)],
    );
  }
}
