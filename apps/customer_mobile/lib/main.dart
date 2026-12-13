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

class PipsApp extends ConsumerWidget {
  const PipsApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final router = ref.watch(routerProvider);
    final themeMode = ref.watch(sessionProvider.select((s) => s.themeMode));
    // Brand theme is data: published DTCG tokens from the server override the defaults.
    final brandTheme = ref.watch(bootProvider.select((b) => b.value?.theme));
    final (light, dark) = QsrThemeBuilder.fromBrandTheme(brandTheme);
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
