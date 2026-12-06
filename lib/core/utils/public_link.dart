import 'package:flutter/foundation.dart';

import '../config/app_config.dart';

/// The full address of a public page such as /portal/<token> or /pay/<token>, or null when the app does not know its
/// public web address yet (set WEB_APP_URL when building the mobile apps).
String? publicLink(String path) {
  var base = AppConfig.webAppUrl.trim();
  if (base.isEmpty && kIsWeb) base = Uri.base.origin;
  if (base.isEmpty) return null;
  while (base.endsWith('/')) {
    base = base.substring(0, base.length - 1);
  }
  return '$base/#$path';
}
