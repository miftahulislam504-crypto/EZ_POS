import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/data/providers.dart';
import '../../core/utils/json.dart';

class ActivityEntry {
  const ActivityEntry({
    required this.id,
    required this.at,
    required this.userName,
    required this.action,
    this.role,
    this.entityType,
    this.entityId,
    this.details = const {},
  });

  final String id;
  final DateTime at;
  final String userName;
  final String? role;
  final String action;
  final String? entityType;
  final String? entityId;
  final Map<String, dynamic> details;

  factory ActivityEntry.fromJson(Map<String, dynamic> j) => ActivityEntry(
        id: j['id'].toString(),
        at: parseDate(j['created_at']) ?? DateTime.now(),
        userName: (j['user_name'] as String?) ?? 'System',
        role: j['role'] as String?,
        action: j['action'] as String,
        entityType: j['entity_type'] as String?,
        entityId: j['entity_id']?.toString(),
        details: j['details'] is Map ? asMap(j['details']) : const {},
      );

  /// A readable name for the action, for example "Sale voided".
  String get label => ActivityLabels.of(action);
}

class ActivityLabels {
  ActivityLabels._();

  static const _known = <String, String>{
    'auth.login': 'Signed in',
    'report.export': 'Exported a report',
    'data.export': 'Exported business data',
    'policy.retention': 'Changed the data retention',
    'policy.purge': 'Cleared old working data',
    'policy.closure_request': 'Asked to close the business',
    'policy.closure_cancel': 'Cancelled the closure request',
    'notification.setting': 'Changed an alert setting',
    'messaging.settings': 'Changed messaging settings',
    'messaging.template': 'Edited a message template',
  };

  static String of(String action) {
    final known = _known[action];
    if (known != null) return known;
    final words = action.replaceAll('.', ' ').replaceAll('_', ' ').trim();
    if (words.isEmpty) return action;
    return words[0].toUpperCase() + words.substring(1);
  }

  /// Groups for the filter. A trailing * matches every action that starts with the prefix.
  static const groups = <(String, String)>[
    ('auth.*', 'Sign-ins'),
    ('sale*', 'Sales'),
    ('purchase*', 'Purchases'),
    ('payment*', 'Payments'),
    ('customer*', 'Customers'),
    ('supplier*', 'Suppliers'),
    ('product*', 'Products'),
    ('stock*', 'Stock'),
    ('expense*', 'Expenses'),
    ('approval*', 'Approvals'),
    ('installment*', 'Installments'),
    ('report.*', 'Report exports'),
    ('data.*', 'Data exports'),
    ('policy.*', 'Data policy'),
  ];
}

class ActivityFilters {
  const ActivityFilters({this.users = const []});

  final List<({String id, String name, String? role})> users;
}

/// People who can appear in the log, for the person filter.
final activityFiltersProvider = FutureProvider.autoDispose<ActivityFilters>((ref) async {
  final j = asMap(await ref.watch(supabaseProvider).rpc('activity_filters'));
  return ActivityFilters(users: [
    for (final u in asRows(j['users'])) (id: u['user_id'] as String, name: (u['name'] as String?) ?? 'Unnamed', role: u['role'] as String?),
  ]);
});

class ActivityPage {
  const ActivityPage({required this.total, required this.rows});

  final int total;
  final List<ActivityEntry> rows;
}

class ActivityRepository {
  ActivityRepository(this._ref);

  final Ref _ref;

  Future<ActivityPage> feed({
    DateTime? from,
    DateTime? to,
    String? userId,
    String? action,
    String? search,
    int offset = 0,
    int limit = 50,
  }) async {
    String? iso(DateTime? d) => d == null ? null : '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
    final j = asMap(await _ref.read(supabaseProvider).rpc('activity_feed', params: {
      'p': {
        'from': iso(from),
        'to': iso(to),
        if (userId != null) 'user_id': userId,
        if (action != null) 'action': action,
        if (search != null && search.isNotEmpty) 'search': search,
        'limit': limit,
        'offset': offset,
      }
    }));
    return ActivityPage(total: intOf(j['total']), rows: [for (final r in asRows(j['rows'])) ActivityEntry.fromJson(r)]);
  }

  /// Records a sign-in. The database keeps one entry per ten minutes at most.
  Future<void> logLogin() async {
    try {
      await _ref.read(supabaseProvider).rpc('log_login');
    } catch (_) {}
  }
}

final activityRepoProvider = Provider<ActivityRepository>(ActivityRepository.new);

/// Records the sign-in once per signed-in person per app launch.
final sessionLogProvider = FutureProvider<void>((ref) async {
  final userId = ref.watch(userIdProvider);
  if (userId == null) return;
  await ref.read(activityRepoProvider).logLogin();
});
