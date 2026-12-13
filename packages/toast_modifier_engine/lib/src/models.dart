enum PricingStrategy {
  basePrice,
  sequencePrice,
  sizePrice,
  sizeSequencePrice;

  static PricingStrategy parse(String? raw) => switch (raw) {
        'SEQUENCE_PRICE' => sequencePrice,
        'SIZE_PRICE' => sizePrice,
        'SIZE_SEQUENCE_PRICE' => sizeSequencePrice,
        _ => basePrice,
      };

  bool get usesSequence => this == sequencePrice || this == sizeSequencePrice;
  bool get usesSize => this == sizePrice || this == sizeSequencePrice;
}

class ModifierOption {
  const ModifierOption({
    required this.id,
    required this.name,
    required this.priceCents,
    this.sizePrices = const {},
    this.nestedGroupId,
    this.isDefault = false,
  });

  factory ModifierOption.fromJson(Map<String, dynamic> j) => ModifierOption(
        id: j['id'] as String,
        name: j['name'] as String,
        priceCents: (j['price_cents'] as num?)?.toInt() ?? 0,
        sizePrices: {
          for (final e in ((j['size_prices'] as Map?) ?? const {}).entries) e.key as String: (e.value as num).toInt(),
        },
        nestedGroupId: j['nested_group_id'] as String?,
        isDefault: j['is_default'] as bool? ?? false,
      );

  final String id;
  final String name;
  final int priceCents;
  final Map<String, int> sizePrices;
  final String? nestedGroupId;
  final bool isDefault;
}

class ModifierGroup {
  const ModifierGroup({
    required this.id,
    required this.name,
    required this.min,
    required this.max,
    required this.options,
    this.strategy = PricingStrategy.basePrice,
    this.sequencePrices = const [],
    this.allowsPremodifiers = false,
  });

  factory ModifierGroup.fromJson(Map<String, dynamic> j) => ModifierGroup(
        id: j['id'] as String,
        name: j['name'] as String,
        min: (j['min'] as num?)?.toInt() ?? 0,
        max: (j['max'] as num?)?.toInt() ?? 1,
        strategy: PricingStrategy.parse(j['pricing_strategy'] as String?),
        sequencePrices: [for (final p in (j['sequence_prices'] as List? ?? const [])) (p as num).toInt()],
        allowsPremodifiers: j['allows_premodifiers'] as bool? ?? false,
        options: [for (final o in (j['options'] as List? ?? const [])) ModifierOption.fromJson(Map<String, dynamic>.from(o as Map))],
      );

  final String id;
  final String name;
  final int min;
  final int max;
  final PricingStrategy strategy;
  final List<int> sequencePrices;
  final bool allowsPremodifiers;
  final List<ModifierOption> options;

  bool get isSingleChoice => max == 1;
  bool get isRequired => min > 0;
}

class Premodifier {
  const Premodifier({required this.id, required this.name, this.multiplierBps = 10000, this.fixedPriceCents});

  factory Premodifier.fromJson(Map<String, dynamic> j) => Premodifier(
        id: j['id'] as String,
        name: j['name'] as String,
        multiplierBps: (j['multiplier_bps'] as num?)?.toInt() ?? 10000,
        fixedPriceCents: (j['fixed_price_cents'] as num?)?.toInt(),
      );

  final String id;
  final String name;
  final int multiplierBps;
  final int? fixedPriceCents;
}

/// One chosen option. Serializes to the exact JSON shape `quote_cart` / `place_order` expect.
class Selection {
  const Selection({required this.groupId, required this.optionId, this.premodifierId, this.size, this.nested = const []});

  factory Selection.fromJson(Map<String, dynamic> j) => Selection(
        groupId: j['group_id'] as String,
        optionId: j['option_id'] as String,
        premodifierId: j['premodifier_id'] as String?,
        size: j['size'] as String?,
        nested: [for (final n in (j['nested'] as List? ?? const [])) Selection.fromJson(Map<String, dynamic>.from(n as Map))],
      );

  final String groupId;
  final String optionId;
  final String? premodifierId;
  final String? size;
  final List<Selection> nested;

  Selection copyWith({String? premodifierId, bool clearPremodifier = false, List<Selection>? nested}) => Selection(
        groupId: groupId,
        optionId: optionId,
        premodifierId: clearPremodifier ? null : (premodifierId ?? this.premodifierId),
        size: size,
        nested: nested ?? this.nested,
      );

  Map<String, dynamic> toJson() => {
        'group_id': groupId,
        'option_id': optionId,
        if (premodifierId != null) 'premodifier_id': premodifierId,
        if (size != null) 'size': size,
        if (nested.isNotEmpty) 'nested': [for (final n in nested) n.toJson()],
      };
}

class EvaluationResult {
  const EvaluationResult({required this.totalCents, required this.summary, this.error});
  const EvaluationResult.error(String message) : totalCents = 0, summary = '', error = message;

  final int totalCents;
  final String summary;
  final String? error;
  bool get isValid => error == null;
}
