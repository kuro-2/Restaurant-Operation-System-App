import 'package:api_contracts/api_contracts.dart';
import 'package:design_tokens_kit/design_tokens_kit.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:toast_modifier_engine/toast_modifier_engine.dart';

import '../../state/providers.dart';
import '../../widgets/common.dart';

Future<void> showItemSheet(BuildContext context, MenuItem item) => showModalBottomSheet<void>(
      context: context,
      useRootNavigator: true,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: .92,
        maxChildSize: .96,
        minChildSize: .5,
        builder: (context, scroll) => ItemSheet(item: item, scroll: scroll),
      ),
    );

/// Mutable selection tree for the sheet (groupId → chosen options, each with nested choices).
class _Node {
  _Node(this.optionId, {this.premodifierId, this.size});
  final String optionId;
  String? premodifierId;
  String? size;
  final Map<String, List<_Node>> nested = {};
}

class ItemSheet extends ConsumerStatefulWidget {
  const ItemSheet({super.key, required this.item, required this.scroll});
  final MenuItem item;
  final ScrollController scroll;
  @override
  ConsumerState<ItemSheet> createState() => _ItemSheetState();
}

class _ItemSheetState extends ConsumerState<ItemSheet> {
  final Map<String, List<_Node>> _root = {};
  int _qty = 1;
  final _note = TextEditingController();
  bool _seeded = false;
  bool _added = false;

  void _seed(ModifierEngine engine) {
    if (_seeded) return;
    _seeded = true;
    void load(Map<String, List<_Node>> into, List<Selection> sels) {
      for (final s in sels) {
        final n = _Node(s.optionId, premodifierId: s.premodifierId, size: s.size);
        load(n.nested, s.nested);
        into.putIfAbsent(s.groupId, () => []).add(n);
      }
    }

    load(_root, engine.defaultsFor(widget.item.modifierGroupIds));
  }

  List<Selection> _selections(Map<String, List<_Node>> map) => [
        for (final e in map.entries)
          for (final n in e.value) Selection(groupId: e.key, optionId: n.optionId, premodifierId: n.premodifierId, size: n.size, nested: _selections(n.nested)),
      ];

  @override
  Widget build(BuildContext context) {
    final boot = ref.watch(bootProvider).value;
    if (boot == null) return const LoadingPip();
    final engine = boot.engine;
    _seed(engine);
    final t = context.qsr;
    final tt = Theme.of(context).textTheme;
    final item = widget.item;
    final sels = _selections(_root);
    final eval = engine.evaluate(item.modifierGroupIds, sels);
    final unit = item.priceCents + (eval.isValid ? eval.totalCents : 0);
    final avoid = ref.watch(allergenAvoidProvider);
    final conflicts = item.allergens.where((a) => avoid.contains(a.toLowerCase())).toList();

    return Column(children: [
      Expanded(
        child: ListView(controller: widget.scroll, padding: const EdgeInsets.fromLTRB(16, 0, 16, 16), children: [
          Container(
            height: 180,
            decoration: BoxDecoration(color: t.blush, borderRadius: BorderRadius.circular(t.radiusLg)),
            alignment: Alignment.center,
            child: _added
                ? const PipMascot(mood: PipMood.excited, size: 140)
                : MenuImage(
                    url: item.imageUrl,
                    artKey: item.artKey,
                    width: MediaQuery.sizeOf(context).width.clamp(0, 720) - 32,
                    height: 180,
                    artSize: 150,
                    radius: t.radiusLg,
                  ),
          ),
          const SizedBox(height: 12),
          Semantics(header: true, child: Text(item.name, style: tt.headlineMedium)),
          const SizedBox(height: 4),
          Wrap(spacing: 8, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
            Text(formatCents(item.priceCents), style: tt.titleMedium),
            Text('${item.calories} cal', style: tt.bodySmall),
            DietMarks(diet: item.diet, spice: item.spice, size: 18),
            if (item.tag != null) QsrBadge(item.tag!, tone: QsrTone.gold),
          ]),
          const SizedBox(height: 8),
          Text(item.description, style: tt.bodyMedium?.copyWith(color: t.muted)),
          if (item.allergens.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text('Contains: ${item.allergens.join(', ')}', style: tt.bodySmall),
          ],
          if (conflicts.isNotEmpty) ...[
            const SizedBox(height: 8),
            QsrCard(
              color: t.blush,
              padding: const EdgeInsets.all(12),
              child: Row(children: [
                Icon(Icons.warning_amber_rounded, color: t.chili),
                const SizedBox(width: 8),
                Expanded(child: Text('Heads up: contains ${conflicts.join(', ')}, which is on your allergy list. Always confirm with the crew.', style: tt.bodySmall?.copyWith(color: t.ink))),
              ]),
            ),
          ],
          for (final gid in item.modifierGroupIds)
            if (engine.group(gid) case final g?) _GroupEditor(group: g, engine: engine, nodes: _root.putIfAbsent(gid, () => []), onChanged: () => setState(() {}), depth: 0),
          const SizedBox(height: 16),
          TextField(
            controller: _note,
            maxLength: 120,
            decoration: const InputDecoration(labelText: 'Special instructions (optional)', hintText: 'e.g. cut in half'),
          ),
          if (!eval.isValid)
            Semantics(liveRegion: true, child: Text(eval.error!, style: tt.bodyMedium?.copyWith(color: t.chili))),
        ]),
      ),
      SafeArea(
        top: false,
        child: Container(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
          decoration: BoxDecoration(color: t.surface, border: Border(top: BorderSide(color: t.line))),
          child: Row(children: [
            QsrStepper(value: _qty, min: 1, max: 50, onChanged: (v) => setState(() => _qty = v)),
            const SizedBox(width: 12),
            Expanded(
              child: QsrPrimaryButton(
                label: 'Add to bag',
                trailing: formatCents(unit * _qty),
                onPressed: !eval.isValid
                    ? null
                    : () async {
                        ref.read(cartProvider.notifier).add(item,
                            quantity: _qty, selections: sels, summary: eval.summary, unitCents: unit, note: _note.text.trim().isEmpty ? null : _note.text.trim());
                        setState(() => _added = true);
                        await Future<void>.delayed(Duration(milliseconds: context.reduceMotion ? 0 : 450));
                        if (context.mounted) {
                          Navigator.pop(context);
                          showSnack(context, '$_qty × ${item.name} added to your bag.');
                        }
                      },
              ),
            ),
          ]),
        ),
      ),
    ]);
  }
}

class _GroupEditor extends StatelessWidget {
  const _GroupEditor({required this.group, required this.engine, required this.nodes, required this.onChanged, required this.depth});
  final ModifierGroup group;
  final ModifierEngine engine;
  final List<_Node> nodes;
  final VoidCallback onChanged;
  final int depth;

  @override
  Widget build(BuildContext context) {
    final t = context.qsr;
    final tt = Theme.of(context).textTheme;
    final single = group.isSingleChoice;
    final hint = group.isRequired
        ? (single ? 'Required · pick 1' : 'Required · pick ${group.min}–${group.max}')
        : (single ? 'Optional' : 'Optional · up to ${group.max}');
    final seqHint = group.strategy.usesSequence && group.sequencePrices.isNotEmpty
        ? ' · ${[for (var i = 0; i < group.sequencePrices.length; i++) '${_ordinal(i + 1)} ${group.sequencePrices[i] == 0 ? 'free' : '+${formatCents(group.sequencePrices[i])}'}'].join(', ')}'
        : '';
    return Padding(
      padding: EdgeInsets.only(left: depth * 14.0, top: 16),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(child: Semantics(header: true, child: Text(group.name, style: depth == 0 ? tt.titleMedium : tt.titleSmall))),
          QsrBadge(group.isRequired ? 'Required' : 'Optional', tone: group.isRequired ? QsrTone.gold : QsrTone.neutral),
        ]),
        Text('$hint$seqHint', style: tt.bodySmall),
        const SizedBox(height: 4),
        for (final o in group.options) ..._option(context, o, single, t, tt),
      ]),
    );
  }

  List<Widget> _option(BuildContext context, ModifierOption o, bool single, QsrTokens t, TextTheme tt) {
    final selected = nodes.where((n) => n.optionId == o.id).firstOrNull;
    final isOn = selected != null;
    final price = group.strategy.usesSize ? (o.sizePrices[o.name] ?? o.priceCents) : o.priceCents;
    final priceLabel = group.strategy.usesSequence ? '' : (price > 0 ? '+${formatCents(price)}' : '');
    void toggle() {
      if (single) {
        if (isOn) {
          if (!group.isRequired) nodes.clear(); // optional single choice can be cleared
        } else {
          nodes
            ..clear()
            ..add(_seedNode(o));
        }
      } else if (isOn) {
        nodes.removeWhere((n) => n.optionId == o.id);
      } else {
        if (nodes.length >= group.max) return;
        nodes.add(_seedNode(o));
      }
      onChanged();
    }

    return [
      Semantics(
        selected: isOn,
        inMutuallyExclusiveGroup: single,
        child: InkWell(
          onTap: toggle,
          borderRadius: BorderRadius.circular(t.radiusMd),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 48),
            child: Row(children: [
              ExcludeSemantics(
                child: Icon(
                  single ? (isOn ? Icons.radio_button_checked : Icons.radio_button_off) : (isOn ? Icons.check_box : Icons.check_box_outline_blank),
                  color: isOn ? t.accent : t.muted,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(child: Text(o.name, style: tt.bodyLarge)),
              if (priceLabel.isNotEmpty) Text(priceLabel, style: tt.bodyMedium?.copyWith(color: t.muted)),
            ]),
          ),
        ),
      ),
      if (isOn && group.allowsPremodifiers && engine.premodifiers.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(left: 34),
          child: Wrap(spacing: 6, children: [
            for (final pm in engine.premodifiers)
              QsrChoiceChip(
                label: _title(pm.name),
                selected: selected.premodifierId == pm.id,
                onSelected: (v) {
                  selected.premodifierId = v ? pm.id : null;
                  onChanged();
                },
              ),
          ]),
        ),
      if (isOn && o.nestedGroupId != null)
        if (engine.group(o.nestedGroupId!) case final nested?)
          _GroupEditor(group: nested, engine: engine, nodes: selected.nested.putIfAbsent(nested.id, () => []), onChanged: onChanged, depth: depth + 1),
    ];
  }

  _Node _seedNode(ModifierOption o) {
    final n = _Node(o.id, size: group.strategy.usesSize ? o.name : null);
    if (o.nestedGroupId != null) {
      for (final s in engine.defaultsFor([o.nestedGroupId!])) {
        void load(Map<String, List<_Node>> into, Selection s) {
          final c = _Node(s.optionId, premodifierId: s.premodifierId, size: s.size);
          for (final x in s.nested) {
            load(c.nested, x);
          }
          into.putIfAbsent(s.groupId, () => []).add(c);
        }

        load(n.nested, s);
      }
    }
    return n;
  }

  static String _title(String s) => s.isEmpty ? s : s[0] + s.substring(1).toLowerCase();
  static String _ordinal(int n) => switch (n) { 1 => '1st', 2 => '2nd', 3 => '3rd', _ => '${n}th' };
}
