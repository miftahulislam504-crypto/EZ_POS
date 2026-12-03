import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/data/providers.dart';
import '../../core/models/app_user.dart';
import '../../core/utils/json.dart';

// Customer insight, segments, tags, notes and tasks, consent and campaigns. The database does the counting; this file only
// carries the rules a person builds and the pages of results.

/// The customer groups of a business.
const crmGroupLabels = {'regular': 'Regular', 'wholesale': 'Wholesale', 'vip': 'VIP', 'corporate': 'Corporate'};

/// The named segments the database works out from how recently, how often and how much each customer buys.
const crmRfmSegments = ['Champions', 'Loyal', 'New or recent', 'Needs attention', 'At risk', 'Hibernating', 'Lost', 'No purchases'];

const crmRfmHints = {
  'Champions': 'Bought recently, often and spent the most',
  'Loyal': 'Buy regularly',
  'New or recent': 'Bought recently, few orders so far',
  'Needs attention': 'Average on all three',
  'At risk': 'Used to buy often, quiet for a while',
  'Hibernating': 'Quiet for a long time',
  'Lost': 'Bought once or twice, long ago',
  'No purchases': 'Registered but never bought',
};

const crmActivityKinds = {'note': 'Note', 'call': 'Call', 'visit': 'Visit', 'message': 'Message', 'task': 'Task', 'complaint': 'Complaint'};

/// The rules of a segment. Every rule is optional; a customer must match all the rules that are set.
class SegmentRules {
  const SegmentRules({
    this.minSpend,
    this.maxSpend,
    this.minOrders,
    this.maxOrders,
    this.inactiveDays,
    this.activeDays,
    this.neverPurchased = false,
    this.groups = const [],
    this.tags = const [],
    this.hasMembership,
    this.minPoints,
    this.hasDue = false,
    this.minDue,
    this.birthdayMonth,
    this.segments = const [],
    this.optInOnly = false,
    this.search,
  });

  final double? minSpend;
  final double? maxSpend;
  final int? minOrders;
  final int? maxOrders;
  final int? inactiveDays;
  final int? activeDays;
  final bool neverPurchased;
  final List<String> groups;
  final List<String> tags;
  final bool? hasMembership;
  final int? minPoints;
  final bool hasDue;
  final double? minDue;
  final int? birthdayMonth;
  final List<String> segments;
  final bool optInOnly;
  final String? search;

  bool get isEmpty => toJson().isEmpty;

  Map<String, dynamic> toJson() => {
        if (minSpend != null) 'min_spend': minSpend,
        if (maxSpend != null) 'max_spend': maxSpend,
        if (minOrders != null) 'min_orders': minOrders,
        if (maxOrders != null) 'max_orders': maxOrders,
        if (inactiveDays != null) 'inactive_days': inactiveDays,
        if (activeDays != null) 'active_days': activeDays,
        if (neverPurchased) 'never_purchased': true,
        if (groups.isNotEmpty) 'groups': groups,
        if (tags.isNotEmpty) 'tags': tags,
        if (hasMembership != null) 'has_membership': hasMembership,
        if (minPoints != null) 'min_points': minPoints,
        if (hasDue) 'has_due': true,
        if (minDue != null) 'min_due': minDue,
        if (birthdayMonth != null) 'birthday_month': birthdayMonth,
        if (segments.isNotEmpty) 'segments': segments,
        if (optInOnly) 'opt_in_only': true,
        if (search != null && search!.trim().isNotEmpty) 'search': search!.trim(),
      };

  factory SegmentRules.fromJson(Map<String, dynamic> j) => SegmentRules(
        minSpend: dblOrNull(j['min_spend']),
        maxSpend: dblOrNull(j['max_spend']),
        minOrders: j['min_orders'] == null ? null : intOf(j['min_orders']),
        maxOrders: j['max_orders'] == null ? null : intOf(j['max_orders']),
        inactiveDays: j['inactive_days'] == null ? null : intOf(j['inactive_days']),
        activeDays: j['active_days'] == null ? null : intOf(j['active_days']),
        neverPurchased: j['never_purchased'] == true,
        groups: [for (final g in (j['groups'] as List? ?? const [])) g.toString()],
        tags: [for (final g in (j['tags'] as List? ?? const [])) g.toString()],
        hasMembership: j['has_membership'] as bool?,
        minPoints: j['min_points'] == null ? null : intOf(j['min_points']),
        hasDue: j['has_due'] == true,
        minDue: dblOrNull(j['min_due']),
        birthdayMonth: j['birthday_month'] == null ? null : intOf(j['birthday_month']),
        segments: [for (final g in (j['segments'] as List? ?? const [])) g.toString()],
        optInOnly: j['opt_in_only'] == true,
        search: j['search'] as String?,
      );

  /// A short sentence for each rule that is set, for lists and the campaign screen.
  List<String> describe() {
    String n(num v) => v == v.roundToDouble() ? v.toInt().toString() : v.toString();
    return [
      if (minSpend != null) 'Spent at least ${n(minSpend!)}',
      if (maxSpend != null) 'Spent at most ${n(maxSpend!)}',
      if (minOrders != null) 'At least ${minOrders!} orders',
      if (maxOrders != null) 'At most ${maxOrders!} orders',
      if (inactiveDays != null) 'No purchase for ${inactiveDays!} days or more',
      if (activeDays != null) 'Bought within ${activeDays!} days',
      if (neverPurchased) 'Never purchased',
      if (groups.isNotEmpty) 'Group: ${groups.map((g) => crmGroupLabels[g] ?? g).join(', ')}',
      if (tags.isNotEmpty) 'Tag: ${tags.join(', ')}',
      if (hasMembership != null) hasMembership! ? 'Has a membership' : 'No membership',
      if (minPoints != null) 'At least ${minPoints!} points',
      if (hasDue) 'Has a due balance',
      if (minDue != null) 'Due at least ${n(minDue!)}',
      if (birthdayMonth != null) 'Birthday in month ${birthdayMonth!}',
      if (segments.isNotEmpty) 'Segment: ${segments.join(', ')}',
      if (optInOnly) 'Agreed to marketing',
      if (search != null && search!.trim().isNotEmpty) 'Name or phone has "${search!.trim()}"',
    ];
  }
}

class SavedSegment {
  const SavedSegment({required this.id, required this.name, required this.rules, this.description});

  final String id;
  final String name;
  final String? description;
  final SegmentRules rules;

  factory SavedSegment.fromJson(Map<String, dynamic> j) => SavedSegment(
        id: j['id'] as String,
        name: j['name'] as String,
        description: j['description'] as String?,
        rules: SegmentRules.fromJson(asMap(j['rules'] ?? const {})),
      );
}

/// A page of customers matching rules. Equal queries share one result.
class SegmentQuery {
  const SegmentQuery({required this.rules, this.sort = 'spend', this.limit = 50});

  final SegmentRules rules;
  final String sort;
  final int limit;

  String get key => jsonEncode([rules.toJson(), sort, limit]);

  @override
  bool operator ==(Object other) => other is SegmentQuery && other.key == key;

  @override
  int get hashCode => key.hashCode;
}

final crmOverviewProvider = FutureProvider.autoDispose<Map<String, dynamic>>((ref) async {
  final res = await ref.watch(supabaseProvider).rpc('crm_overview');
  return asMap(res);
});

final savedSegmentsProvider = FutureProvider.autoDispose<List<SavedSegment>>((ref) async {
  final rows = await ref.watch(supabaseProvider).from('customer_segments').select().order('name');
  return [for (final r in rows) SavedSegment.fromJson(r)];
});

final segmentCustomersProvider = FutureProvider.autoDispose.family<Map<String, dynamic>, SegmentQuery>((ref, q) async {
  final res = await ref.watch(supabaseProvider).rpc('segment_customers', params: {'p_rules': q.rules.toJson(), 'p_sort': q.sort, 'p_limit': q.limit, 'p_offset': 0});
  return asMap(res);
});

/// Every tag in use, for the tag picker in the segment builder.
final crmTagsProvider = FutureProvider.autoDispose<List<String>>((ref) async {
  final rows = await ref.watch(supabaseProvider).from('customer_tags').select('tag');
  final tags = {for (final r in rows) (r['tag'] as String)};
  return tags.toList()..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
});

final crmBirthdaysProvider = FutureProvider.autoDispose.family<List<Map<String, dynamic>>, int>((ref, days) async {
  final res = await ref.watch(supabaseProvider).rpc('upcoming_birthdays', params: {'p_days': days});
  return asRows(res);
});

/// Open, overdue or finished follow-ups across all customers.
final crmTasksProvider = FutureProvider.autoDispose.family<List<Map<String, dynamic>>, String>((ref, status) async {
  var q = ref.watch(supabaseProvider).from('crm_tasks_view').select();
  if (status == 'overdue') {
    q = q.eq('status', 'open').eq('is_overdue', true);
  } else if (status == 'open') {
    q = q.eq('status', 'open');
  } else {
    q = q.inFilter('status', ['done', 'cancelled']);
  }
  final rows = await q.order('due_on', ascending: status != 'done').limit(200);
  return asRows(rows);
});

final crmCampaignsProvider = FutureProvider.autoDispose<List<Map<String, dynamic>>>((ref) async {
  final rows = await ref.watch(supabaseProvider).from('crm_campaigns').select().order('created_at', ascending: false).limit(60);
  return asRows(rows);
});

/// Insight, tags, recent notes and tasks, top products and open work for one customer.
final customerCrmProvider = FutureProvider.autoDispose.family<Map<String, dynamic>, String>((ref, customerId) async {
  final user = ref.watch(currentUserProvider);
  if (!user.can(Perm.crmView)) return const {};
  final res = await ref.watch(supabaseProvider).rpc('customer_profile', params: {'p_customer': customerId});
  return asMap(res);
});

class CrmRepository {
  CrmRepository(this._ref);

  final Ref _ref;

  dynamic _rpc(String fn, Map<String, dynamic> params) => _ref.read(supabaseProvider).rpc(fn, params: params);

  Future<String> saveSegment(Map<String, dynamic> p) async => (await _rpc('save_segment', {'p': p})).toString();
  Future<void> deleteSegment(String id) async => await _rpc('delete_segment', {'p_id': id});
  Future<void> addTag(String customerId, String tag) async => await _rpc('add_customer_tag', {'p_customer': customerId, 'p_tag': tag});
  Future<void> removeTag(String customerId, String tag) async => await _rpc('remove_customer_tag', {'p_customer': customerId, 'p_tag': tag});
  Future<int> tagCustomers(SegmentRules rules, String tag) async => intOf(await _rpc('tag_customers', {'p_rules': rules.toJson(), 'p_tag': tag}));
  Future<String> logActivity(Map<String, dynamic> p) async => (await _rpc('log_crm_activity', {'p': p})).toString();
  Future<void> completeTask(String id, {String? outcome, bool cancel = false}) async =>
      await _rpc('complete_crm_task', {'p_id': id, 'p_outcome': outcome, 'p_cancel': cancel});
  Future<void> assignCustomer(String customerId, String? userId) async => await _rpc('assign_customer', {'p_customer': customerId, 'p_user': userId});
  Future<void> setMarketingOptIn(String customerId, bool optIn) async => await _rpc('set_marketing_opt_in', {'p_customer': customerId, 'p_opt_in': optIn});
  Future<Map<String, dynamic>> launchCampaign(Map<String, dynamic> p) async => asMap(await _rpc('launch_campaign', {'p': p}));
}

final crmRepoProvider = Provider<CrmRepository>(CrmRepository.new);
