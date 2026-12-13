import 'package:api_contracts/api_contracts.dart';
import 'package:design_tokens_kit/design_tokens_kit.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/providers.dart';
import '../home/item_sheet.dart';

/// "Ask Pip": an on-device, rules-based helper over the live menu.
/// Answers come only from the published menu data (no generated claims about food).
class AskPipScreen extends ConsumerStatefulWidget {
  const AskPipScreen({super.key});
  @override
  ConsumerState<AskPipScreen> createState() => _AskPipScreenState();
}

class _Msg {
  _Msg(this.fromPip, this.text, [this.items = const []]);
  final bool fromPip;
  final String text;
  final List<MenuItem> items;
}

class _AskPipScreenState extends ConsumerState<AskPipScreen> {
  final _input = TextEditingController();
  final _scroll = ScrollController();
  final List<_Msg> _msgs = [_Msg(true, 'Hi! Ask me things like "something vegan", "under \$7", "spicy chicken", "no dairy" or "where\'s my order".')];

  static const _suggestions = ['Something vegan', 'Under \$7', 'Spicy please', 'No dairy', 'Low calorie', 'Best deal', 'Where\'s my order?'];

  void _ask(String q) {
    final text = q.trim();
    if (text.isEmpty) return;
    final boot = ref.read(bootProvider).value;
    setState(() {
      _msgs.add(_Msg(false, text));
      _msgs.add(boot == null ? _Msg(true, 'Give me a second, the menu is still loading.') : _answer(text.toLowerCase(), boot));
    });
    _input.clear();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) _scroll.animateTo(_scroll.position.maxScrollExtent, duration: const Duration(milliseconds: 250), curve: Curves.easeOut);
    });
  }

  _Msg _answer(String q, BootData boot) {
    final avail = boot.items.where((i) => !i.soldOut).toList();
    if (RegExp(r'order|where|status|track').hasMatch(q)) {
      return _Msg(true, 'Your orders live in the Orders tab. Tap one to see live status. If something went wrong, use "Something wrong?" there and I\'ll make it right.');
    }
    if (RegExp(r'point|reward|free').hasMatch(q) && !q.contains('gluten')) {
      return _Msg(true, 'You earn ${boot.earnPerDollar} Pip Points per \$1. Rewards: ${boot.rewards.map((r) => '${r.name} (${r.pointsCost})').join(', ')}. Spend \$15+ and fries are on me!');
    }
    if (RegExp(r'hour|open|close').hasMatch(q)) {
      final s = boot.store(ref.read(sessionProvider).storeId ?? boot.storeId);
      return _Msg(true, s == null ? 'Pick a store on the menu first.' : (s.state.accepting ? 'Pip\'s ${s.name} is taking orders now, about ${s.state.etaMinutes} min.' : 'Pip\'s ${s.name}: ${s.state.reason ?? 'paused right now'}. You can schedule ahead.'));
    }
    var list = avail;
    final reasons = <String>[];
    if (q.contains('vegan')) {
      list = list.where((i) => i.diet.contains('vg')).toList();
      reasons.add('vegan');
    } else if (q.contains('vegetarian') || q.contains('veggie')) {
      list = list.where((i) => i.diet.contains('v') || i.diet.contains('vg')).toList();
      reasons.add('vegetarian');
    }
    if (q.contains('chicken')) {
      list = list.where((i) => i.diet.contains('ch') || i.name.toLowerCase().contains('chicken')).toList();
      reasons.add('chicken');
    }
    if (q.contains('spic') || q.contains('hot')) {
      list = list.where((i) => i.spice > 0).toList()..sort((a, b) => b.spice.compareTo(a.spice));
      reasons.add('with some heat');
    }
    if (q.contains('mild') || q.contains('not spicy')) {
      list = list.where((i) => i.spice == 0).toList();
      reasons.add('not spicy');
    }
    for (final a in ['dairy', 'egg', 'gluten', 'soy', 'sesame', 'peanut', 'nut', 'fish', 'shellfish']) {
      if (q.contains('no $a') || q.contains('$a free') || q.contains('$a-free') || q.contains('without $a')) {
        list = list.where((i) => !i.allergens.any((x) => x.toLowerCase().contains(a))).toList();
        reasons.add('no $a');
      }
    }
    final under = RegExp(r'under \$?(\d+(\.\d+)?)').firstMatch(q);
    if (under != null) {
      final cap = (double.parse(under.group(1)!) * 100).round();
      list = list.where((i) => i.priceCents <= cap).toList()..sort((a, b) => a.priceCents.compareTo(b.priceCents));
      reasons.add('under ${formatCents(cap)}');
    }
    if (q.contains('calorie') || q.contains('light') || q.contains('healthy')) {
      list = [...list]..sort((a, b) => a.calories.compareTo(b.calories));
      reasons.add('lightest first');
    }
    if (q.contains('deal') || q.contains('combo') || q.contains('value')) {
      list = list.where((i) => i.isCombo).toList();
      reasons.add('combos');
    }
    for (final g in boot.groups) {
      if (q.contains(g.name.toLowerCase()) || (g.name.toLowerCase().endsWith('s') && q.contains(g.name.toLowerCase().substring(0, g.name.length - 1)))) {
        list = list.where((i) => i.groupId == g.id).toList();
        reasons.add(g.name.toLowerCase());
      }
    }
    if (reasons.isEmpty) {
      final words = q.split(RegExp(r'\W+')).where((w) => w.length > 2).toList();
      list = avail.where((i) => words.any((w) => '${i.name} ${i.description}'.toLowerCase().contains(w))).toList();
      if (list.isEmpty) {
        return _Msg(true, 'Hmm, I\'m just a bag, so I only know the menu. Try "vegan", "under \$8", "no dairy" or "spicy".');
      }
      return _Msg(true, 'Here\'s what I found:', list.take(4).toList());
    }
    if (list.isEmpty) return _Msg(true, 'Nothing on today\'s menu is ${reasons.join(', ')}. Sorry! Want to try something else?');
    final avoid = ref.read(allergenAvoidProvider);
    final note = avoid.isEmpty ? '' : ' Allergy info comes from the menu; please confirm with the crew.';
    return _Msg(true, 'Picks that are ${reasons.join(', ')}:$note', list.take(4).toList());
  }

  @override
  Widget build(BuildContext context) {
    final t = context.qsr;
    final tt = Theme.of(context).textTheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Ask Pip')),
      body: Column(children: [
        Expanded(
          child: ListView.builder(
            controller: _scroll,
            padding: const EdgeInsets.all(16),
            itemCount: _msgs.length,
            itemBuilder: (context, i) {
              final m = _msgs[i];
              final bubble = Container(
                constraints: const BoxConstraints(maxWidth: 320),
                margin: const EdgeInsets.only(bottom: 10),
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: m.fromPip ? t.blush : t.plum,
                  borderRadius: BorderRadius.circular(t.radiusLg),
                ),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(m.text, style: tt.bodyMedium?.copyWith(color: m.fromPip ? t.ink : t.onPlum)),
                  for (final item in m.items)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: QsrCard(
                        padding: const EdgeInsets.all(8),
                        onTap: () => showItemSheet(context, item),
                        semanticLabel: '${item.name}, ${formatCents(item.priceCents)}',
                        child: Row(children: [
                          MenuImage(url: item.imageUrl, artKey: item.artKey, size: 40, radius: 8),
                          const SizedBox(width: 8),
                          Expanded(child: Text(item.name, style: tt.titleSmall)),
                          Text(formatCents(item.priceCents), style: tt.bodyMedium),
                        ]),
                      ),
                    ),
                ]),
              );
              return Row(
                mainAxisAlignment: m.fromPip ? MainAxisAlignment.start : MainAxisAlignment.end,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (m.fromPip) const Padding(padding: EdgeInsets.only(right: 6), child: PipMascot(size: 36, animate: false)),
                  Flexible(child: Semantics(liveRegion: m.fromPip && i == _msgs.length - 1, child: bubble)),
                ],
              );
            },
          ),
        ),
        SizedBox(
          height: 56,
          child: ListView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 12), children: [
            for (final s in _suggestions)
              Padding(padding: const EdgeInsets.symmetric(horizontal: 4), child: ActionChip(label: Text(s), onPressed: () => _ask(s))),
          ]),
        ),
        SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
            child: Row(children: [
              Expanded(
                child: TextField(
                  controller: _input,
                  decoration: const InputDecoration(hintText: 'Ask Pip about the menu…', isDense: true),
                  textInputAction: TextInputAction.send,
                  onSubmitted: _ask,
                ),
              ),
              const SizedBox(width: 8),
              IconButton.filled(tooltip: 'Send', onPressed: () => _ask(_input.text), icon: const Icon(Icons.send)),
              IconButton(tooltip: 'Back to menu', onPressed: () => context.go('/menu'), icon: const Icon(Icons.restaurant_menu)),
            ]),
          ),
        ),
      ]),
    );
  }
}
