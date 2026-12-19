// Pulls the details out of a message: how many people, which day, what time, the occasion.
import 'text.dart';

const _numberWords = {
  'one': 1, 'two': 2, 'three': 3, 'four': 4, 'five': 5, 'six': 6, 'seven': 7, 'eight': 8, 'nine': 9, 'ten': 10, 'eleven': 11,
  'twelve': 12, 'fifteen': 15, 'twenty': 20, 'thirty': 30, 'forty': 40, 'fifty': 50, 'sixty': 60, 'hundred': 100, 'dozen': 12,
  'couple': 2, 'pair': 2,
};
const weekdays = ['sunday', 'monday', 'tuesday', 'wednesday', 'thursday', 'friday', 'saturday'];
const _dayAbbr = {'sun': 0, 'mon': 1, 'tue': 2, 'tues': 2, 'wed': 3, 'thu': 4, 'thur': 4, 'thurs': 4, 'fri': 5, 'sat': 6};
const months = ['january', 'february', 'march', 'april', 'may', 'june', 'july', 'august', 'september', 'october', 'november', 'december'];
const _monAbbr = {'jan': 1, 'feb': 2, 'mar': 3, 'apr': 4, 'jun': 6, 'jul': 7, 'aug': 8, 'sep': 9, 'sept': 9, 'oct': 10, 'nov': 11, 'dec': 12};

class Slots {
  Slots({this.party, this.date, this.dayWord, this.minutes, this.occasion, this.headcount, this.mode});

  /// Party size for a table (1–20).
  final int? party;

  /// Guests for an event (can be large).
  final int? headcount;
  final DateTime? date;

  /// How the day was said, for replies: "tonight", "tomorrow", "Saturday", "Dec 24".
  final String? dayWord;

  /// Minutes from midnight.
  final int? minutes;
  final String? occasion;

  /// DELIVERY / PICKUP when the guest said so.
  final String? mode;

  bool get isEmpty => party == null && date == null && minutes == null && occasion == null && headcount == null && mode == null;
}

int? _num(String w) => int.tryParse(w) ?? _numberWords[w];

Slots extractSlots(String text, DateTime now) {
  final t = normalize(text);
  final w = words(text);

  // ---- people -------------------------------------------------------------------------------------
  int? party, headcount;
  final m1 = RegExp(r'\b(?:for|party of|table for|table of|group of|reservation for|booking for)\s+(\d{1,3}|[a-z]+)\b').firstMatch(t);
  final m2 = RegExp(r'\b(\d{1,3}|[a-z]+)\s*(?:people|persons|person|guests|guest|ppl|pax|adults|of us|friends|diners|covers)\b').firstMatch(t);
  final n = _num((m2 ?? m1)?[1] ?? '');
  if (n != null) {
    headcount = n;
    if (n >= 1 && n <= 20) party = n;
  } else if (RegExp(r'\b(me and my (wife|husband|partner|girlfriend|boyfriend|date|mom|dad|friend)|just the two of us|date night|for two|couple)\b').hasMatch(t)) {
    party = 2;
  } else if (RegExp(r'\b(just me|by myself|solo|table for one|party of one)\b').hasMatch(t)) {
    party = 1;
  }

  // ---- day ----------------------------------------------------------------------------------------
  final today = DateTime(now.year, now.month, now.day);
  DateTime? date;
  String? dayWord;
  if (RegExp(r'\b(tonight|today|this evening|now|right now)\b').hasMatch(t)) {
    date = today;
    dayWord = t.contains('today') ? 'today' : 'tonight';
  } else if (RegExp(r'\b(tomorrow|tmrw|tmr|tomorow|tommorow)\b').hasMatch(t)) {
    date = today.add(const Duration(days: 1));
    dayWord = 'tomorrow';
  } else if (RegExp(r'\bthis weekend\b|\bweekend\b').hasMatch(t)) {
    final dow = today.weekday % 7;
    date = today.add(Duration(days: dow == 6 ? 0 : (dow == 0 ? 0 : 5 - dow)));
    dayWord = 'this weekend';
  }
  // explicit dates: "dec 24", "december 24th", "24 december", "12/24"
  int? month, dom;
  for (var i = 0; i < w.length; i++) {
    final mi = months.indexOf(w[i]) + 1;
    final ma = _monAbbr[w[i]];
    final mm = mi > 0 ? mi : ma;
    if (mm == null) continue;
    final next = i + 1 < w.length ? RegExp(r'^(\d{1,2})(st|nd|rd|th)?$').firstMatch(w[i + 1]) : null;
    final prev = i > 0 ? RegExp(r'^(\d{1,2})(st|nd|rd|th)?$').firstMatch(w[i - 1]) : null;
    month = mm;
    dom = int.tryParse((next ?? prev)?[1] ?? '');
    break;
  }
  final slash = RegExp(r'\b(\d{1,2})/(\d{1,2})\b').firstMatch(t);
  if (month == null && slash != null) {
    month = int.parse(slash[1]!);
    dom = int.parse(slash[2]!);
  }
  if (month != null && month >= 1 && month <= 12 && dom != null && dom >= 1 && dom <= 31) {
    var d = DateTime(now.year, month, dom);
    if (d.isBefore(today)) d = DateTime(now.year + 1, month, dom);
    date = d;
    dayWord = '${_cap(months[month - 1]).substring(0, 3)} $dom';
  } else if (month != null && date == null) {
    dayWord = _cap(months[month - 1]);
  }
  if (date == null) {
    for (var i = 0; i < w.length; i++) {
      final wd = weekdays.indexOf(w[i]);
      final ab = _dayAbbr[w[i]];
      final plural = w[i].endsWith('s') ? weekdays.indexOf(w[i].substring(0, w[i].length - 1)) : -1;
      final d = wd >= 0 ? wd : (ab ?? (plural >= 0 ? plural : null));
      if (d == null) continue;
      final next = i > 0 && w[i - 1] == 'next';
      var add = (d - today.weekday % 7 + 7) % 7;
      if (next && add == 0) add = 7;
      date = today.add(Duration(days: add));
      dayWord = add == 0 ? 'tonight' : _cap(weekdays[d]);
      break;
    }
  }

  // ---- time ---------------------------------------------------------------------------------------
  int? minutes;
  final tm = RegExp(r'\b(\d{1,2})(?::(\d{2}))?\s*(am|pm|a\.m\.|p\.m\.|a|p)\b').firstMatch(t) ??
      RegExp(r'\b(?:at|around|by|@)\s*(\d{1,2})(?::(\d{2}))?\b(?!\s*(?:people|guests|persons|ppl|of us|pax))').firstMatch(t) ??
      RegExp(r'\b(\d{1,2}):(\d{2})\b').firstMatch(t);
  if (tm != null) {
    var h = int.parse(tm[1]!);
    final mm = int.tryParse(tm[2] ?? '') ?? 0;
    final ap = tm.groupCount >= 3 ? (tm[3] ?? '') : '';
    if (h <= 24 && mm < 60) {
      if (ap.startsWith('p') && h < 12) h += 12;
      if (ap.startsWith('a') && h == 12) h = 0;
      // "at 7" at a restaurant means the evening
      if (ap.isEmpty && h >= 1 && h <= 10) h += 12;
      minutes = h * 60 + mm;
    }
  } else if (RegExp(r'\bnoon\b|\blunch\b').hasMatch(t)) {
    minutes = 12 * 60;
  } else if (RegExp(r'\bbrunch\b').hasMatch(t)) {
    minutes = 11 * 60;
  } else if (RegExp(r'\blate( night)?\b|after the (game|show|concert)').hasMatch(t)) {
    minutes = 21 * 60 + 45;
  } else if (RegExp(r'\bearly\b|before the (game|show|concert)|pregame|pre-game').hasMatch(t)) {
    minutes = 17 * 60 + 30;
  }

  // ---- occasion -----------------------------------------------------------------------------------
  String? occ;
  const occs = {
    'anniversary': 'Anniversary', 'birthday': 'Birthday', 'bday': 'Birthday', 'propos': 'Proposal', 'engag': 'Engagement',
    'graduat': 'Graduation', 'promotion': 'Celebration', 'date night': 'Date night', 'valentine': 'Valentine\'s Day',
    'business': 'Business dinner', 'client': 'Business dinner', 'celebrat': 'Celebration', 'retire': 'Retirement',
  };
  for (final e in occs.entries) {
    if (t.contains(e.key)) {
      occ = e.value;
      break;
    }
  }

  final mode = RegExp(r'\b(deliver|delivery|delivered|bring it|to my (house|place|door))\b').hasMatch(t)
      ? 'DELIVERY'
      : RegExp(r'\b(pick ?up|carry ?out|takeout|take out|to go|curbside)\b').hasMatch(t)
          ? 'PICKUP'
          : null;

  return Slots(party: party, headcount: headcount, date: date, dayWord: dayWord, minutes: minutes, occasion: occ, mode: mode);
}

String _cap(String s) => s.isEmpty ? s : s[0].toUpperCase() + s.substring(1);

String clock(int minutes) {
  final h = (minutes ~/ 60) % 24, m = minutes % 60;
  final h12 = h % 12 == 0 ? 12 : h % 12;
  return '$h12${m == 0 ? '' : ':${m.toString().padLeft(2, '0')}'} ${h < 12 ? 'AM' : 'PM'}';
}

String clockFull(int minutes) {
  final h = (minutes ~/ 60) % 24, m = minutes % 60;
  final h12 = h % 12 == 0 ? 12 : h % 12;
  return '$h12:${m.toString().padLeft(2, '0')} ${h < 12 ? 'AM' : 'PM'}';
}

int? parseClock(String s) {
  final m = RegExp(r'(\d{1,2})(?::(\d{2}))?\s*(am|pm)?', caseSensitive: false).firstMatch(s);
  if (m == null) return null;
  var h = int.parse(m[1]!);
  final mm = int.tryParse(m[2] ?? '') ?? 0;
  final ap = (m[3] ?? '').toLowerCase();
  if (ap == 'pm' && h < 12) h += 12;
  if (ap == 'am' && h == 12) h = 0;
  return h * 60 + mm;
}

/// "Sat, Dec 20" or "Tonight".
String dayLabel(DateTime d, DateTime now) {
  final today = DateTime(now.year, now.month, now.day);
  final diff = DateTime(d.year, d.month, d.day).difference(today).inDays;
  if (diff == 0) return 'Tonight';
  if (diff == 1) return 'Tomorrow';
  const wd = ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat'];
  const mo = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  return '${wd[d.weekday % 7]}, ${mo[d.month - 1]} ${d.day}';
}

/// Number words are handled by the tokenizer elsewhere; expose for tests.
int? numberWord(String w) => _numberWords[w];
bool hasWord(String text, String w) => words(text).contains(w);
