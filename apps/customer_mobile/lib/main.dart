// Prime Concepts Detroit customer app (the PCD redesign). Demo data is local to the device.
// The previous Pip's app is still in lib/pips_main.dart.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'pcd/app.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const ProviderScope(child: PcdApp()));
}
