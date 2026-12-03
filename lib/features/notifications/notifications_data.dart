import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/data/providers.dart';
import '../../core/utils/json.dart';

class AppNotification {
  const AppNotification({
    required this.id,
    required this.eventType,
    required this.severity,
    required this.title,
    required this.createdAt,
    required this.isRead,
    this.body,
    this.entityType,
    this.entityId,
  });

  final String id;
  final String eventType;

  /// info, warning or critical
  final String severity;
  final String title;
  final String? body;
  final String? entityType;
  final String? entityId;
  final DateTime createdAt;
  final bool isRead;

  factory AppNotification.fromJson(Map<String, dynamic> j) => AppNotification(
        id: j['id'] as String,
        eventType: j['event_type'] as String,
        severity: (j['severity'] as String?) ?? 'info',
        title: j['title'] as String,
        body: j['body'] as String?,
        entityType: j['entity_type'] as String?,
        entityId: j['entity_id'] as String?,
        createdAt: parseDate(j['created_at']) ?? DateTime.now(),
        isRead: j['is_read'] == true,
      );

  /// Where tapping the notification should lead.
  String? get route {
    switch (eventType) {
      case 'low_stock':
      case 'out_of_stock':
        return '/inventory';
      case 'installment_due_today':
      case 'installment_overdue':
        return entityId != null && entityType == 'installment_plan' ? '/installments/$entityId' : '/installments';
      case 'purchase_due':
      case 'supplier_payment_due':
        return '/suppliers';
      case 'day_closing_pending':
      case 'day_closed':
        return '/cash/day-closing';
      case 'approval_requested':
      case 'approval_decided':
        return '/approvals';
      case 'abnormal_adjustment':
        return '/inventory';
      case 'big_sale':
      case 'big_discount':
        return entityId != null && entityType == 'sale' ? '/sales/$entityId' : '/transactions';
      case 'due_increase':
        return entityId != null && entityType == 'customer' ? '/customers/$entityId' : '/customers';
    }
    return null;
  }
}

class NotificationSetting {
  const NotificationSetting({
    required this.eventType,
    required this.label,
    required this.enabled,
    required this.push,
    this.unit,
    this.hasThreshold = false,
    this.threshold,
  });

  final String eventType;
  final String label;

  /// amount, percent, days or hour. Null when the alert has no limit.
  final String? unit;
  final bool hasThreshold;
  final bool enabled;
  final bool push;
  final double? threshold;

  factory NotificationSetting.fromJson(Map<String, dynamic> j) => NotificationSetting(
        eventType: j['event_type'] as String,
        label: j['label'] as String,
        unit: j['unit'] as String?,
        hasThreshold: j['has_threshold'] == true,
        enabled: j['enabled'] != false,
        push: j['push'] == true,
        threshold: dblOrNull(j['threshold']),
      );

  String get thresholdLabel => switch (unit) {
        'amount' => 'Alert at or above (BDT)',
        'percent' => 'Alert at or above (%)',
        'days' => 'Days ahead',
        'hour' => 'Hour of the day (0 to 23)',
        _ => 'Limit',
      };

  String get explainer => switch (eventType) {
        'big_sale' => 'A single sale at or above the limit.',
        'big_discount' => 'A sale discounted by at least this percentage.',
        'due_increase' => 'A sale that leaves the customer owing at least this much.',
        'installment_due_today' => 'A summary of installments due today.',
        'installment_overdue' => 'An installment is past its due date.',
        'low_stock' => 'A product has reached its low stock limit.',
        'out_of_stock' => 'A product has run out.',
        'purchase_due' => 'A supplier bill is past its due date.',
        'supplier_payment_due' => 'A supplier payment is due within this many days.',
        'abnormal_adjustment' => 'A stock adjustment worth at least this much.',
        'day_closing_pending' => 'The day has not been closed by this hour.',
        'day_closed' => 'A branch has closed its day.',
        'approval_requested' => 'Someone asked for approval.',
        'approval_decided' => 'Your request was approved or rejected.',
        _ => '',
      };
}

class MessagingSettings {
  const MessagingSettings({
    this.smsEnabled = false,
    this.whatsappEnabled = false,
    this.emailEnabled = false,
    this.smsProvider,
    this.whatsappProvider,
    this.emailProvider,
    this.senderName,
    this.quietStart,
    this.quietEnd,
    this.maxPerDay = 2,
  });

  final bool smsEnabled;
  final bool whatsappEnabled;
  final bool emailEnabled;
  final String? smsProvider;
  final String? whatsappProvider;
  final String? emailProvider;
  final String? senderName;

  /// HH:MM, or null when there are no quiet hours.
  final String? quietStart;
  final String? quietEnd;
  final int maxPerDay;

  factory MessagingSettings.fromJson(Map<String, dynamic> j) => MessagingSettings(
        smsEnabled: j['sms_enabled'] == true,
        whatsappEnabled: j['whatsapp_enabled'] == true,
        emailEnabled: j['email_enabled'] == true,
        smsProvider: j['sms_provider'] as String?,
        whatsappProvider: j['whatsapp_provider'] as String?,
        emailProvider: j['email_provider'] as String?,
        senderName: j['sender_name'] as String?,
        quietStart: _hhmm(j['quiet_start']),
        quietEnd: _hhmm(j['quiet_end']),
        maxPerDay: j['max_per_day'] == null ? 2 : intOf(j['max_per_day']),
      );

  static String? _hhmm(dynamic v) {
    final s = v as String?;
    if (s == null || s.length < 5) return null;
    return s.substring(0, 5);
  }
}

class MessageTemplate {
  const MessageTemplate({required this.eventType, required this.channel, required this.body, required this.isActive, required this.isDefault, this.subject});

  final String eventType;
  final String channel;
  final String? subject;
  final String body;
  final bool isActive;
  final bool isDefault;

  factory MessageTemplate.fromJson(Map<String, dynamic> j) => MessageTemplate(
        eventType: j['event_type'] as String,
        channel: j['channel'] as String,
        subject: j['subject'] as String?,
        body: (j['body'] as String?) ?? '',
        isActive: j['is_active'] != false,
        isDefault: j['is_default'] == true,
      );

  static String eventLabel(String e) => switch (e) {
        'sale_confirmation' => 'Sale confirmation',
        'payment_received' => 'Payment received',
        'return_confirmation' => 'Return confirmation',
        'due_reminder' => 'Due reminder',
        _ => e,
      };

  static String channelLabel(String c) => switch (c) {
        'sms' => 'SMS',
        'whatsapp' => 'WhatsApp',
        'email' => 'Email',
        _ => c,
      };

  /// Placeholders that make sense for each message type.
  static List<String> placeholders(String e) => switch (e) {
        'sale_confirmation' => ['{name}', '{shop}', '{invoice}', '{amount}', '{paid}', '{due}'],
        'payment_received' => ['{name}', '{shop}', '{amount}', '{date}', '{receipt}', '{balance}'],
        'return_confirmation' => ['{name}', '{shop}', '{receipt}', '{amount}'],
        'due_reminder' => ['{name}', '{shop}', '{balance}'],
        _ => const [],
      };
}

class OutboxMessage {
  const OutboxMessage({
    required this.id,
    required this.channel,
    required this.eventType,
    required this.recipient,
    required this.body,
    required this.status,
    required this.scheduledAt,
    required this.attempts,
    this.customerName,
    this.error,
    this.sentAt,
    this.subject,
  });

  final String id;
  final String channel;
  final String eventType;
  final String recipient;
  final String? subject;
  final String body;
  final String status;
  final String? error;
  final int attempts;
  final DateTime scheduledAt;
  final DateTime? sentAt;
  final String? customerName;

  bool get canRetry => status == 'failed';
  bool get canCancel => status == 'queued' || status == 'failed';

  factory OutboxMessage.fromJson(Map<String, dynamic> j) => OutboxMessage(
        id: j['id'] as String,
        channel: j['channel'] as String,
        eventType: j['event_type'] as String,
        recipient: j['recipient'] as String,
        subject: j['subject'] as String?,
        body: j['body'] as String,
        status: j['status'] as String,
        error: j['error'] as String?,
        attempts: intOf(j['attempts']),
        scheduledAt: parseDate(j['scheduled_at']) ?? DateTime.now(),
        sentAt: parseDate(j['sent_at']),
        customerName: (j['customers'] as Map?)?['name'] as String?,
      );

  String get eventLabel {
    if (eventType.startsWith('installment_')) {
      return switch (eventType.substring(12)) {
        'upcoming' => 'Installment reminder',
        'due_today' => 'Installment due today',
        'overdue' => 'Installment overdue',
        _ => 'Installment message',
      };
    }
    return MessageTemplate.eventLabel(eventType);
  }
}

/// Alerts for the signed-in person. Pass true to see only the unread ones.
final notificationsProvider = FutureProvider.autoDispose.family<List<AppNotification>, bool>((ref, unreadOnly) async {
  ref.watch(userIdProvider);
  final res = await ref.watch(supabaseProvider).rpc('list_notifications', params: {'p_limit': 100, 'p_unread': unreadOnly});
  return [for (final r in asRows(res)) AppNotification.fromJson(r)];
});

/// Unread count for the bell. Refreshed every minute while a screen is showing it.
final unreadCountProvider = StreamProvider.autoDispose<int>((ref) async* {
  ref.watch(userIdProvider);
  final client = ref.watch(supabaseProvider);
  Future<int> load() async => intOf(await client.rpc('unread_notification_count'));
  yield await load();
  await for (final _ in Stream<void>.periodic(const Duration(seconds: 60))) {
    try {
      yield await load();
    } catch (_) {
      // Keep showing the last count when the network drops.
    }
  }
});

final notificationSettingsProvider = FutureProvider.autoDispose<List<NotificationSetting>>((ref) async {
  final res = await ref.watch(supabaseProvider).rpc('get_notification_settings');
  return [for (final r in asRows(res)) NotificationSetting.fromJson(r)];
});

final messagingSettingsProvider = FutureProvider.autoDispose<MessagingSettings>((ref) async {
  final res = await ref.watch(supabaseProvider).rpc('get_messaging_settings');
  return MessagingSettings.fromJson(asMap(res));
});

final messageTemplatesProvider = FutureProvider.autoDispose<List<MessageTemplate>>((ref) async {
  final res = await ref.watch(supabaseProvider).rpc('list_message_templates');
  return [for (final r in asRows(res)) MessageTemplate.fromJson(r)];
});

/// Status filter for the message log: null for all, or queued, sent, failed.
final outboxFilterProvider = StateProvider.autoDispose<String?>((ref) => null);

final outboxProvider = FutureProvider.autoDispose<List<OutboxMessage>>((ref) async {
  final filter = ref.watch(outboxFilterProvider);
  var q = ref.watch(supabaseProvider).from('message_outbox').select('*, customers(name)');
  if (filter == 'queued') {
    q = q.inFilter('status', ['queued', 'sending']);
  } else if (filter == 'sent') {
    q = q.inFilter('status', ['sent', 'delivered']);
  } else if (filter == 'failed') {
    q = q.inFilter('status', ['failed', 'skipped', 'cancelled']);
  }
  final rows = await q.order('created_at', ascending: false).limit(150);
  return [for (final r in rows) OutboxMessage.fromJson(r)];
});

class OutboxSummary {
  const OutboxSummary({this.queued = 0, this.sentToday = 0, this.failed = 0});

  final int queued;
  final int sentToday;
  final int failed;
}

final outboxSummaryProvider = FutureProvider.autoDispose<OutboxSummary>((ref) async {
  final j = asMap(await ref.watch(supabaseProvider).rpc('outbox_summary'));
  return OutboxSummary(queued: intOf(j['queued']), sentToday: intOf(j['sent_today']), failed: intOf(j['failed']));
});

class NotificationsRepository {
  NotificationsRepository(this._ref);

  final Ref _ref;

  dynamic get _db => _ref.read(supabaseProvider);

  /// Checks stock, installments, supplier bills and the day close, and creates any alerts that are due.
  Future<void> refreshAlerts() async => _db.rpc('refresh_alerts');

  Future<void> markRead([List<String>? ids]) async => _db.rpc('mark_notifications_read', params: {'p_ids': ids});

  Future<void> saveSetting(String eventType, {required bool enabled, required bool push, double? threshold}) async =>
      _db.rpc('save_notification_setting', params: {'p': {'event_type': eventType, 'enabled': enabled, 'push': push, if (threshold != null) 'threshold': threshold}});

  Future<void> saveMessaging(Map<String, dynamic> payload) async => _db.rpc('save_messaging_settings', params: {'p': payload});

  Future<void> saveTemplate(Map<String, dynamic> payload) async => _db.rpc('save_message_template', params: {'p': payload});

  Future<void> cancelMessage(String id) async => _db.rpc('cancel_outbox', params: {'p_id': id});

  Future<void> retryMessage(String id) async => _db.rpc('retry_outbox', params: {'p_id': id});

  Future<int> queueInstallmentReminders() async => intOf(asMap(await _db.rpc('queue_installment_reminders'))['queued']);

  Future<int> queueDueReminders({int minDays = 7, double minAmount = 1}) async =>
      intOf(asMap(await _db.rpc('queue_due_reminders', params: {'p_min_days': minDays, 'p_min_amount': minAmount}))['queued']);
}

final notificationsRepoProvider = Provider<NotificationsRepository>(NotificationsRepository.new);
