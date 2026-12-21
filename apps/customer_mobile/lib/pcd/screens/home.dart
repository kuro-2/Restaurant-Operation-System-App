// Home: the full-screen restaurant reel (Main.dc.html / GuestHome.dc.html), with the
// member, guest and signed-out strips, live order / dining-in strips, the review sheet,
// the happy-hour notification and the first-launch splash.
import 'dart:async';

import 'package:api_contracts/api_contracts.dart' show asInt, asJson;
import 'package:brand_kit/brand_kit.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:video_player/video_player.dart';

import '../data.dart';
import '../live.dart';
import '../state.dart';
import '../ui.dart';

class HomeScreen extends ConsumerStatefulWidget {
  const HomeScreen({super.key});
  @override
  ConsumerState<HomeScreen> createState() => _HomeState();
}

class _HomeState extends ConsumerState<HomeScreen> with TickerProviderStateMixin {
  static const durs = [10500, 6000, 6000, 6000];
  int i = 0;
  bool holidayClosed = false;

  /// The reel: the restaurant's own slides (PCD Kitchen → Content), else the built-in four.
  List<Slide> get slides {
    final list = brandStore.config.list('slides');
    if (list == null || list.isEmpty) return pcdSlides;
    return [
      for (final x in list)
        if ('${x['poster'] ?? ''}'.isNotEmpty) Slide('${x['name'] ?? ''}', x['video'] as String?, '${x['poster']}', '${x['label'] ?? x['name'] ?? ''}'),
    ];
  }

  int _dur(int n) => ((slides[n % slides.length].video == null ? 6000 : durs[n % durs.length]));
  late final AnimationController prog = AnimationController(vsync: this)..addStatusListener(_onDone);
  final Map<int, VideoPlayerController> vids = {};
  int splash = 0; // 0 off, 1 shown, 2 fading
  bool notif = false;
  final timers = <Timer>[];

  // Review sheet
  String rvStep = 'rate';
  String? rvMood, rvDoneName, rvMsg;
  int? rvSkip;
  final rvText = TextEditingController();

  @override
  void initState() {
    super.initState();
    final s = ref.read(pcdProvider);
    if (!s.splashSeen) {
      splash = 1;
      timers.add(Timer(const Duration(milliseconds: 2200), () => mounted ? setState(() => splash = 2) : null));
      timers.add(Timer(const Duration(milliseconds: 2850), () {
        ref.read(pcdProvider.notifier).seenSplash();
        if (mounted) setState(() => splash = 0);
      }));
    }
    if (!s.notifSeen) {
      timers.add(Timer(const Duration(seconds: 6), () {
        if (!mounted || !ref.read(pcdProvider).authed) return;
        ref.read(pcdProvider.notifier).seenNotif();
        setState(() => notif = true);
        timers.add(Timer(const Duration(seconds: 6), () => mounted ? setState(() => notif = false) : null));
      }));
    }
    _go(0);
  }

  void _onDone(AnimationStatus st) {
    if (st == AnimationStatus.completed && slides.isNotEmpty) _go((i + 1) % slides.length);
  }

  Future<void> _go(int n) async {
    if (slides.isEmpty) return;
    n %= slides.length;
    setState(() => i = n);
    prog
      ..duration = Duration(milliseconds: _dur(n))
      ..forward(from: 0);
    for (final e in vids.entries) {
      if (e.key != n) e.value.pause();
    }
    final file = slides[n].video;
    if (file == null) return;
    var c = vids[n];
    if (c == null) {
      final opts = VideoPlayerOptions(mixWithOthers: true);
      c = vids[n] = file.startsWith('http')
          ? VideoPlayerController.networkUrl(Uri.parse(file), videoPlayerOptions: opts)
          : VideoPlayerController.asset(pa(file.startsWith('asset:') ? file.substring(6) : file), videoPlayerOptions: opts);
      try {
        await c.initialize();
        await c.setVolume(0);
        await c.setLooping(true);
      } catch (_) {
        return; // poster stays up
      }
      if (!mounted) return;
      setState(() {});
    }
    if (i == n) {
      await c.seekTo(Duration.zero);
      await c.play();
    }
  }

  @override
  void dispose() {
    for (final t in timers) {
      t.cancel();
    }
    prog.dispose();
    for (final c in vids.values) {
      c.dispose();
    }
    rvText.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(pcdProvider);
    final l = ref.watch(liveProvider);
    final cfg = brandStore.config;
    final authed = l.signedIn, guest = !authed && l.guestToken != null;
    if (slides.isEmpty) return const ColoredBox(color: C.black);
    final slide = slides[i % slides.length];
    final vc = vids[i];
    final din = authed ? s.dining : null;
    final ord = l.activeOrder;
    final olvl = switch (ord?['status']) { 'PREPARING' => 1, 'READY' => 2, 'COMPLETED' => 3, _ => 0 };
    final hasOrder = ord != null && din == null;
    // a bag the guest started (saved on the device): one tap takes them back to it
    final bag = ref.watch(bagProvider);
    final bagStore = cfg.feature('ordering') ? bag.anyStore : null;
    final hasBag = bagStore != null && !hasOrder && din == null;
    final rv = authed ? s.dined.where((x) => x['reviewed'] != true && x['at'] != rvSkip).firstOrNull : null;
    final showRv = rv != null || rvDoneName != null;
    final next = l.upcomingReservations.firstOrNull;
    final resLabel = next != null ? 'My Reservations' : cfg.text('nav_reserve', 'Reserve');
    final holiday = holidayClosed || !cfg.feature('holiday_banner') ? null : cfg.holidayFor('customer');
    final initials = [l.first, l.last].where((e) => e.isNotEmpty).map((e) => e[0].toUpperCase()).join();
    final tierPts = asInt(l.loyalty['tier_points']);
    final nextAt = asInt(l.nextTier?['threshold']);

    return ColoredBox(
      color: C.black,
      child: Stack(fit: StackFit.expand, children: [
        // Reel
        AnimatedSwitcher(
          duration: const Duration(milliseconds: 350),
          child: Stack(key: ValueKey(i), fit: StackFit.expand, children: [
            Pic(slide.poster),
            if (vc != null && vc.value.isInitialized)
              FittedBox(
                fit: BoxFit.cover,
                clipBehavior: Clip.hardEdge,
                child: SizedBox(width: vc.value.size.width, height: vc.value.size.height, child: VideoPlayer(vc)),
              ),
          ]),
        ),
        Semantics(label: slide.label, image: true, child: const SizedBox.expand()),
        const Positioned(
          left: 0,
          right: 0,
          top: 0,
          height: 170,
          child: IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [Color(0x8C000000), Color(0x47000000), Color(0x00000000)], stops: [0, 0.45, 1]),
              ),
            ),
          ),
        ),
        const Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          height: 340,
          child: IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.bottomCenter,
                  end: Alignment.topCenter,
                  colors: [Color(0xB3000000), Color(0x80000000), Color(0x33000000), Color(0x0F000000), Color(0x00000000)],
                  stops: [0, 0.3, 0.62, 0.85, 1],
                ),
              ),
            ),
          ),
        ),
        // Tap zones: back on the left third, forward on the rest.
        Positioned(
          left: 0,
          top: 110,
          bottom: 220,
          width: MediaQuery.sizeOf(context).width * 0.35,
          child: Tap(onTap: () => _go((i + slides.length - 1) % slides.length), label: 'Previous', child: const SizedBox.expand()),
        ),
        Positioned(
          right: 0,
          top: 110,
          bottom: 220,
          width: MediaQuery.sizeOf(context).width * 0.65,
          child: Tap(onTap: () => _go((i + 1) % slides.length), label: 'Next', child: const SizedBox.expand()),
        ),
        // Top bar
        Positioned(
          left: 16,
          right: 16,
          top: topPad(context) - 2,
          child: Column(children: [
            AnimatedBuilder(
              animation: prog,
              builder: (_, _) => Row(children: [
                for (var k = 0; k < slides.length; k++) ...[
                  if (k > 0) const SizedBox(width: 4),
                  Expanded(
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(999),
                      child: SizedBox(
                        height: 3,
                        child: Stack(children: [
                          const Positioned.fill(child: ColoredBox(color: Color(0x59FFFFFF))),
                          FractionallySizedBox(widthFactor: k < i ? 1 : (k == i ? prog.value : 0), child: const ColoredBox(color: C.white, child: SizedBox.expand())),
                        ]),
                      ),
                    ),
                  ),
                ],
              ]),
            ),
            const SizedBox(height: 14),
            Row(children: [
              Semantics(label: cfg.appName, image: true, child: Pic(A.logo, h: 24, fit: BoxFit.contain)),
              const Spacer(),
              _conciergePill(context),
              if (authed) ...[
                const SizedBox(width: 8),
                RoundBtn(icon: Ic.qr, label: 'Wallet', onTap: () => context.push('/wallet')),
                const SizedBox(width: 8),
                initials.isEmpty ? RoundBtn(icon: Ic.user, label: 'Profile', onTap: () => context.push('/family')) : RoundBtn(text: initials, label: 'Profile', onTap: () => context.push('/family')),
              ] else if (guest) ...[
                const SizedBox(width: 8),
                RoundBtn(icon: Ic.qr, label: 'Scan & Pay', onTap: () => context.push('/wallet')),
                const SizedBox(width: 8),
                RoundBtn(icon: Ic.user, label: 'Sign in', onTap: () => context.go('/cut')),
              ] else ...[
                const SizedBox(width: 8),
                RoundBtn(icon: Ic.user, label: 'Sign in', onTap: () => context.go('/cut')),
              ],
            ]),
          ]),
        ),
        // Bottom block
        Positioned(
          left: 20,
          right: 20,
          bottom: 20,
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            if (holiday != null) ...[
              HolidayBanner(
                theme: holiday,
                textStyle: ts(14, w: w6, c: C.white),
                onTap: holiday.ctaRoute.isEmpty ? null : () => context.go(holiday.ctaRoute),
                onClose: () => setState(() => holidayClosed = true),
              ),
              const SizedBox(height: 16),
            ],
            Kicker(l.first.isNotEmpty ? cfg.text('home_greeting', 'Good evening, {first}').replaceAll('{first}', l.first) : 'Now Showing', c: C.soft),
            const SizedBox(height: 4),
            AnimatedSwitcher(
              duration: const Duration(milliseconds: 250),
              child: DotTitle(slide.name, key: ValueKey(slide.name), size: 30),
            ),
            const SizedBox(height: 16),
            Row(children: [
              if (cfg.feature('reservations')) ...[
                Pill(resLabel, h: 46, size: 13, w: w7, ls: 1, expand: false, onTap: () => context.go('/reserve')),
                const SizedBox(width: 10),
              ],
              if (cfg.feature('ordering')) Pill(cfg.text('nav_order', 'Order'), h: 46, size: 13, w: w7, ls: 1, expand: false, onTap: () => context.go('/order')),
            ]),
            if (din != null) ...[const SizedBox(height: 16), _dining(context, din)],
            if (hasOrder) ...[const SizedBox(height: 16), _orderStrip(context, ord, olvl)],
            if (!hasOrder && din == null && next != null) ...[const SizedBox(height: 16), _resStrip(context, next)],
            if (hasBag) ...[const SizedBox(height: 16), _bagStrip(context, bag, bagStore)],
            if (!hasOrder && din == null && next == null && !hasBag && cfg.feature('rewards')) ...[
              const SizedBox(height: 16),
              if (authed)
                _cutStrip(
                  context,
                  '${l.tierName} · ${pts(l.points)} pts',
                  l.nextTier == null ? 'Top tier' : '${pts(l.toNextTier)} pts to ${l.nextTier!['name']}',
                  l.nextTier == null || nextAt <= 0 ? 1 : (tierPts / nextAt).clamp(0.0, 1.0),
                  '/cut',
                )
              else if (guest)
                _cutStrip(context, 'Join ${cfg.text('membership_name', 'The Cut')}', 'Earn ${l.earnRate} pt per \$1', 0.0, '/cut')
              else
                Tap(
                  onTap: () => context.go('/cut'),
                  label: 'The Cut. Sign in',
                  child: Glass(
                    child: Row(children: [
                      Pic(A.cutLogo, h: 26, fit: BoxFit.contain),
                      const SizedBox(width: 12),
                      Expanded(child: Tx('Exclusive · Members Only', size: 12, c: C.soft)),
                      Tx('Sign In ›', size: 12, w: w7, ls: 1, upper: true),
                    ]),
                  ),
                ),
            ],
          ]),
        ),
        if (showRv) _review(context, rv),
        // Notification
        AnimatedPositioned(
          duration: const Duration(milliseconds: 350),
          curve: Curves.easeOutCubic,
          left: 10,
          right: 10,
          top: notif ? topPad(context) - 6 : -120,
          child: Tap(
            onTap: () {
              setState(() => notif = false);
              context.go('/reserve');
            },
            label: 'Prime29 Steakhouse: happy hour',
            child: Container(
              decoration: BoxDecoration(borderRadius: BorderRadius.circular(20), boxShadow: const [BoxShadow(color: Color(0x73000000), blurRadius: 30, offset: Offset(0, 10))]),
              child: Glass(
                r: 20,
                blur: 24,
                tint: const Color(0xD1282828),
                border: Colors.transparent,
                child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Container(
                    width: 38,
                    height: 38,
                    padding: const EdgeInsets.all(6),
                    decoration: BoxDecoration(color: C.black, borderRadius: BorderRadius.circular(9)),
                    child: Pic(A.appIcon, fit: BoxFit.contain),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Row(children: [Expanded(child: Tx('Prime29 Steakhouse', size: 13, w: w6)), Tx('now', size: 13, c: C.dim)]),
                      Tx('Happy hour is on, 4 to 6 PM. Your table\'s waiting tonight${l.first.isEmpty ? '' : ', ${l.first}'}.', size: 13, c: C.soft, h: 1.35),
                    ]),
                  ),
                ]),
              ),
            ),
          ),
        ),
        if (splash > 0)
          Positioned.fill(
            child: IgnorePointer(
              ignoring: splash == 2,
              child: AnimatedOpacity(
                opacity: splash == 2 ? 0 : 1,
                duration: const Duration(milliseconds: 600),
                child: Semantics(
                  label: cfg.appName,
                  child: DecoratedBox(
                    decoration: const BoxDecoration(
                      gradient: RadialGradient(center: Alignment(0, -0.1), radius: 1.1, colors: [Color(0xFF161616), C.black, Color(0xFF060606)], stops: [0, 0.6, 1]),
                    ),
                    child: Stack(children: [
                      Center(child: Pic(A.logo, w: 150, fit: BoxFit.contain)),
                      Positioned(right: 26, bottom: 40, child: Pic(A.appIcon, h: 40, fit: BoxFit.contain)),
                    ]),
                  ),
                ),
              ),
            ),
          ),
      ]),
    );
  }

  Widget _conciergePill(BuildContext context) => Tap(
        onTap: () => context.push('/concierge'),
        label: 'Concierge',
        child: Glass(
          r: 999,
          pad: const EdgeInsets.fromLTRB(5, 0, 16, 0),
          border: const Color(0x80FFFFFF),
          child: SizedBox(
            height: 42,
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Container(
                decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: const Color(0x59FFFFFF))),
                child: ClipOval(child: Pic(A.prima, w: 32, h: 32)),
              ),
              const SizedBox(width: 8),
              Tx('Concierge', size: 12, w: w6, ls: 1, upper: true),
            ]),
          ),
        ),
      );

  Widget _cutStrip(BuildContext context, String left, String right, double v, String to) => Tap(
        onTap: () => context.go(to),
        label: 'The Cut. $left',
        child: Glass(
          child: Row(children: [
            Pic(A.cutLogo, h: 26, fit: BoxFit.contain),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Row(children: [Expanded(child: Tx(left, size: 12, w: w6)), Tx(right, size: 12, c: C.soft)]),
                const SizedBox(height: 6),
                Bar(v, track: const Color(0x40FFFFFF)),
              ]),
            ),
          ]),
        ),
      );

  Widget _resStrip(BuildContext context, Map<String, dynamic> r) => Tap(
        onTap: () => context.push('/reserve/mine'),
        label: 'Your reservation at ${r['store_name']}',
        child: Glass(
          child: Row(children: [
            const Ic(Ic.calendar, size: 18),
            const SizedBox(width: 10),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Tx('${r['store_name']}', size: 14, w: w6, max: 1),
                Tx('${r['local_time']} · ${r['party_size']} guests', size: 12, c: C.soft),
              ]),
            ),
            Tx(r['status'] == 'PENDING_PAYMENT' ? 'Deposit due' : 'Confirmed', size: 10, w: w7, ls: 2, c: C.soft, upper: true),
          ]),
        ),
      );

  /// "Your bag from Prime29 · 3 items": back to the order screen with the saved bag.
  Widget _bagStrip(BuildContext context, BagState bag, String store) {
    final name = venues().where((v) => v.storeId == store).firstOrNull?.name ?? 'your order';
    final n = bag.count(store);
    return Tap(
      onTap: () => context.go('/order?store=$store'),
      label: 'Your bag from $name, $n ${n == 1 ? 'item' : 'items'}',
      child: Glass(
        child: Row(children: [
          const Ic(Ic.bag, size: 18),
          const SizedBox(width: 10),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Tx(bag.pending != null ? 'Finish your order' : 'Your bag from $name', size: 14, w: w6, max: 1),
              Tx('$n ${n == 1 ? 'item' : 'items'} · ${cents(bag.subtotal(store))}', size: 12, c: C.soft),
            ]),
          ),
          Tx('View ›', size: 12, w: w7, ls: 1, upper: true),
        ]),
      ),
    );
  }

  Widget _orderStrip(BuildContext context, Map<String, dynamic> ord, int olvl) {
    final del = ord['fulfillment_mode'] == 'DELIVERY';
    final t = DateTime.tryParse('${ord['promised_at']}')?.toLocal();
    final eta = t == null ? 'Soon' : '${t.hour % 12 == 0 ? 12 : t.hour % 12}:${t.minute.toString().padLeft(2, '0')} ${t.hour < 12 ? 'AM' : 'PM'}';
    final title = (del ? ['Order placed', 'Preparing your order', 'On the way', 'Delivered'] : ['Order placed', 'Preparing your order', 'Ready for pickup', 'Picked up'])[olvl];
    return Tap(
      onTap: () => context.go('/order?track=1'),
      label: title,
      child: Glass(
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            const Ic(Ic.bag, size: 18),
            const SizedBox(width: 10),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Tx(title, size: 14, w: w6), Tx('${asJson(ord['store'])['name'] ?? ord['store_name'] ?? ''}', size: 12, c: C.soft)])),
            Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
              Tx(del ? 'Arriving' : 'Ready', size: 10, w: w7, ls: 2, c: C.soft, upper: true),
              Tx(eta, size: 16, w: w7),
            ]),
          ]),
          const SizedBox(height: 8),
          Bar(const [0.15, 0.40, 0.72, 1.0][olvl], track: const Color(0x40FFFFFF)),
        ]),
      ),
    );
  }

  Widget _dining(BuildContext context, Map<String, dynamic> din) {
    const steps = ['Drinks', 'Apps', 'Entrées', 'Dessert', 'Check'];
    final stage = (din['stage'] as int?) ?? 0;
    return Glass(
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Tx('Dining In · Table ${din['table']}', size: 10, w: w7, ls: 2, c: C.soft, upper: true),
              Tx(din['name'] as String, size: 14, w: w6, max: 1),
            ]),
          ),
          Pill('My Check', h: 34, size: 11, w: w7, ls: 1, expand: false, pad: 14, onTap: () => context.push('/wallet')),
        ]),
        const SizedBox(height: 10),
        Row(children: [
          for (var k = 0; k < steps.length; k++) ...[
            if (k > 0) const SizedBox(width: 4),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Container(height: 4, decoration: BoxDecoration(color: k <= stage ? C.red : const Color(0x40FFFFFF), borderRadius: BorderRadius.circular(999))),
                const SizedBox(height: 5),
                Tx(steps[k], size: 10, c: k <= stage ? C.ink : C.dim, w: k == stage ? w7 : w4),
              ]),
            ),
          ],
        ]),
        const SizedBox(height: 10),
        Align(
          alignment: Alignment.centerLeft,
          child: Tap(
            onTap: stage >= 4 ? null : () => ref.read(pcdProvider.notifier).edit((d) => (d['dining'] as Map)['stage'] = stage + 1),
            child: Tx(stage < 4 ? 'Demo: next course' : 'Your check is ready in Wallet', size: 11, c: C.mute, deco: TextDecoration.underline),
          ),
        ),
      ]),
    );
  }

  // ---- Review sheet (ReviewPrompt) ----

  void _rvSave(Map<String, dynamic> rv, Map<String, dynamic> patch) {
    ref.read(pcdProvider.notifier).edit((d) {
      d['dined'] = ((d['dined'] as List?) ?? []).map((x) => (x as Map)['at'] == rv['at'] ? {...x, ...patch} : x).toList();
    });
  }

  Future<void> _open(String url) => launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);

  Widget _review(BuildContext context, Map<String, dynamic>? rv) {
    final name = rvDoneName ?? (rv?['name'] as String? ?? '');
    final q = Uri.encodeComponent(name);
    void later() {
      if (rv == null) return;
      if (rvStep != 'rate') _rvSave(rv, {'reviewed': true});
      setState(() {
        rvSkip = rv['at'] as int?;
        rvStep = 'rate';
      });
    }

    void rate(String mood) {
      if (rv == null) return;
      _rvSave(rv, {'rating': mood});
      setState(() {
        rvStep = mood == 'Needs work' ? 'sorry' : 'share';
        rvMood = mood;
      });
    }

    void go(String site, String url) {
      if (rv == null) return;
      _open(url);
      _rvSave(rv, {'reviewed': true, 'site': site});
      setState(() {
        rvDoneName = rv['name'] as String;
        rvMsg = 'Your review means a lot to the ${rv['name']} team. We can\'t wait to see you again.';
        rvStep = 'rate';
      });
    }

    Widget link(String label, VoidCallback onTap) => Center(child: Tap(onTap: onTap, child: SizedBox(height: 36, child: Center(child: Tx(label, size: 13, c: C.mute, deco: TextDecoration.underline)))));

    Widget body;
    if (rvDoneName != null) {
      body = Column(children: [
        const SizedBox(height: 10),
        DotTitle(ref.read(liveProvider).first.isEmpty ? 'Thank you' : 'Thank you, ${ref.read(liveProvider).first}', size: 22, h: 1.25, align: TextAlign.center),
        const SizedBox(height: 10),
        Tx(rvMsg ?? '', size: 14, c: C.mute, h: 1.5, align: TextAlign.center),
        const SizedBox(height: 16),
        Pill('Done', h: 48, size: 12, w: w7, ls: 1, onTap: () => setState(() => rvDoneName = null)),
      ]);
    } else if (rvStep == 'share') {
      Widget site(String label, Color bg, Widget icon, String url) => Tap(
            onTap: () => go(label, url),
            label: 'Review on $label',
            child: Container(width: 72, height: 72, alignment: Alignment.center, decoration: BoxDecoration(shape: BoxShape.circle, color: bg), child: icon),
          );
      body = Column(children: [
        DotTitle(rvMood == 'Prime service' ? 'Love to hear it' : 'So glad you enjoyed it', size: 22, h: 1.25, align: TextAlign.center),
        const SizedBox(height: 16),
        Tx('Share it in a review. It means the world to the $name team.', size: 14, c: C.mute, h: 1.5, align: TextAlign.center),
        const SizedBox(height: 16),
        Row(mainAxisAlignment: MainAxisAlignment.center, children: [
          site('Google', C.white, Tx('G', size: 30, w: w7, c: const Color(0xFF4285F4)), 'https://www.google.com/search?q=$q+reviews'),
          const SizedBox(width: 18),
          site('OpenTable', const Color(0xFFDA3743), Container(width: 26, height: 26, decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: C.white, width: 6))), 'https://www.opentable.com/s?term=$q'),
          const SizedBox(width: 18),
          site('Yelp', const Color(0xFFD32323), Tx('y', size: 34, w: w7, c: C.white, h: 1), 'https://www.yelp.com/search?find_desc=$q&find_loc=Michigan'),
        ]),
        const SizedBox(height: 16),
        link('Maybe later', later),
      ]);
    } else if (rvStep == 'sorry') {
      body = Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const DotTitle('We\'re sorry we missed the mark', size: 22, h: 1.25),
        const SizedBox(height: 14),
        Tx('Tell us what happened. It goes straight to the $name management team, not online.', size: 14, c: C.mute, h: 1.5),
        const SizedBox(height: 14),
        Field(controller: rvText, hint: 'The service, the food, the timing, anything', lines: 4),
        const SizedBox(height: 14),
        Pill('Send to Our Team', h: 48, size: 12, w: w7, ls: 1, onTap: () {
          if (rv == null) return;
          _rvSave(rv, {'reviewed': true, 'feedback': rvText.text.trim()});
          setState(() {
            rvDoneName = rv['name'] as String;
            rvMsg = 'A manager from ${rv['name']} will reach out personally. We want to make it right.';
            rvStep = 'rate';
          });
        }),
        const SizedBox(height: 14),
        link('Skip', later),
      ]);
    } else {
      Widget mood(String label, String img) => Expanded(
            child: Tap(
              onTap: () => rate(label),
              label: label,
              child: Container(
                clipBehavior: Clip.antiAlias,
                decoration: BoxDecoration(color: Colors.black, borderRadius: BorderRadius.circular(18), border: Border.all(color: C.border)),
                child: Column(children: [
                  AspectRatio(aspectRatio: 1, child: Pic(img)),
                  const SizedBox(height: 8),
                  Tx(label, size: 12, w: w6, h: 1.3, max: 1),
                  const SizedBox(height: 12),
                ]),
              ),
            ),
          );
      body = Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          if (rv?['img'] != null) Pic(rv!['img'] as String, w: 56, h: 56, r: 12),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Kicker('You dined with us'),
              Tx('How was dinner at $name?', size: 20, w: w7, h: 1.25),
            ]),
          ),
        ]),
        const SizedBox(height: 18),
        Row(children: [
          mood('Needs work', '4e2a25a15fbecb1987ea43d2bfdf5948.jpg'),
          const SizedBox(width: 10),
          mood('Good service', '4e731c14bcae372ddbf38371effd51b1.jpg'),
          const SizedBox(width: 10),
          mood('Prime service', '1ee467595435fcb797a5ad9428dfa60c.jpg'),
        ]),
        const SizedBox(height: 18),
        link('Not now', later),
      ]);
    }

    return Positioned.fill(
      child: Container(
        color: const Color(0x9E000000),
        alignment: Alignment.bottomCenter,
        child: Container(
          width: double.infinity,
          padding: EdgeInsets.fromLTRB(20, 12, 20, 34 + MediaQuery.viewInsetsOf(context).bottom),
          decoration: const BoxDecoration(color: C.bg, borderRadius: BorderRadius.vertical(top: Radius.circular(24)), border: Border(top: BorderSide(color: C.border))),
          child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Center(child: Container(width: 40, height: 4, decoration: BoxDecoration(color: C.border, borderRadius: BorderRadius.circular(999)))),
              const SizedBox(height: 16),
              AnimatedSize(duration: const Duration(milliseconds: 200), child: body),
            ]),
          ),
        ),
      ),
    );
  }
}
