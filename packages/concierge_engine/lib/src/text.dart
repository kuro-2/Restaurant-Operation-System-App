// Text handling: normalising, tokenising, a light English stemmer, synonyms and typo tolerance.

const _stop = {
  'a', 'an', 'the', 'and', 'or', 'but', 'to', 'of', 'in', 'on', 'at', 'for', 'with', 'is', 'are', 'was', 'be', 'it', 'its', 'this',
  'that', 'there', 'i', 'me', 'my', 'we', 'our', 'us', 'you', 'your', 'do', 'does', 'did', 'can', 'could', 'would', 'should', 'will',
  'please', 'pls', 'any', 'some', 'what', 'whats', 'how', 'hows', 'when', 'where', 'which', 'who', 'about', 'from', 'up', 'out', 'so',
  'just', 'like', 'get', 'got', 'have', 'has', 'had', 'im', 'id', 'ill', 'want', 'wanna', 'need', 'let', 'lets', 'know', 'tell', 'go',
  'going', 'if', 'then', 'than', 'too', 'very', 'really', 'also', 'am', 'been', 'being', 'into', 'by', 'as', 'not', 'no', 'yes', 'ok',
};

/// Lower-case, straighten quotes, drop accents we care about, collapse spaces.
String normalize(String s) {
  var t = s.toLowerCase();
  const map = {'’': "'", '‘': "'", '“': '"', '”': '"', 'é': 'e', 'è': 'e', 'à': 'a', 'ñ': 'n', 'ö': 'o', 'ü': 'u', '–': '-', '—': '-', '&': ' and '};
  map.forEach((k, v) => t = t.replaceAll(k, v));
  t = t.replaceAll(RegExp(r"'s\b"), '').replaceAll("'", '');
  return t.replaceAll(RegExp(r'\s+'), ' ').trim();
}

/// Words, without punctuation. Keeps numbers and times like 7:30.
List<String> words(String s) => RegExp(r'[a-z0-9]+(?::[0-9]{2})?').allMatches(normalize(s)).map((m) => m[0]!).toList();

/// A small suffix-stripping stemmer: good enough to match "reservations" with "reservation",
/// "booking" with "book", "dates" with "date", "dining" with "dine".
String stem(String w) {
  if (w.length <= 3 || RegExp(r'^\d').hasMatch(w)) return w;
  var s = w;
  if (s.endsWith('ies') && s.length > 4) {
    s = '${s.substring(0, s.length - 3)}y';
  } else if (s.endsWith('sses')) {
    s = s.substring(0, s.length - 2);
  } else if (s.endsWith('s') && !s.endsWith('ss') && !s.endsWith('us') && !s.endsWith('is')) {
    s = s.substring(0, s.length - 1);
  }
  for (final suf in const ['ations', 'ation', 'ings', 'ing', 'edly', 'ed', 'ly', 'ment', 'ness', 'er']) {
    if (s.endsWith(suf) && s.length - suf.length >= 3) {
      s = s.substring(0, s.length - suf.length);
      if (suf == 'ing' || suf == 'ed') {
        // dining → din → dine; booking → book; planned → plann → plan
        if (s.length >= 2 && s[s.length - 1] == s[s.length - 2] && !'lsz'.contains(s[s.length - 1])) s = s.substring(0, s.length - 1);
      }
      break;
    }
  }
  if (s.endsWith('e') && s.length > 4) s = s.substring(0, s.length - 1);
  return s;
}

/// Content tokens: stemmed, no stop words.
List<String> tokens(String s) => [for (final w in words(s)) if (!_stop.contains(w)) stem(w)];

/// Damerau-Levenshtein distance, stopping early once it passes [max].
int editDistance(String a, String b, {int max = 2}) {
  if ((a.length - b.length).abs() > max) return max + 1;
  final n = a.length, m = b.length;
  var prev2 = List<int>.filled(m + 1, 0), prev = List<int>.generate(m + 1, (j) => j), cur = List<int>.filled(m + 1, 0);
  for (var i = 1; i <= n; i++) {
    cur[0] = i;
    var best = cur[0];
    for (var j = 1; j <= m; j++) {
      final cost = a[i - 1] == b[j - 1] ? 0 : 1;
      var v = [prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + cost].reduce((x, y) => x < y ? x : y);
      if (i > 1 && j > 1 && a[i - 1] == b[j - 2] && a[i - 2] == b[j - 1]) v = v < prev2[j - 2] + 1 ? v : prev2[j - 2] + 1;
      cur[j] = v;
      if (v < best) best = v;
    }
    if (best > max) return max + 1;
    final t = prev2;
    prev2 = prev;
    prev = cur;
    cur = t;
  }
  return prev[m];
}

/// Allowed typos for a word of this length.
int typoBudget(String w) => w.length >= 8 ? 2 : (w.length >= 4 ? 1 : 0);

/// Expands tokens with synonyms (both directions). Keys and values are plain phrases; they are
/// tokenised the same way as queries.
class Synonyms {
  Synonyms(Map<String, List<String>> raw) {
    raw.forEach((k, vs) {
      final group = {k, ...vs}.map((x) => tokens(x).join(' ')).where((x) => x.isNotEmpty).toSet();
      for (final g in group) {
        (_map[g] ??= <String>{}).addAll(group.where((x) => x != g));
      }
    });
  }
  final Map<String, Set<String>> _map = {};

  /// Returns extra tokens implied by the query (single words and two-word phrases).
  List<String> expand(List<String> toks) {
    final out = <String>[];
    for (var i = 0; i < toks.length; i++) {
      for (final key in [toks[i], if (i + 1 < toks.length) '${toks[i]} ${toks[i + 1]}']) {
        for (final s in _map[key] ?? const <String>{}) {
          out.addAll(s.split(' '));
        }
      }
    }
    return out;
  }
}

/// Does the (normalised) text contain this phrase as whole words, allowing a typo or two in longer
/// words? Used for venue names and keywords.
bool containsPhrase(List<String> textWords, String phrase, {bool fuzzy = true}) {
  final p = words(phrase);
  if (p.isEmpty || p.length > textWords.length) return false;
  for (var i = 0; i + p.length <= textWords.length; i++) {
    var ok = true;
    for (var j = 0; j < p.length && ok; j++) {
      final a = textWords[i + j], b = p[j];
      if (a == b || stem(a) == stem(b)) continue;
      ok = fuzzy && typoBudget(b) > 0 && a.length >= 4 && editDistance(a, b, max: typoBudget(b)) <= typoBudget(b);
    }
    if (ok) return true;
  }
  return false;
}
