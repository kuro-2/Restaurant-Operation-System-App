// The Prime Concepts Detroit app: routes and the bottom navigation.
import 'dart:convert';

import 'package:brand_kit/brand_kit.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'screens/concierge.dart';
import 'screens/cut.dart';
import 'screens/edit.dart';
import 'screens/events.dart';
import 'screens/guest.dart';
import 'screens/home.dart';
import 'screens/order.dart';
import 'screens/profile.dart';
import 'screens/reserve.dart';
import 'screens/social.dart';
import 'screens/wallet.dart';
import 'live.dart';
import 'ui.dart';

final _rootKey = GlobalKey<NavigatorState>();
final _shellKey = GlobalKey<NavigatorState>();

CustomTransitionPage<void> _fade(GoRouterState s, Widget child) => CustomTransitionPage(
      key: s.pageKey,
      child: child,
      transitionDuration: const Duration(milliseconds: 220),
      reverseTransitionDuration: const Duration(milliseconds: 180),
      transitionsBuilder: (_, a, _, c) => FadeTransition(opacity: CurvedAnimation(parent: a, curve: Curves.easeOut), child: c),
    );

CustomTransitionPage<void> _slide(GoRouterState s, Widget child) => CustomTransitionPage(
      key: s.pageKey,
      child: child,
      transitionDuration: const Duration(milliseconds: 280),
      reverseTransitionDuration: const Duration(milliseconds: 220),
      transitionsBuilder: (_, a, _, c) => SlideTransition(
        position: Tween(begin: const Offset(1, 0), end: Offset.zero).animate(CurvedAnimation(parent: a, curve: Curves.easeOutCubic)),
        child: c,
      ),
    );

/// Members (an ACTIVE membership of The Cut) get the member screen; everyone else, signed in or
/// not, gets the guest version (the design's GuestWallet / GuestProfile). The Cut itself shows its
/// sign-in, or the invitation code, to non-members.
class _ByWho extends ConsumerWidget {
  const _ByWho({required this.member, required this.guest});
  final Widget member, guest;
  @override
  Widget build(BuildContext context, WidgetRef ref) => ref.watch(liveProvider.select((l) => l.isMember)) ? member : guest;
}

final pcdRouter = GoRouter(
  navigatorKey: _rootKey,
  initialLocation: '/home',
  routes: [
    ShellRoute(
      navigatorKey: _shellKey,
      builder: (context, state, child) => Shell(location: state.uri.path, child: child),
      routes: [
        GoRoute(path: '/home', pageBuilder: (_, s) => _fade(s, const HomeScreen())),
        GoRoute(path: '/reserve', pageBuilder: (_, s) => _fade(s, ReserveScreen(start: s.uri.queryParameters['view']))),
        GoRoute(path: '/reserve/mine', pageBuilder: (_, s) => _slide(s, const MyReservationsScreen())),
        GoRoute(path: '/order', pageBuilder: (_, s) => _fade(s, OrderScreen(key: ValueKey(s.uri.query), storeId: s.uri.queryParameters['store'], start: s.uri.queryParameters['track'] == '1' ? 'track' : null))),
        GoRoute(path: '/edit', pageBuilder: (_, s) => _fade(s, const EditScreen())),
        // non-members can't open The Cut: they get its sign-in ("Invited? Activate it")
        GoRoute(path: '/cut', pageBuilder: (_, s) => _fade(s, const CutScreen())),
        GoRoute(path: '/wallet', pageBuilder: (_, s) => _slide(s, const _ByWho(member: WalletScreen(), guest: GuestWalletScreen()))),
        GoRoute(path: '/family', pageBuilder: (_, s) => _slide(s, const _ByWho(member: FamilyScreen(), guest: GuestProfileScreen()))),
        GoRoute(path: '/events', pageBuilder: (_, s) => _slide(s, PrivateEventsScreen(key: ValueKey(s.uri.toString()), note: s.uri.queryParameters['note']))),
      ],
    ),
    GoRoute(path: '/concierge', parentNavigatorKey: _rootKey, pageBuilder: (_, s) => _slide(s, ConciergeScreen(ask: s.uri.queryParameters['q']))),
    GoRoute(path: '/social', parentNavigatorKey: _rootKey, pageBuilder: (_, s) => _slide(s, const SocialRsvpScreen())),
  ],
);

class Shell extends StatelessWidget {
  const Shell({super.key, required this.location, required this.child});
  final String location;
  final Widget child;

  int? get _tab {
    if (location.startsWith('/home')) return 0;
    if (location.startsWith('/reserve')) return 1;
    if (location.startsWith('/order')) return 2;
    if (location.startsWith('/edit')) return 3;
    if (location.startsWith('/cut')) return 4;
    return null;
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        backgroundColor: C.black,
        resizeToAvoidBottomInset: true,
        body: child,
        bottomNavigationBar: NavBar(current: _tab),
      );
}

class NavBar extends ConsumerWidget {
  const NavBar({super.key, required this.current});
  final int? current;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // starts the account connection; the design shows the diamond to members only
    final member = ref.watch(liveProvider.select((l) => l.isMember));
    final bottom = MediaQuery.viewPaddingOf(context).bottom;
    Widget item(int k, String label, Widget icon, String to) {
      final on = current == k;
      return Expanded(
        child: Tap(
          onTap: () => context.go(to),
          label: label,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              icon,
              const SizedBox(height: 4),
              k == 4
                  ? Row(mainAxisSize: MainAxisSize.min, children: [
                      Tx(label, size: 11, w: on ? w6 : w4, c: on ? C.ink : C.dim),
                      if (member) ...[const SizedBox(width: 3), Diamond(color: on ? C.ink : C.dim)],
                    ])
                  : Tx(label, size: 11, w: on ? w6 : w4, c: on ? C.ink : C.dim),
            ]),
          ),
        ),
      );
    }

    Color col(int k) => current == k ? C.ink : C.dim;
    final cfg = brandStore.config;
    String label(String k, String d) => cfg.text('nav_$k', d);
    return Container(
      padding: EdgeInsets.fromLTRB(6, 10, 6, bottom > 0 ? bottom + 6 : 30),
      decoration: const BoxDecoration(color: C.nav, border: Border(top: BorderSide(color: C.line))),
      child: Row(children: [
        item(0, label('home', 'Home'), Ic(Ic.home, color: col(0)), '/home'),
        if (cfg.feature('reservations')) item(1, label('reserve', 'Reserve'), Ic(Ic.calendar, color: col(1)), '/reserve'),
        if (cfg.feature('ordering')) item(2, label('order', 'Order'), Ic(Ic.bag, color: col(2)), '/order'),
        if (cfg.feature('the_edit')) item(3, label('edit', 'The Edit'), Ic(Ic.edit, color: col(3)), '/edit'),
        if (cfg.feature('rewards')) item(
          4,
          label('cut', 'The Cut'),
          Container(
            width: 22,
            height: 22,
            alignment: Alignment.center,
            decoration: BoxDecoration(color: C.red, borderRadius: BorderRadius.circular(6)),
            child: Tx(label('cut', 'The Cut').replaceFirst(RegExp(r'^The\s+'), '').characters.first.toUpperCase(), size: 11, w: w7, c: C.onRed, h: 1),
          ),
          '/cut',
        ),
      ]),
    );
  }
}

/// The app. It follows the restaurant's settings live: colours (light and dark), fonts, the holiday
/// theme and its effects. When any of them change the screens rebuild with the new look.
class PcdApp extends StatefulWidget {
  const PcdApp({super.key});
  @override
  State<PcdApp> createState() => _PcdAppState();
}

/// The guest's own light/dark choice (only offered when the restaurant allows it).
final themeChoice = ValueNotifier<String?>(null);

class _PcdAppState extends State<PcdApp> with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    brandStore.addListener(_changed);
    themeChoice.addListener(_changed);
    brandStore.start();
    SharedPreferences.getInstance().then((p) => themeChoice.value = p.getString('pcdThemeMode'));
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    brandStore.removeListener(_changed);
    themeChoice.removeListener(_changed);
    super.dispose();
  }

  @override
  void didChangePlatformBrightness() => _changed();

  void _changed() {
    if (mounted) setState(() {});
  }

  /// Applies the settings to the colour tokens and fonts. Returns a key that changes with the look.
  String _apply() {
    final cfg = brandStore.config;
    final choice = cfg.allowToggle('customer') ? (themeChoice.value ?? cfg.defaultMode('customer')) : cfg.defaultMode('customer');
    final dark = switch (choice) {
      'light' => false,
      'system' => WidgetsBinding.instance.platformDispatcher.platformBrightness == Brightness.dark,
      _ => true,
    };
    final pal = cfg.palette('customer', dark: dark);
    final h = cfg.holidayFor('customer');
    LiveColor.palette = pal;
    LiveColor.accentOverride = h != null && h.recolor ? h.accent : null;
    F.display = cfg.displayFont;
    F.body = cfg.bodyFont;
    F.titleDot = cfg.titleDot;
    return [jsonEncode(pal.toJson()), dark, F.display, F.body, F.titleDot, h?.key, h?.accent?.toARGB32()].join('|');
  }

  @override
  Widget build(BuildContext context) {
    final look = _apply();
    final cfg = brandStore.config;
    final dark = LiveColor.palette.dark;
    final ink = LiveColor.resolve('ink'), bg = LiveColor.resolve('bg'), accent = LiveColor.resolve('accent');
    final holiday = cfg.holidayFor('customer');
    return MaterialApp.router(
      key: ValueKey(look),
      title: cfg.appName,
      debugShowCheckedModeBanner: false,
      routerConfig: pcdRouter,
      theme: ThemeData(
        brightness: dark ? Brightness.dark : Brightness.light,
        scaffoldBackgroundColor: bg,
        colorScheme: (dark ? const ColorScheme.dark() : const ColorScheme.light()).copyWith(primary: ink, onPrimary: bg, surface: bg, onSurface: ink, error: accent),
        textTheme: (dark ? ThemeData.dark() : ThemeData.light()).textTheme.apply(fontFamily: ts(14).fontFamily, bodyColor: ink, displayColor: ink),
        textSelectionTheme: TextSelectionThemeData(cursorColor: ink, selectionColor: ink.withValues(alpha: 0.33), selectionHandleColor: ink),
        splashFactory: NoSplash.splashFactory,
        highlightColor: Colors.transparent,
      ),
      builder: (context, child) => _PhoneFrame(
        child: HolidayEffects(
          theme: holiday,
          enabled: cfg.holidayEffects && cfg.feature('holiday_effects'),
          child: child ?? const SizedBox(),
        ),
      ),
    );
  }
}

/// On a wide browser window the app sits in a phone-width column, like the design.
class _PhoneFrame extends StatelessWidget {
  const _PhoneFrame({required this.child});
  final Widget child;
  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    if (size.width <= 520) return child;
    final h = size.height.clamp(0.0, 900.0);
    return ColoredBox(
      color: const Color(0xFF050505),
      child: Center(
        child: Container(
          width: 390,
          height: h,
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(borderRadius: BorderRadius.circular(h < size.height ? 28 : 0), border: Border.all(color: C.line)),
          child: MediaQuery(data: MediaQuery.of(context).copyWith(size: Size(390, h)), child: child),
        ),
      ),
    );
  }
}
