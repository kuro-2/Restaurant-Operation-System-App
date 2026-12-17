// The previous Pip's customer app, kept runnable: flutter run -t lib/pips_main.dart

import 'dart:convert';

import 'package:api_contracts/api_contracts.dart';
import 'package:design_tokens_kit/design_tokens_kit.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'router.dart';
import 'state/providers.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final prefs = await SharedPreferences.getInstance();
  await QsrConfig.init();
  runApp(ProviderScope(
    overrides: [prefsProvider.overrideWithValue(prefs)],
    child: const PipsApp(),
  ));
}

(ThemeData, ThemeData)? _cached;
String? _cachedKey = '';

(ThemeData, ThemeData) _themes(String? key) {
  if (_cached != null && key == _cachedKey) return _cached!;
  _cachedKey = key;
  return _cached = QsrThemeBuilder.fromBrandTheme(key == null ? null : (jsonDecode(key) as Map).cast<String, dynamic>());
}

class PipsApp extends ConsumerWidget {
  const PipsApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final router = ref.watch(routerProvider);
    final themeMode = ref.watch(sessionProvider.select((s) => s.themeMode));
    // Brand theme is data: published DTCG tokens from the server override the defaults.
    // Watch the theme's content, not the map object: menu data reloads often (after an order,
    // pull to refresh…) and each reload brings an equal but new map. Rebuilding the themes then
    // would re-style and re-animate every screen for nothing.
    final themeKey = ref.watch(bootProvider.select((b) => b.value?.theme == null ? null : jsonEncode(b.value!.theme)));
    final (light, dark) = _themes(themeKey);
    return MaterialApp.router(
      title: "Pip's",
      debugShowCheckedModeBanner: false,
      theme: light,
      darkTheme: dark,
      themeMode: themeMode,
      routerConfig: router,
    );
  }
}
