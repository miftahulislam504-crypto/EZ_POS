import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/config/app_config.dart';
import '../../core/errors.dart';
import '../../core/theme/app_colors.dart';
import '../../core/utils/format.dart';
import '../../core/utils/json.dart';
import '../../core/widgets/buttons.dart';
import '../../core/widgets/inputs.dart';
import '../../core/widgets/layout.dart';
import '../../core/widgets/surfaces.dart';
import '../paylinks/paylinks_data.dart';

/// The page a customer opens from a payment link. It shows how much to pay and where, and lets the customer send the
/// transaction ID of the payment they made. The shop confirms it; nothing is booked until then.
class PayLinkPage extends ConsumerStatefulWidget {
  const PayLinkPage({super.key, required this.token});

  final String token;

  @override
  ConsumerState<PayLinkPage> createState() => _PayLinkPageState();
}

class _PayLinkPageState extends ConsumerState<PayLinkPage> {
  final _txn = TextEditingController();
  final _phone = TextEditingController();
  final _name = TextEditingController();
  bool _sending = false;
  bool _sent = false;
  String? _error;

  @override
  void dispose() {
    _txn.dispose();
    _phone.dispose();
    _name.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    if (_txn.text.trim().isEmpty) {
      setState(() => _error = 'Enter the transaction ID from your payment.');
      return;
    }
    setState(() {
      _sending = true;
      _error = null;
    });
    try {
      await ref.read(paylinksRepoProvider).submitClaim(
            token: widget.token,
            txnRef: _txn.text.trim(),
            phone: _phone.text.trim().isEmpty ? null : _phone.text.trim(),
            name: _name.text.trim().isEmpty ? null : _name.text.trim(),
          );
      ref.invalidate(paymentLinkPublicProvider(widget.token));
      if (mounted) setState(() => _sent = true);
    } catch (e) {
      if (mounted) {
        setState(() {
          _sending = false;
          _error = friendlyError(e);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final value = ref.watch(paymentLinkPublicProvider(widget.token));
    return Scaffold(
      backgroundColor: c.background,
      body: SafeArea(
        child: value.when(
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (e, _) => Center(
            child: Padding(
              padding: const EdgeInsets.all(32),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.link_off_rounded, size: 48, color: c.textMuted),
                  const SizedBox(height: 16),
                  Text('This link cannot be opened', style: context.text.titleLarge?.copyWith(fontWeight: FontWeight.w800), textAlign: TextAlign.center),
                  const SizedBox(height: 8),
                  Text('Please ask the shop for a new link. ${friendlyError(e)}', style: context.text.bodyMedium?.copyWith(color: c.textMuted), textAlign: TextAlign.center),
                ],
              ),
            ),
          ),
          data: (d) => _content(context, d),
        ),
      ),
    );
  }

  Widget _content(BuildContext context, Map<String, dynamic> d) {
    final c = context.colors;
    final business = asMap(d['business']);
    final status = (d['status'] as String?) ?? 'active';
    final instructions = d['instructions'] as String?;
    final accounts = asRows(d['accounts']);
    final done = _sent || status == 'claimed';
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520),
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 24, 16, 40),
          children: [
            Row(
              children: [
                Avatar((business['name'] ?? 'Shop').toString(), size: 44),
                const SizedBox(width: 12),
                Expanded(child: Text((business['name'] ?? '').toString(), style: context.text.titleMedium?.copyWith(fontWeight: FontWeight.w800))),
              ],
            ),
            const SizedBox(height: 20),
            AppCard(
              padding: const EdgeInsets.all(20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text((d['description'] ?? 'Payment').toString(), style: context.text.bodyMedium?.copyWith(color: c.textMuted)),
                  const SizedBox(height: 4),
                  MoneyText(dbl(d['amount']), style: context.text.displaySmall?.copyWith(fontWeight: FontWeight.w800)),
                  const SizedBox(height: 4),
                  Text('For ${d['customer_name'] ?? ''}', style: context.text.bodySmall?.copyWith(color: c.textMuted)),
                ],
              ),
            ),
            const SizedBox(height: 16),
            if (status == 'paid')
              _banner(context, Icons.check_circle_rounded, c.success, 'Paid. Thank you', 'Receipt ${d['receipt_no'] ?? ''}')
            else if (status == 'expired' || status == 'cancelled')
              _banner(context, Icons.schedule_rounded, c.warning, status == 'expired' ? 'This link has expired' : 'This link was cancelled', 'Please ask the shop for a new link.')
            else if (done)
              _banner(context, Icons.hourglass_top_rounded, c.primary, 'Thank you', 'The shop has your transaction ID and will confirm your payment shortly.')
            else ...[
              if (instructions != null && instructions.isNotEmpty || accounts.isNotEmpty)
                AppCard(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('How to pay', style: context.text.titleSmall?.copyWith(fontWeight: FontWeight.w800)),
                      if (instructions != null && instructions.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 6), child: Text(instructions, style: context.text.bodyMedium)),
                      for (final a in accounts) InfoRow((a['label'] ?? '').toString(), (a['number'] ?? '').toString(), bold: true),
                    ],
                  ),
                ),
              const SizedBox(height: 16),
              AppCard(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text('After you pay', style: context.text.titleSmall?.copyWith(fontWeight: FontWeight.w800)),
                    const SizedBox(height: 4),
                    Text('Enter the transaction ID so the shop can match your payment.', style: context.text.bodySmall?.copyWith(color: c.textMuted)),
                    const SizedBox(height: 12),
                    AppTextField(controller: _txn, label: 'Transaction ID', hint: 'For example 9XK2L4M7'),
                    const SizedBox(height: 10),
                    FieldRow([
                      AppTextField(controller: _name, label: 'Your name', hint: 'Optional'),
                      AppTextField(controller: _phone, label: 'Phone you paid from', hint: 'Optional', keyboardType: TextInputType.phone),
                    ]),
                    if (_error != null) Padding(padding: const EdgeInsets.only(top: 10), child: Text(_error!, style: TextStyle(color: c.danger))),
                    const SizedBox(height: 14),
                    AppButton('I have paid', expand: true, loading: _sending, onPressed: _send),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 24),
            Center(child: Text('Powered by ${AppConfig.appName}', style: context.text.bodySmall?.copyWith(color: c.textMuted))),
          ],
        ),
      ),
    );
  }

  Widget _banner(BuildContext context, IconData icon, Color color, String title, String text) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(color: color.withOpacity(0.10), borderRadius: BorderRadius.circular(14)),
      child: Row(
        children: [
          Icon(icon, color: color, size: 28),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: context.text.titleSmall?.copyWith(fontWeight: FontWeight.w800)),
                const SizedBox(height: 2),
                Text(text, style: context.text.bodyMedium),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
