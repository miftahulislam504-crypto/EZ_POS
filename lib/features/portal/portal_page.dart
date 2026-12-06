import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/config/app_config.dart';
import '../../core/errors.dart';
import '../../core/theme/app_colors.dart';
import '../../core/utils/format.dart';
import '../../core/utils/json.dart';
import '../../core/widgets/feedback.dart';
import '../../core/widgets/layout.dart';
import '../../core/widgets/surfaces.dart';
import '../paylinks/paylinks_data.dart';

/// The page a customer opens from the link the shop sent them. No sign-in: the link is the key.
/// It shows only that customer's own invoices, payments and installments.
class PortalPage extends ConsumerWidget {
  const PortalPage({super.key, required this.token});

  final String token;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final value = ref.watch(portalDataProvider(token));
    return Scaffold(
      backgroundColor: context.colors.background,
      body: SafeArea(
        child: value.when(
          data: (d) => _PortalBody(data: d),
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (e, _) => _Unavailable(message: friendlyError(e)),
        ),
      ),
    );
  }
}

class _Unavailable extends StatelessWidget {
  const _Unavailable({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.link_off_rounded, size: 48, color: c.textMuted),
            const SizedBox(height: 16),
            Text('This link cannot be opened', style: context.text.titleLarge?.copyWith(fontWeight: FontWeight.w800), textAlign: TextAlign.center),
            const SizedBox(height: 8),
            Text('It may have expired or been switched off. Please ask the shop for a new link.', style: context.text.bodyMedium?.copyWith(color: c.textMuted), textAlign: TextAlign.center),
            const SizedBox(height: 8),
            Text(message, style: context.text.bodySmall?.copyWith(color: c.textMuted), textAlign: TextAlign.center),
          ],
        ),
      ),
    );
  }
}

class _PortalBody extends StatelessWidget {
  const _PortalBody({required this.data});

  final Map<String, dynamic> data;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final business = asMap(data['business']);
    final customer = asMap(data['customer']);
    final owed = dbl(data['owed']);
    final advance = dbl(data['advance']);
    final invoices = asRows(data['invoices']);
    final payments = asRows(data['payments']);
    final plans = asRows(data['plans']);
    final payInfo = data['pay_info'] as String?;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 720),
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 20, 16, 40),
          children: [
            Row(
              children: [
                Avatar((business['name'] ?? 'Shop').toString(), size: 46),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text((business['name'] ?? '').toString(), style: context.text.titleMedium?.copyWith(fontWeight: FontWeight.w800)),
                      Text([business['phone'], business['address']].where((e) => e != null && e.toString().isNotEmpty).join('  |  '), style: context.text.bodySmall?.copyWith(color: c.textMuted)),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 20),
            AppCard(
              padding: const EdgeInsets.all(18),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Hello ${customer['name'] ?? ''}', style: context.text.titleMedium?.copyWith(fontWeight: FontWeight.w800)),
                  const SizedBox(height: 14),
                  Text(owed > 0.004 ? 'You owe' : advance > 0.004 ? 'Advance with us' : 'Your account is clear', style: context.text.bodySmall?.copyWith(color: c.textMuted)),
                  const SizedBox(height: 2),
                  MoneyText(owed > 0.004 ? owed : advance, style: context.text.headlineMedium?.copyWith(fontWeight: FontWeight.w800, color: owed > 0.004 ? c.danger : c.success)),
                  const SizedBox(height: 4),
                  Text('As of ${Fmt.dateTime(parseDate(data['as_of']))}', style: context.text.bodySmall?.copyWith(color: c.textMuted)),
                ],
              ),
            ),
            if (payInfo != null && payInfo.isNotEmpty && owed > 0.004) ...[
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(color: c.primarySoft, borderRadius: BorderRadius.circular(14)),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Icons.account_balance_wallet_outlined, color: c.primary, size: 20),
                    const SizedBox(width: 10),
                    Expanded(child: Text(payInfo, style: context.text.bodyMedium)),
                  ],
                ),
              ),
            ],
            for (final p in plans) ...[
              const SizedBox(height: 20),
              SectionHeader('Installment plan ${p['plan_no'] ?? ''}', subtitle: (p['status'] == 'completed') ? 'Completed' : null),
              AppCard(
                child: Column(
                  children: [
                    InfoRow('Total payable', Fmt.money(dbl(p['total_payable']))),
                    InfoRow('Paid so far', Fmt.money(dbl(p['paid']))),
                    InfoRow('Remaining', Fmt.money(dbl(p['remaining'])), bold: true),
                    if (dbl(p['overdue']) > 0.004) InfoRow('Overdue', Fmt.money(dbl(p['overdue'])), valueColor: c.danger, bold: true),
                    if (dbl(p['late_fee_open']) > 0.004) InfoRow('Late fees', Fmt.money(dbl(p['late_fee_open'])), valueColor: c.danger),
                    if (p['next_due'] is Map) InfoRow('Next due', '${Fmt.money(dbl(asMap(p['next_due'])['amount']))} on ${Fmt.date(parseDate(asMap(p['next_due'])['due_date']))}'),
                  ],
                ),
              ),
              const SizedBox(height: 8),
              for (final i in asRows(p['schedule']))
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: AppCard(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                    child: Row(
                      children: [
                        Expanded(child: Text('Installment ${i['no']}  |  ${Fmt.date(parseDate(i['due_date']))}', style: context.text.bodyMedium)),
                        MoneyText(dbl(i['amount']), style: context.text.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
                        const SizedBox(width: 10),
                        StatusPill(
                          switch (i['status']) { 'paid' => 'Paid', 'partial' => 'Part paid', _ => 'Due' },
                          tone: switch (i['status']) { 'paid' => Tone.success, 'partial' => Tone.warning, _ => Tone.neutral },
                          dense: true,
                        ),
                      ],
                    ),
                  ),
                ),
            ],
            const SizedBox(height: 20),
            const SectionHeader('Invoices'),
            if (invoices.isEmpty)
              Text('No invoices yet.', style: context.text.bodyMedium?.copyWith(color: c.textMuted))
            else
              for (final i in invoices)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: AppCard(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text((i['invoice_no'] ?? '').toString(), style: context.text.titleSmall?.copyWith(fontWeight: FontWeight.w800)),
                              Text(Fmt.date(parseDate(i['date'])), style: context.text.bodySmall?.copyWith(color: c.textMuted)),
                            ],
                          ),
                        ),
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: [
                            MoneyText(dbl(i['total']), style: context.text.titleSmall?.copyWith(fontWeight: FontWeight.w800)),
                            Text(dbl(i['due']) > 0.004 ? 'Due ${Fmt.money(dbl(i['due']))}' : 'Paid', style: context.text.bodySmall?.copyWith(color: dbl(i['due']) > 0.004 ? c.danger : c.success)),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
            const SizedBox(height: 20),
            const SectionHeader('Payments received'),
            if (payments.isEmpty)
              Text('No payments yet.', style: context.text.bodyMedium?.copyWith(color: c.textMuted))
            else
              for (final p in payments)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: AppCard(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                    child: Row(
                      children: [
                        Expanded(child: Text('${p['receipt_no'] ?? ''}  |  ${Fmt.date(parseDate(p['date']))}', style: context.text.bodyMedium)),
                        MoneyText(dbl(p['amount']), style: context.text.titleSmall?.copyWith(fontWeight: FontWeight.w800)),
                      ],
                    ),
                  ),
                ),
            const SizedBox(height: 24),
            Center(child: Text('Powered by ${AppConfig.appName}', style: context.text.bodySmall?.copyWith(color: c.textMuted))),
          ],
        ),
      ),
    );
  }
}
