import 'dart:async';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/providers.dart';
import '../router/app_router.dart';
import '../widgets/feedback.dart';

/// Push notifications through Firebase Cloud Messaging.
///
/// Off unless the app is built with --dart-define=PUSH_ENABLED=true and the Firebase files are in place
/// (see docs/PUSH_SETUP.md). When off, nothing here runs and the app behaves exactly as before.
/// Phones only: the web build uses the in-app notification list.
class PushService {
  PushService._();

  static const requested = bool.fromEnvironment('PUSH_ENABLED');
  static bool get supported => requested && !kIsWeb && (defaultTargetPlatform == TargetPlatform.android || defaultTargetPlatform == TargetPlatform.iOS);

  static bool _ready = false;

  /// Starts Firebase. Safe to call when push is off or when the Firebase files are missing: it then does nothing.
  static Future<void> init() async {
    if (!supported || _ready) return;
    try {
      await Firebase.initializeApp();
      FirebaseMessaging.onBackgroundMessage(firebaseBackgroundHandler);
      _ready = true;
    } catch (e) {
      debugPrint('Push is switched on but Firebase could not start: $e');
    }
  }
}

/// Runs when a message arrives while the app is closed. The system shows the notification itself; nothing else is needed.
@pragma('vm:entry-point')
Future<void> firebaseBackgroundHandler(RemoteMessage message) async {}

/// Registers this phone for push while someone is signed in, and removes it when they sign out.
final pushRegistrationProvider = Provider<void>((ref) {
  if (!PushService.supported) return;
  String? token;
  StreamSubscription<String>? refreshSub;
  StreamSubscription<RemoteMessage>? foregroundSub;
  StreamSubscription<RemoteMessage>? openedSub;

  Future<void> register(String t) async {
    token = t;
    try {
      await ref.read(supabaseProvider).rpc('register_device_token', params: {
        'p_token': t,
        'p_platform': defaultTargetPlatform == TargetPlatform.iOS ? 'ios' : 'android',
      });
    } catch (e) {
      debugPrint('Could not register the device for push: $e');
    }
  }

  Future<void> start() async {
    await PushService.init();
    if (!PushService._ready) return;
    final messaging = FirebaseMessaging.instance;
    final settings = await messaging.requestPermission();
    if (settings.authorizationStatus == AuthorizationStatus.denied) return;
    final t = await messaging.getToken();
    if (t != null) await register(t);
    refreshSub = messaging.onTokenRefresh.listen(register);
    // while the app is open the message is shown in the app
    foregroundSub = FirebaseMessaging.onMessage.listen((m) {
      final n = m.notification;
      final ctx = rootMessengerKey.currentContext;
      if (n != null && ctx != null) showToast(ctx, [if (n.title != null) n.title!, if (n.body != null) n.body!].join(': '));
    });
    openedSub = FirebaseMessaging.onMessageOpenedApp.listen((_) => ref.read(routerProvider).go('/notifications'));
  }

  Future<void> stop() async {
    await refreshSub?.cancel();
    await foregroundSub?.cancel();
    await openedSub?.cancel();
    final t = token;
    token = null;
    if (t != null) {
      try {
        await ref.read(supabaseProvider).rpc('unregister_device_token', params: {'p_token': t});
      } catch (_) {}
    }
  }

  if (ref.read(userIdProvider) != null) start();
  ref.listen<String?>(userIdProvider, (prev, next) {
    if (prev != null) stop();
    if (next != null) start();
  });
  ref.onDispose(() {
    refreshSub?.cancel();
    foregroundSub?.cancel();
    openedSub?.cancel();
  });
});
