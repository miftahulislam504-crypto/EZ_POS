import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/data/providers.dart';
import '../../core/errors.dart';
import '../../core/models/app_user.dart';
import '../../core/theme/app_colors.dart';
import '../../core/utils/format.dart';
import '../../core/utils/json.dart';
import '../../core/widgets/buttons.dart';
import '../../core/widgets/feedback.dart';
import '../../core/widgets/inputs.dart';
import '../../core/widgets/layout.dart';
import '../../core/widgets/surfaces.dart';
import '../marketing/p4_ui.dart';
import '../pos/customer_picker.dart';
import 'campaign_form.dart';
import 'crm_data.dart';
import 'crm_activity_form.dart';
import 'segment_builder.dart';

/// Customer insight, segments, follow-up tasks and campaigns.
class CrmPage extends ConsumerWidget {
  const CrmPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final user = ref.watch(currentUserProvider);
    final showCampaigns = user.can(Perm.crmCampaigns);
    return DefaultTabController(
      length: 3 + (showCampaigns ? 1 : 0),
      child: PageScaffold(
        title: 'Customer insight',
        subtitle: 'Segments, follow-ups and campaigns',
        maxWidth: 900,
        bottom: TabBar(isScrollable: true, tabs: [
          const Tab(text: 'Overview'),
          const Tab(text: 'Segments'),
          const Tab(text: 'Follow-ups'),
          if (showCampaigns) const Tab(text: 'Campaigns'),
        ]),
        body: TabBarView(children: [
          const _OverviewTab(),
          const _SegmentsTab(),
          const _TasksTab(),
          if (showCampaigns) const _CampaignsTab(),
        ]),
      ),
    );
  }
}

// ---------------------------------------------------------------- overview

class _OverviewTab extends ConsumerStatefulWidget {
  const _OverviewTab();

  @override
  ConsumerState<_OverviewTab> createState() => _OverviewTabState();
}

class _OverviewTabState extends ConsumerState<_OverviewTab> {
  int _days = 30;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final overview = ref.watch(crmOverviewProvider);
    final birthdays = ref.watch(crmBirthdaysProvider(_days));
    return RefreshIndicator(
      onRefresh: () async {
        ref.invalidate(crmOverviewProvider);
        ref.invalidate(crmBirthdaysProvider);
      },
      child: AsyncBody<Map<String, dynamic>>(
        value: overview,
        onRetry: () => ref.invalidate(crmOverviewProvider),
        builder: (o) {
          final segments = asRows(o['segments']);
          final repeat = o['repeat_rate'];
          return ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 60),
            children: [
              GridView.count(
                crossAxisCount: Breakpoints.isWide(context) ? 4 : 2,
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                mainAxisSpacing: 10,
                crossAxisSpacing: 10,
                childAspectRatio: 1.9,
                children: [
                  _Stat('Customers', '${intOf(o['customers'])}', Icons.people_alt_outlined),
                  _Stat('Have bought', '${intOf(o['buyers'])}', Icons.shopping_bag_outlined),
                  _Stat('Active in 90 days', '${intOf(o['active_90'])}', Icons.bolt_outlined, tone: Tone.success),
                  _Stat('New in 30 days', '${intOf(o['new_30'])}', Icons.person_add_alt_outlined, tone: Tone.info),
                  _Stat('Repeat buyers', repeat == null ? '-' : '${Fmt.qty(dbl(repeat))}%', Icons.repeat_rounded),
                  _Stat('Average spend', Fmt.money(dbl(o['avg_spend'])), Icons.payments_outlined),
                  _Stat('With membership', '${intOf(o['with_membership'])}', Icons.workspace_premium_outlined, tone: Tone.brand),
                  _Stat('Agreed to marketing', '${intOf(o['opted_in'])}', Icons.mark_email_read_outlined, tone: Tone.success),
                  _Stat('With a due balance', '${intOf(o['with_due'])}', Icons.account_balance_wallet_outlined, tone: Tone.warning),
                  _Stat('Birthdays in 7 days', '${intOf(o['birthdays_7'])}', Icons.cake_outlined, tone: Tone.info),
                  _Stat('Open follow-ups', '${intOf(o['open_tasks'])}', Icons.checklist_rounded),
                  _Stat('Overdue follow-ups', '${intOf(o['overdue_tasks'])}', Icons.alarm_rounded, tone: intOf(o['overdue_tasks']) > 0 ? Tone.danger : Tone.neutral),
                ],
              ),
              const SizedBox(height: 18),
              const SectionHeader('Buying patterns', subtitle: 'Worked out from how recently, how often and how much each customer buys'),
              if (segments.isEmpty)
                const EmptyState(icon: Icons.insights_outlined, title: 'No sales to analyse yet', message: 'Patterns appear once customers have bought.')
              else
                for (final s in segments)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: AppCard(
                      onTap: () => showSegmentResults(context, title: s['segment'] as String, rules: SegmentRules(segments: [s['segment'] as String])),
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(children: [
                                  StatusPill(s['segment'] as String, tone: segmentTone(s['segment'] as String?), dense: true),
                                  const SizedBox(width: 8),
                                  Text('${intOf(s['customers'])} customers', style: const TextStyle(fontWeight: FontWeight.w800)),
                                ]),
                                const SizedBox(height: 4),
                                Text(crmRfmHints[s['segment']] ?? '', style: context.text.bodySmall?.copyWith(color: c.textMuted)),
                              ],
                            ),
                          ),
                          MoneyText(dbl(s['spend']), style: const TextStyle(fontWeight: FontWeight.w800)),
                          Icon(Icons.chevron_right_rounded, color: c.textMuted),
                        ],
                      ),
                    ),
                  ),
              const SizedBox(height: 18),
              SectionHeader(
                'Upcoming birthdays',
                trailing: SegmentedButton<int>(
                  showSelectedIcon: false,
                  style: const ButtonStyle(visualDensity: VisualDensity.compact),
                  segments: const [ButtonSegment(value: 7, label: Text('7 days')), ButtonSegment(value: 30, label: Text('30 days'))],
                  selected: {_days},
                  onSelectionChanged: (v) => setState(() => _days = v.first),
                ),
              ),
              AsyncBody<List<Map<String, dynamic>>>(
                value: birthdays,
                builder: (rows) => rows.isEmpty
                    ? const EmptyState(icon: Icons.cake_outlined, title: 'No birthdays in this period', message: 'Add dates of birth on customer profiles to see them here.')
                    : Column(
                        children: [
                          for (final b in rows)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 8),
                              child: AppCard(
                                onTap: () => context.push('/customers/${b['customer_id']}'),
                                child: Row(
                                  children: [
                                    Avatar(b['name'] as String, size: 40),
                                    const SizedBox(width: 12),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          Text(b['name'] as String, style: const TextStyle(fontWeight: FontWeight.w800)),
                                          Text(b['phone'] as String? ?? 'No phone', style: context.text.bodySmall?.copyWith(color: c.textMuted)),
                                        ],
                                      ),
                                    ),
                                    StatusPill(intOf(b['days_to']) == 0 ? 'Today' : (intOf(b['days_to']) == 1 ? 'Tomorrow' : 'In ${intOf(b['days_to'])} days'),
                                        tone: intOf(b['days_to']) <= 1 ? Tone.success : Tone.info, dense: true),
                                  ],
                                ),
                              ),
                            ),
                        ],
                      ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _Stat extends StatelessWidget {
  const _Stat(this.label, this.value, this.icon, {this.tone = Tone.brand});

  final String label;
  final String value;
  final IconData icon;
  final Tone tone;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return AppCard(
      padding: const EdgeInsets.all(12),
      child: Row(
        children: [
          IconBadge(icon, tone: tone, size: 36),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(value, maxLines: 1, overflow: TextOverflow.ellipsis, style: context.text.titleMedium?.copyWith(fontWeight: FontWeight.w800)),
                Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: context.text.bodySmall?.copyWith(color: c.textMuted)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------- segments

class _SegmentsTab extends ConsumerWidget {
  const _SegmentsTab();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final user = ref.watch(currentUserProvider);
    final value = ref.watch(savedSegmentsProvider);
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
          child: Row(
            children: [
              Expanded(child: AppButton('Find customers', icon: Icons.manage_search_rounded, kind: ButtonKind.secondary, dense: true, onPressed: () => showSegmentBuilder(context))),
              if (user.can(Perm.crmManage)) ...[
                const SizedBox(width: 10),
                Expanded(child: AppButton('New segment', icon: Icons.add_rounded, dense: true, onPressed: () => showSegmentBuilder(context))),
              ],
            ],
          ),
        ),
        Expanded(
          child: AsyncBody<List<SavedSegment>>(
            value: value,
            onRetry: () => ref.invalidate(savedSegmentsProvider),
            builder: (items) {
              if (items.isEmpty) {
                return EmptyState(
                  icon: Icons.groups_2_outlined,
                  title: 'No saved segments yet',
                  message: 'A segment is a group of customers found by rules, for example customers who spent over 50,000 and have not bought for 60 days.',
                  actionLabel: user.can(Perm.crmManage) ? 'New segment' : null,
                  onAction: user.can(Perm.crmManage) ? () => showSegmentBuilder(context) : null,
                );
              }
              return ListView.separated(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 100),
                itemCount: items.length,
                separatorBuilder: (_, __) => const SizedBox(height: 10),
                itemBuilder: (_, i) {
                  final s = items[i];
                  return AppCard(
                    onTap: () => showSegmentResults(context, title: s.name, rules: s.rules),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            const IconBadge(Icons.groups_2_outlined, size: 40),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(s.name, style: const TextStyle(fontWeight: FontWeight.w800)),
                                  if (s.description != null) Text(s.description!, style: context.text.bodySmall?.copyWith(color: c.textMuted)),
                                ],
                              ),
                            ),
                            if (user.can(Perm.crmManage))
                              PopupMenuButton<String>(
                                onSelected: (v) async {
                                  if (v == 'edit') {
                                    showSegmentBuilder(context, initial: s);
                                  } else if (v == 'delete') {
                                    final ok = await confirmDialog(context, title: 'Delete "${s.name}"?', message: 'The customers stay. Campaigns already sent keep their history.', confirmLabel: 'Delete', danger: true);
                                    if (ok != true || !context.mounted) return;
                                    if (await runAction(context, () => ref.read(crmRepoProvider).deleteSegment(s.id), done: 'Segment deleted')) {
                                      ref.invalidate(savedSegmentsProvider);
                                    }
                                  }
                                },
                                itemBuilder: (_) => const [PopupMenuItem(value: 'edit', child: Text('Edit rules')), PopupMenuItem(value: 'delete', child: Text('Delete'))],
                              ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Wrap(spacing: 6, runSpacing: 6, children: [for (final d in s.rules.describe()) StatusPill(d, tone: Tone.neutral, dense: true)]),
                      ],
                    ),
                  );
                },
              );
            },
          ),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------- follow-ups

class _TasksTab extends ConsumerStatefulWidget {
  const _TasksTab();

  @override
  ConsumerState<_TasksTab> createState() => _TasksTabState();
}

class _TasksTabState extends ConsumerState<_TasksTab> {
  String _status = 'open';

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final user = ref.watch(currentUserProvider);
    final canManage = user.can(Perm.crmManage);
    final value = ref.watch(crmTasksProvider(_status));
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
          child: Row(
            children: [
              Expanded(
                child: ChipFilterInline<String>(
                  options: const {'open': 'Open', 'overdue': 'Overdue', 'done': 'Finished'},
                  value: _status,
                  onChanged: (v) => setState(() => _status = v),
                ),
              ),
              if (canManage)
                AppButton('New follow-up', icon: Icons.add_rounded, dense: true, onPressed: () async {
                  final pick = await showCustomerPicker(context);
                  if (pick == null || pick.customer == null || !context.mounted) return;
                  final done = await showActivityForm(context, customerId: pick.customer!.id, customerName: pick.customer!.name, startAsTask: true);
                  if (done == true) {
                    ref.invalidate(crmTasksProvider);
                    ref.invalidate(crmOverviewProvider);
                  }
                }),
            ],
          ),
        ),
        Expanded(
          child: AsyncBody<List<Map<String, dynamic>>>(
            value: value,
            onRetry: () => ref.invalidate(crmTasksProvider),
            builder: (rows) {
              if (rows.isEmpty) {
                return EmptyState(
                  icon: Icons.checklist_rounded,
                  title: _status == 'done' ? 'Nothing finished yet' : 'No follow-ups here',
                  message: 'Add a follow-up from a customer profile or with New follow-up, for example to call a customer about a due balance.',
                );
              }
              return ListView.separated(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 100),
                itemCount: rows.length,
                separatorBuilder: (_, __) => const SizedBox(height: 10),
                itemBuilder: (_, i) {
                  final t = rows[i];
                  final overdue = t['is_overdue'] == true;
                  final open = t['status'] == 'open';
                  return AppCard(
                    onTap: () => context.push('/customers/${t['customer_id']}'),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        IconBadge(open ? Icons.radio_button_unchecked_rounded : Icons.check_circle_outline_rounded, tone: overdue ? Tone.danger : (open ? Tone.warning : Tone.success), size: 40),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Wrap(spacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
                                Text(t['subject'] as String, style: const TextStyle(fontWeight: FontWeight.w800)),
                                StatusPill(crmActivityKinds[t['kind']] ?? titleCase(t['kind'] as String), tone: Tone.neutral, dense: true),
                                if (overdue) const StatusPill('Overdue', tone: Tone.danger, dense: true),
                                if (t['status'] == 'cancelled') const StatusPill('Cancelled', dense: true),
                              ]),
                              const SizedBox(height: 2),
                              Text('${t['customer_name']}${t['customer_phone'] == null ? '' : '  |  ${t['customer_phone']}'}', style: context.text.bodyMedium),
                              Text(
                                [
                                  if (t['due_on'] != null) 'Due ${Fmt.date(parseDate(t['due_on']))}',
                                  if (t['assigned_name'] != null) 'For ${t['assigned_name']}',
                                  if (t['outcome'] != null) '${t['outcome']}',
                                ].join('  |  '),
                                style: context.text.bodySmall?.copyWith(color: c.textMuted),
                              ),
                              if (t['body'] != null) Padding(padding: const EdgeInsets.only(top: 2), child: Text(t['body'] as String, style: context.text.bodySmall)),
                            ],
                          ),
                        ),
                        if (open && canManage)
                          IconButton(
                            tooltip: 'Finish',
                            icon: Icon(Icons.check_rounded, color: c.success),
                            onPressed: () async {
                              final done = await finishTask(context, ref, t['id'] as String);
                              if (done) {
                                ref.invalidate(crmTasksProvider);
                                ref.invalidate(crmOverviewProvider);
                                ref.invalidate(customerCrmProvider(t['customer_id'] as String));
                              }
                            },
                          ),
                      ],
                    ),
                  );
                },
              );
            },
          ),
        ),
      ],
    );
  }
}

/// A row of choice chips that fits inside another row.
class ChipFilterInline<T> extends StatelessWidget {
  const ChipFilterInline({super.key, required this.options, required this.value, required this.onChanged});

  final Map<T, String> options;
  final T value;
  final ValueChanged<T> onChanged;

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          for (final e in options.entries)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: ChoiceChip(label: Text(e.value), selected: e.key == value, onSelected: (_) => onChanged(e.key)),
            ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------- campaigns

class _CampaignsTab extends ConsumerWidget {
  const _CampaignsTab();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final value = ref.watch(crmCampaignsProvider);
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
          child: Align(alignment: Alignment.centerRight, child: AppButton('New campaign', icon: Icons.campaign_outlined, dense: true, onPressed: () => showCampaignForm(context))),
        ),
        Expanded(
          child: AsyncBody<List<Map<String, dynamic>>>(
            value: value,
            onRetry: () => ref.invalidate(crmCampaignsProvider),
            builder: (rows) {
              if (rows.isEmpty) {
                return EmptyState(
                  icon: Icons.campaign_outlined,
                  title: 'No campaigns yet',
                  message: 'Send an offer to a segment. Only customers who agreed to marketing receive it.',
                  actionLabel: 'New campaign',
                  onAction: () => showCampaignForm(context),
                );
              }
              return ListView.separated(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 100),
                itemCount: rows.length,
                separatorBuilder: (_, __) => const SizedBox(height: 10),
                itemBuilder: (_, i) {
                  final r = rows[i];
                  return AppCard(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(child: Text(r['name'] as String, style: const TextStyle(fontWeight: FontWeight.w800))),
                            Text(Fmt.dateTime(parseDate(r['created_at'])), style: context.text.bodySmall?.copyWith(color: c.textMuted)),
                          ],
                        ),
                        const SizedBox(height: 6),
                        Text(r['body'] as String, maxLines: 3, overflow: TextOverflow.ellipsis, style: context.text.bodyMedium),
                        const SizedBox(height: 10),
                        Row(
                          children: [
                            Expanded(child: Fact('Audience', '${intOf(r['audience_count'])}')),
                            Expanded(child: Fact('Queued', '${intOf(r['queued_count'])}', color: c.success)),
                            Expanded(child: Fact('Not agreed', '${intOf(r['skipped_optout'])}')),
                            Expanded(child: Fact('Other skips', '${intOf(r['skipped_other'])}')),
                          ],
                        ),
                      ],
                    ),
                  );
                },
              );
            },
          ),
        ),
      ],
    );
  }
}
