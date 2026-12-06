/// Build-time configuration. Pass values with --dart-define (see README).
class AppConfig {
  AppConfig._();

  static const supabaseUrl = String.fromEnvironment('SUPABASE_URL');
  static const supabaseAnonKey = String.fromEnvironment('SUPABASE_ANON_KEY');
  static bool get isConfigured => supabaseUrl.isNotEmpty && supabaseAnonKey.isNotEmpty;

  /// Public address of the web app, used in customer portal and payment links (for example https://pos.example.com).
  /// Leave empty on the web build to use the address the app is opened from.
  static const webAppUrl = String.fromEnvironment('WEB_APP_URL');

  static const appName = 'EZ POS';
  static const currencySymbol = '\u09F3';
  static const currencyCode = 'BDT';
  static const listPageSize = 60;
}
