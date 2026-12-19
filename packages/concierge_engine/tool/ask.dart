// Try the concierge from a terminal:  dart run tool/ask.dart "is nara open tonight" "make it 4 people"
// Messages are one conversation, in order.
import 'package:concierge_engine/concierge_engine.dart';

void main(List<String> args) {
  final prima = Concierge(KnowledgeBase.fromJson(pcdDefaultKnowledge));
  final ctx = ConciergeContext(now: DateTime.now(), firstName: 'Guest', member: true, points: 420, pointsValueCents: 4200, tierName: 'Member');
  var st = const ConvState();
  for (final q in args) {
    final r = prima.reply(q, st, ctx);
    st = r.state;
    print('> $q\n$r\n  ${r.card ?? ''}\n  chips: ${r.chips}\n');
  }
}
