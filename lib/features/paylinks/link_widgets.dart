import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/data/providers.dart';
import '../../core/errors.dart';
import '../../core/models/app_user.dart';
import '../../core/theme/app_colors.dart';
import '../../core/utils/format.dart';
import '../../core/utils/public_link.dart';
import '../../core/widgets/buttons.dart';
import '../../core/widgets/feedback.dart';
import '../../core/widgets/inputs.dart';
import '../../core/widgets/layout.dart';
import '../../core/widgets/surfaces.dart';
import '../customers/credit_data.dart';
import 'paylinks_data.dart';

String _waNumber(String phone) {
  var d = phone.replaceAll(RegExp(r'[^0-9]'), '');
  if (d.startsWith('0')) d = '88$d';
  return d;
}

/// Shows a freshly made link once, with Copy and WhatsApp.
Future<void> showLinkCreated(BuildContext context, {required String title, required CreatedLink link, String? phone, required String message}) {
  return showAppSheet<void>(
    context,
    title: title,
    builder: (ctx) => _LinkCreatedBody(link: link, phone: phone, message: message),
  );
}

class _LinkCreatedBody extends StatelessWidget {
  const _LinkCreatedBody({required this.link, required this.message, this.phone});

  final CreatedLink link;
  final String? phone;
  final String message;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final url = publicLink(link.path);
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(color: c.surfaceMuted, borderRadius: BorderRadius.circular(12), border: Border.all(color: c.border)),
            child: SelectableText(url ?? link.path, style: context.text.bodyMedium),
          ),
          const SizedBox(height: 8),
          Text(
            url == null
                ? 'The web address of the app is not set. Build the app with WEB_APP_URL to get a full link; until then share this path after your web address.'
                : 'This link is shown only now. It works until ${Fmt.dateTime(link.expiresAt)}.',
            style: context.text.bodySmall?.copyWith(color: url == null ? c.warning : c.textMuted),
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                child: AppButton('Copy link', icon: Icons.copy_rounded, kind: ButtonKind.secondary, onPressed: () async {
                  await Clipboard.setData(ClipboardData(text: url ?? link.path));
                  if (context.mounted) showToast(context, 'Link copied');
                }),
              ),
              if (url != null) ...[
                const SizedBox(width: 10),
                Expanded(
                  child: AppButton('WhatsApp', icon: Icons.chat_outlined, onPressed: () async {
                    final text = Uri.encodeComponent('$message\n$url');
                    final uri = (phone ?? '').trim().isEmpty ? Uri.parse('https://wa.me/?text=$text') : Uri.parse('https://wa.me/${_waNumber(phone!)}?text=$text');
                    try {
                      await launchUrl(uri, mode: LaunchMode.externalApplication);
                    } catch (_) {
                      if (context.mounted) showToast(context, 'Could not open WhatsApp.', error: true);
                    }
                  }),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }
}

/// Create an online payment link for an invoice, an installment plan, or any amount. Returns true when a link was made.
Future<bool> showCreatePaymentLink(
  BuildContext context,
  WidgetRef ref, {
  required String customerId,
  String? customerPhone,
  String? saleId,
  String? planId,
  double? suggestedAmount,
  String? description,
}) async {
  final made = await showAppSheet<CreatedLink>(
    context,
    title: 'Online payment link',
    builder: (ctx) => _CreatePaymentLinkBody(customerId: customerId, saleId: saleId, planId: planId, suggestedAmount: suggestedAmount, description: description),
  );
  if (made == null || !context.mounted) return false;
  await showLinkCreated(context, title: 'Payment link ready', link: made, phone: customerPhone, message: 'Please pay here:');
  return true;
}

class _CreatePaymentLinkBody extends ConsumerStatefulWidget {
  const _CreatePaymentLinkBody({required this.customerId, this.saleId, this.planId, this.suggestedAmount, this.description});

  final String customerId;
  final String? saleId;
  final String? planId;
  final double? suggestedAmount;
  final String? description;

  @override
  ConsumerState<_CreatePaymentLinkBody> createState() => _CreatePaymentLinkBodyState();
}

class _CreatePaymentLinkBodyState extends ConsumerState<_CreatePaymentLinkBody> {
  late final _amount = TextEditingController(text: widget.suggestedAmount == null || widget.suggestedAmount! <= 0 ? '' : widget.suggestedAmount!.toStringAsFixed(2));
  late final _desc = TextEditingController(text: widget.description ?? '');
  int _days = 7;
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _amount.dispose();
    _desc.dispose();
    super.dispose();
  }

  Future<void> _make() async {
    final amount = Fmt.parse(_amount.text);
    if (amount <= 0) {
      setState(() => _error = 'Enter an amount greater than zero.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final link = await ref.read(paylinksRepoProvider).createPaymentLink(
            customerId: widget.customerId,
            amount: amount,
            saleId: widget.saleId,
            planId: widget.planId,
            description: _desc.text.trim().isEmpty ? null : _desc.text.trim(),
            days: _days,
          );
      ref.invalidate(paymentLinksProvider);
      if (mounted) Navigator.pop(context, link);
    } catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = friendlyError(e);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          MoneyField(controller: _amount, label: 'Amount to pay', autofocus: true),
          if (widget.saleId == null && widget.planId == null) ...[
            const SizedBox(height: 12),
            AppTextField(controller: _desc, label: 'What is it for?', hint: 'For example advance payment'),
          ],
          const SizedBox(height: 12),
          PickerField<int>(
            label: 'Link works for',
            value: _days,
            options: const [PickerOption(1, '1 day'), PickerOption(3, '3 days'), PickerOption(7, '7 days'), PickerOption(14, '14 days'), PickerOption(30, '30 days')],
            onChanged: (v) => setState(() => _days = v ?? 7),
          ),
          const SizedBox(height: 8),
          Text('Money is only recorded in your books after a staff member confirms it, or a payment gateway reports it.', style: context.text.bodySmall?.copyWith(color: c.textMuted)),
          if (_error != null) Padding(padding: const EdgeInsets.only(top: 10), child: Text(_error!, style: TextStyle(color: c.danger))),
          const SizedBox(height: 16),
          AppButton('Create link', expand: true, loading: _saving, onPressed: _make),
        ],
      ),
    );
  }
}

/// Credit limit of one customer, with the right to change it for those who may.
class CreditSection extends ConsumerWidget {
  const CreditSection({super.key, required this.customerId});

  final String customerId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final user = ref.watch(currentUserProvider);
    final c = context.colors;
    final value = ref.watch(creditStatusProvider(customerId));
    return value.maybeWhen(
      data: (s) => Padding(
        padding: const EdgeInsets.only(top: 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SectionHeader(
              'Credit limit',
              trailing: user.can(Perm.creditOverride) ? TextButton(onPressed: () => _edit(context, ref, s), child: const Text('Change')) : null,
            ),
            AppCard(
              child: Column(
                children: [
                  InfoRow('Limit', s.limit == null ? 'No limit' : Fmt.money(s.limit)),
                  if (s.limit != null && s.ownLimit == null) const InfoRow('Set by', 'Business default'),
                  InfoRow('Owed now', Fmt.money(s.balance > 0 ? s.balance : 0), valueColor: s.isOver ? c.danger : null),
                  if (s.available != null) InfoRow('Available credit', Fmt.money(s.available), bold: true),
                  if (s.onHold) InfoRow('Credit hold', 'On hold: credit sales need a manager', valueColor: c.danger),
                  if (s.note != null && s.note!.isNotEmpty) InfoRow('Note', s.note!),
                ],
              ),
            ),
          ],
        ),
      ),
      orElse: () => const SizedBox.shrink(),
    );
  }

  Future<void> _edit(BuildContext context, WidgetRef ref, CreditStatus s) async {
    final done = await showAppSheet<bool>(context, title: 'Credit limit', builder: (ctx) => _CreditEditBody(customerId: customerId, status: s));
    if (done == true) ref.invalidate(creditStatusProvider(customerId));
  }
}

class _CreditEditBody extends ConsumerStatefulWidget {
  const _CreditEditBody({required this.customerId, required this.status});

  final String customerId;
  final CreditStatus status;

  @override
  ConsumerState<_CreditEditBody> createState() => _CreditEditBodyState();
}

class _CreditEditBodyState extends ConsumerState<_CreditEditBody> {
  late final _limit = TextEditingController(text: widget.status.ownLimit == null ? '' : widget.status.ownLimit!.toStringAsFixed(2));
  late final _note = TextEditingController(text: widget.status.note ?? '');
  late bool _hold = widget.status.onHold;
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _limit.dispose();
    _note.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await ref.read(creditRepoProvider).setLimit(
            customerId: widget.customerId,
            limit: _limit.text.trim().isEmpty ? null : Fmt.parse(_limit.text),
            hold: _hold,
            note: _note.text.trim(),
          );
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = friendlyError(e);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          MoneyField(controller: _limit, label: 'Credit limit', hint: 'Empty = use the business default'),
          const SizedBox(height: 4),
          Text('The most this customer may owe in total, including installments and late fees.', style: context.text.bodySmall?.copyWith(color: c.textMuted)),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            value: _hold,
            onChanged: (v) => setState(() => _hold = v),
            title: const Text('Credit hold', style: TextStyle(fontWeight: FontWeight.w700)),
            subtitle: const Text('Stops every credit sale until a manager releases it'),
          ),
          AppTextField(controller: _note, label: 'Note', maxLines: 2),
          if (_error != null) Padding(padding: const EdgeInsets.only(top: 10), child: Text(_error!, style: TextStyle(color: c.danger))),
          const SizedBox(height: 16),
          AppButton('Save', expand: true, loading: _saving, onPressed: _save),
        ],
      ),
    );
  }
}

/// Portal links and an online payment link for one customer.
class CustomerLinksSection extends ConsumerWidget {
  const CustomerLinksSection({super.key, required this.customerId, required this.customerName, this.phone, this.balance = 0});

  final String customerId;
  final String customerName;
  final String? phone;
  final double balance;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final user = ref.watch(currentUserProvider);
    final canPortal = user.can(Perm.portalManage);
    final canPay = user.can(Perm.paylinksManage);
    if (!canPortal && !canPay) return const SizedBox.shrink();
    final c = context.colors;
    final links = canPortal ? ref.watch(portalLinksProvider(customerId)) : const AsyncValue<List<PortalLinkRow>>.data([]);
    return Padding(
      padding: const EdgeInsets.only(top: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SectionHeader('Customer links', subtitle: 'Let the customer see their account or pay online, without an account'),
          AppCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    if (canPortal) AppButton('Portal link', icon: Icons.link_rounded, dense: true, onPressed: () => _createPortal(context, ref)),
                    if (canPay) AppButton('Payment link', icon: Icons.account_balance_wallet_outlined, dense: true, kind: ButtonKind.secondary, onPressed: () => showCreatePaymentLink(context, ref, customerId: customerId, customerPhone: phone, suggestedAmount: balance > 0 ? balance : null)),
                  ],
                ),
                if (canPortal)
                  links.maybeWhen(
                    data: (rows) => rows.isEmpty
                        ? Padding(padding: const EdgeInsets.only(top: 10), child: Text('No portal links yet.', style: context.text.bodySmall?.copyWith(color: c.textMuted)))
                        : Column(children: [for (final r in rows.take(5)) _portalRow(context, ref, r)]),
                    orElse: () => const SizedBox.shrink(),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _portalRow(BuildContext context, WidgetRef ref, PortalLinkRow r) {
    final c = context.colors;
    final tone = switch (r.status) { 'active' => Tone.success, 'expired' => Tone.warning, _ => Tone.neutral };
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(r.label ?? 'Portal link', style: context.text.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
                Text(
                  'Until ${Fmt.date(r.expiresAt)}  |  opened ${r.useCount} time(s)${r.lastUsedAt == null ? '' : ', last ${Fmt.dateTime(r.lastUsedAt)}'}',
                  style: context.text.bodySmall?.copyWith(color: c.textMuted),
                ),
              ],
            ),
          ),
          StatusPill(r.status == 'active' ? 'Active' : r.status == 'expired' ? 'Expired' : 'Revoked', tone: tone, dense: true),
          if (r.status == 'active')
            IconButton(
              tooltip: 'Revoke',
              icon: const Icon(Icons.link_off_rounded),
              onPressed: () async {
                final ok = await confirmDialog(context, title: 'Revoke this link?', message: 'Anyone who has it will no longer see the account.', confirmLabel: 'Revoke');
                if (!ok) return;
                try {
                  await ref.read(paylinksRepoProvider).revokePortalLink(r.id);
                  ref.invalidate(portalLinksProvider(customerId));
                } catch (e) {
                  if (context.mounted) showToast(context, friendlyError(e), error: true);
                }
              },
            ),
        ],
      ),
    );
  }

  Future<void> _createPortal(BuildContext context, WidgetRef ref) async {
    final made = await showAppSheet<CreatedLink>(context, title: 'Customer portal link', builder: (ctx) => _PortalCreateBody(customerId: customerId));
    ref.invalidate(portalLinksProvider(customerId));
    if (made == null || !context.mounted) return;
    await showLinkCreated(context, title: 'Portal link ready', link: made, phone: phone, message: 'Hello $customerName, see your invoices and installments here:');
  }
}

class _PortalCreateBody extends ConsumerStatefulWidget {
  const _PortalCreateBody({required this.customerId});

  final String customerId;

  @override
  ConsumerState<_PortalCreateBody> createState() => _PortalCreateBodyState();
}

class _PortalCreateBodyState extends ConsumerState<_PortalCreateBody> {
  int _days = 30;
  final _label = TextEditingController();
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _label.dispose();
    super.dispose();
  }

  Future<void> _make() async {
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final link = await ref.read(paylinksRepoProvider).createPortalLink(customerId: widget.customerId, days: _days, label: _label.text.trim().isEmpty ? null : _label.text.trim());
      if (mounted) Navigator.pop(context, link);
    } catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = friendlyError(e);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('The customer sees their invoices, payments, balance and installment schedule. National ID details and documents are never shown.', style: context.text.bodyMedium),
          const SizedBox(height: 14),
          PickerField<int>(
            label: 'Link works for',
            value: _days,
            options: const [PickerOption(7, '7 days'), PickerOption(30, '30 days'), PickerOption(90, '90 days'), PickerOption(180, '180 days'), PickerOption(365, '1 year')],
            onChanged: (v) => setState(() => _days = v ?? 30),
          ),
          const SizedBox(height: 12),
          AppTextField(controller: _label, label: 'Label', hint: 'Optional, for example Sent on WhatsApp'),
          if (_error != null) Padding(padding: const EdgeInsets.only(top: 10), child: Text(_error!, style: TextStyle(color: c.danger))),
          const SizedBox(height: 16),
          AppButton('Create link', expand: true, loading: _saving, onPressed: _make),
        ],
      ),
    );
  }
}
