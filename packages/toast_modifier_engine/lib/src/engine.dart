import 'models.dart';

/// Client-side mirror of `app.eval_selections` (server is authoritative; this keeps
/// the customize sheet honest so price never jumps at checkout).
class ModifierEngine {
  ModifierEngine({required List<ModifierGroup> groups, List<Premodifier> premodifiers = const []})
      : _groups = {for (final g in groups) g.id: g},
        _premods = {for (final p in premodifiers) p.id: p};

  static const maxDepth = 5;

  final Map<String, ModifierGroup> _groups;
  final Map<String, Premodifier> _premods;

  ModifierGroup? group(String id) => _groups[id];
  Iterable<Premodifier> get premodifiers => _premods.values;

  /// Evaluates [selections] against the item's ordered [allowedGroupIds].
  EvaluationResult evaluate(List<String> allowedGroupIds, List<Selection> selections) =>
      _eval(allowedGroupIds, selections, 1, const {});

  EvaluationResult _eval(List<String> allowed, List<Selection> sel, int depth, Set<String> visitedGroupRefIds) {
    if (depth > maxDepth) return const EvaluationResult.error('Modifier nesting is too deep.');
    for (final s in sel) {
      if (!allowed.contains(s.groupId)) return const EvaluationResult.error('A choice does not belong to this item.');
    }
    var total = 0;
    final parts = <String>[];
    for (final gid in allowed) {
      if (visitedGroupRefIds.contains(gid)) {
        return const EvaluationResult.error('Menu loop detected in modifier groups (visitedGroupRefIds guard).');
      }
      final g = _groups[gid];
      if (g == null) continue;
      var n = 0;
      for (final s in sel.where((s) => s.groupId == gid)) {
        n++;
        final o = g.options.where((o) => o.id == s.optionId).firstOrNull;
        if (o == null) return const EvaluationResult.error('That choice is no longer available.');
        var price = o.priceCents;
        if (g.strategy.usesSequence && g.sequencePrices.length >= n) price = g.sequencePrices[n - 1];
        if (g.strategy.usesSize && s.size != null && o.sizePrices.containsKey(s.size)) price = o.sizePrices[s.size]!;
        var label = o.name;
        final pm = s.premodifierId == null ? null : _premods[s.premodifierId];
        if (pm != null && g.allowsPremodifiers) {
          price = pm.fixedPriceCents ?? (price * pm.multiplierBps / 10000).round();
          label = '${_title(pm.name)} ${o.name}';
        }
        total += price;
        if (o.nestedGroupId != null) {
          final r = _eval([o.nestedGroupId!], s.nested, depth + 1, {...visitedGroupRefIds, gid});
          if (!r.isValid) return r;
          total += r.totalCents;
          if (r.summary.isNotEmpty) label = '$label (${r.summary})';
        }
        parts.add(label);
      }
      if (n < g.min) return EvaluationResult.error('Choose at least ${g.min} for ${g.name}.');
      if (n > g.max) return EvaluationResult.error('Choose up to ${g.max} for ${g.name}.');
    }
    return EvaluationResult(totalCents: total, summary: parts.join(', '));
  }

  /// Default selections (options flagged `is_default`, recursively) for a fresh customize sheet.
  List<Selection> defaultsFor(List<String> allowedGroupIds, [int depth = 1]) {
    if (depth > maxDepth) return const [];
    final out = <Selection>[];
    for (final gid in allowedGroupIds) {
      final g = _groups[gid];
      if (g == null) continue;
      var defaults = g.options.where((o) => o.isDefault).toList();
      if (defaults.isEmpty && g.min > 0) defaults = g.options.take(g.min).toList();
      for (final o in defaults.take(g.max)) {
        out.add(Selection(
          groupId: g.id,
          optionId: o.id,
          size: g.strategy.usesSize ? o.name : null,
          nested: o.nestedGroupId == null ? const [] : defaultsFor([o.nestedGroupId!], depth + 1),
        ));
      }
    }
    return out;
  }

  static String _title(String s) => s.isEmpty ? s : s[0].toUpperCase() + s.substring(1).toLowerCase();
}
