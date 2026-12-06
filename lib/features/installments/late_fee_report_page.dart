import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/theme/app_colors.dart';
import '../../core/utils/format.dart';
import '../../core/utils/json.dart';
import '../../core/widgets/date_range_bar.dart';
import '../../core/widgets/feedback.dart';
import '../../core/widgets/layout.dart';
import '../../core/widgets/stat_card.dart';
import '../../core/widgets/surfaces.dart';
import 'late_fee_data.dart';

/// Late fees charged, collected, waived and still open, with the customers who owe most.
class LateFeeReportPage extends ConsumerStatefulWidget {
  const LateFeeReportPage({super.key});

  @override
  ConsumerState<LateFeeReportPage> createState() => _LateFeeReportPageState();
}

class _LateFeeReportPageState extends ConsumerState<LateFeeReportPage> {
  DateRange _range = DateRange.of(RangePreset.thisMonth);

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final value = ref.watch(lateFeeReportProvider((from: _range.from, to: _range.to)));
    return PageScaffold(
      title: 'Late fee report',
      subtitle: 'Charged, collected, waived and open',
      maxWidth: 900,
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 40),
        children: [
          DateRangeBar(value: _range, onChanged: (r) => setState(() => _range = r)),
          const SizedBox(height: 12),
          AsyncBody<LateFeeReport>(
            value: value,
            onRetry: () => ref.invalidate(lateFeeReportProvider),
            builder: (r) => Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                GridView.count(
                  crossAxisCount: Breakpoints.isPhone(context) ? 2 : 4,
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  mainAxisSpacing: 10,
                  crossAxisSpacing: 10,
                  childAspectRatio: 1.55,
                  children: [
                    StatCard(label: 'Charged', value: r.charged, icon: Icons.gavel_rounded, tone: Tone.warning),
                    StatCard(label: 'Collected', value: r.collected, icon: Icons.payments_outlined, tone: Tone.success),
                    StatCard(label: 'Waived', value: r.waived, icon: Icons.cancel_outlined, tone: Tone.neutral),
                    StatCard(label: 'Open now', value: r.open, icon: Icons.hourglass_bottom_rounded, tone: Tone.danger, caption: 'All dates'),
                  ],
                ),
                const SizedBox(height: 16),
                const SectionHeader('By customer', subtitle: 'Fees charged in the period'),
                if (r.byCustomer.isEmpty)
                  const EmptyState(icon: Icons.verified_outlined, title: 'No late fees in this period')
                else
                  for (final row in r.byCustomer)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: AppCard(
                        onTap: () => context.push('/customers/${row['customer_id']}'),
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                        child: Row(
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text((row['customer_name'] ?? '').toString(), style: context.text.titleSmall?.copyWith(fontWeight: FontWeight.w800)),
                                  Text('Charged ${Fmt.money(dbl(row['charged']))}  |  Paid ${Fmt.money(dbl(row['paid']))}', style: context.text.bodySmall?.copyWith(color: c.textMuted)),
                                ],
                              ),
                            ),
                            MoneyText(dbl(row['open']), style: context.text.titleSmall?.copyWith(fontWeight: FontWeight.w800), color: dbl(row['open']) > 0.004 ? c.danger : null),
                          ],
                        ),
                      ),
                    ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
