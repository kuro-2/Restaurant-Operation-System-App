import 'dart:convert';
import 'dart:math' as math;

import 'package:api_contracts/api_contracts.dart';
import 'package:brand_kit/brand_kit.dart';
import 'package:design_tokens_kit/design_tokens_kit.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'features/customers.dart';
import 'features/home.dart';
import 'features/menu.dart';
import 'features/more.dart';
import 'features/orders.dart';
import 'brand.dart';
import 'kitchen.dart';
import 'features/sign_in.dart';
import 'features/team.dart';
import 'pcd.dart';
import 'roles.dart';
import 'state.dart';
import 'widgets.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final prefs = await SharedPreferences.getInstance();
  // Separate from the customer app's session when both are hosted on one web address.
  await QsrConfig.init(webSessionKey: 'sb-pips-restaurant-auth-token');
  runApp(ProviderScope(overrides: [prefsProvider.overrideWithValue(prefs)], child: const RestaurantApp()));
}

class RestaurantApp extends ConsumerStatefulWidget {
  const RestaurantApp({super.key});
  @override
  ConsumerState<RestaurantApp> createState() => _RestaurantAppState();
}

/// Repaints the app when the brand's look changes. Only a real change to the branding (or
/// light/dark) gives the app a fresh tree, because brand colours are live tokens that compare
/// equal by name. Publishing features, content, offers or a menu never does: a kitchen tablet
/// stays on the page it shows, and the page itself is kept in [workspacePageProvider].
class _RestaurantAppState extends ConsumerState<RestaurantApp> with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    kitchenBrand.addListener(_changed);
    kitchenBrand.start();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    kitchenBrand.removeListener(_changed);
    super.dispose();
  }

  @override
  void didChangePlatformBrightness() => _changed();

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final cfg = kitchenBrand.config;
    final pick = ref.watch(themeModeProvider);
    final mode = cfg.allowToggle('restaurant')
        ? pick
        : (cfg.defaultMode('restaurant') == 'light' ? ThemeMode.light : (cfg.defaultMode('restaurant') == 'system' ? ThemeMode.system : ThemeMode.dark));
    final dark = switch (mode) {
      ThemeMode.light => false,
      ThemeMode.dark => true,
      ThemeMode.system => WidgetsBinding.instance.platformDispatcher.platformBrightness == Brightness.dark,
    };
    LiveColor.palette = cfg.palette('restaurant', dark: true);
    LiveColor.accentOverride = null;
    F.display = cfg.displayFont;
    F.body = cfg.bodyFont;
    F.titleDot = cfg.titleDot;
    final tokens = kitchenTokens(cfg, dark: dark);
    return MaterialApp(
      key: ValueKey(lookSignature(cfg.raw['branding'], dark: dark)),
      title: cfg.kitchenName,
      debugShowCheckedModeBanner: false,
      theme: pcdTheme(tokens),
      themeMode: dark ? ThemeMode.dark : ThemeMode.light,
      darkTheme: pcdTheme(tokens),
      home: const _Gate(),
    );
  }
}

/// A stable fingerprint of the brand look. Compares the branding by value (a Map's hashCode is
/// per instance, so the old key changed on every config refresh) and ignores the config version.
String lookSignature(Object? branding, {required bool dark}) {
  String enc;
  try {
    enc = jsonEncode(branding);
  } catch (_) {
    enc = '$branding';
  }
  return '$enc|$dark';
}

/// Signed out → sign in. Signed in → memberships → store picker → workspace.
class _Gate extends ConsumerWidget {
  const _Gate();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final user = ref.watch(authUserProvider);
    if (user.isLoading && !user.hasValue) return const _Loading();
    if (user.value == null) return const SignInScreen();
    final boot = ref.watch(bootstrapProvider);
    return boot.when(
      loading: () => const _Loading(),
      error: (e, _) => Scaffold(body: ErrorView(error: e, onRetry: () => ref.invalidate(bootstrapProvider))),
      data: (list) {
        if (list.isEmpty) {
          return const JoinTeamScreen();
        }
        final ctx = ref.watch(storeContextProvider);
        if (ctx == null) return StorePicker(memberships: list);
        return const Workspace();
      },
    );
  }
}

class _Loading extends StatelessWidget {
  const _Loading();
  @override
  Widget build(BuildContext context) => Scaffold(
        body: Center(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            PcdLogo(height: 30, color: context.qsr.brightness == Brightness.light ? context.qsr.ink : null),
            const SizedBox(height: 24),
            const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2)),
          ]),
        ),
      );
}

class StorePicker extends ConsumerWidget {
  const StorePicker({super.key, required this.memberships});
  final List<Json> memberships;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.qsr;
    return Scaffold(
      appBar: AppBar(title: const PcdTitle('Pick a store'), actions: [
        TextButton(onPressed: () => ref.read(opApiProvider).signOut(), child: const Text('Sign out')),
        const SizedBox(width: 8),
      ]),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640),
          child: ListView(padding: const EdgeInsets.fromLTRB(20, 8, 20, 24), children: [
            for (final m in memberships) ...[
              Kicker('${m['brand_name']} · ${roleLabel(m['role'] as String)}'),
              const SizedBox(height: 10),
              for (final s in asJsonList(m['stores']))
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: QsrCard(
                    onTap: () => ref.read(selectedStoreIdProvider.notifier).select(s['id'] as String),
                    child: Row(children: [
                      Container(
                        width: 44,
                        height: 44,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(color: t.blush, borderRadius: BorderRadius.circular(12)),
                        child: Icon(Icons.storefront_outlined, color: t.ink, size: 22),
                      ),
                      const SizedBox(width: 14),
                      Expanded(child: Text(s['name'] as String, style: Theme.of(context).textTheme.titleMedium)),
                      if (s['is_training_mode'] == true) const QsrBadge('Training', tone: QsrTone.gold),
                      const SizedBox(width: 6),
                      Icon(Icons.chevron_right, color: t.muted),
                    ]),
                  ),
                ),
              const SizedBox(height: 14),
            ],
          ]),
        ),
      ),
    );
  }
}

class Workspace extends ConsumerStatefulWidget {
  const Workspace({super.key});
  @override
  ConsumerState<Workspace> createState() => _WorkspaceState();
}

/// One workspace page: its id, nav icon, label and the lowest role that can use it.
typedef WorkspaceDest = ({String id, String icon, String label, String minRole, Widget page});

/// The pages a role sees, by the server's ladder (a runner ranks with kitchen staff, so both get
/// the Menu tab; a franchise owner sits between store manager and HQ). Nobody lands on an error page.
List<WorkspaceDest> workspaceDestinations(StoreContext ctx) => [
      (id: 'home', icon: Ic.grid, label: 'Home', minRole: 'CURBSIDE_RUNNER', page: const HomeTab()),
      (id: 'orders', icon: Ic.receipt, label: 'Orders', minRole: 'CURBSIDE_RUNNER', page: const OrdersTab()),
      (id: 'menu', icon: Ic.menu, label: 'Menu', minRole: Perm.viewMenu, page: const MenuTab()),
      (id: 'guests', icon: Ic.users, label: 'Guests', minRole: 'CURBSIDE_RUNNER', page: const CustomersTab()),
      (id: 'more', icon: Ic.more, label: 'More', minRole: 'CURBSIDE_RUNNER', page: const MoreTab()),
    ].where((d) => ctx.atLeast(d.minRole)).toList();

class _WorkspaceState extends ConsumerState<Workspace> {
  final _board = BoardWatcher();

  @override
  Widget build(BuildContext context) {
    final ctx = ref.watch(storeContextProvider)!;
    useKitchenBrand(ctx.brandId);
    ref.watch(liveTickProvider); // keeps the realtime subscription alive while signed in
    // New-order chime + buzz, wherever the tablet is in the app (muted from the Orders bar).
    ref.listen<AsyncValue<List<Json>>>(activeOrdersProvider, (_, next) {
      final list = next.value;
      if (list == null) return;
      final say = _board.see(list);
      if (ref.read(chimeMutedProvider)) return;
      final chime = ref.read(chimeProvider);
      if (say.posFailure) {
        chime.posFailure();
      } else if (say.newOrder) {
        chime.newOrder();
      }
    });
    final t = context.qsr;
    final failed = asInt(asJson(ref.watch(dashboardProvider).value?['counts'])['failed_pos']);
    final wide = MediaQuery.sizeOf(context).width >= 900;
    final dest = workspaceDestinations(ctx);
    final current = ref.watch(workspacePageProvider);
    final index = math.max(0, dest.indexWhere((d) => d.id == current));
    void go(int i) => ref.read(workspacePageProvider.notifier).go(dest[i].id);
    final body = Column(children: [
      if (ctx.training)
        Container(
          width: double.infinity,
          color: C.red,
          padding: const EdgeInsets.symmetric(vertical: 5, horizontal: 12),
          child: SafeArea(
            bottom: false,
            left: false,
            right: false,
            child: Text('TRAINING STORE · HIDDEN FROM CUSTOMERS, SAFE TO PRACTICE',
                textAlign: TextAlign.center, style: ts(10.5, w: w6, ls: 1.5, c: C.white)),
          ),
        ),
      Expanded(child: IndexedStack(index: index, children: [for (final d in dest) d.page])),
    ]);
    Widget icon(int i) {
      final on = index == i;
      final ic = Ic(dest[i].icon, color: on ? t.ink : t.muted);
      return dest[i].id == 'orders' && failed > 0 ? Badge(label: Text('$failed'), child: ic) : ic;
    }

    if (wide) {
      return Scaffold(
        body: Row(children: [
          NavigationRail(
            selectedIndex: index,
            onDestinationSelected: go,
            labelType: NavigationRailLabelType.all,
            leading: const Padding(padding: EdgeInsets.fromLTRB(0, 16, 0, 20), child: PcdMark(size: 44)),
            destinations: [
              for (var i = 0; i < dest.length; i++) NavigationRailDestination(icon: icon(i), label: Text(dest[i].label)),
            ],
          ),
          VerticalDivider(width: 1, color: t.line),
          Expanded(child: body),
        ]),
      );
    }
    return Scaffold(
      body: body,
      bottomNavigationBar: _PcdNav(index: index, labels: [for (final d in dest) d.label], onTap: go, icon: icon),
    );
  }
}

/// Bottom bar drawn like the customer app's: stroke icons, small labels, thin top rule.
class _PcdNav extends StatelessWidget {
  const _PcdNav({required this.index, required this.labels, required this.onTap, required this.icon});
  final int index;
  final List<String> labels;
  final ValueChanged<int> onTap;
  final Widget Function(int) icon;
  @override
  Widget build(BuildContext context) {
    final t = context.qsr;
    final bottom = MediaQuery.viewPaddingOf(context).bottom;
    return Container(
      padding: EdgeInsets.fromLTRB(6, 10, 6, bottom > 0 ? bottom + 4 : 12),
      decoration: BoxDecoration(color: t.brightness == Brightness.dark ? C.nav : t.surface, border: Border(top: BorderSide(color: t.line))),
      child: Row(children: [
        for (var i = 0; i < labels.length; i++)
          Expanded(
            child: Semantics(
              button: true,
              selected: index == i,
              label: labels[i],
              excludeSemantics: true,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => onTap(i),
                child: MouseRegion(
                  cursor: SystemMouseCursors.click,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                      icon(i),
                      const SizedBox(height: 4),
                      Text(labels[i], style: ts(11, w: index == i ? w6 : w4, c: index == i ? t.ink : t.muted)),
                      const SizedBox(height: 3),
                      AnimatedOpacity(
                        opacity: index == i ? 1 : 0,
                        duration: MediaQuery.disableAnimationsOf(context) ? Duration.zero : const Duration(milliseconds: 180),
                        child: const Dot(size: 4),
                      ),
                    ]),
                  ),
                ),
              ),
            ),
          ),
      ]),
    );
  }
}
