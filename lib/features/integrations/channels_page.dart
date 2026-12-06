import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/config/app_config.dart';
import '../../core/data/common_data.dart';
import '../../core/errors.dart';
import '../../core/theme/app_colors.dart';
import '../../core/utils/format.dart';
import '../../core/widgets/buttons.dart';
import '../../core/widgets/feedback.dart';
import '../../core/widgets/inputs.dart';
import '../../core/widgets/layout.dart';
import '../../core/widgets/surfaces.dart';
import 'integrations_data.dart';

const _kinds = {'woocommerce': 'WooCommerce', 'shopify': 'Shopify', 'facebook': 'Facebook shop', 'daraz': 'Daraz or marketplace', 'custom': 'Own website', 'other': 'Other'};

/// Online shops connected to EZ POS. Each has an API key; the shop reads the catalogue with live stock and sends orders,
/// and every order becomes an ordinary sale.
class ChannelsPage extends ConsumerWidget {
  const ChannelsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final channels = ref.watch(channelsProvider);
    final orders = ref.watch(channelOrdersProvider);
    final c = context.colors;
    final api = AppConfig.supabaseUrl.isEmpty ? '<your Supabase URL>/functions/v1/ecommerce-api' : '${AppConfig.supabaseUrl}/functions/v1/ecommerce-api';
    return PageScaffold(
      title: 'Sales channels',
      subtitle: 'Online shops and marketplaces',
      maxWidth: 860,
      floatingActionButton: FloatingActionButton.extended(onPressed: () => _create(context, ref), icon: const Icon(Icons.add_rounded), label: const Text('Connect a shop')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 96),
        children: [
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(color: c.primarySoft, borderRadius: BorderRadius.circular(14)),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('API address', style: context.text.labelMedium?.copyWith(fontWeight: FontWeight.w800)),
                const SizedBox(height: 4),
                SelectableText(api, style: context.text.bodySmall),
                const SizedBox(height: 6),
                Text('Send the key in the x-api-key header. GET /catalog lists products with stock; POST /orders sends an order. See docs/INTEGRATIONS.md.', style: context.text.bodySmall?.copyWith(color: c.textMuted)),
              ],
            ),
          ),
          const SizedBox(height: 16),
          AsyncBody<List<SalesChannel>>(
            value: channels,
            onRetry: () => ref.invalidate(channelsProvider),
            builder: (rows) {
              if (rows.isEmpty) return const EmptyState(icon: Icons.storefront_outlined, title: 'No shops connected', message: 'Connect your online shop to sell the same stock in both places.');
              return Column(children: [for (final r in rows) _ChannelCard(channel: r)]);
            },
          ),
          const SizedBox(height: 16),
          const SectionHeader('Recent online orders'),
          AsyncBody<List<ChannelOrder>>(
            value: orders,
            onRetry: () => ref.invalidate(channelOrdersProvider),
            builder: (rows) {
              if (rows.isEmpty) return Text('No orders received yet.', style: context.text.bodyMedium?.copyWith(color: c.textMuted));
              return Column(
                children: [
                  for (final o in rows)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: AppCard(
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Expanded(child: Text('${o.externalId}${o.customerName == null ? '' : '  |  ${o.customerName}'}', style: context.text.titleSmall?.copyWith(fontWeight: FontWeight.w700))),
                                if (o.total != null) MoneyText(o.total!, style: context.text.titleSmall?.copyWith(fontWeight: FontWeight.w800)),
                                const SizedBox(width: 8),
                                StatusPill(o.status == 'imported' ? 'Imported' : 'Failed', tone: o.status == 'imported' ? Tone.success : Tone.danger, dense: true),
                              ],
                            ),
                            Text(Fmt.dateTime(o.createdAt), style: context.text.bodySmall?.copyWith(color: c.textMuted)),
                            if (o.error != null) Padding(padding: const EdgeInsets.only(top: 4), child: Text(o.error!, style: context.text.bodySmall?.copyWith(color: c.danger))),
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

  Future<void> _create(BuildContext context, WidgetRef ref) async {
    final key = await showAppSheet<String>(context, title: 'Connect a shop', builder: (ctx) => const _CreateBody());
    ref.invalidate(channelsProvider);
    if (key == null || !context.mounted) return;
    await showKey(context, key);
  }
}

Future<void> showKey(BuildContext context, String key) {
  return showAppSheet<void>(
    context,
    title: 'API key',
    builder: (ctx) => Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(color: ctx.colors.surfaceMuted, borderRadius: BorderRadius.circular(12), border: Border.all(color: ctx.colors.border)),
            child: SelectableText(key, style: ctx.text.bodyMedium),
          ),
          const SizedBox(height: 8),
          Text('Copy it now. For safety it cannot be shown again; if it is lost, make a new key.', style: ctx.text.bodySmall?.copyWith(color: ctx.colors.textMuted)),
          const SizedBox(height: 14),
          AppButton('Copy key', icon: Icons.copy_rounded, expand: true, onPressed: () async {
            await Clipboard.setData(ClipboardData(text: key));
            if (ctx.mounted) showToast(ctx, 'Key copied');
          }),
        ],
      ),
    ),
  );
}

class _CreateBody extends ConsumerStatefulWidget {
  const _CreateBody();

  @override
  ConsumerState<_CreateBody> createState() => _CreateBodyState();
}

class _CreateBodyState extends ConsumerState<_CreateBody> {
  final _name = TextEditingController();
  String _kind = 'custom';
  String? _accountId;
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _go() async {
    if (_name.text.trim().isEmpty) {
      setState(() => _error = 'Give the shop a name.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final res = await ref.read(integrationsRepoProvider).createChannel(name: _name.text.trim(), kind: _kind, accountId: _accountId);
      if (mounted) Navigator.pop(context, res['api_key'] as String);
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
    final accounts = (ref.watch(paymentAccountsProvider).valueOrNull ?? const <PaymentAccount>[]).where((a) => a.isActive).toList();
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            AppTextField(controller: _name, label: 'Shop name', hint: 'For example My web shop', textCapitalization: TextCapitalization.words),
            const SizedBox(height: 12),
            PickerField<String>(label: 'Kind', value: _kind, options: [for (final e in _kinds.entries) PickerOption(e.key, e.value)], onChanged: (v) => setState(() => _kind = v ?? 'custom')),
            const SizedBox(height: 12),
            PickerField<String>(
              label: 'Account for orders paid online',
              hint: 'Optional',
              value: _accountId,
              allowClear: true,
              options: [for (final a in accounts) PickerOption(a.id, a.name)],
              onChanged: (v) => setState(() => _accountId = v),
            ),
            const SizedBox(height: 4),
            Text('Stock is taken from your current branch. Orders sent as paid are recorded in the account above; others stay due.', style: context.text.bodySmall?.copyWith(color: c.textMuted)),
            if (_error != null) Padding(padding: const EdgeInsets.only(top: 10), child: Text(_error!, style: TextStyle(color: c.danger))),
            const SizedBox(height: 16),
            AppButton('Connect and get key', expand: true, loading: _saving, onPressed: _go),
          ],
        ),
      ),
    );
  }
}

class _ChannelCard extends ConsumerWidget {
  const _ChannelCard({required this.channel});

  final SalesChannel channel;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: AppCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(child: Text(channel.name, style: context.text.titleSmall?.copyWith(fontWeight: FontWeight.w800))),
                Switch(
                  value: channel.isActive,
                  onChanged: (v) async {
                    try {
                      await ref.read(integrationsRepoProvider).setChannelActive(channel.id, v);
                      ref.invalidate(channelsProvider);
                    } catch (e) {
                      if (context.mounted) showToast(context, friendlyError(e), error: true);
                    }
                  },
                ),
              ],
            ),
            Text('${_kinds[channel.kind] ?? channel.kind}  |  key ${channel.keyPrefix}...  |  ${channel.lastUsedAt == null ? 'never used' : 'last used ${Fmt.dateTime(channel.lastUsedAt)}'}', style: context.text.bodySmall?.copyWith(color: c.textMuted)),
            const SizedBox(height: 10),
            AppButton('Make a new key', dense: true, kind: ButtonKind.secondary, icon: Icons.key_rounded, onPressed: () async {
              final ok = await confirmDialog(context, title: 'Make a new key?', message: 'The old key stops working at once. Update the shop with the new one.', confirmLabel: 'Make new key');
              if (!ok) return;
              try {
                final key = await ref.read(integrationsRepoProvider).rotateChannelKey(channel.id);
                ref.invalidate(channelsProvider);
                if (context.mounted) await showKey(context, key);
              } catch (e) {
                if (context.mounted) showToast(context, friendlyError(e), error: true);
              }
            }),
          ],
        ),
      ),
    );
  }
}
