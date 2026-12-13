import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:supabase_flutter/supabase_flutter.dart';

/// Build-time configuration. Override per brand / environment with
/// `--dart-define=SUPABASE_URL=... --dart-define=SUPABASE_PUBLISHABLE_KEY=... --dart-define=BRAND_ID=...`.
/// Only the *publishable* key ever ships in an app.
class QsrConfig {
  static const supabaseUrl = String.fromEnvironment('SUPABASE_URL', defaultValue: 'https://mjuxzellwtompiojnhph.supabase.co');
  static const publishableKey =
      String.fromEnvironment('SUPABASE_PUBLISHABLE_KEY', defaultValue: 'sb_publishable_4ZW9mk4Xj5kNl_yQLLHm_Q_JOYnjWlX');
  static const brandId = String.fromEnvironment('BRAND_ID', defaultValue: 'b0000000-0000-4000-8000-000000000001');
  static const brandSlug = String.fromEnvironment('BRAND_SLUG', defaultValue: 'pips');

  static bool _ready = false;

  /// Initializes Supabase once. Every request carries `x-brand-id` so anonymous
  /// catalog reads are tenant-scoped by RLS (`app.current_brand_id()`).
  ///
  /// [webSessionKey] gives this app its own sign-in slot in browser storage. On the web
  /// both apps can be served from one address (GitHub Pages), and by default they would
  /// share the same saved session. Phones keep each app's storage apart already.
  static Future<void> init({String? brandId, String? webSessionKey}) async {
    if (_ready) return;
    await Supabase.initialize(
      url: supabaseUrl,
      publishableKey: publishableKey,
      headers: {'x-brand-id': brandId ?? QsrConfig.brandId},
      authOptions: FlutterAuthClientOptions(
        authFlowType: AuthFlowType.pkce,
        localStorage: kIsWeb && webSessionKey != null ? SharedPreferencesLocalStorage(persistSessionKey: webSessionKey) : null,
      ),
    );
    _ready = true;
  }

  static SupabaseClient get client => Supabase.instance.client;
}
