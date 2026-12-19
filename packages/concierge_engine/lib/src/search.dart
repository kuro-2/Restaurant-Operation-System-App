// BM25 retrieval over the knowledge base, with synonym expansion and typo-tolerant term matching.
import 'dart:math' as math;

import 'text.dart';

class Doc {
  Doc(this.id, this.kind, this.fields);
  final String id;

  /// faq, topic, venue, dish, event
  final String kind;

  /// text → weight (a question counts more than an answer).
  final Map<String, double> fields;
}

class Hit {
  Hit(this.doc, this.score);
  final Doc doc;
  final double score;
  @override
  String toString() => '${doc.kind}:${doc.id}=${score.toStringAsFixed(2)}';
}

class Bm25Index {
  Bm25Index(List<Doc> docs, {Synonyms? synonyms, this.k1 = 1.2, this.b = 0.75}) : _syn = synonyms {
    for (final d in docs) {
      final tf = <String, double>{};
      var len = 0.0;
      d.fields.forEach((text, w) {
        for (final t in tokens(text)) {
          tf[t] = (tf[t] ?? 0) + w;
          len += w;
        }
      });
      _docs.add((d, tf, len));
      for (final t in tf.keys) {
        _df[t] = (_df[t] ?? 0) + 1;
      }
    }
    _avg = _docs.isEmpty ? 1 : _docs.fold<double>(0, (s, e) => s + e.$3) / _docs.length;
  }

  final Synonyms? _syn;
  final double k1, b;
  final List<(Doc, Map<String, double>, double)> _docs = [];
  final Map<String, int> _df = {};
  double _avg = 1;

  /// Query terms mapped onto the index vocabulary: exact, then a close spelling.
  Map<String, double> _terms(String query) {
    final toks = tokens(query);
    final out = <String, double>{};
    void add(String t, double w) {
      if (_df.containsKey(t)) {
        out[t] = math.max(out[t] ?? 0, w);
        return;
      }
      final budget = typoBudget(t);
      if (budget == 0) return;
      String? best;
      var bestD = budget + 1;
      for (final v in _df.keys) {
        if ((v.length - t.length).abs() > budget || v.length < 4) continue;
        final d = editDistance(t, v, max: budget);
        if (d < bestD) {
          bestD = d;
          best = v;
        }
      }
      if (best != null) out[best] = math.max(out[best] ?? 0, w * (bestD == 1 ? 0.8 : 0.6));
    }

    for (final t in toks) {
      add(t, 1);
    }
    for (final t in _syn?.expand(toks) ?? const <String>[]) {
      add(t, 0.7);
    }
    return out;
  }

  List<Hit> search(String query, {int limit = 5, Set<String>? kinds}) {
    final q = _terms(query);
    if (q.isEmpty) return const [];
    final n = _docs.length;
    final hits = <Hit>[];
    for (final (d, tf, len) in _docs) {
      if (kinds != null && !kinds.contains(d.kind)) continue;
      var s = 0.0;
      q.forEach((t, qw) {
        final f = tf[t];
        if (f == null) return;
        final df = _df[t]!;
        final idf = math.log(1 + (n - df + 0.5) / (df + 0.5));
        s += qw * idf * (f * (k1 + 1)) / (f + k1 * (1 - b + b * len / _avg));
      });
      if (s > 0) hits.add(Hit(d, s));
    }
    hits.sort((a, b) => b.score.compareTo(a.score));
    return hits.take(limit).toList();
  }

  /// Share of the query's content words found in the document's vocabulary (0..1): a sanity check
  /// so one shared word does not count as an answer.
  double coverage(String query, Doc doc) {
    final q = tokens(query).toSet();
    if (q.isEmpty) return 0;
    final entry = _docs.firstWhere((e) => identical(e.$1, doc));
    final vocab = entry.$2.keys.toSet();
    var hit = 0;
    for (final t in q) {
      if (vocab.contains(t) || vocab.any((v) => v.length >= 4 && t.length >= 4 && editDistance(t, v, max: typoBudget(t)) <= typoBudget(t))) {
        hit++;
      }
    }
    return hit / q.length;
  }
}
