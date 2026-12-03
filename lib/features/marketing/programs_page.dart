import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/data/providers.dart';
import '../../core/errors.dart';
import '../../core/models/app_user.dart';
import '../../core/theme/app_colors.dart';
import '../../core/utils/format.dart';
import '../../core/widgets/buttons.dart';
import '../../core/widgets/feedback.dart';
import '../../core/widgets/inputs.dart';
import '../../core/widgets/layout.dart';
import '../../core/widgets/surfaces.dart';
import '../products/products_data.dart';
import '../settings/settings_data.dart';
import 'marketing_data.dart';
import 'p4_ui.dart';

/// Where every Phase 4 sales program is reached from. Each tile shows only if the person has the right for it.
class ProgramsHubPage extends ConsumerWidget {
  const ProgramsHubPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final user = ref.watch(currentUserProvider);
    final tiles = <(IconData, String, String, String, bool)>[
      (Icons.local_offer_outlined, 'Promotions and coupons', 'Discounts, buy-and-get offers and coupon codes', '/programs/promotions', user.can(Perm.promotionsManage)),
      (Icons.stars_rounded, 'Loyalty points', 'Earn on purchases and spend at checkout', '/programs/loyalty', user.canAny([Perm.loyaltyView, Perm.loyaltyManage])),
      (Icons.workspace_premium_outlined, 'Membership', 'Plans with a discount and bonus points', '/programs/membership', user.can(Perm.membershipManage)),
      (Icons.card_giftcard_rounded, 'Gift cards', 'Sell, check and reload prepaid cards', '/programs/gift-cards', user.canAny([Perm.giftcardsView, Perm.giftcardsSell])),
      (Icons.request_quote_outlined, 'Price lists', 'Wholesale and group prices by quantity', '/price-lists', user.can(Perm.pricelistsManage)),
      (Icons.inventory_2_outlined, 'Bundles', 'Several products sold together at one price', '/bundles', user.can(Perm.productsManage)),
    ].where((t) => t.$5).toList();

    return PageScaffold(
      title: 'Offers and loyalty',
      subtitle: 'Programs that bring customers back',
      maxWidth: 820,
      actions: [
        if (user.can(Perm.settingsManage)) IconButton(icon: const Icon(Icons.tune_rounded), tooltip: 'Program settings', onPressed: () => showAppSheet<void>(context, title: 'Program settings', builder: (_) => const _ProgramSettings()),),
      ],
      body: tiles.isEmpty
          ? const EmptyState(icon: Icons.lock_outline_rounded, title: 'Nothing here for your role', message: 'Ask the owner to give you access.')
          : ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 40),
              children: [
                for (final t in tiles)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: AppCard(
                      onTap: () => context.push(t.$4),
                      child: Row(
                        children: [
                          IconBadge(t.$1, tone: Tone.brand, size: 46),
                          const SizedBox(width: 14),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(t.$2, style: context.text.titleSmall?.copyWith(fontWeight: FontWeight.w800)),
                                const SizedBox(height: 2),
                                Text(t.$3, style: context.text.bodySmall?.copyWith(color: c.textMuted)),
                              ],
                            ),
                          ),
                          Icon(Icons.chevron_right_rounded, color: c.textMuted),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
    );
  }
}

/// Settings that belong to Phase 4 and live in the business settings: how long gift cards last and the order amount that
/// needs approval.
class _ProgramSettings extends ConsumerStatefulWidget {
  const _ProgramSettings();

  @override
  ConsumerState<_ProgramSettings> createState() => _ProgramSettingsState();
}

class _ProgramSettingsState extends ConsumerState<_ProgramSettings> {
  late final _gift = TextEditingController(text: _initial('gift_card_validity_months'));
  late final _po = TextEditingController(text: _initial('po_approval_amount'));
  bool _saving = false;
  String? _error;

  String _initial(String key) {
    final v = ref.read(currentUserProvider).business.settings[key];
    return v == null ? '' : v.toString();
  }

  @override
  void dispose() {
    _gift.dispose();
    _po.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final user = ref.read(currentUserProvider);
      await ref.read(settingsRepoProvider).saveSettings(user.business, {
        'gift_card_validity_months': _gift.text.trim().isEmpty ? null : int.tryParse(_gift.text.trim()),
        'po_approval_amount': _po.text.trim().isEmpty ? null : Fmt.parse(_po.text),
      });
      ref.invalidate(appUserProvider);
      if (mounted) {
        Navigator.pop(context);
        showToast(context, 'Settings saved');
      }
    } catch (e) {
      if (mounted) setState(() {
        _saving = false;
        _error = friendlyError(e);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AppTextField(controller: _gift, label: 'Gift cards stay valid for (months)', hint: 'Never expire', keyboardType: TextInputType.number, inputFormatters: [FilteringTextInputFormatter.digitsOnly]),
        const SizedBox(height: 12),
        MoneyField(controller: _po, label: 'Purchase orders at or above this amount need approval', hint: 'No approval needed'),
        const SizedBox(height: 14),
        if (_error != null) ErrorBox(_error!),
        AppButton('Save', icon: Icons.check_rounded, loading: _saving, expand: true, onPressed: _save),
      ],
    );
  }
}

final _bundlesProvider = FutureProvider.autoDispose<List<Product>>((ref) async {
  final rows = await ref.watch(supabaseProvider).from('products').select(productSelect).eq('product_type', 'combo').order('name');
  return [for (final r in rows) Product.fromRow(r)];
});

/// Bundles are products of type combo.
class BundlesPage extends ConsumerWidget {
  const BundlesPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final value = ref.watch(_bundlesProvider);
    final avail = ref.watch(comboAvailabilityProvider).valueOrNull ?? const <String, double>{};
    final canManage = ref.watch(currentUserProvider).can(Perm.productsManage);

    return PageScaffold(
      title: 'Bundles',
      subtitle: 'Products sold together at one price',
      maxWidth: 820,
      floatingActionButton: canManage ? FloatingActionButton.extended(onPressed: () => context.push('/bundles/new'), icon: const Icon(Icons.add_rounded), label: const Text('New bundle')) : null,
      body: AsyncBody<List<Product>>(
        value: value,
        onRetry: () => ref.invalidate(_bundlesProvider),
        builder: (items) {
          if (items.isEmpty) {
            return EmptyState(
              icon: Icons.inventory_2_outlined,
              title: 'No bundles yet',
              message: 'Group products into a kit or a combo with its own price. The cashier sells it with one tap.',
              actionLabel: canManage ? 'New bundle' : null,
              onAction: canManage ? () => context.push('/bundles/new') : null,
            );
          }
          return ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 100),
            children: [
              for (final b in items)
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: AppCard(
                    onTap: canManage ? () => context.push('/bundles/${b.id}') : null,
                    child: Row(
                      children: [
                        IconBadge(Icons.inventory_2_outlined, tone: b.isActive ? Tone.brand : Tone.neutral, size: 44),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Flexible(child: Text(b.name, style: const TextStyle(fontWeight: FontWeight.w800), overflow: TextOverflow.ellipsis)),
                                  if (!b.isActive) ...[const SizedBox(width: 8), const StatusPill('Off', dense: true)],
                                ],
                              ),
                              Text(
                                avail.containsKey(b.id) ? '${Fmt.qty(avail[b.id])} available from stock' : 'Availability follows the items',
                                style: context.text.bodySmall?.copyWith(color: (avail[b.id] ?? 1) <= 0 ? c.danger : c.textMuted),
                              ),
                            ],
                          ),
                        ),
                        MoneyText(b.sellingPrice, style: context.text.titleSmall?.copyWith(fontWeight: FontWeight.w800)),
                      ],
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}
