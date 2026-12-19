/// Search-based concierge: knowledge base + BM25 retrieval + intent and detail understanding +
/// conversation memory. Runs on the device; no language model and no network.
library;

export 'src/default_kb.dart';
export 'src/engine.dart';
export 'src/kb.dart';
export 'src/search.dart' show Hit;
export 'src/slots.dart' show Slots, extractSlots, clock, clockFull, dayLabel, parseClock;
export 'src/text.dart' show normalize, tokens, editDistance;
