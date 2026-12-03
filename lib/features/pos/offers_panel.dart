import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/data/providers.dart';
import '../../core/theme/app_colors.dart';
import '../../core/utils/format.dart';
import '../../core/widgets/buttons.dart';
import '../../core/widgets/inputs.dart';
import '../../core/widgets/layout.dart';
import '../../core/widgets/surfaces.dart';
import '../marketing/marketing_data.dart';
import '../marketing/p4_ui.dart';
import 'pos_controller.dart';
import 'program_preview.dart';

/// What the database applied to the current sale, with the places to type a coupon or spend points.
class OffersBlock extends ConsumerWidget {
  const OffersBlock({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final cart = ref.watch(cartProvider);
    if (cart.isEmpty) return const SizedBox.shrink();
    final pricing = ref.watch(cartPricingProvider);
    final preview = pricing.preview;
    final notifier = ref.read(cartProvider.notifier);
    final customerId = cart.customer?.id;
    final summary = customerId == null ? null : ref.watch(loyaltySummaryProvider(customerId)).valueOrNull;
    final loyaltyOn = summary?['enabled'] == true;
    final balance = intOf0(summary?['balance']);
    final plan = summary?['membership'] is Map ? Map<String, dynamic>.from(summary!['membership'] as Map) : null;

    final notes = <Widget>[];
    if (pricing.offline) {
      notes.add(_Note(
        icon: Icons.cloud_off_rounded,
        text: 'No connection. Offers, coupons and points are applied when the sale is sent, so the final total can be lower.',
        color: c.warning,
        background: c.warningSoft,
      ));
    } else if (pricing.message != null) {
      notes.add(_Note(icon: Icons.error_outline_rounded, text: pricing.message!, color: c.danger, background: c.dangerSoft));
    }
    if (preview?.pointsError != null) {
      notes.add(_Note(icon: Icons.stars_rounded, text: preview!.pointsError!, color: c.danger, background: c.dangerSoft));
    }

    final rows = <Widget>[];
    if (plan != null) {
      final pct = dbl0(plan['discount_percent']);
      rows.add(_Chip(
        icon: Icons.workspace_premium_outlined,
        text: '${plan['name']} member${pct > 0 ? '  |  ${Fmt.qty(pct)}% off' : ''}',
        tone: Tone.brand,
      ));
    }
    if (preview != null) {
      for (final o in preview.offers) {
        rows.add(_Chip(icon: Icons.local_offer_outlined, text: '${o.label}  |  - ${Fmt.money(o.amount)}', tone: Tone.success));
      }
      for (final l in preview.lines) {
        if (l.listName != null) {
          rows.add(_Chip(icon: Icons.price_change_outlined, text: '${l.listName} prices', tone: Tone.info));
          break;
        }
      }
    }
    for (final code in cart.couponCodes) {
      final note = preview?.couponNotes.where((n) => n.code == code).firstOrNull;
      final tone = note == null ? Tone.neutral : (note.applied ? Tone.success : (note.blocks ? Tone.danger : Tone.warning));
      final detail = note == null ? 'checking' : (note.applied ? 'applied' : (note.reason ?? 'not applied'));
      rows.add(_Chip(
        icon: Icons.confirmation_number_outlined,
        text: '$code  |  $detail',
        tone: tone,
        onRemove: () => notifier.removeCoupon(code),
      ));
    }
    if (cart.redeemPoints > 0 && preview?.pointsError == null) {
      rows.add(_Chip(
        icon: Icons.stars_rounded,
        text: '${cart.redeemPoints} points  |  - ${Fmt.money(preview?.loyaltyDiscount ?? 0)}',
        tone: Tone.success,
        onRemove: () => notifier.setRedeemPoints(0),
      ));
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ...notes,
          if (rows.isNotEmpty) Wrap(spacing: 8, runSpacing: 6, children: rows),
          const SizedBox(height: 6),
          Row(
            children: [
              TextButton.icon(
                onPressed: () => showCouponSheet(context, ref),
                icon: const Icon(Icons.confirmation_number_outlined, size: 18),
                label: const Text('Coupon'),
              ),
              if (customerId != null && loyaltyOn && balance > 0)
                TextButton.icon(
                  onPressed: () => showPointsSheet(context, ref),
                  icon: const Icon(Icons.stars_rounded, size: 18),
                  label: Text('Use points ($balance)'),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

int intOf0(dynamic v) => v is num ? v.toInt() : int.tryParse('${v ?? 0}') ?? 0;
double dbl0(dynamic v) => v is num ? v.toDouble() : double.tryParse('${v ?? 0}') ?? 0;

class _Note extends StatelessWidget {
  const _Note({required this.icon, required this.text, required this.color, required this.background});

  final IconData icon;
  final String text;
  final Color color;
  final Color background;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(color: background, borderRadius: BorderRadius.circular(12)),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 16, color: color),
          const SizedBox(width: 8),
          Expanded(child: Text(text, style: TextStyle(color: color, fontWeight: FontWeight.w700, fontSize: 12.5))),
        ],
      ),
    );
  }
}

class _Chip extends StatelessWidget {
  const _Chip({required this.icon, required this.text, required this.tone, this.onRemove});

  final IconData icon;
  final String text;
  final Tone tone;
  final VoidCallback? onRemove;

  @override
  Widget build(BuildContext context) {
    final fg = tone.fg(context);
    return Container(
      padding: EdgeInsets.fromLTRB(10, 5, onRemove == null ? 10 : 4, 5),
      decoration: BoxDecoration(color: tone.bg(context), borderRadius: BorderRadius.circular(20)),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: fg),
          const SizedBox(width: 6),
          Flexible(child: Text(text, style: TextStyle(color: fg, fontWeight: FontWeight.w800, fontSize: 12))),
          if (onRemove != null)
            InkWell(
              borderRadius: BorderRadius.circular(12),
              onTap: onRemove,
              child: Padding(padding: const EdgeInsets.all(3), child: Icon(Icons.close_rounded, size: 14, color: fg)),
            ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------- coupon

Future<void> showCouponSheet(BuildContext context, WidgetRef ref) {
  return showAppSheet<void>(
    context,
    title: 'Coupon code',
    maxWidth: 440,
    builder: (_) => const _CouponForm(),
  );
}

class _CouponForm extends ConsumerStatefulWidget {
  const _CouponForm();

  @override
  ConsumerState<_CouponForm> createState() => _CouponFormState();
}

class _CouponFormState extends ConsumerState<_CouponForm> {
  final _code = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _code.dispose();
    super.dispose();
  }

  void _add() {
    final err = ref.read(cartProvider.notifier).addCoupon(_code.text);
    if (err != null) {
      setState(() => _error = err);
      return;
    }
    Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_error != null) ErrorBox(_error!),
        AppTextField(
          controller: _code,
          label: 'Code',
          hint: 'For example SAVE10',
          autofocus: true,
          inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[A-Za-z0-9\-_]')), _UpperCase()],
          onSubmitted: (_) => _add(),
        ),
        const SizedBox(height: 8),
        Text('The price is checked as soon as the code is added. A code that does not fit this sale shows the reason.',
            style: context.text.bodySmall?.copyWith(color: context.colors.textMuted)),
        const SizedBox(height: 18),
        AppButton('Add coupon', expand: true, onPressed: _add),
      ],
    );
  }
}

class _UpperCase extends TextInputFormatter {
  @override
  TextEditingValue formatEditUpdate(TextEditingValue oldValue, TextEditingValue newValue) =>
      newValue.copyWith(text: newValue.text.toUpperCase());
}

// ---------------------------------------------------------------- loyalty points

Future<void> showPointsSheet(BuildContext context, WidgetRef ref) {
  return showAppSheet<void>(context, title: 'Use loyalty points', maxWidth: 440, builder: (_) => const _PointsForm());
}

class _PointsForm extends ConsumerStatefulWidget {
  const _PointsForm();

  @override
  ConsumerState<_PointsForm> createState() => _PointsFormState();
}

class _PointsFormState extends ConsumerState<_PointsForm> {
  late final TextEditingController _points = TextEditingController(text: ref.read(cartProvider).redeemPoints > 0 ? '${ref.read(cartProvider).redeemPoints}' : '');
  String? _error;

  @override
  void dispose() {
    _points.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final cart = ref.watch(cartProvider);
    final customerId = cart.customer?.id;
    if (customerId == null) return const Text('Select a customer to use points.');
    final summary = ref.watch(loyaltySummaryProvider(customerId)).valueOrNull;
    final preview = ref.watch(cartPricingProvider).preview;
    final balance = intOf0(summary?['balance']);
    final value = dbl0(summary?['redeem_value']);
    final minPts = intOf0(summary?['min_redeem_points']);
    final maxPct = dbl0(summary?['max_redeem_percent']);
    final payable = preview?.loyaltyPayableBefore ?? 0;
    // the most points the bill can take: a share of what is left to pay, never more than the balance
    final byBill = value > 0 ? (payable * maxPct / 100 / value).floor() : 0;
    final maxPts = byBill < balance ? byBill : balance;
    final entered = int.tryParse(_points.text.trim()) ?? 0;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_error != null) ErrorBox(_error!),
        AppCard(
          color: c.surfaceMuted,
          child: Column(
            children: [
              InfoRow('Points balance', '$balance'),
              if (value > 0) InfoRow('Worth', Fmt.money(balance * value)),
              if (value > 0) InfoRow('One point', Fmt.money(value)),
              if (minPts > 0) InfoRow('Minimum to use', '$minPts points'),
              InfoRow('Most this bill can take', '$maxPts points', bold: true),
            ],
          ),
        ),
        const SizedBox(height: 14),
        AppTextField(
          controller: _points,
          label: 'Points to use',
          keyboardType: TextInputType.number,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly],
          autofocus: true,
          onChanged: (_) => setState(() => _error = null),
          helper: entered > 0 && value > 0 ? 'Takes ${Fmt.money(entered * value)} off the bill' : null,
        ),
        const SizedBox(height: 10),
        Wrap(spacing: 8, children: [
          ActionChip(label: const Text('Use the most'), onPressed: maxPts > 0 ? () => setState(() => _points.text = '$maxPts') : null),
          if (cart.redeemPoints > 0)
            ActionChip(
              label: const Text('Do not use points'),
              onPressed: () {
                ref.read(cartProvider.notifier).setRedeemPoints(0);
                Navigator.pop(context);
              },
            ),
        ]),
        const SizedBox(height: 18),
        AppButton('Apply points', expand: true, onPressed: () {
          if (entered <= 0) {
            setState(() => _error = 'Enter the number of points to use.');
          } else if (entered > balance) {
            setState(() => _error = 'The customer has only $balance points.');
          } else if (entered < minPts) {
            setState(() => _error = 'At least $minPts points are needed.');
          } else if (entered > maxPts) {
            setState(() => _error = 'At most $maxPts points can be used on this bill.');
          } else {
            ref.read(cartProvider.notifier).setRedeemPoints(entered);
            Navigator.pop(context);
          }
        }),
      ],
    );
  }
}
