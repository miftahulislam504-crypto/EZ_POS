import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/providers.dart';
import '../data/refresh.dart';
import '../theme/app_colors.dart';
import 'feedback.dart';
import 'glass.dart';
import 'layout.dart';
import 'surfaces.dart';

/// Shows the location the person is working in and lets them change it (branch-wise POS and stock).
/// A person who is limited to one branch sees the name only. A business with one location does not see it at all.
class BranchSwitcher extends ConsumerWidget {
  const BranchSwitcher({super.key, this.inverted = false, this.expand = false});

  /// Light text for the dark sidebar.
  final bool inverted;
  final bool expand;

  Future<void> _open(BuildContext context, WidgetRef ref) async {
    await showAppSheet<void>(
      context,
      title: 'Working location',
      builder: (ctx) => _LocationList(onDone: () => Navigator.pop(ctx)),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final user = ref.watch(currentUserProvider);
    final locations = ref.watch(locationsProvider).valueOrNull ?? const [];
    if (locations.length < 2 && !user.branchRestricted) return const SizedBox.shrink();

    final c = context.colors;
    final fg = inverted ? Colors.white : c.text;
    final bg = inverted ? c.sidebarActive.withValues(alpha: 0.5) : (GlassScope.of(context) ? Glass.hairline : c.surfaceMuted);
    final canChange = !user.branchRestricted && locations.length > 1;

    final pill = Material(
      color: bg,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: canChange ? () => _open(context, ref) : null,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
          child: Row(
            mainAxisSize: expand ? MainAxisSize.max : MainAxisSize.min,
            children: [
              Icon(Icons.storefront_outlined, size: 18, color: inverted ? c.sidebarMuted : c.primary),
              const SizedBox(width: 8),
              Flexible(
                child: Text(user.branchName, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: fg, fontWeight: FontWeight.w700, fontSize: 13)),
              ),
              if (canChange) ...[
                const SizedBox(width: 4),
                Icon(Icons.unfold_more_rounded, size: 18, color: inverted ? c.sidebarMuted : c.textMuted),
              ] else if (user.branchRestricted) ...[
                const SizedBox(width: 6),
                Icon(Icons.lock_outline_rounded, size: 15, color: inverted ? c.sidebarMuted : c.textMuted),
              ],
            ],
          ),
        ),
      ),
    );
    return Tooltip(message: canChange ? 'Change working location' : 'Your branch', child: pill);
  }
}

class _LocationList extends ConsumerWidget {
  const _LocationList({required this.onDone});

  final VoidCallback onDone;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final user = ref.watch(currentUserProvider);
    final locations = ref.watch(locationsProvider).valueOrNull ?? const [];
    final chosen = ref.watch(activeBranchProvider);

    Future<void> pick(String id, String name) async {
      await ref.read(activeBranchProvider.notifier).choose(id, name);
      refreshAfterTransaction(ref);
      onDone();
      if (context.mounted) showToast(context, 'Now working in $name');
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('POS, stock and cash follow the location you choose here. Reports can still compare all locations.', style: context.text.bodySmall?.copyWith(color: c.textMuted)),
        const SizedBox(height: 12),
        Flexible(
          child: ListView(
            shrinkWrap: true,
            children: [
              for (final l in locations)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: AppCard(
                    onTap: () => pick(l.id, l.name),
                    borderColor: l.id == user.branchId ? c.primary : null,
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                    child: Row(
                      children: [
                        IconBadge(l.kind == 'warehouse' ? Icons.warehouse_outlined : Icons.storefront_outlined, tone: l.id == user.branchId ? Tone.brand : Tone.neutral, size: 38),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(l.name, style: const TextStyle(fontWeight: FontWeight.w800)),
                              Text(l.kind == 'warehouse' ? 'Warehouse, no sales' : (l.allowSales ? 'Branch' : 'Branch, sales off'), style: context.text.bodySmall?.copyWith(color: c.textMuted)),
                            ],
                          ),
                        ),
                        if (l.id == user.branchId) Icon(Icons.check_circle_rounded, color: c.primary),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
        if (chosen != null)
          TextButton.icon(
            onPressed: () async {
              await ref.read(activeBranchProvider.notifier).reset();
              refreshAfterTransaction(ref);
              onDone();
            },
            icon: const Icon(Icons.restart_alt_rounded, size: 18),
            label: const Text('Use my assigned branch'),
          ),
      ],
    );
  }
}
