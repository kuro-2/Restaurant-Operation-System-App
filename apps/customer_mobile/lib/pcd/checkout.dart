// Paying through Toast hosted checkout. The app never sees card details: Toast's own page takes the
// payment, and the order (or the reservation deposit) only goes ahead once the backend has checked
// the payment with Toast. In the simulated setup a stand-in page plays Toast's part.
import 'dart:async';

import 'package:api_contracts/api_contracts.dart' show Json, QsrApiException, asJson;
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import 'live.dart';
import 'ui.dart';

/// Runs the checkout for [checkout] (from place_order / book_reservation). Returns the final
/// checkout_status, or null if the guest closed it before paying.
/// Whatever happens to the sheet (paid, declined, swiped away), the answer comes from the server:
/// Toast's word is the only thing that counts as paid.
Future<Json?> runToastCheckout(BuildContext context, Json checkout, {required String title}) async {
  final r = await pcdSheet<Json>(context, (c) => _CheckoutSheet(checkout: checkout, title: title));
  if (r?['status'] == 'PAID' || r?['status'] == 'CANCELLED') return r;
  final sessionRef = checkout['session_ref'] as String?;
  if (sessionRef == null) return r;
  try {
    return {...checkout, ...?r, ...await api.checkoutStatus(sessionRef)};
  } catch (_) {
    return r;
  }
}

class _CheckoutSheet extends StatefulWidget {
  const _CheckoutSheet({required this.checkout, required this.title});
  final Json checkout;
  final String title;
  @override
  State<_CheckoutSheet> createState() => _CheckoutSheetState();
}

class _CheckoutSheetState extends State<_CheckoutSheet> with WidgetsBindingObserver {
  late Json cs = widget.checkout;
  Timer? _poll;
  bool busy = false, opened = false;
  String? err;

  String get ref => '${cs['session_ref']}';
  bool get simulated => cs['mode'] == 'SIMULATED';
  String get status => '${cs['status']}';
  bool get done => const {'PAID', 'FAILED', 'CANCELLED', 'EXPIRED'}.contains(status);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _poll = Timer.periodic(const Duration(seconds: 3), (_) => _check());
  }

  @override
  void dispose() {
    _poll?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  // back from Toast's page: ask Toast straight away
  @override
  void didChangeAppLifecycleState(AppLifecycleState s) {
    if (s == AppLifecycleState.resumed && opened && !simulated) _verify();
  }

  Future<void> _check() async {
    if (done) return _finish();
    try {
      final r = await api.checkoutStatus(ref);
      if (!mounted) return;
      setState(() => cs = {...cs, ...r});
      if (done) _finish();
    } catch (_) {}
  }

  Future<void> _verify() async {
    try {
      await api.checkoutLive(ref, 'verify');
    } catch (_) {}
    await _check();
  }

  bool _finished = false;
  void _finish() {
    if (_finished) return;
    _finished = true;
    _poll?.cancel();
    if (status == 'PAID') {
      Future.delayed(const Duration(milliseconds: 700), () {
        if (mounted) Navigator.pop(context, cs);
      });
    }
  }

  Future<void> _act(Future<void> Function() f) async {
    setState(() {
      busy = true;
      err = null;
    });
    try {
      await f();
    } catch (e) {
      if (mounted) setState(() => err = QsrApiException.from(e).friendly);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _open() => _act(() async {
        var url = cs['checkout_url'] as String?;
        if (url == null || url.isEmpty) {
          final r = await api.checkoutLive(ref, 'create');
          url = (r['checkout_url'] ?? asJson(r['checkout'])['checkout_url']) as String?;
          setState(() => cs = {...cs, 'checkout_url': url});
        }
        if (url == null || url.isEmpty) throw const QsrApiException('Toast did not return a payment page. Please try again.');
        opened = true;
        await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
      });

  Future<void> _simulate(String outcome) => _act(() async {
        final r = await api.checkoutSimulate(ref, outcome);
        setState(() => cs = {...cs, ...r});
        await _check();
      });

  Future<void> _cancel() async {
    try {
      await api.checkoutCancel(ref);
    } catch (_) {}
    if (mounted) Navigator.pop(context, {...cs, 'status': 'CANCELLED'});
  }

  @override
  Widget build(BuildContext context) {
    final amount = cents((cs['amount_cents'] as num?) ?? 0);
    final paid = status == 'PAID';
    final failed = const {'FAILED', 'EXPIRED', 'CANCELLED'}.contains(status);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Row(children: [
        Expanded(child: DotTitle(paid ? 'Paid' : (failed ? 'Payment not completed' : 'Pay with Toast'), size: 22, h: 1.25)),
        Tx(amount, size: 18, w: w7),
      ]),
      const SizedBox(height: 6),
      Tx(widget.title, size: 13, c: C.dim),
      const SizedBox(height: 16),
      if (paid)
        Row(children: [
          Container(width: 34, height: 34, alignment: Alignment.center, decoration: const BoxDecoration(shape: BoxShape.circle, color: C.success), child: const Ic(Ic.check, size: 18, color: C.white, stroke: 2.4)),
          const SizedBox(width: 12),
          Expanded(child: Tx('Toast confirmed your payment${cs['card'] is Map ? ' (${asJson(cs['card'])['brand'] ?? 'card'} ···· ${asJson(cs['card'])['last4'] ?? ''})' : ''}.', size: 14, c: C.soft, h: 1.45)),
        ])
      else if (failed) ...[
        Tx(
          status == 'EXPIRED'
              ? 'The payment page timed out. Nothing was charged.'
              : (cs['failure_reason'] as String?) ?? 'The payment did not go through. Nothing was charged.',
          size: 14,
          c: C.soft,
          h: 1.45,
        ),
        const SizedBox(height: 16),
        Pill('Close', onTap: () => Navigator.pop(context, cs)),
      ] else if (simulated) ...[
        Panel(
          r: 14,
          pad: const EdgeInsets.all(14),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Tx('Toast checkout · test mode', size: 11, w: w7, ls: 2, upper: true, c: C.dim),
            const SizedBox(height: 6),
            Tx('This restaurant is connected to Toast in test mode. No card is charged. Choose what Toast answers:', size: 13, c: C.mute, h: 1.45),
          ]),
        ),
        const SizedBox(height: 14),
        Pill(busy ? 'Waiting for Toast…' : 'Pay $amount', onTap: busy ? null : () => _simulate('PAID')),
        const SizedBox(height: 10),
        Pill('Card declined (test)', outline: true, onTap: busy ? null : () => _simulate('DECLINED')),
        const SizedBox(height: 10),
        Center(child: Tap(onTap: _cancel, child: Padding(padding: const EdgeInsets.all(8), child: Tx('Cancel', size: 13, c: C.dim, deco: TextDecoration.underline)))),
      ] else ...[
        Tx(
          opened
              ? 'Finish paying on Toast\'s page. This updates by itself when Toast confirms the payment.'
              : 'You\'ll pay on Toast\'s secure page. Your order goes to the kitchen as soon as Toast confirms it.',
          size: 14,
          c: C.mute,
          h: 1.5,
        ),
        const SizedBox(height: 16),
        Pill(busy ? 'Opening…' : (opened ? 'Open the payment page again' : 'Continue to Toast'), onTap: busy ? null : _open),
        if (opened) ...[const SizedBox(height: 10), Pill('I\'ve paid', outline: true, onTap: busy ? null : () => _act(_verify))],
        const SizedBox(height: 10),
        Center(child: Tap(onTap: _cancel, child: Padding(padding: const EdgeInsets.all(8), child: Tx('Cancel', size: 13, c: C.dim, deco: TextDecoration.underline)))),
      ],
      if (err != null) Padding(padding: const EdgeInsets.only(top: 10), child: Tx(err!, size: 13, c: C.red, align: TextAlign.center)),
    ]);
  }
}
