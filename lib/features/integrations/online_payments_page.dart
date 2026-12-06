import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/config/app_config.dart';
import '../../core/data/common_data.dart';
import '../../core/data/providers.dart';
import '../../core/errors.dart';
import '../../core/theme/app_colors.dart';
import '../../core/widgets/buttons.dart';
import '../../core/widgets/feedback.dart';
import '../../core/widgets/inputs.dart';
import '../../core/widgets/layout.dart';
import '../paylinks/paylinks_data.dart';

/// Where online payments land, what customers are told when they open a payment link, and the key a payment gateway signs with.
class OnlinePaymentSettingsPage extends ConsumerStatefulWidget {
  const OnlinePaymentSettingsPage({super.key});

  @override
  ConsumerState<OnlinePaymentSettingsPage> createState() => _OnlinePaymentSettingsPageState();
}

class _OnlinePaymentSettingsPageState extends ConsumerState<OnlinePaymentSettingsPage> {
  late final Map<String, dynamic> _s = ref.read(currentUserProvider).business.settings;
  late String? _accountId = _s['online_payment_account_id'] as String?;
  late final _instructions = TextEditingController(text: ((_s['online_payment'] as Map?)?['instructions'] as String?) ?? '');
  late final List<(TextEditingController, TextEditingController)> _rows = [
    for (final a in ((_s['online_payment'] as Map?)?['accounts'] as List? ?? const []))
      (TextEditingController(text: (a as Map)['label']?.toString() ?? ''), TextEditingController(text: a['number']?.toString() ?? '')),
  ];
  bool _saving = false;
  String? _secret;
  bool _rotating = false;

  @override
  void initState() {
    super.initState();
    if (_rows.isEmpty) _rows.add((TextEditingController(text: 'bKash'), TextEditingController()));
  }

  @override
  void dispose() {
    _instructions.dispose();
    for (final r in _rows) {
      r.$1.dispose();
      r.$2.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    setState(() => _saving = true);
    try {
      await ref.read(paylinksRepoProvider).saveOnlinePaymentSettings(
            accountId: _accountId,
            instructions: _instructions.text.trim(),
            accounts: [
              for (final r in _rows)
                if (r.$1.text.trim().isNotEmpty && r.$2.text.trim().isNotEmpty) {'label': r.$1.text.trim(), 'number': r.$2.text.trim()},
            ],
          );
      ref.invalidate(appUserProvider);
      if (mounted) {
        context.pop();
        showToast(context, 'Online payment settings saved');
      }
    } catch (e) {
      if (mounted) {
        setState(() => _saving = false);
        showToast(context, friendlyError(e), error: true);
      }
    }
  }

  Future<void> _rotate() async {
    final ok = _secret == null
        ? true
        : await confirmDialog(context, title: 'Replace the signing key?', message: 'The gateway must be given the new key, or its payments will not be accepted.', confirmLabel: 'Replace');
    if (!ok) return;
    setState(() => _rotating = true);
    try {
      final k = await ref.read(paylinksRepoProvider).rotateWebhookSecret();
      if (mounted) setState(() => _secret = k);
    } catch (e) {
      if (mounted) showToast(context, friendlyError(e), error: true);
    } finally {
      if (mounted) setState(() => _rotating = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final accounts = (ref.watch(paymentAccountsProvider).valueOrNull ?? const <PaymentAccount>[]).where((a) => a.isActive).toList();
    final hook = AppConfig.supabaseUrl.isEmpty ? '<your Supabase URL>/functions/v1/payment-webhook' : '${AppConfig.supabaseUrl}/functions/v1/payment-webhook';
    return FormScaffold(
      title: 'Online payments',
      saving: _saving,
      onSave: _save,
      children: [
        FormSection('Where the money lands', subtitle: 'Payments reported by a payment gateway are recorded in this account.', children: [
          PickerField<String>(
            label: 'Online payment account',
            hint: 'Choose an account',
            value: _accountId,
            allowClear: true,
            options: [for (final a in accounts) PickerOption(a.id, a.name)],
            onChanged: (v) => setState(() => _accountId = v),
          ),
        ]),
        FormSection('What customers see', subtitle: 'Shown on every payment link and in the customer portal.', children: [
          AppTextField(controller: _instructions, label: 'How to pay', hint: 'Send money to bKash 01XXXXXXXXX (Personal), then enter the transaction ID', maxLines: 3),
          for (var i = 0; i < _rows.length; i++)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Row(
                children: [
                  Expanded(child: AppTextField(controller: _rows[i].$1, label: 'Method', hint: 'bKash, Nagad, Bank')),
                  const SizedBox(width: 10),
                  Expanded(flex: 2, child: AppTextField(controller: _rows[i].$2, label: 'Number or account')),
                  IconButton(onPressed: () => setState(() => _rows.removeAt(i)), icon: Icon(Icons.close_rounded, color: c.textMuted)),
                ],
              ),
            ),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(onPressed: () => setState(() => _rows.add((TextEditingController(), TextEditingController()))), icon: const Icon(Icons.add_rounded, size: 18), label: const Text('Add a method')),
          ),
        ]),
        FormSection('Payment gateway (optional)', subtitle: 'A gateway can tell EZ POS when a customer has paid, so the payment is recorded without anyone confirming it by hand.', children: [
          Text('Give the gateway this address and the signing key below. It must send the payment link reference, the amount and its own transaction ID, signed with the key. See docs/INTEGRATIONS.md.', style: context.text.bodySmall?.copyWith(color: c.textMuted)),
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(color: c.surfaceMuted, borderRadius: BorderRadius.circular(12)),
            child: Row(
              children: [
                Expanded(child: SelectableText(hook, style: context.text.bodySmall)),
                IconButton(
                  tooltip: 'Copy',
                  icon: const Icon(Icons.copy_rounded, size: 18),
                  onPressed: () async {
                    await Clipboard.setData(ClipboardData(text: hook));
                    if (context.mounted) showToast(context, 'Address copied');
                  },
                ),
              ],
            ),
          ),
          const SizedBox(height: 10),
          if (_secret != null)
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(color: c.warningSoft, borderRadius: BorderRadius.circular(12)),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Signing key (shown only now)', style: context.text.labelMedium?.copyWith(fontWeight: FontWeight.w800)),
                  const SizedBox(height: 4),
                  SelectableText(_secret!, style: context.text.bodySmall),
                  const SizedBox(height: 6),
                  AppButton('Copy key', dense: true, kind: ButtonKind.secondary, icon: Icons.copy_rounded, onPressed: () async {
                    await Clipboard.setData(ClipboardData(text: _secret!));
                    if (context.mounted) showToast(context, 'Key copied');
                  }),
                ],
              ),
            ),
          const SizedBox(height: 10),
          AppButton(_secret == null ? 'Create signing key' : 'Replace signing key', kind: ButtonKind.secondary, icon: Icons.key_rounded, loading: _rotating, onPressed: _rotate),
        ]),
      ],
    );
  }
}
