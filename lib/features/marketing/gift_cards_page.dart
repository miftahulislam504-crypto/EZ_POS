import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/data/common_data.dart';
import '../../core/data/providers.dart';
import '../../core/errors.dart';
import '../../core/models/app_user.dart';
import '../../core/theme/app_colors.dart';
import '../../core/utils/format.dart';
import '../../core/utils/json.dart';
import '../../core/widgets/buttons.dart';
import '../../core/widgets/date_range_bar.dart';
import '../../core/widgets/feedback.dart';
import '../../core/widgets/inputs.dart';
import '../../core/widgets/layout.dart';
import '../../core/widgets/stat_card.dart';
import '../../core/widgets/surfaces.dart';
import 'marketing_data.dart';
import 'p4_ui.dart';

Tone _statusTone(String s) => switch (s) {
      'active' => Tone.success,
      'used' => Tone.neutral,
      'expired' => Tone.warning,
      _ => Tone.danger,
    };

/// Prepaid gift cards. Money taken for a card is kept apart from sales until the card is spent.
class GiftCardsPage extends ConsumerStatefulWidget {
  const GiftCardsPage({super.key});

  @override
  ConsumerState<GiftCardsPage> createState() => _GiftCardsPageState();
}

class _GiftCardsPageState extends ConsumerState<GiftCardsPage> {
  String _search = '';
  final DateRange _range = DateRange.of(RangePreset.last30);

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final user = ref.watch(currentUserProvider);
    final cards = ref.watch(giftCardsProvider(_search));
    final report = ref.watch(giftCardReportProvider((from: _range.from, to: _range.to))).valueOrNull;
    final canSell = user.can(Perm.giftcardsSell);

    Future<void> sell() async {
      final r = await showAppSheet<Map<String, dynamic>>(context, title: 'Sell a gift card', maxWidth: 560, builder: (_) => const _IssueForm());
      if (r != null && context.mounted) {
        ref.invalidate(giftCardsProvider);
        ref.invalidate(giftCardReportProvider);
        ref.invalidate(paymentAccountsProvider);
        await showAppSheet<void>(context, title: 'Gift card sold', builder: (_) => _CardSold(result: r));
      }
    }

    return PageScaffold(
      title: 'Gift cards',
      subtitle: 'Sell, check and spend prepaid cards',
      maxWidth: 820,
      floatingActionButton: canSell ? FloatingActionButton.extended(onPressed: sell, icon: const Icon(Icons.add_card_rounded), label: const Text('Sell card')) : null,
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 100),
        children: [
          if (report != null)
            Row(
              children: [
                Expanded(child: StatCard(label: 'Owed on cards', value: dbl(report['outstanding']), icon: Icons.account_balance_wallet_outlined, tone: Tone.info, caption: '${intOf(report['active_cards'])} active cards')),
                const SizedBox(width: 10),
                Expanded(child: StatCard(label: 'Spent (30 days)', value: dbl(report['redeemed']), icon: Icons.shopping_bag_outlined, tone: Tone.success)),
              ],
            ),
          if (report != null && dbl(report['expired_unclaimed']) > 0) ...[
            const SizedBox(height: 10),
            AppCard(
              color: c.warningSoft,
              borderColor: Colors.transparent,
              child: Text('${Fmt.money(dbl(report['expired_unclaimed']))} sits on expired cards. A manager can write it off from the card.', style: TextStyle(color: c.warning, fontWeight: FontWeight.w700)),
            ),
          ],
          const SizedBox(height: 12),
          SearchField(hint: 'Code, name or phone', onChanged: (v) => setState(() => _search = v)),
          const SizedBox(height: 12),
          AsyncBody<List<GiftCard>>(
            value: cards,
            onRetry: () => ref.invalidate(giftCardsProvider),
            builder: (items) {
              if (items.isEmpty) {
                return EmptyState(
                  icon: Icons.card_giftcard_outlined,
                  title: _search.isEmpty ? 'No gift cards yet' : 'No card found',
                  message: _search.isEmpty ? 'Sell a card for any amount. It can be spent at the POS in full or in part.' : 'Check the code and try again.',
                );
              }
              return Column(
                children: [
                  for (final g in items)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: AppCard(
                        onTap: () => showAppSheet<void>(context, title: g.code, maxWidth: 560, builder: (_) => _CardDetail(card: g)),
                        child: Row(
                          children: [
                            IconBadge(Icons.card_giftcard_rounded, tone: _statusTone(g.status), size: 44),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Wrap(
                                    spacing: 8,
                                    crossAxisAlignment: WrapCrossAlignment.center,
                                    children: [
                                      Text(g.code, style: const TextStyle(fontWeight: FontWeight.w800, letterSpacing: 0.5)),
                                      StatusPill(titleCase(g.status), tone: _statusTone(g.status), dense: true),
                                    ],
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    [
                                      if (g.recipientName != null) 'For ${g.recipientName}',
                                      'Issued ${Fmt.date(g.issuedOn)}',
                                      if (g.expiresOn != null) 'expires ${Fmt.date(g.expiresOn)}',
                                    ].join('  |  '),
                                    style: context.text.bodySmall?.copyWith(color: c.textMuted),
                                  ),
                                ],
                              ),
                            ),
                            Column(
                              crossAxisAlignment: CrossAxisAlignment.end,
                              children: [
                                MoneyText(g.balance, style: context.text.titleSmall?.copyWith(fontWeight: FontWeight.w800)),
                                Text('of ${Fmt.money(g.initialAmount)}', style: context.text.labelSmall?.copyWith(color: c.textMuted)),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
              );
            },
          ),
        ],
      ),
    );
  }
}

class _CardSold extends StatelessWidget {
  const _CardSold({required this.result});

  final Map<String, dynamic> result;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AppCard(
          color: c.successSoft,
          borderColor: Colors.transparent,
          child: Column(
            children: [
              Text('Card code', style: context.text.labelMedium?.copyWith(color: c.textMuted, fontWeight: FontWeight.w700)),
              const SizedBox(height: 4),
              SelectableText(result['code'] as String, style: context.text.headlineSmall?.copyWith(fontWeight: FontWeight.w800, letterSpacing: 1.2)),
              const SizedBox(height: 6),
              Text('${Fmt.money(dbl(result['amount']))}  |  receipt ${result['receipt_no']}', style: context.text.bodyMedium),
              if (result['expires_on'] != null) Text('Valid until ${Fmt.date(parseDate(result['expires_on']))}', style: context.text.bodySmall?.copyWith(color: c.textMuted)),
            ],
          ),
        ),
        const SizedBox(height: 12),
        AppButton(
          'Copy code',
          icon: Icons.copy_rounded,
          kind: ButtonKind.secondary,
          expand: true,
          onPressed: () async {
            await Clipboard.setData(ClipboardData(text: result['code'] as String));
            if (context.mounted) showToast(context, 'Code copied');
          },
        ),
        const SizedBox(height: 8),
        Text('Give the customer this code. It is the only way to spend the card.', textAlign: TextAlign.center, style: context.text.bodySmall?.copyWith(color: c.textMuted)),
      ],
    );
  }
}

class _IssueForm extends ConsumerStatefulWidget {
  const _IssueForm();

  @override
  ConsumerState<_IssueForm> createState() => _IssueFormState();
}

class _IssueFormState extends ConsumerState<_IssueForm> {
  final _amount = TextEditingController();
  final _name = TextEditingController();
  final _phone = TextEditingController();
  final _message = TextEditingController();
  final _code = TextEditingController();
  String? _accountId;
  DateTime? _expires;
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    for (final c in [_amount, _name, _phone, _message, _code]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    if (Fmt.parse(_amount.text) <= 0) return setState(() => _error = 'Enter the card amount.');
    if (_accountId == null) return setState(() => _error = 'Choose how the customer pays.');
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final r = await ref.read(marketingRepoProvider).issueCard({
        'amount': Fmt.parse(_amount.text),
        'account_id': _accountId,
        'branch_id': ref.read(currentUserProvider).branchId,
        'recipient_name': _name.text.trim(),
        'recipient_phone': _phone.text.trim(),
        'message': _message.text.trim(),
        if (_code.text.trim().isNotEmpty) 'code': _code.text.trim(),
        if (_expires != null) 'expires_on': Fmt.iso(_expires!),
      });
      if (mounted) Navigator.pop(context, r);
    } catch (e) {
      if (mounted) setState(() {
        _saving = false;
        _error = friendlyError(e);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final accounts = (ref.watch(paymentAccountsProvider).valueOrNull ?? const <PaymentAccount>[]).where((a) => a.isActive).toList();
    if (_accountId == null && accounts.isNotEmpty) _accountId = accounts.firstWhere((a) => a.isCash, orElse: () => accounts.first).id;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        FieldRow([
          MoneyField(controller: _amount, label: 'Card amount', autofocus: true),
          PickerField<String>(label: 'Paid by', value: _accountId, options: [for (final a in accounts) PickerOption(a.id, a.name)], onChanged: (v) => setState(() => _accountId = v)),
        ]),
        const SizedBox(height: 12),
        AppTextField(controller: _name, label: 'Recipient name (optional)', textCapitalization: TextCapitalization.words),
        const SizedBox(height: 12),
        AppTextField(controller: _phone, label: 'Recipient phone (optional)', keyboardType: TextInputType.phone),
        const SizedBox(height: 12),
        AppTextField(controller: _message, label: 'Message (optional)', maxLines: 2),
        const SizedBox(height: 12),
        FieldRow([
          DateField(label: 'Valid until', value: _expires, allowClear: true, hint: 'Business default', onChanged: (d) => setState(() => _expires = d), firstDate: DateTime.now(), lastDate: DateTime(2100)),
          AppTextField(controller: _code, label: 'Printed code (optional)', textCapitalization: TextCapitalization.characters),
        ]),
        const SizedBox(height: 14),
        if (_error != null) ErrorBox(_error!),
        AppButton('Sell card', icon: Icons.check_rounded, loading: _saving, expand: true, onPressed: _save),
      ],
    );
  }
}

class _CardDetail extends ConsumerWidget {
  const _CardDetail({required this.card});

  final GiftCard card;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final user = ref.watch(currentUserProvider);
    final txns = ref.watch(giftCardTxnsProvider(card.id));
    void refresh() {
      ref.invalidate(giftCardsProvider);
      ref.invalidate(giftCardTxnsProvider(card.id));
      ref.invalidate(giftCardReportProvider);
      ref.invalidate(paymentAccountsProvider);
    }

    Future<void> topUp() async {
      final done = await showAppSheet<bool>(context, title: 'Add money to ${card.code}', builder: (_) => _TopUpForm(code: card.code));
      if (done == true) {
        refresh();
        if (context.mounted) Navigator.pop(context);
      }
    }

    Future<void> voidCard() async {
      final reason = await reasonDialog(context, title: 'Void this card?', message: 'Only a card nobody has used can be voided. The money goes back to the account it came from.', confirmLabel: 'Void card');
      if (reason == null || !context.mounted) return;
      final ok = await runAction(context, () => ref.read(marketingRepoProvider).voidCard(card.id, reason, null), done: 'Card voided');
      if (ok) {
        refresh();
        if (context.mounted) Navigator.pop(context);
      }
    }

    Future<void> writeOff() async {
      final reason = await reasonDialog(context, title: 'Write off the balance?', message: 'The ${Fmt.money(card.balance)} left on this expired card is removed from what you owe card holders. It is not counted as sales income.', confirmLabel: 'Write off');
      if (reason == null || !context.mounted) return;
      final ok = await runAction(context, () => ref.read(marketingRepoProvider).writeOffCard(card.id, reason), done: 'Balance written off');
      if (ok) {
        refresh();
        if (context.mounted) Navigator.pop(context);
      }
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AppCard(
          color: c.surfaceMuted,
          child: Row(
            children: [
              Expanded(child: Fact('Balance', Fmt.money(card.balance))),
              Expanded(child: Fact('Sold for', Fmt.money(card.initialAmount))),
              Expanded(child: Fact('Status', titleCase(card.status))),
            ],
          ),
        ),
        const SizedBox(height: 10),
        InfoRow('Receipt', card.receiptNo ?? '-'),
        if (card.recipientName != null) InfoRow('Recipient', '${card.recipientName}${card.recipientPhone == null ? '' : '  |  ${card.recipientPhone}'}'),
        if (card.buyerName != null) InfoRow('Bought by', card.buyerName!),
        InfoRow('Expires', card.expiresOn == null ? 'Never' : Fmt.date(card.expiresOn)),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            if (user.can(Perm.giftcardsSell) && card.status == 'active') AppButton('Add money', icon: Icons.add_rounded, dense: true, kind: ButtonKind.secondary, onPressed: topUp),
            if (user.can(Perm.giftcardsManage) && card.status == 'active' && card.balance == card.initialAmount) AppButton('Void', icon: Icons.block_rounded, dense: true, kind: ButtonKind.danger, onPressed: voidCard),
            if (user.can(Perm.giftcardsManage) && card.status == 'expired' && card.balance > 0) AppButton('Write off balance', icon: Icons.delete_sweep_outlined, dense: true, kind: ButtonKind.danger, onPressed: writeOff),
          ],
        ),
        const SizedBox(height: 14),
        const SectionHeader('History'),
        txns.when(
          loading: () => const Padding(padding: EdgeInsets.all(16), child: Center(child: CircularProgressIndicator())),
          error: (e, _) => ErrorState(message: friendlyError(e), onRetry: () => ref.invalidate(giftCardTxnsProvider(card.id))),
          data: (rows) => Column(
            children: [
              for (final t in rows)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 5),
                  child: Row(
                    children: [
                      Expanded(child: Text(titleCase(t['txn_type'] as String), style: const TextStyle(fontWeight: FontWeight.w700))),
                      Text(Fmt.dateTime(parseDate(t['created_at'])), style: context.text.bodySmall?.copyWith(color: c.textMuted)),
                      const SizedBox(width: 12),
                      SizedBox(width: 90, child: MoneyText(dbl(t['amount']), signed: true, style: const TextStyle(fontWeight: FontWeight.w800))),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

class _TopUpForm extends ConsumerStatefulWidget {
  const _TopUpForm({required this.code});

  final String code;

  @override
  ConsumerState<_TopUpForm> createState() => _TopUpFormState();
}

class _TopUpFormState extends ConsumerState<_TopUpForm> {
  final _amount = TextEditingController();
  String? _accountId;
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _amount.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (Fmt.parse(_amount.text) <= 0) return setState(() => _error = 'Enter the amount to add.');
    if (_accountId == null) return setState(() => _error = 'Choose how the customer pays.');
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await ref.read(marketingRepoProvider).topUp(widget.code, Fmt.parse(_amount.text), _accountId!);
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) setState(() {
        _saving = false;
        _error = friendlyError(e);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final accounts = (ref.watch(paymentAccountsProvider).valueOrNull ?? const <PaymentAccount>[]).where((a) => a.isActive).toList();
    if (_accountId == null && accounts.isNotEmpty) _accountId = accounts.firstWhere((a) => a.isCash, orElse: () => accounts.first).id;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        MoneyField(controller: _amount, label: 'Amount to add', autofocus: true),
        const SizedBox(height: 12),
        PickerField<String>(label: 'Paid by', value: _accountId, options: [for (final a in accounts) PickerOption(a.id, a.name)], onChanged: (v) => setState(() => _accountId = v)),
        const SizedBox(height: 14),
        if (_error != null) ErrorBox(_error!),
        AppButton('Add money', icon: Icons.check_rounded, loading: _saving, expand: true, onPressed: _save),
      ],
    );
  }
}
