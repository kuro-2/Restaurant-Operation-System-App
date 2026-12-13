import 'package:api_contracts/api_contracts.dart';
import 'package:design_tokens_kit/design_tokens_kit.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'features/customers.dart';
import 'features/home.dart';
import 'features/menu.dart';
import 'features/more.dart';
import 'features/orders.dart';
import 'features/sign_in.dart';
import 'state.dart';
import 'widgets.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final prefs = await SharedPreferences.getInstance();
  // Separate from the customer app's session when both are hosted on one web address.
  await QsrConfig.init(webSessionKey: 'sb-pips-restaurant-auth-token');
  runApp(ProviderScope(overrides: [prefsProvider.overrideWithValue(prefs)], child: const RestaurantApp()));
}

class RestaurantApp extends StatelessWidget {
  const RestaurantApp({super.key});

  @override
  Widget build(BuildContext context) {
    final (light, dark) = QsrThemeBuilder.fromBrandTheme(null);
    return MaterialApp(
      title: "Pip's Restaurant",
      debugShowCheckedModeBanner: false,
      theme: light,
      darkTheme: dark,
      home: const _Gate(),
    );
  }
}

/// Signed out → sign in. Signed in → memberships → store picker → workspace.
class _Gate extends ConsumerWidget {
  const _Gate();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final user = ref.watch(authUserProvider);
    if (user.isLoading && !user.hasValue) return const Scaffold(body: Center(child: CircularProgressIndicator()));
    if (user.value == null) return const SignInScreen();
    final boot = ref.watch(bootstrapProvider);
    return boot.when(
      loading: () => const Scaffold(body: Center(child: CircularProgressIndicator())),
      error: (e, _) => Scaffold(body: ErrorView(error: e, onRetry: () => ref.invalidate(bootstrapProvider))),
      data: (list) {
        if (list.isEmpty) {
          return Scaffold(
            body: QsrEmptyState(
              mascot: const PipMascot(mood: PipMood.sorry, size: 90),
              title: 'No restaurant access',
              message: 'This account is not on any restaurant team. Ask your manager to add you, or sign in with a team account.',
              action: 'Sign out',
              onAction: () => ref.read(opApiProvider).signOut(),
            ),
          );
        }
        final ctx = ref.watch(storeContextProvider);
        if (ctx == null) return StorePicker(memberships: list);
        return const Workspace();
      },
    );
  }
}

class StorePicker extends ConsumerWidget {
  const StorePicker({super.key, required this.memberships});
  final List<Json> memberships;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tt = Theme.of(context).textTheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Pick a store'), actions: [
        TextButton(onPressed: () => ref.read(opApiProvider).signOut(), child: const Text('Sign out')),
      ]),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        for (final m in memberships) ...[
          Text('${m['brand_name']} · ${roleLabel(m['role'] as String)}', style: tt.titleMedium),
          const SizedBox(height: 8),
          for (final s in asJsonList(m['stores']))
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: QsrCard(
                onTap: () => ref.read(selectedStoreIdProvider.notifier).select(s['id'] as String),
                child: Row(children: [
                  const Icon(Icons.storefront),
                  const SizedBox(width: 12),
                  Expanded(child: Text(s['name'] as String, style: tt.titleSmall)),
                  if (s['is_training_mode'] == true) const QsrBadge('Training', tone: QsrTone.gold),
                  const Icon(Icons.chevron_right),
                ]),
              ),
            ),
          const SizedBox(height: 12),
        ],
      ]),
    );
  }
}

class Workspace extends ConsumerStatefulWidget {
  const Workspace({super.key});
  @override
  ConsumerState<Workspace> createState() => _WorkspaceState();
}

class _WorkspaceState extends ConsumerState<Workspace> {
  int _tab = 0;

  @override
  Widget build(BuildContext context) {
    final ctx = ref.watch(storeContextProvider)!;
    ref.watch(liveTickProvider); // keeps the realtime subscription alive while signed in
    final t = context.qsr;
    final failed = asInt(asJson(ref.watch(dashboardProvider).value?['counts'])['failed_pos']);
    const pages = [HomeTab(), OrdersTab(), MenuTab(), CustomersTab(), MoreTab()];
    const destinations = [
      (Icons.dashboard_outlined, Icons.dashboard, 'Home'),
      (Icons.receipt_long_outlined, Icons.receipt_long, 'Orders'),
      (Icons.restaurant_menu_outlined, Icons.restaurant_menu, 'Menu'),
      (Icons.people_outline, Icons.people, 'Guests'),
      (Icons.more_horiz, Icons.more_horiz, 'More'),
    ];
    final wide = MediaQuery.sizeOf(context).width >= 900;
    final body = Column(children: [
      if (ctx.training)
        Container(
          width: double.infinity,
          color: t.gold,
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: SafeArea(
            bottom: false,
            child: Text('TRAINING STORE · hidden from customers, safe to practice',
                textAlign: TextAlign.center, style: Theme.of(context).textTheme.labelMedium?.copyWith(color: t.onGold)),
          ),
        ),
      Expanded(child: IndexedStack(index: _tab, children: pages)),
    ]);
    Widget icon(IconData i, int idx) => idx == 1 && failed > 0 ? Badge(label: Text('$failed'), child: Icon(i)) : Icon(i);
    if (wide) {
      return Scaffold(
        body: Row(children: [
          NavigationRail(
            selectedIndex: _tab,
            onDestinationSelected: (i) => setState(() => _tab = i),
            labelType: NavigationRailLabelType.all,
            leading: const Padding(padding: EdgeInsets.symmetric(vertical: 12), child: PipMascot(size: 44, animate: false)),
            destinations: [
              for (var i = 0; i < destinations.length; i++)
                NavigationRailDestination(icon: icon(destinations[i].$1, i), selectedIcon: icon(destinations[i].$2, i), label: Text(destinations[i].$3)),
            ],
          ),
          const VerticalDivider(width: 1),
          Expanded(child: body),
        ]),
      );
    }
    return Scaffold(
      body: body,
      bottomNavigationBar: NavigationBar(
        selectedIndex: _tab,
        onDestinationSelected: (i) => setState(() => _tab = i),
        destinations: [
          for (var i = 0; i < destinations.length; i++)
            NavigationDestination(icon: icon(destinations[i].$1, i), selectedIcon: icon(destinations[i].$2, i), label: destinations[i].$3),
        ],
      ),
    );
  }
}
