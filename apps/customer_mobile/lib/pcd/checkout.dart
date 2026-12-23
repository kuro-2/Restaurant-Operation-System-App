// Paying online. The app never sees card details: the provider's own page (Stripe through the payment
// service, or Toast's checkout; the restaurant's connection decides) takes the payment, and the order
// (or the reservation deposit) only goes ahead once the backend has checked the payment with the
// provider. The wording is the same for every provider. In the simulated setup a stand-in plays its part.
import 'dart:async';

import 'package:api_contracts/api_contracts.dart' show Json, QsrApiException, asJson;
import 'package:flutter/foundation.dart' show kReleaseMode;
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import 'live.dart';
import 'ui.dart';

/// What a checkout ended with, from the guest's point of view.
enum PayOutcome {
  /// The payment is confirmed.
  paid,

  /// Declined, cancelled or timed out. Nothing was charged.
  notPaid,

  /// No answer yet. The guest may have paid on the payment page, so they must not be
  /// asked to pay again until it does.
  unsure,
}

/// Reads a checkout_status answer.
PayOutcome payOutcome(Json? cs) => switch (cs?['status']) {
      'PAID' => PayOutcome.paid,
      'FAILED' || 'CANCELLED' || 'EXPIRED' => PayOutcome.notPaid,
      _ => PayOutcome.unsure,
    };

/// What to tell the guest about a checkout that ended without the order or table going ahead.
/// The server's own message wins: it explains a late payment or a mismatched amount being
/// refunded (checkout_status late_payment / refund).
String checkoutEndedText(Json cs) {
  final m = '${cs['message'] ?? ''}'.trim();
  if (m.isNotEmpty) return m;
  if (cs['status'] == 'EXPIRED') return 'The payment page timed out. Nothing was charged.';
  return (cs['failure_reason'] as String?) ?? 'The payment did not go through. Nothing was charged.';
}

/// Simulated (test) checkouts mark an order paid without a card. A release build only offers them
/// when the restaurant has switched `test_checkout` on in its app settings.
bool get testCheckoutAllowed => !kReleaseMode || brandStore.config.feature('test_checkout', false);

/// Runs the checkout for [checkout] (from place_order / book_reservation) and returns the final
/// checkout_status. Use [payOutcome] on it: anything that is not PAID or a clear "not paid" is
/// [PayOutcome.unsure] and must be checked again later, never retried as a new payment.
/// The sheet sits above the bottom navigation and only its own buttons close it, so a stray tap
/// can't abandon a payment half way.
Future<Json?> runCheckout(BuildContext context, Json checkout, {required String title}) async {
  final r = await pcdSheet<Json>(context, (c) => _CheckoutSheet(checkout: checkout, title: title), root: true, dismissible: false);
  if (payOutcome(r) != PayOutcome.unsure) return r;
  final sessionRef = checkout['session_ref'] as String?;
  if (sessionRef == null) return r;
  try {
    return {...checkout, ...?r, ...await api.checkoutStatus(sessionRef)};
  } catch (_) {
    return {...checkout, ...?r};
  }
}

/// Asks the backend (and, for a live checkout, the provider) where a checkout stands now.
Future<Json> recheckCheckout(Json checkout) async {
  final ref = '${checkout['session_ref']}';
  if (checkout['mode'] != 'SIMULATED') {
    try {
      await api.checkoutLive(ref, 'verify', provider: checkout['provider'] as String?);
    } catch (_) {}
  }
  return {...checkout, ...await api.checkoutStatus(ref)};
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
    // a reopened live checkout may already have been paid on the payment page
    opened = !simulated && status == 'OPEN' && (cs['checkout_url'] as String?)?.isNotEmpty == true;
    _poll = Timer.periodic(const Duration(seconds: 3), (_) => _check());
  }

  @override
  void dispose() {
    _poll?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  // back from the payment page: ask straight away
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
      await api.checkoutLive(ref, 'verify', provider: cs['provider'] as String?);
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
          final r = await api.checkoutLive(ref, 'create', provider: cs['provider'] as String?);
          url = (r['checkout_url'] ?? asJson(r['checkout'])['checkout_url']) as String?;
          if (mounted) setState(() => cs = {...cs, 'checkout_url': url});
        }
        if (url == null || url.isEmpty) throw const QsrApiException('The payment page didn\'t open. Please try again.');
        opened = true;
        await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
      });

  Future<void> _simulate(String outcome) => _act(() async {
        final r = await api.checkoutSimulate(ref, outcome);
        if (mounted) setState(() => cs = {...cs, ...r});
        await _check();
      });

  /// Closing without paying. A live page the guest already opened may have been paid there, so
  /// the provider is asked first; the backend only cancels a checkout nobody can still pay.
  Future<void> _cancel() async {
    if (busy) return;
    setState(() => busy = true);
    if (opened && !simulated) {
      await _verify();
      if (!mounted) return;
      if (status == 'PAID') return; // _finish closes the sheet
    }
    var r = cs;
    try {
      r = {...cs, ...await api.checkoutCancel(ref)};
    } catch (_) {
      // offline: leave it as it is; the order screen checks again
    }
    if (mounted) Navigator.pop(context, r);
  }

  @override
  Widget build(BuildContext context) {
    final amount = cents((cs['amount_cents'] as num?) ?? 0);
    final paid = status == 'PAID';
    final failed = const {'FAILED', 'EXPIRED', 'CANCELLED'}.contains(status);
    return PopScope(
      canPop: false,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Expanded(child: DotTitle(paid ? 'Paid' : (failed ? 'Payment not completed' : 'Pay by card'), size: 22, h: 1.25)),
          Tx(amount, size: 18, w: w7),
        ]),
        const SizedBox(height: 6),
        Tx(widget.title, size: 13, c: C.dim),
        const SizedBox(height: 16),
        if (paid)
          Semantics(
            liveRegion: true,
            child: Row(children: [
              Container(width: 34, height: 34, alignment: Alignment.center, decoration: const BoxDecoration(shape: BoxShape.circle, color: C.success), child: const Ic(Ic.check, size: 18, color: C.white, stroke: 2.4)),
              const SizedBox(width: 12),
              Expanded(child: Tx('Your payment is confirmed${cs['card'] is Map ? ' (${asJson(cs['card'])['brand'] ?? 'card'} ···· ${asJson(cs['card'])['last4'] ?? ''})' : ''}.', size: 14, c: C.soft, h: 1.45)),
            ]),
          )
        else if (failed) ...[
          Semantics(
            liveRegion: true,
            child: Tx(checkoutEndedText(cs), size: 14, c: C.soft, h: 1.45),
          ),
          const SizedBox(height: 16),
          Pill('Close', onTap: () => Navigator.pop(context, cs)),
        ] else if (simulated && !testCheckoutAllowed) ...[
          Tx('Online payment isn\'t switched on for this restaurant yet, so nothing can be charged. Please call the restaurant to order.', size: 14, c: C.mute, h: 1.5),
          const SizedBox(height: 16),
          Pill('Close', outline: true, onTap: busy ? null : _cancel),
        ] else if (simulated) ...[
          Panel(
            r: 14,
            pad: const EdgeInsets.all(14),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Tx('Test mode', size: 11, w: w7, ls: 2, upper: true, c: C.dim),
              const SizedBox(height: 6),
              Tx('This restaurant takes test payments only. No card is charged. Choose how the payment ends:', size: 13, c: C.mute, h: 1.45),
            ]),
          ),
          const SizedBox(height: 14),
          Pill(busy ? 'Working…' : 'Pay $amount', onTap: busy ? null : () => _simulate('PAID')),
          const SizedBox(height: 10),
          Pill('Card declined (test)', outline: true, onTap: busy ? null : () => _simulate('DECLINED')),
          const SizedBox(height: 6),
          _cancelLink('Cancel'),
        ] else ...[
          Tx(
            opened
                ? 'Finish paying on the payment page. This updates by itself when the payment is confirmed.'
                : cs['purpose'] == 'RESERVATION_DEPOSIT'
                    ? 'You\'ll pay on a secure payment page. Your table is booked as soon as the payment is confirmed.'
                    : 'You\'ll pay on a secure payment page. Your order goes to the kitchen as soon as the payment is confirmed.',
            size: 14,
            c: C.mute,
            h: 1.5,
          ),
          const SizedBox(height: 16),
          Pill(busy ? 'Checking…' : (opened ? 'Open the payment page again' : 'Continue to payment'), onTap: busy ? null : _open),
          if (opened) ...[const SizedBox(height: 10), Pill('I\'ve paid', outline: true, onTap: busy ? null : () => _act(_verify))],
          const SizedBox(height: 6),
          _cancelLink(opened ? 'Close' : 'Cancel'),
        ],
        if (err != null) Padding(padding: const EdgeInsets.only(top: 10), child: Semantics(liveRegion: true, child: Tx(err!, size: 13, c: C.red, align: TextAlign.center))),
      ]),
    );
  }

  Widget _cancelLink(String label) => Center(
        child: Tap(
          onTap: busy ? null : _cancel,
          label: label,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 44, minWidth: 88),
            child: Center(widthFactor: 1, heightFactor: 1, child: Tx(label, size: 13, c: C.dim, deco: TextDecoration.underline)),
          ),
        ),
      );
}
