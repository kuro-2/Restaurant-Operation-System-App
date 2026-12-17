// App state for the PCD app. It mirrors the design prototype: one "demo" record that every
// screen reads and writes (bookings, RSVP, orders, dining, profile, family, credits), saved on
// the device, plus who is signed in (Rachel, a Diamond member of The Cut, or Jordan, a guest).
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

enum Who { out, member, guest }

class PcdState {
  const PcdState({required this.who, required this.demo, this.stay = false, this.splashSeen = false, this.notifSeen = false});
  final Who who;
  final Map<String, dynamic> demo;
  final bool stay, splashSeen, notifSeen;

  bool get authed => who == Who.member;
  bool get guest => who == Who.guest;

  List<Map<String, dynamic>> list(String k) => ((demo[k] as List?) ?? const []).map((e) => Map<String, dynamic>.from(e as Map)).toList();
  Map<String, dynamic>? obj(String k) => demo[k] == null ? null : Map<String, dynamic>.from(demo[k] as Map);
  Map<String, dynamic> get profile => obj('profile') ?? {};
  List<Map<String, dynamic>> get bookings => list('bookings');
  List<Map<String, dynamic>> get orders => list('orders');
  List<Map<String, dynamic>> get family => list('family');
  List<Map<String, dynamic>> get dined => list('dined');
  Map<String, dynamic>? get rsvp => obj('rsvp');
  Map<String, dynamic>? get dining => obj('dining');
  bool get tableCard => demo['tableCard'] == true;

  /// Profile details counted toward "N of 16 details added".
  int get profileFilled {
    const skip = {'nutrition', 'inviteOpenings', 'inviteTastings', 'diet'};
    return profile.entries.where((e) => !skip.contains(e.key) && _filled(e.value)).length;
  }

  static bool _filled(Object? v) => v != null && v != '' && v != false && !(v is List && v.isEmpty);

  PcdState copy({Who? who, Map<String, dynamic>? demo, bool? stay, bool? splashSeen, bool? notifSeen}) =>
      PcdState(who: who ?? this.who, demo: demo ?? this.demo, stay: stay ?? this.stay, splashSeen: splashSeen ?? this.splashSeen, notifSeen: notifSeen ?? this.notifSeen);
}

class PcdStore extends Notifier<PcdState> {
  static const _kDemo = 'pcdDemo', _kWho = 'pcdWho', _kChat = 'pcdChatHistory';
  SharedPreferences? _prefs;

  @override
  PcdState build() {
    _load();
    return const PcdState(who: Who.out, demo: {});
  }

  Future<void> _load() async {
    final p = _prefs = await SharedPreferences.getInstance();
    Map<String, dynamic> demo = {};
    try {
      demo = Map<String, dynamic>.from(jsonDecode(p.getString(_kDemo) ?? '{}') as Map);
    } catch (_) {}
    final who = Who.values.firstWhere((w) => w.name == p.getString(_kWho), orElse: () => Who.out);
    state = state.copy(who: who, demo: demo, stay: who != Who.out);
  }

  void _save() => _prefs?.setString(_kDemo, jsonEncode(state.demo));

  /// Change the demo record. The callback gets a mutable copy.
  void edit(void Function(Map<String, dynamic> d) f) {
    final d = jsonDecode(jsonEncode(state.demo)) as Map<String, dynamic>;
    f(d);
    state = state.copy(demo: d);
    _save();
  }

  void resetDemo() {
    state = state.copy(demo: {});
    _save();
  }

  void signIn(Who who, {required bool stay}) {
    state = state.copy(who: who, stay: stay);
    if (stay) {
      _prefs?.setString(_kWho, who.name);
    } else {
      _prefs?.remove(_kWho);
    }
  }

  void signOut() {
    state = state.copy(who: Who.out, stay: false);
    _prefs?.remove(_kWho);
  }

  void seenSplash() => state = state.copy(splashSeen: true);
  void seenNotif() => state = state.copy(notifSeen: true);

  // Concierge chat history (kept apart from the demo record, like the prototype).
  List<Map<String, dynamic>> chats() {
    try {
      return (jsonDecode(_prefs?.getString(_kChat) ?? '[]') as List).map((e) => Map<String, dynamic>.from(e as Map)).toList();
    } catch (_) {
      return [];
    }
  }

  void saveChats(List<Map<String, dynamic>> c) => _prefs?.setString(_kChat, jsonEncode(c.take(20).toList()));
}

final pcdProvider = NotifierProvider<PcdStore, PcdState>(PcdStore.new);
