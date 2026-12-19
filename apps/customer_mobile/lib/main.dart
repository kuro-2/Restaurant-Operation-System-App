// Prime Concepts Detroit customer app. Branding, holiday themes, content, the concierge and
// features come from the restaurant's settings (PCD Kitchen); menus, orders (Toast), reservations
// (OpenTable) and The Cut points come from the backend.
// The previous Pip's app is still in lib/pips_main.dart.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'pcd/app.dart';
import 'pcd/live.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await initBackend();
  runApp(const ProviderScope(child: PcdApp()));
}
