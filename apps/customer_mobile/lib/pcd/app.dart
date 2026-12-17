// The Prime Concepts Detroit app: routes and the bottom navigation.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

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
import 'state.dart';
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

/// Picks the guest version of a screen when Jordan (a PCD guest, not a Cut member) is signed in.
class _ByWho extends ConsumerWidget {
  const _ByWho({required this.member, required this.guest});
  final Widget member, guest;
  @override
  Widget build(BuildContext context, WidgetRef ref) => ref.watch(pcdProvider.select((s) => s.guest)) ? guest : member;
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
        GoRoute(path: '/order', pageBuilder: (_, s) => _fade(s, OrderScreen(key: ValueKey(s.uri.query), start: s.uri.queryParameters['track'] == '1' ? 'track' : null))),
        GoRoute(path: '/edit', pageBuilder: (_, s) => _fade(s, const EditScreen())),
        GoRoute(path: '/cut', pageBuilder: (_, s) => _fade(s, const _ByWho(member: CutScreen(), guest: GuestCutScreen()))),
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
    final member = !ref.watch(pcdProvider.select((s) => s.guest)); // the design hides the diamond only for guests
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
    return Container(
      padding: EdgeInsets.fromLTRB(6, 10, 6, bottom > 0 ? bottom + 6 : 30),
      decoration: const BoxDecoration(color: C.nav, border: Border(top: BorderSide(color: C.line))),
      child: Row(children: [
        item(0, 'Home', Ic(Ic.home, color: col(0)), '/home'),
        item(1, 'Reserve', Ic(Ic.calendar, color: col(1)), '/reserve'),
        item(2, 'Order', Ic(Ic.bag, color: col(2)), '/order'),
        item(3, 'The Edit', Ic(Ic.edit, color: col(3)), '/edit'),
        item(
          4,
          'The Cut',
          Container(
            width: 22,
            height: 22,
            alignment: Alignment.center,
            decoration: BoxDecoration(color: C.red, borderRadius: BorderRadius.circular(6)),
            child: Tx('C', size: 11, w: w7, c: C.white, h: 1),
          ),
          '/cut',
        ),
      ]),
    );
  }
}

class PcdApp extends StatelessWidget {
  const PcdApp({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp.router(
        title: 'Prime Concepts Detroit',
        debugShowCheckedModeBanner: false,
        routerConfig: pcdRouter,
        theme: ThemeData(
          brightness: Brightness.dark,
          scaffoldBackgroundColor: C.bg,
          colorScheme: const ColorScheme.dark(primary: C.ink, onPrimary: C.bg, surface: C.bg, onSurface: C.ink, error: C.red),
          textTheme: ThemeData.dark().textTheme.apply(fontFamily: ts(14).fontFamily, bodyColor: C.ink, displayColor: C.ink),
          textSelectionTheme: const TextSelectionThemeData(cursorColor: C.ink, selectionColor: Color(0x55F3F3F2), selectionHandleColor: C.ink),
          splashFactory: NoSplash.splashFactory,
          highlightColor: Colors.transparent,
        ),
        builder: (context, child) => _PhoneFrame(child: child ?? const SizedBox()),
      );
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
