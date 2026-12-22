// Kitchen-floor helpers shared by the board, the menu and the reservation book: the new-order
// chime, ticket ageing, allergy flags, honest refund wording and deposit (cover) status.
// Everything here is plain logic or a small provider so widget tests can drive it.
import 'dart:async';

import 'package:api_contracts/api_contracts.dart';
import 'package:design_tokens_kit/design_tokens_kit.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:timezone/data/latest.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;
import 'package:video_player/video_player.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import 'state.dart';

// ---------------------------------------------------------------------------------------------
// Clock (overridable in tests) and a slow tick so ticket timers move without a rebuild storm.

final nowProvider = Provider<DateTime Function()>((_) => DateTime.now);

/// Ticks every 30 s while something on screen shows a timer.
final ageTickProvider = StreamProvider.autoDispose<int>((ref) => Stream.periodic(const Duration(seconds: 30), (i) => i));

// ---------------------------------------------------------------------------------------------
// New-order chime + vibration.

abstract class Chime {
  /// A new order reached the board.
  Future<void> newOrder();

  /// An order did not reach the POS and needs rescue (a different, more urgent sound).
  Future<void> posFailure();
}

/// Plays the bundled chime (video_player handles audio on iOS, Android and web) with a haptic
/// buzz; falls back to the system alert sound where audio playback is not available.
class DeviceChime implements Chime {
  final _players = <String, VideoPlayerController>{};

  Future<void> _play(String asset) async {
    try {
      var p = _players[asset];
      if (p == null) {
        p = VideoPlayerController.asset(asset);
        _players[asset] = p;
        await p.initialize();
      }
      await p.seekTo(Duration.zero);
      await p.play();
    } catch (_) {
      _players.remove(asset);
      await SystemSound.play(SystemSoundType.alert);
    }
  }

  @override
  Future<void> newOrder() async {
    unawaited(HapticFeedback.heavyImpact());
    await _play('assets/sounds/new_order.wav');
  }

  @override
  Future<void> posFailure() async {
    unawaited(HapticFeedback.vibrate());
    await _play('assets/sounds/pos_failure.wav');
  }
}

final chimeProvider = Provider<Chime>((_) => DeviceChime());

/// Chime on/off, saved on this device (a quiet front-of-house tablet can mute it).
class ChimeMuted extends Notifier<bool> {
  @override
  bool build() => ref.read(prefsProvider).getBool('op.chime.muted') ?? false;

  void toggle() {
    state = !state;
    ref.read(prefsProvider).setBool('op.chime.muted', state);
  }
}

final chimeMutedProvider = NotifierProvider<ChimeMuted, bool>(ChimeMuted.new);

/// Remembers which orders the board has already announced. The first load is silent (no chime
/// for orders that were already waiting when the app opened); after that every new order rings
/// once, and every new POS failure plays the rescue sound once.
class BoardWatcher {
  Set<String>? _new, _failed;

  /// Returns what to announce for this refresh of the active orders.
  ({bool newOrder, bool posFailure}) see(List<Json> orders) {
    final news = {for (final o in orders) if (o['status'] == 'RECEIVED') '${o['id']}'};
    final failed = {for (final o in orders) if (o['status'] == 'FAILED_POS_HANDOFF') '${o['id']}'};
    final first = _new == null;
    final ring = !first && news.difference(_new!).isNotEmpty;
    final alarm = !first && failed.difference(_failed!).isNotEmpty;
    _new = {...?_new, ...news};
    _failed = {...?_failed, ...failed};
    return (newOrder: ring, posFailure: alarm);
  }
}

// ---------------------------------------------------------------------------------------------
// Keep the screen awake while the kitchen board is open (a tablet that dims mid-rush misses
// tickets). On by default for floor roles, off for managers on their own phones; saved per device.

abstract class KeepAwake {
  Future<void> set(bool on);
}

class DeviceKeepAwake implements KeepAwake {
  @override
  Future<void> set(bool on) async {
    try {
      await WakelockPlus.toggle(enable: on);
    } catch (_) {
      // not available on this platform: the screen just follows the device setting
    }
  }
}

final keepAwakeServiceProvider = Provider<KeepAwake>((_) => DeviceKeepAwake());

/// Floor roles (runner, kitchen, shift lead) get the board kept awake by default.
bool keepAwakeDefault(String role) => const {'CURBSIDE_RUNNER', 'KITCHEN_STAFF', 'SHIFT_LEAD'}.contains(role);

class KeepBoardAwake extends Notifier<bool> {
  @override
  bool build() {
    final role = ref.watch(storeContextProvider)?.role ?? '';
    return ref.read(prefsProvider).getBool('op.board.awake') ?? keepAwakeDefault(role);
  }

  void toggle() {
    state = !state;
    ref.read(prefsProvider).setBool('op.board.awake', state);
  }
}

final keepBoardAwakeProvider = NotifierProvider<KeepBoardAwake, bool>(KeepBoardAwake.new);

// ---------------------------------------------------------------------------------------------
// Ticket ageing against the promised time.

/// How urgent a ticket is: [QsrTone.neutral] with time to spare, [QsrTone.gold] within five
/// minutes of the promised time, [QsrTone.chili] once it is late.
QsrTone dueTone(DateTime? promised, DateTime now) {
  if (promised == null) return QsrTone.neutral;
  final left = promised.difference(now);
  if (left.isNegative) return QsrTone.chili;
  if (left.inMinutes < 5) return QsrTone.gold;
  return QsrTone.neutral;
}

/// "4 min", "1 h 05" since the order was placed.
String ageLabel(DateTime? placed, DateTime now) {
  if (placed == null) return '';
  final m = now.difference(placed).inMinutes;
  if (m < 1) return 'just in';
  if (m < 60) return '$m min';
  return '${m ~/ 60} h ${(m % 60).toString().padLeft(2, '0')}';
}

// ---------------------------------------------------------------------------------------------
// Allergy flags from the guest's note and item choices.

const _allergens = {
  'gluten': ['gluten', 'celiac', 'coeliac', 'wheat'],
  'nuts': ['peanut', 'tree nut', 'nut', 'nuts', 'almond', 'cashew', 'pecan', 'walnut', 'pistachio'],
  'shellfish': ['shellfish', 'shrimp', 'crab', 'lobster', 'scallop', 'oyster', 'clam', 'mussel'],
  'fish': ['fish', 'salmon', 'tuna'],
  'dairy': ['dairy', 'lactose', 'milk', 'cheese', 'butter', 'cream'],
  'egg': ['egg', 'eggs'],
  'soy': ['soy', 'soya'],
  'sesame': ['sesame'],
};

/// Only a note that sounds like a dietary need counts ("peanut allergy", "gluten free",
/// "no dairy"); "extra cheese" is a topping, not a flag.
final _cue = RegExp(r'allerg|anaphyla|epipen|celiac|coeliac|intoleran|\bno\b|\bwithout\b|\bfree\b|-free');
final _strong = RegExp(r'allerg|anaphyla|epipen');

/// The allergy flags for an order, from the guest's note and item choices (empty when none).
List<String> allergyFlags(Json order) {
  final parts = [
    order['special_instructions'],
    for (final i in asJsonList(order['items'])) ...[i['summary'], i['note']],
  ].whereType<String>().map((e) => e.toLowerCase()).where(_cue.hasMatch);
  final found = <String>[];
  var strong = false;
  for (final text in parts) {
    strong = strong || _strong.hasMatch(text);
    for (final e in _allergens.entries) {
      if (found.contains(e.key)) continue;
      if (e.value.any((w) => RegExp('\\b${RegExp.escape(w)}\\b').hasMatch(text))) found.add(e.key);
    }
  }
  if (found.isEmpty && strong) return const ['allergy'];
  return found;
}

// ---------------------------------------------------------------------------------------------
// Refunds: say exactly where the money is. Nothing reads "refunded" until the card refund is
// SUCCEEDED and the Toast side is voided, marked done, or not needed.

enum RefundStage { done, requested, finishInToast, failed, points }

RefundStage refundStage(Json r) {
  if (r['scope'] == 'MAKE_GOOD_CREDIT') return RefundStage.points;
  final card = '${r['psp'] ?? r['psp_status'] ?? r['psp_refund_status'] ?? ''}';
  final pos = '${r['toast'] ?? r['toast_status'] ?? r['toast_void_refund_status'] ?? ''}';
  if (card == 'FAILED' || pos == 'FAILED') return RefundStage.failed;
  if (card != 'SUCCEEDED' && card != 'NOT_APPLICABLE') return RefundStage.requested;
  if (pos == 'PENDING') return RefundStage.finishInToast;
  return RefundStage.done;
}

String refundStageLabel(RefundStage s) => switch (s) {
      RefundStage.done => 'Refunded',
      RefundStage.requested => 'Refund requested · waiting on Toast',
      RefundStage.finishInToast => 'Refund requested · finish it in Toast',
      RefundStage.failed => 'Refund did not go through · redo it in Toast',
      RefundStage.points => 'Points added',
    };

QsrTone refundStageTone(RefundStage s) => switch (s) {
      RefundStage.done => QsrTone.success,
      RefundStage.points => QsrTone.success,
      RefundStage.failed => QsrTone.chili,
      _ => QsrTone.gold,
    };

/// One line for a refund row: amount (or points), reason, and its honest status.
String refundLine(Json r, String Function(int) money, Map<String, String> reasons) {
  final s = refundStage(r);
  final amount = s == RefundStage.points ? '${asInt(r['amount_cents'])} pts' : money(asInt(r['amount_cents']));
  return '$amount · ${reasons[r['reason']] ?? r['reason'] ?? ''} · ${refundStageLabel(s)}';
}

/// What staff are told right after asking for a refund, read from the row the server returned.
String refundDoneMessage(Json row) {
  final s = refundStage({
    'scope': row['refund_scope'] ?? row['scope'],
    'psp': row['psp_refund_status'] ?? row['psp'],
    'toast': row['toast_void_refund_status'] ?? row['toast'],
  });
  return switch (s) {
    RefundStage.done => 'Refunded. The guest gets the money back on their card.',
    RefundStage.points => 'Points added to the guest\'s account.',
    RefundStage.finishInToast => 'Refund requested. Finish it in Toast, then tap "Done in Toast" in Guests → Refunds.',
    RefundStage.failed => 'The refund did not go through. Please redo it in Toast.',
    RefundStage.requested => 'Refund requested. It shows as refunded once Toast confirms.',
  };
}

/// Money already refunded or asked for, by the server's own rule (op_create_refund): every
/// refund row counts except points credits, which are not money.
int refundedCents(List<Json> refunds) =>
    refunds.where((r) => r['scope'] != 'MAKE_GOOD_CREDIT').fold(0, (a, r) => a + asInt(r['amount_cents']));

// ---------------------------------------------------------------------------------------------
// Reservations: cover charge / deposit, and the guest's ETA.

/// The deposit (cover charge) of a booking, from the server's `deposit` object
/// (NONE · DUE · PAID · REFUND_PENDING · REFUNDED · FORFEITED · VOID). Rows without it (older
/// servers) fall back to `deposit_cents` + the checkout.
enum DepositState { none, waiting, paid, refundPending, refunded, forfeited, failed }

DepositState depositState(Json r) {
  final dep = r['deposit'];
  if (dep is Map) {
    return switch ('${dep['status'] ?? ''}') {
      'DUE' => DepositState.waiting,
      'PAID' => DepositState.paid,
      'REFUND_PENDING' => DepositState.refundPending,
      'REFUNDED' => DepositState.refunded,
      'FORFEITED' => DepositState.forfeited,
      'VOID' => DepositState.failed,
      _ => asInt(dep['amount_cents']) > 0 && r['status'] == 'PENDING_PAYMENT' ? DepositState.waiting : DepositState.none,
    };
  }
  final cents = asInt(r['deposit_cents']);
  final cs = asJson(r['checkout']);
  if (cents <= 0 && cs.isEmpty) return DepositState.none;
  final status = '${cs['status'] ?? ''}';
  if (status == 'PAID' || cs['paid_at'] != null) return DepositState.paid;
  if (status == 'FAILED' || status == 'EXPIRED' || status == 'CANCELLED') return DepositState.failed;
  return DepositState.waiting;
}

/// Deposit amount: the deposit object, else what the checkout asked for, else the booking's deposit.
int depositCents(Json r) {
  final dep = asJson(r['deposit']);
  if (asInt(dep['amount_cents']) > 0) return asInt(dep['amount_cents']);
  final cs = asJson(r['checkout']);
  final a = asInt(cs['amount_cents']);
  return a > 0 ? a : asInt(r['deposit_cents']);
}

/// What the cover is called ("Table deposit", "NYE gala"), or "Deposit".
String depositName(Json r) {
  final l = '${asJson(r['deposit'])['label'] ?? r['cover_label'] ?? ''}'.trim();
  return l.isEmpty ? 'Deposit' : l;
}

/// "Deposit $100 paid", "Table deposit $100 due", or null when the booking has no cover charge.
(String, QsrTone)? depositBadge(Json r) {
  final s = depositState(r);
  if (s == DepositState.none) return null;
  final what = '${depositName(r)} ${formatCents(depositCents(r))}';
  return switch (s) {
    DepositState.none => null,
    DepositState.paid => ('$what paid', QsrTone.success),
    DepositState.waiting => ('$what due', QsrTone.gold),
    DepositState.refundPending => ('$what · refund pending', QsrTone.gold),
    DepositState.refunded => ('$what refunded', QsrTone.neutral),
    DepositState.forfeited => ('$what kept', QsrTone.neutral),
    // VOID: the checkout lapsed and nothing was taken. Information only: the table can still be seated.
    DepositState.failed => ('${depositName(r)} not taken', QsrTone.neutral),
  };
}

/// Seating (or marking arrived) a booking whose cover charge is unpaid is blocked, exactly where
/// the server refuses it: PENDING_PAYMENT or deposit DUE. A VOID deposit (checkout lapsed, nothing
/// taken) does not block.
bool seatingBlocked(Json r) => r['status'] == 'PENDING_PAYMENT' || depositState(r) == DepositState.waiting;

// ---------------------------------------------------------------------------------------------
// Reservation moves: the same pairs the server's app.rsv_transition_ok allows (and the Nexora
// kitchen's RESERVATION_MOVES), so the sheet never offers a change the server refuses.

const reservationMoves = <String, List<String>>{
  'PENDING_PAYMENT': ['CANCELLED'],
  'REQUESTED': ['CONFIRMED', 'ARRIVED', 'LATE', 'SEATED', 'NO_SHOW', 'CANCELLED'],
  'CONFIRMED': ['ARRIVED', 'LATE', 'SEATED', 'NO_SHOW', 'CANCELLED'],
  'LATE': ['ARRIVED', 'SEATED', 'CONFIRMED', 'NO_SHOW', 'CANCELLED'],
  'ARRIVED': ['SEATED', 'CONFIRMED', 'COMPLETED', 'CANCELLED'],
  'SEATED': ['COMPLETED', 'ARRIVED'],
  'COMPLETED': ['SEATED'],
  'NO_SHOW': ['ARRIVED', 'SEATED', 'CONFIRMED'],
  'FAILED': ['CANCELLED'],
  'CANCELLED': [],
};

/// Moves that undo a step: the server allows them, but the sheet does not offer them as buttons.
const _undoMoves = {'ARRIVED>CONFIRMED', 'LATE>CONFIRMED', 'SEATED>ARRIVED', 'COMPLETED>SEATED', 'NO_SHOW>CONFIRMED'};

/// Statuses that hold or give a guest a table: refused while the cover charge is unpaid.
const tableStatuses = {'CONFIRMED', 'ARRIVED', 'LATE', 'SEATED', 'COMPLETED'};

/// Bookings whose table can no longer be changed (the server refuses edits to FAILED and CANCELLED;
/// finished ones have nothing left to set).
const closedReservation = {'COMPLETED', 'CANCELLED', 'NO_SHOW', 'FAILED'};

/// The status buttons the sheet shows for a booking, in order: forward moves the server allows.
/// Table moves stay in the list while the deposit is unpaid; the sheet shows them disabled.
List<String> reservationActions(Json r) {
  final status = '${r['status'] ?? ''}';
  return [for (final to in reservationMoves[status] ?? const <String>[]) if (!_undoMoves.contains('$status>$to')) to];
}

// ---------------------------------------------------------------------------------------------
// Store time. Bookings, the business day (4 AM to 4 AM) and phone-booking times follow the
// store's timezone, never the phone's (an HQ phone in another zone books the store's 7 PM).

bool _tzReady = false;

tz.Location storeLocation(String? zone) {
  if (!_tzReady) {
    tzdata.initializeTimeZones();
    _tzReady = true;
  }
  try {
    return tz.getLocation((zone ?? '').isEmpty ? 'America/Detroit' : zone!);
  } catch (_) {
    return tz.getLocation('America/Detroit');
  }
}

/// The store's wall clock at [at], as a plain DateTime whose fields are the store's (for display).
DateTime inStore(String? zone, DateTime at) {
  final t = tz.TZDateTime.from(at, storeLocation(zone));
  return DateTime(t.year, t.month, t.day, t.hour, t.minute, t.second);
}

/// A store wall-clock time ([wall]'s fields) as the real instant, in UTC.
DateTime storeWallToUtc(String? zone, DateTime wall) =>
    tz.TZDateTime(storeLocation(zone), wall.year, wall.month, wall.day, wall.hour, wall.minute).toUtc();

/// The store's business date at [at]: the day runs 4 AM to 4 AM store time (op_reservations).
DateTime storeBusinessDate(String? zone, DateTime at) {
  final l = inStore(zone, at);
  final d = DateTime.utc(l.year, l.month, l.day, l.hour, l.minute).subtract(const Duration(hours: 4));
  return DateTime(d.year, d.month, d.day);
}

/// A manager may keep a paid deposit when cancelling only once free cancellation is over
/// (op_update_reservation's keep_deposit rule).
bool canKeepDeposit(Json r, DateTime now) {
  if (depositState(r) != DepositState.paid) return false;
  final dep = asJson(r['deposit']);
  if (dep.isEmpty) return false;
  if (dep['refundable'] == false) return true;
  final until = asDate(dep['refundable_until']);
  return until != null && now.isAfter(until);
}

/// The guest's own "running late / on my way" message (reservation_guest_eta), or null.
/// Returns the badge text and whether it means late.
(String, bool)? etaBadge(Json r, {String? timezone}) {
  final eta = r['eta'];
  if (eta is! Map) return null;
  final m = eta['minutes'];
  if (m == null) return null;
  final mins = asInt(m);
  final at = asDate(eta['at']);
  final when = at == null ? '' : ' · ~${_clock(timezone == null ? at.toLocal() : inStore(timezone, at))}';
  if (mins <= 0) return ('On the way$when', false);
  return ('Running $mins min late$when', mins >= 10);
}

String _clock(DateTime d) {
  final h = d.hour % 12 == 0 ? 12 : d.hour % 12;
  return '$h:${d.minute.toString().padLeft(2, '0')} ${d.hour < 12 ? 'AM' : 'PM'}';
}

/// Covers per hour for the day view: "5 PM" → 14. Cancelled and no-show bookings do not count.
List<(String, int)> coversByHour(List<Json> list) {
  final byHour = <int, int>{};
  for (final r in list) {
    if (const {'CANCELLED', 'NO_SHOW', 'FAILED'}.contains(r['status'])) continue;
    final clock = '${r['local_clock'] ?? ''}';
    final h = int.tryParse(clock.split(':').first);
    if (h == null) continue;
    byHour[h] = (byHour[h] ?? 0) + asInt(r['party_size']);
  }
  final hours = byHour.keys.toList()..sort();
  return [
    for (final h in hours) ('${h % 12 == 0 ? 12 : h % 12} ${h < 12 ? 'AM' : 'PM'}', byHour[h]!),
  ];
}
