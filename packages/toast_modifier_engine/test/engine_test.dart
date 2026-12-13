import 'package:test/test.dart';
import 'package:toast_modifier_engine/toast_modifier_engine.dart';

// Mirrors supabase/seed.sql so client and server price identically.
final groups = [
  ModifierGroup.fromJson({
    'id': 'patty', 'name': 'Patty', 'min': 1, 'max': 1, 'pricing_strategy': 'BASE_PRICE',
    'options': [
      {'id': 'single', 'name': 'Single', 'price_cents': 0},
      {'id': 'double', 'name': 'Double', 'price_cents': 250, 'nested_group_id': 'cheese', 'is_default': true},
    ],
  }),
  ModifierGroup.fromJson({
    'id': 'cheese', 'name': 'Double patty cheese', 'min': 0, 'max': 1,
    'options': [
      {'id': 'american', 'name': 'American', 'price_cents': 0, 'nested_group_id': 'melt', 'is_default': true},
      {'id': 'pepperjack', 'name': 'Pepper jack', 'price_cents': 50, 'nested_group_id': 'melt'},
    ],
  }),
  ModifierGroup.fromJson({
    'id': 'melt', 'name': 'Melt', 'min': 0, 'max': 1,
    'options': [
      {'id': 'extra_melty', 'name': 'Extra melty', 'price_cents': 0},
    ],
  }),
  ModifierGroup.fromJson({
    'id': 'sauces', 'name': 'Dipping sauces', 'min': 0, 'max': 3, 'pricing_strategy': 'SEQUENCE_PRICE',
    'sequence_prices': [0, 50, 75],
    'options': [
      {'id': 'ranch', 'name': 'Ranch', 'price_cents': 50},
      {'id': 'bbq', 'name': 'BBQ', 'price_cents': 50},
      {'id': 'honey', 'name': 'Honey mustard', 'price_cents': 50},
      {'id': 'pip', 'name': 'Pip sauce', 'price_cents': 50},
    ],
  }),
  ModifierGroup.fromJson({
    'id': 'size', 'name': 'Size', 'min': 1, 'max': 1, 'pricing_strategy': 'SIZE_PRICE',
    'options': [
      {'id': 'regular', 'name': 'Regular', 'price_cents': 0, 'size_prices': {'Regular': 0, 'Large': 100}, 'is_default': true},
      {'id': 'large', 'name': 'Large', 'price_cents': 100, 'size_prices': {'Regular': 0, 'Large': 100}},
    ],
  }),
  ModifierGroup.fromJson({
    'id': 'extras', 'name': 'Burger extras', 'min': 0, 'max': 3, 'allows_premodifiers': true,
    'options': [
      {'id': 'cheese_x', 'name': 'Extra cheese', 'price_cents': 99},
      {'id': 'onions', 'name': 'Onions', 'price_cents': 0},
    ],
  }),
];
final premods = [
  Premodifier.fromJson({'id': 'no', 'name': 'NO', 'multiplier_bps': 10000, 'fixed_price_cents': 0}),
  Premodifier.fromJson({'id': 'extra', 'name': 'EXTRA', 'multiplier_bps': 20000}),
];
final engine = ModifierEngine(groups: groups, premodifiers: premods);

void main() {
  test('three-level nesting prices like the server (Double + Pepper jack + Extra melty = 300)', () {
    final r = engine.evaluate(['patty', 'extras'], [
      const Selection(groupId: 'patty', optionId: 'double', nested: [
        Selection(groupId: 'cheese', optionId: 'pepperjack', nested: [Selection(groupId: 'melt', optionId: 'extra_melty')]),
      ]),
    ]);
    expect(r.isValid, isTrue);
    expect(r.totalCents, 300);
    expect(r.summary, 'Double (Pepper jack (Extra melty))');
  });

  test('SEQUENCE_PRICE: first sauce free, then 50, then 75', () {
    final r = engine.evaluate(['sauces'], [
      const Selection(groupId: 'sauces', optionId: 'ranch'),
      const Selection(groupId: 'sauces', optionId: 'bbq'),
      const Selection(groupId: 'sauces', optionId: 'honey'),
    ]);
    expect(r.totalCents, 125);
  });

  test('max selections enforced', () {
    final r = engine.evaluate(['sauces'], [
      for (final id in ['ranch', 'bbq', 'honey', 'pip']) Selection(groupId: 'sauces', optionId: id),
    ]);
    expect(r.error, 'Choose up to 3 for Dipping sauces.');
  });

  test('required group enforced', () {
    expect(engine.evaluate(['size'], const []).error, 'Choose at least 1 for Size.');
  });

  test('SIZE_PRICE uses the size table', () {
    final r = engine.evaluate(['size'], [const Selection(groupId: 'size', optionId: 'large', size: 'Large')]);
    expect(r.totalCents, 100);
  });

  test('premodifiers: EXTRA doubles, NO is free', () {
    expect(engine.evaluate(['extras'], [const Selection(groupId: 'extras', optionId: 'cheese_x', premodifierId: 'extra')]).totalCents, 198);
    final no = engine.evaluate(['extras'], [const Selection(groupId: 'extras', optionId: 'onions', premodifierId: 'no')]);
    expect(no.totalCents, 0);
    expect(no.summary, 'No Onions');
  });

  test('choice from a foreign group is rejected', () {
    expect(engine.evaluate(['size'], [const Selection(groupId: 'sauces', optionId: 'ranch')]).isValid, isFalse);
  });

  test('cycle guard (visitedGroupRefIds)', () {
    final loop = ModifierEngine(groups: [
      ModifierGroup.fromJson({'id': 'a', 'name': 'A', 'min': 0, 'max': 1, 'options': [{'id': 'x', 'name': 'X', 'price_cents': 0, 'nested_group_id': 'b'}]}),
      ModifierGroup.fromJson({'id': 'b', 'name': 'B', 'min': 0, 'max': 1, 'options': [{'id': 'y', 'name': 'Y', 'price_cents': 0, 'nested_group_id': 'a'}]}),
    ]);
    final r = loop.evaluate(['a'], [const Selection(groupId: 'a', optionId: 'x', nested: [Selection(groupId: 'b', optionId: 'y', nested: [Selection(groupId: 'a', optionId: 'x')])])]);
    expect(r.error, contains('visitedGroupRefIds'));
  });

  test('defaults pick flagged options recursively and satisfy required groups', () {
    final d = engine.defaultsFor(['patty', 'size']);
    expect(d.map((s) => s.optionId), ['double', 'regular']);
    expect(d.first.nested.single.optionId, 'american');
    expect(engine.evaluate(['patty', 'size'], d).isValid, isTrue);
  });

  test('selection JSON round-trips in the RPC shape', () {
    const s = Selection(groupId: 'g', optionId: 'o', premodifierId: 'p', size: 'Large', nested: [Selection(groupId: 'g2', optionId: 'o2')]);
    expect(Selection.fromJson(s.toJson()).toJson(), s.toJson());
    expect(s.toJson()['nested'], isA<List>());
  });
}
