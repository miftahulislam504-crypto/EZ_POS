import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/theme/app_colors.dart';
import '../../core/utils/format.dart';
import '../../core/widgets/layout.dart';
import '../../core/widgets/surfaces.dart';
import '../customers/credit_data.dart';
import '../settings/settings_data.dart';
import 'pos_controller.dart';

class _SalespersonPick {
  const _SalespersonPick(this.id, this.name);

  /// Null id means the person ringing up the sale.
  final String? id;
  final String? name;
}

/// Shows who is credited with the sale (for commission) and lets the cashier choose another team member.
/// Left empty, the sale is credited to the person ringing it up.
class SalespersonTile extends ConsumerWidget {
  const SalespersonTile({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final cart = ref.watch(cartProvider);
    final notifier = ref.read(cartProvider.notifier);
    final chosen = cart.salespersonName;

    Future<void> pick() async {
      final r = await showAppSheet<_SalespersonPick>(context, title: 'Salesperson', maxWidth: 480, builder: (_) => _SalespersonList(selectedId: cart.salespersonId));
      if (r != null) notifier.setSalesperson(r.id, r.name);
    }

    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: pick,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
        decoration: BoxDecoration(color: c.surfaceMuted, borderRadius: BorderRadius.circular(12)),
        child: Row(
          children: [
            Icon(Icons.badge_outlined, size: 18, color: c.textMuted),
            const SizedBox(width: 8),
            Text('Salesperson', style: TextStyle(color: c.textMuted, fontSize: 12, fontWeight: FontWeight.w600)),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                chosen ?? 'Me (default)',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.end,
                style: TextStyle(fontWeight: FontWeight.w800, color: chosen == null ? c.textMuted : null),
              ),
            ),
            if (chosen != null)
              InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: () => notifier.setSalesperson(null, null),
                child: Padding(padding: const EdgeInsets.all(4), child: Icon(Icons.close_rounded, size: 16, color: c.textMuted)),
              ),
            Icon(Icons.expand_more_rounded, color: c.textMuted),
          ],
        ),
      ),
    );
  }
}

class _SalespersonList extends ConsumerWidget {
  const _SalespersonList({required this.selectedId});

  final String? selectedId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final members = ref.watch(membersProvider);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const IconBadge(Icons.person_outline_rounded, tone: Tone.neutral),
          title: const Text('Me (default)', style: TextStyle(fontWeight: FontWeight.w700)),
          subtitle: const Text('The person ringing up this sale'),
          trailing: selectedId == null ? Icon(Icons.check_circle_rounded, color: c.success) : null,
          onTap: () => Navigator.pop(context, const _SalespersonPick(null, null)),
        ),
        members.when(
          data: (items) => Column(
            children: [
              for (final m in items.where((m) => m.isActive))
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Avatar(m.name, size: 40),
                  title: Text(m.name, style: const TextStyle(fontWeight: FontWeight.w700)),
                  subtitle: Text(roleLabel(m.role)),
                  trailing: m.userId == selectedId ? Icon(Icons.check_circle_rounded, color: c.success) : null,
                  onTap: () => Navigator.pop(context, _SalespersonPick(m.userId, m.name)),
                ),
            ],
          ),
          loading: () => const Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator())),
          error: (_, __) => Padding(
            padding: const EdgeInsets.all(16),
            child: Text('The team list could not be loaded. The sale stays with you.', style: TextStyle(color: c.textMuted)),
          ),
        ),
        const SizedBox(height: 12),
      ],
    );
  }
}

/// One line with what a customer can still buy on credit. [saleDue] is the part of this sale that would go on credit; when it is
/// more than what is left the line turns amber and says so. Nothing is shown when the position cannot be read (for example offline).
class CreditLeftLine extends ConsumerStatefulWidget {
  const CreditLeftLine({super.key, required this.customerId, this.saleDue, this.refreshOnOpen = false});

  final String customerId;
  final double? saleDue;

  /// Reads the position again when the line first appears, so a balance that changed meanwhile is not shown stale.
  final bool refreshOnOpen;

  @override
  ConsumerState<CreditLeftLine> createState() => _CreditLeftLineState();
}

class _CreditLeftLineState extends ConsumerState<CreditLeftLine> {
  @override
  void initState() {
    super.initState();
    if (widget.refreshOnOpen) {
      Future.microtask(() {
        if (mounted) ref.invalidate(creditStatusProvider(widget.customerId));
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final s = ref.watch(creditStatusProvider(widget.customerId)).valueOrNull;
    if (s == null) return const SizedBox.shrink();

    final due = widget.saleDue ?? 0;
    final left = s.available ?? 0;
    final over = !s.onHold && s.hasLimit && due > left + 0.004;

    String title;
    String? detail;
    Tone tone = Tone.neutral;
    IconData icon = Icons.account_balance_wallet_outlined;
    String? value;

    if (s.onHold) {
      title = 'Credit hold';
      detail = 'Full payment only. A manager can override.';
      tone = Tone.danger;
      icon = Icons.block_rounded;
    } else if (!s.hasLimit) {
      title = 'Credit left';
      value = 'No limit set';
      detail = s.balance > 0.004 ? 'Owes ${Fmt.money(s.balance)}' : null;
    } else {
      title = 'Credit left';
      value = Fmt.money(left);
      detail = 'Limit ${Fmt.money(s.limit)}  |  Owes ${Fmt.money(s.balance > 0 ? s.balance : 0)}';
      if (over) {
        tone = Tone.warning;
        icon = Icons.warning_amber_rounded;
        detail = s.canOverride ? 'This sale goes above the credit left.' : 'This sale is above the credit left and needs approval.';
      }
    }

    final bg = tone == Tone.neutral ? c.surfaceMuted : tone.bg(context);
    final fg = tone == Tone.neutral ? c.textMuted : tone.fg(context);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(12)),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(padding: const EdgeInsets.only(top: 1), child: Icon(icon, size: 18, color: fg)),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: TextStyle(color: fg, fontSize: 12, fontWeight: FontWeight.w700)),
                if (detail != null) Text(detail, style: TextStyle(color: fg, fontSize: 11.5)),
              ],
            ),
          ),
          if (value != null) Text(value, style: TextStyle(color: tone == Tone.neutral ? null : fg, fontWeight: FontWeight.w800)),
        ],
      ),
    );
  }
}
