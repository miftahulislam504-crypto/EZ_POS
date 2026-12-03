import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../data/providers.dart';
import '../errors.dart';

/// True when a request failed because the device could not reach the server, not because the server said no.
bool isNetworkError(Object e) {
  if (e is PostgrestException || e is FunctionException) return false;
  final s = '${e.runtimeType} $e';
  const signs = [
    'SocketException',
    'ClientException',
    'TimeoutException',
    'Failed host lookup',
    'Connection refused',
    'Connection reset',
    'Connection closed',
    'Network is unreachable',
    'Failed to fetch',
    'XMLHttpRequest error',
    'HandshakeException',
    'AuthRetryableFetchException',
  ];
  return signs.any(s.contains);
}

/// What can be kept on the device and sent later. Both carry a client reference, so sending twice never duplicates.
enum QueueKind { sale, customerPayment }

class QueuedOp {
  const QueuedOp({
    required this.id,
    required this.kind,
    required this.payload,
    required this.summary,
    required this.amount,
    required this.createdAt,
    this.attempts = 0,
    this.error,
    this.failed = false,
  });

  /// The client reference of the sale or payment.
  final String id;
  final QueueKind kind;
  final Map<String, dynamic> payload;
  final String summary;
  final double amount;
  final DateTime createdAt;
  final int attempts;
  final String? error;

  /// True when the server refused it. It waits for a person to retry or discard it.
  final bool failed;

  String get kindLabel => kind == QueueKind.sale ? 'Sale' : 'Customer payment';

  QueuedOp copyWith({int? attempts, String? error, bool? failed, bool clearError = false}) => QueuedOp(
        id: id,
        kind: kind,
        payload: payload,
        summary: summary,
        amount: amount,
        createdAt: createdAt,
        attempts: attempts ?? this.attempts,
        error: clearError ? null : (error ?? this.error),
        failed: failed ?? this.failed,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'kind': kind.name,
        'payload': payload,
        'summary': summary,
        'amount': amount,
        'created_at': createdAt.toIso8601String(),
        'attempts': attempts,
        'error': error,
        'failed': failed,
      };

  factory QueuedOp.fromJson(Map<String, dynamic> j) => QueuedOp(
        id: j['id'] as String,
        kind: QueueKind.values.firstWhere((k) => k.name == j['kind'], orElse: () => QueueKind.sale),
        payload: Map<String, dynamic>.from(j['payload'] as Map),
        summary: (j['summary'] as String?) ?? '',
        amount: (j['amount'] as num?)?.toDouble() ?? 0,
        createdAt: DateTime.tryParse(j['created_at'] as String? ?? '') ?? DateTime.now(),
        attempts: (j['attempts'] as num?)?.toInt() ?? 0,
        error: j['error'] as String?,
        failed: j['failed'] == true,
      );
}

class OfflineState {
  const OfflineState({this.ops = const [], this.syncing = false, this.syncedTotal = 0});

  final List<QueuedOp> ops;
  final bool syncing;

  /// Counts up every time an item was sent, so screens know to refresh.
  final int syncedTotal;

  int get pending => ops.where((o) => !o.failed).length;
  int get needAttention => ops.where((o) => o.failed).length;

  OfflineState copyWith({List<QueuedOp>? ops, bool? syncing, int? syncedTotal}) => OfflineState(ops: ops ?? this.ops, syncing: syncing ?? this.syncing, syncedTotal: syncedTotal ?? this.syncedTotal);
}

/// Sales and customer payments made without a connection. They are kept on this device for this person and sent in order
/// as soon as the connection is back. Anything the server refuses is held for a person to look at, never dropped.
class OfflineQueue extends Notifier<OfflineState> {
  Timer? _timer;

  String _key(String uid) => 'offline_queue_v1_$uid';

  @override
  OfflineState build() {
    ref.onDispose(() => _timer?.cancel());
    _timer?.cancel();
    final uid = ref.watch(userIdProvider);
    if (uid == null) return const OfflineState();
    final raw = ref.read(sharedPrefsProvider).getString(_key(uid));
    var ops = <QueuedOp>[];
    if (raw != null) {
      try {
        ops = [for (final e in jsonDecode(raw) as List) QueuedOp.fromJson(Map<String, dynamic>.from(e as Map))];
      } catch (_) {
        ops = [];
      }
    }
    _timer = Timer.periodic(const Duration(seconds: 30), (_) => sync());
    if (ops.any((o) => !o.failed)) Future<void>.microtask(sync);
    return OfflineState(ops: ops);
  }

  Future<void> _persist() async {
    final uid = ref.read(userIdProvider);
    if (uid == null) return;
    final prefs = ref.read(sharedPrefsProvider);
    if (state.ops.isEmpty) {
      await prefs.remove(_key(uid));
    } else {
      await prefs.setString(_key(uid), jsonEncode([for (final o in state.ops) o.toJson()]));
    }
  }

  /// Keeps an item on the device. The same client reference is only kept once.
  Future<void> enqueue({required QueueKind kind, required Map<String, dynamic> payload, required String summary, required double amount}) async {
    final id = payload['client_ref'] as String;
    if (state.ops.any((o) => o.id == id)) return;
    state = state.copyWith(ops: [
      ...state.ops,
      QueuedOp(id: id, kind: kind, payload: payload, summary: summary, amount: amount, createdAt: DateTime.now(), error: 'No internet connection'),
    ]);
    await _persist();
  }

  Future<void> _send(QueuedOp op) async {
    final db = ref.read(supabaseProvider);
    switch (op.kind) {
      case QueueKind.sale:
        await db.rpc('create_sale', params: {'p': op.payload});
      case QueueKind.customerPayment:
        await db.rpc('record_customer_payment', params: {'p': op.payload});
    }
  }

  void _update(String id, QueuedOp Function(QueuedOp) change) {
    state = state.copyWith(ops: [for (final o in state.ops) o.id == id ? change(o) : o]);
  }

  /// Sends everything that is waiting, oldest first. Stops at the first connection problem.
  Future<void> sync() async {
    if (state.syncing || ref.read(userIdProvider) == null) return;
    final todo = [for (final o in state.ops) if (!o.failed) o.id];
    if (todo.isEmpty) return;
    state = state.copyWith(syncing: true);
    var sent = 0;
    try {
      for (final id in todo) {
        final op = state.ops.where((o) => o.id == id).firstOrNull;
        if (op == null) continue;
        try {
          await _send(op);
          state = state.copyWith(ops: [for (final o in state.ops) if (o.id != id) o]);
          sent++;
        } catch (e) {
          if (isNetworkError(e) || e is AuthException) {
            _update(id, (o) => o.copyWith(attempts: o.attempts + 1, error: e is AuthException ? 'Sign in again to send this' : 'No internet connection'));
            break;
          }
          _update(id, (o) => o.copyWith(attempts: o.attempts + 1, failed: true, error: friendlyError(e)));
        }
      }
    } finally {
      state = state.copyWith(syncing: false, syncedTotal: state.syncedTotal + sent);
      await _persist();
    }
  }

  /// Puts a refused item back in line and tries again.
  Future<void> retry(String id) async {
    _update(id, (o) => o.copyWith(failed: false, clearError: true));
    await _persist();
    await sync();
  }

  Future<void> discard(String id) async {
    state = state.copyWith(ops: [for (final o in state.ops) if (o.id != id) o]);
    await _persist();
  }
}

final offlineQueueProvider = NotifierProvider<OfflineQueue, OfflineState>(OfflineQueue.new);
