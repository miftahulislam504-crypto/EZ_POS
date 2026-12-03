import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/data/providers.dart';
import '../../core/models/app_user.dart';
import '../../core/theme/app_colors.dart';
import '../../core/utils/format.dart';
import '../../core/utils/json.dart';
import '../../core/widgets/buttons.dart';
import '../../core/widgets/feedback.dart';
import '../../core/widgets/inputs.dart';
import '../../core/widgets/surfaces.dart';
import '../customers/customers_data.dart';
import '../marketing/p4_ui.dart';
import '../settings/settings_data.dart';
import 'crm_activity_form.dart';
import 'crm_data.dart';
import 'segment_builder.dart';

/// What the shop knows about one customer as a buyer: pattern, consent, tags, assigned person, notes and follow-ups.
class CustomerCrmTab extends ConsumerWidget {
  const CustomerCrmTab({super.key, required this.customer});

  final Customer customer;

  void _reload(WidgetRef ref) {
    ref.invalidate(customerCrmProvider(customer.id));
    ref.invalidate(customerProvider(customer.id));
    ref.invalidate(crmTasksProvider);
    ref.invalidate(crmOverviewProvider);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final user = ref.watch(currentUserProvider);
    final canManage = user.can(Perm.crmManage);
    final canConsent = canManage || user.can(Perm.customersManage);
    final repo = ref.read(crmRepoProvider);
    final value = ref.watch(customerCrmProvider(customer.id));
    final members = ref.watch(membersProvider).valueOrNull ?? const <Member>[];

    return AsyncBody<Map<String, dynamic>>(
      value: value,
      onRetry: () => _reload(ref),
      builder: (p) {
        final i = asMap(p['insight'] ?? const {});
        final tags = [for (final t in (i['tags'] as List? ?? const [])) t.toString()];
        final activities = asRows(p['activities']);
        final top = asRows(p['top_products']);
        final segment = i['segment'] as String?;
        final assigned = members.where((m) => m.userId == i['assigned_to']).firstOrNull;
        final optIn = i['marketing_opt_in'] == true;

        return ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 60),
          children: [
            AppCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(children: [
                    if (segment != null) StatusPill(segment, tone: segmentTone(segment)),
                    const SizedBox(width: 10),
                    Expanded(child: Text(crmRfmHints[segment] ?? '', style: context.text.bodySmall?.copyWith(color: c.textMuted))),
                  ]),
                  const SizedBox(height: 14),
                  Row(children: [
                    Expanded(child: Fact('Orders', '${intOf(i['orders'])}')),
                    Expanded(child: Fact('Spend', Fmt.money(dbl(i['spend'])))),
                    Expanded(child: Fact('Average order', Fmt.money(dbl(i['avg_order'])))),
                  ]),
                  const SizedBox(height: 12),
                  Row(children: [
                    Expanded(child: Fact('First purchase', i['first_purchase'] == null ? '-' : Fmt.date(parseDate(i['first_purchase'])))),
                    Expanded(child: Fact('Last purchase', i['last_purchase'] == null ? '-' : Fmt.date(parseDate(i['last_purchase'])))),
                    Expanded(child: Fact('Days since', i['days_since'] == null ? '-' : '${intOf(i['days_since'])}')),
                  ]),
                  if (i['r'] != null) ...[
                    const SizedBox(height: 12),
                    Text('Recency ${intOf(i['r'])}   Frequency ${intOf(i['f'])}   Value ${intOf(i['m'])}   (1 lowest, 5 highest)', style: context.text.bodySmall?.copyWith(color: c.textMuted)),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 12),
            AppCard(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
              child: SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Agrees to marketing messages', style: TextStyle(fontWeight: FontWeight.w700)),
                subtitle: const Text('Offers and campaigns go only to customers who agreed.'),
                value: optIn,
                onChanged: canConsent
                    ? (v) async {
                        if (await runAction(context, () => repo.setMarketingOptIn(customer.id, v), done: v ? 'Marketing messages allowed' : 'Marketing messages stopped')) _reload(ref);
                      }
                    : null,
              ),
            ),
            const SizedBox(height: 12),
            const SectionHeader('Tags'),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                for (final t in tags)
                  InputChip(
                    label: Text(t),
                    onDeleted: canManage
                        ? () async {
                            if (await runAction(context, () => repo.removeTag(customer.id, t))) _reload(ref);
                          }
                        : null,
                  ),
                if (canManage)
                  ActionChip(
                    avatar: const Icon(Icons.add_rounded, size: 16),
                    label: const Text('Add tag'),
                    onPressed: () async {
                      final controller = TextEditingController();
                      final tag = await showDialog<String>(
                        context: context,
                        builder: (ctx) => AlertDialog(
                          title: const Text('Add a tag'),
                          content: AppTextField(controller: controller, label: 'Tag', hint: 'For example eid-offer', autofocus: true),
                          actions: [
                            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
                            FilledButton(onPressed: () => Navigator.pop(ctx, controller.text.trim()), child: const Text('Add')),
                          ],
                        ),
                      );
                      controller.dispose();
                      if (tag == null || tag.isEmpty || !context.mounted) return;
                      if (await runAction(context, () => repo.addTag(customer.id, tag))) {
                        ref.invalidate(crmTagsProvider);
                        _reload(ref);
                      }
                    },
                  ),
                if (tags.isEmpty && !canManage) Text('No tags', style: context.text.bodySmall?.copyWith(color: c.textMuted)),
              ],
            ),
            const SizedBox(height: 14),
            AppCard(
              child: Column(
                children: [
                  InfoRow('Looked after by', assigned?.name ?? (i['assigned_to'] == null ? 'Nobody yet' : 'A team member')),
                  InfoRow('Open service tickets', '${intOf(p['open_tickets'])}'),
                  InfoRow('Active warranties', '${intOf(p['active_warranties'])}'),
                  InfoRow('Open exchanges', '${intOf(p['open_exchanges'])}'),
                  if (canManage && members.isNotEmpty)
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton.icon(
                        icon: const Icon(Icons.person_outline_rounded, size: 18),
                        label: const Text('Change who looks after this customer'),
                        onPressed: () async {
                          final pick = await showDialog<String>(
                            context: context,
                            builder: (ctx) => SimpleDialog(
                              title: const Text('Looked after by'),
                              children: [
                                SimpleDialogOption(onPressed: () => Navigator.pop(ctx, ''), child: const Text('Nobody')),
                                for (final m in members.where((m) => m.isActive)) SimpleDialogOption(onPressed: () => Navigator.pop(ctx, m.userId), child: Text(m.name)),
                              ],
                            ),
                          );
                          if (pick == null || !context.mounted) return;
                          if (await runAction(context, () => repo.assignCustomer(customer.id, pick.isEmpty ? null : pick), done: 'Updated')) _reload(ref);
                        },
                      ),
                    ),
                ],
              ),
            ),
            if (top.isNotEmpty) ...[
              const SizedBox(height: 14),
              const SectionHeader('Buys most often'),
              AppCard(
                child: Column(
                  children: [
                    for (final t in top)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 5),
                        child: Row(children: [
                          Expanded(child: Text(t['product_name'] as String, style: const TextStyle(fontWeight: FontWeight.w700))),
                          Text('${Fmt.qty(dbl(t['qty']))} sold', style: context.text.bodySmall?.copyWith(color: c.textMuted)),
                          const SizedBox(width: 12),
                          MoneyText(dbl(t['value']), style: const TextStyle(fontWeight: FontWeight.w800)),
                        ]),
                      ),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 14),
            SectionHeader(
              'Notes and follow-ups',
              trailing: canManage
                  ? AppButton('Add', icon: Icons.add_rounded, dense: true, onPressed: () async {
                      if (await showActivityForm(context, customerId: customer.id, customerName: customer.name) == true) _reload(ref);
                    })
                  : null,
            ),
            if (activities.isEmpty)
              const EmptyState(icon: Icons.sticky_note_2_outlined, title: 'Nothing logged yet', message: 'Record calls, visits, complaints and follow-ups so anyone on the team knows the history.')
            else
              for (final a in activities)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: AppCard(
                    padding: const EdgeInsets.all(14),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Wrap(spacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
                                Text(a['subject'] as String, style: const TextStyle(fontWeight: FontWeight.w800)),
                                StatusPill(crmActivityKinds[a['kind']] ?? titleCase(a['kind'] as String), dense: true),
                                if (a['status'] == 'open') const StatusPill('Open', tone: Tone.warning, dense: true),
                                if (a['status'] == 'cancelled') const StatusPill('Cancelled', dense: true),
                              ]),
                              if (a['body'] != null) Padding(padding: const EdgeInsets.only(top: 2), child: Text(a['body'] as String)),
                              if (a['outcome'] != null) Text('Outcome: ${a['outcome']}', style: context.text.bodySmall),
                              const SizedBox(height: 2),
                              Text(
                                [
                                  Fmt.dateTime(parseDate(a['created_at'])),
                                  if (a['by_name'] != null) '${a['by_name']}',
                                  if (a['due_on'] != null) 'due ${Fmt.date(parseDate(a['due_on']))}',
                                  if (a['assigned_name'] != null) 'for ${a['assigned_name']}',
                                ].join('  |  '),
                                style: context.text.bodySmall?.copyWith(color: c.textMuted),
                              ),
                            ],
                          ),
                        ),
                        if (a['status'] == 'open' && canManage)
                          IconButton(
                            tooltip: 'Finish',
                            icon: Icon(Icons.check_rounded, color: c.success),
                            onPressed: () async {
                              if (await finishTask(context, ref, a['id'] as String)) _reload(ref);
                            },
                          ),
                      ],
                    ),
                  ),
                ),
          ],
        );
      },
    );
  }
}
