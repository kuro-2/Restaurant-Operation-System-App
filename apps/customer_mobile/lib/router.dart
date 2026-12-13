import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import 'features/access/access_screens.dart';
import 'features/ask/ask_pip_screen.dart';
import 'features/bag/bag_screen.dart';
import 'features/group/group_screen.dart';
import 'features/home/home_shell.dart';
import 'features/home/menu_screen.dart';
import 'features/order/tracking_screen.dart';
import 'features/orders/orders_screen.dart';
import 'features/profile/profile_screen.dart';
import 'features/rewards/rewards_screen.dart';
import 'state/providers.dart';
import 'widgets/readable.dart';

const _openRoutes = {'/welcome', '/signin', '/signup', '/verify', '/forgot', '/guest'};

class _RouterRefresh extends ChangeNotifier {
  _RouterRefresh(Ref ref) {
    ref.listen(hasIdentityProvider, (_, _) => notifyListeners());
  }
}

final routerProvider = Provider<GoRouter>((ref) {
  final refresh = _RouterRefresh(ref);
  ref.onDispose(refresh.dispose);
  return GoRouter(
    initialLocation: '/menu',
    refreshListenable: refresh,
    redirect: (context, state) {
      final hasIdentity = ref.read(hasIdentityProvider);
      final path = state.uri.path;
      final open = _openRoutes.contains(path) || path == '/hello';
      // Group invites and order links work for anyone; everything else needs member or guest identity.
      if (!hasIdentity && !open && !path.startsWith('/group')) return '/welcome';
      if (hasIdentity && (path == '/welcome' || path == '/signin' || path == '/guest')) return '/menu';
      return null;
    },
    routes: [
      GoRoute(path: '/welcome', builder: (_, _) => const Readable(child: WelcomeScreen())),
      GoRoute(path: '/signin', builder: (_, _) => const Readable(child: SignInScreen())),
      GoRoute(path: '/signup', builder: (_, _) => const Readable(child: SignUpScreen())),
      GoRoute(path: '/verify', builder: (_, s) => Readable(child: VerifyScreen(email: s.uri.queryParameters['email'] ?? ''))),
      GoRoute(path: '/forgot', builder: (_, _) => const Readable(child: ForgotScreen())),
      GoRoute(path: '/guest', builder: (_, s) => Readable(child: GuestScreen(next: s.uri.queryParameters['next']))),
      GoRoute(path: '/hello', builder: (_, s) => Readable(child: WelcomeAboardScreen(points: int.tryParse(s.uri.queryParameters['points'] ?? '') ?? 100))),
      StatefulShellRoute.indexedStack(
        builder: (_, _, shell) => HomeShell(shell: shell),
        branches: [
          StatefulShellBranch(routes: [GoRoute(path: '/menu', builder: (_, _) => const MenuScreen())]),
          StatefulShellBranch(routes: [GoRoute(path: '/orders', builder: (_, _) => const OrdersScreen())]),
          StatefulShellBranch(routes: [GoRoute(path: '/rewards', builder: (_, _) => const RewardsScreen())]),
          StatefulShellBranch(routes: [GoRoute(path: '/profile', builder: (_, _) => const ProfileScreen())]),
        ],
      ),
      GoRoute(path: '/bag', builder: (_, _) => const Readable(child: BagScreen())),
      GoRoute(path: '/order/:id', builder: (_, s) => Readable(child: TrackingScreen(orderId: s.pathParameters['id']!))),
      GoRoute(path: '/group', builder: (_, s) => Readable(child: GroupScreen(joinCode: s.uri.queryParameters['code']))),
      GoRoute(path: '/ask', builder: (_, _) => const Readable(child: AskPipScreen())),
      GoRoute(path: '/privacy', builder: (_, _) => const Readable(child: PrivacyScreen())),
    ],
  );
});
