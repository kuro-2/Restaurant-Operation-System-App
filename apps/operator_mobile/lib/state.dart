import 'dart:async';

import 'package:api_contracts/api_contracts.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart' show ThemeMode;
import 'package:shared_preferences/shared_preferences.dart';

final prefsProvider = Provider<SharedPreferences>((ref) => throw UnimplementedError());
final opApiProvider = Provider<OperatorApi>((ref) => OperatorApi());

final authUserProvider = StreamProvider<User?>((ref) async* {
  final api = ref.watch(opApiProvider);
  yield api.currentUser;
  await for (final s in api.authChanges) {
    yield s.session?.user;
  }
});

/// Operator memberships for the signed-in user (one per brand).
final bootstrapProvider = FutureProvider<List<Json>>((ref) async {
  final user = ref.watch(authUserProvider.select((u) => u.value?.id));
  if (user == null) return const [];
  return ref.read(opApiProvider).bootstrap();
});

class StoreContext {
  const StoreContext({required this.membership, required this.store});
  final Json membership, store;
  String get storeId => store['id'] as String;
  String get brandId => membership['brand_id'] as String;
  String get brandName => membership['brand_name'] as String;
  String get role => membership['role'] as String;
  String get name => membership['display_name'] as String? ?? '';
  bool get training => store['is_training_mode'] == true;

  /// The server's ladder (app.role_rank): a runner and kitchen staff share a rank, so anything
  /// open to one is open to the other. Rules that only bind runners are written out as [isRunner].
  static const rank = {'CURBSIDE_RUNNER': 20, 'KITCHEN_STAFF': 20, 'SHIFT_LEAD': 30, 'STORE_MANAGER': 40, 'FRANCHISE_OWNER': 50, 'BRAND_HQ_ADMIN': 60};
  bool atLeast(String r) => (rank[role] ?? 0) >= (rank[r] ?? 999);
  bool get isHq => role == 'BRAND_HQ_ADMIN';

  /// op_advance_order: a curbside runner may only hand orders over (READY → COMPLETED).
  bool get isRunner => role == 'CURBSIDE_RUNNER';

  /// Order totals, payments and sales reach managers and up only (op_orders / op_dashboard send null below).
  bool get seesMoney => atLeast('STORE_MANAGER');

  /// The store's IANA timezone (America/Detroit when the server sent none).
  String get timezone => '${store['timezone'] ?? ''}'.trim().isEmpty ? 'America/Detroit' : '${store['timezone']}';
}

class StoreSelection extends Notifier<String?> {
  @override
  String? build() => ref.read(prefsProvider).getString('op.store');
  void select(String id) {
    state = id;
    ref.read(prefsProvider).setString('op.store', id);
  }

  void clear() {
    state = null;
    ref.read(prefsProvider).remove('op.store');
  }
}

final selectedStoreIdProvider = NotifierProvider<StoreSelection, String?>(StoreSelection.new);

/// Light / dark / follow the device. Saved on this device.
class ThemeModeSetting extends Notifier<ThemeMode> {
  @override
  ThemeMode build() => switch (ref.read(prefsProvider).getString('op.theme')) {
        'light' => ThemeMode.light,
        'dark' => ThemeMode.dark,
        'system' => ThemeMode.system,
        _ => ThemeMode.dark, // PCD is a dark brand; light and device-follow stay available in More
      };

  void set(ThemeMode mode) {
    state = mode;
    ref.read(prefsProvider).setString('op.theme', mode.name);
  }
}

final themeModeProvider = NotifierProvider<ThemeModeSetting, ThemeMode>(ThemeModeSetting.new);

/// The workspace page on screen ('home', 'orders', 'menu', 'guests', 'more'). Kept outside the
/// widget tree so a config publish or theme change never sends a busy tablet back to Home.
class WorkspacePage extends Notifier<String> {
  @override
  String build() => 'home';
  void go(String page) => state = page;
}

final workspacePageProvider = NotifierProvider<WorkspacePage, String>(WorkspacePage.new);

final storeContextProvider = Provider<StoreContext?>((ref) {
  final list = ref.watch(bootstrapProvider).value ?? const [];
  final selected = ref.watch(selectedStoreIdProvider);
  StoreContext? first;
  for (final m in list) {
    for (final s in asJsonList(m['stores'])) {
      final ctx = StoreContext(membership: m, store: s);
      first ??= ctx;
      if (s['id'] == selected) return ctx;
    }
  }
  // A single-store operator never sees the picker.
  final count = list.fold<int>(0, (a, m) => a + asJsonList(m['stores']).length);
  return count == 1 ? first : null;
});

/// Bumped on every realtime change for the current store; data providers watch it.
class LiveTick extends Notifier<int> {
  RealtimeChannel? _channel;
  Timer? _fallback;

  @override
  int build() {
    final ctx = ref.watch(storeContextProvider);
    final api = ref.read(opApiProvider);
    if (ctx != null) {
      _channel = api.watchStore(ctx.storeId, bump);
      // Realtime can drop on flaky store Wi-Fi: refresh every 20s regardless.
      _fallback = Timer.periodic(const Duration(seconds: 20), (_) => bump());
    }
    ref.onDispose(() {
      _fallback?.cancel();
      final c = _channel;
      if (c != null) api.unwatch(c);
    });
    return 0;
  }

  void bump() => state++;
}

final liveTickProvider = NotifierProvider<LiveTick, int>(LiveTick.new);

final dashboardProvider = FutureProvider.autoDispose<Json>((ref) async {
  ref.watch(liveTickProvider);
  final ctx = ref.watch(storeContextProvider)!;
  return ref.read(opApiProvider).dashboard(ctx.storeId);
});

/// The board: every active order, most urgent first (op_orders ACTIVE, the server's 200 maximum).
/// The list is an [OrderPage]: `hasMore` says the server had more than it sent.
final activeOrdersProvider = FutureProvider.autoDispose<List<Json>>((ref) async {
  ref.watch(liveTickProvider);
  final ctx = ref.watch(storeContextProvider)!;
  return ref.read(opApiProvider).orders(ctx.storeId, limit: OperatorApi.activeOrdersLimit);
});

final historyOrdersProvider = FutureProvider.autoDispose<List<Json>>((ref) async {
  ref.watch(liveTickProvider);
  final ctx = ref.watch(storeContextProvider)!;
  return ref.read(opApiProvider).orders(ctx.storeId, scope: 'HISTORY', limit: 80);
});

final menuProvider = FutureProvider.autoDispose<Json>((ref) async {
  ref.watch(liveTickProvider); // an 86 on one tablet shows on the others
  final ctx = ref.watch(storeContextProvider)!;
  return ref.read(opApiProvider).menu(ctx.storeId);
});

/// Menu method, categories, option groups, API keys and import history (shift lead and up).
final menuSetupProvider = FutureProvider.autoDispose<Json>((ref) async {
  final ctx = ref.watch(storeContextProvider)!;
  return ref.read(opApiProvider).menuSetup(ctx.storeId);
});

final teamProvider = FutureProvider.autoDispose<Json>((ref) async {
  final ctx = ref.watch(storeContextProvider)!;
  return ref.read(opApiProvider).team(ctx.storeId);
});

/// Reloads everything that shows the menu after a change.
void refreshMenu(WidgetRef ref) {
  ref.invalidate(menuProvider);
  ref.invalidate(menuSetupProvider);
}

final ticketsProvider =FutureProvider.autoDispose<Json>((ref) async {
  ref.watch(liveTickProvider);
  final ctx = ref.watch(storeContextProvider)!;
  return ref.read(opApiProvider).tickets(ctx.storeId);
});

final posProvider = FutureProvider.autoDispose<Json>((ref) async {
  final ctx = ref.watch(storeContextProvider)!;
  return ref.read(opApiProvider).posStatus(ctx.storeId);
});

final adminProvider = FutureProvider.autoDispose<Json>((ref) async {
  final ctx = ref.watch(storeContextProvider)!;
  return ref.read(opApiProvider).storeAdmin(ctx.storeId);
});

/// Payments that need a person: refunds to finish in Toast, late payments, wrong amounts
/// (op_payment_issues, shift lead and up). Follows the live tick.
final paymentIssuesProvider = FutureProvider.autoDispose<Json>((ref) async {
  ref.watch(liveTickProvider);
  final ctx = ref.watch(storeContextProvider)!;
  return ref.read(opApiProvider).paymentIssues(ctx.storeId);
});

/// The rush controls and slot capacity as saved (op_store_controls, kitchen staff and up).
final storeControlsProvider = FutureProvider.autoDispose<Json>((ref) async {
  ref.watch(liveTickProvider);
  final ctx = ref.watch(storeContextProvider)!;
  return ref.read(opApiProvider).readStoreControls(ctx.storeId);
});
