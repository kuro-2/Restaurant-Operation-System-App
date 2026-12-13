import 'package:toast_modifier_engine/toast_modifier_engine.dart';

typedef Json = Map<String, dynamic>;

Json asJson(Object? o) => o == null ? <String, dynamic>{} : Map<String, dynamic>.from(o as Map);
List<Json> asJsonList(Object? o) => [for (final e in (o as List? ?? const [])) asJson(e)];
int asInt(Object? o, [int fallback = 0]) => o is num ? o.toInt() : int.tryParse('$o') ?? fallback;
List<String> asStrings(Object? o) => [for (final e in (o as List? ?? const [])) '$e'];
DateTime? asDate(Object? o) => o == null ? null : DateTime.tryParse('$o')?.toLocal();

class StoreState {
  const StoreState({required this.accepting, this.reason, required this.etaMinutes, required this.busyExtraMinutes});
  factory StoreState.fromJson(Json j) => StoreState(
        accepting: j['accepting'] == true,
        reason: j['reason'] as String?,
        etaMinutes: asInt(j['eta_minutes'], 15),
        busyExtraMinutes: asInt(j['busy_extra_minutes']),
      );
  final bool accepting;
  final String? reason;
  final int etaMinutes, busyExtraMinutes;
}

class StoreInfo {
  const StoreInfo({required this.id, required this.name, required this.address, required this.modes, required this.state, this.phone, this.timezone = 'America/New_York', this.maxScheduleDays = 7});
  factory StoreInfo.fromJson(Json j) => StoreInfo(
        id: j['id'] as String,
        name: j['name'] as String,
        address: j['address'] as String? ?? '',
        phone: j['phone'] as String?,
        timezone: j['timezone'] as String? ?? 'America/New_York',
        modes: asStrings(j['modes']),
        maxScheduleDays: asInt(j['max_future_schedule_days'], 7),
        state: StoreState.fromJson(asJson(j['state'])),
      );
  final String id, name, address;
  final String? phone;
  final String timezone;
  final List<String> modes;
  final int maxScheduleDays;
  final StoreState state;
}

class MenuGroup {
  const MenuGroup(this.id, this.name);
  final String id, name;
}

class MenuItem {
  const MenuItem({
    required this.id,
    required this.groupId,
    required this.name,
    required this.description,
    required this.priceCents,
    required this.calories,
    required this.artKey,
    required this.diet,
    required this.spice,
    required this.allergens,
    required this.modifierGroupIds,
    this.tag,
    this.imageUrl,
    this.isCombo = false,
    this.stockStatus = 'IN_STOCK',
    this.quantity,
    this.isSecret = false,
  });

  factory MenuItem.fromJson(Json j) => MenuItem(
        id: j['id'] as String,
        groupId: j['group_id'] as String? ?? '',
        name: j['name'] as String,
        description: j['description'] as String? ?? '',
        priceCents: asInt(j['price_cents']),
        calories: asInt(j['calories']),
        artKey: j['art_key'] as String? ?? 'burger',
        diet: asStrings(j['diet']),
        spice: asInt(j['spice']),
        allergens: asStrings(j['allergens']),
        tag: j['tag'] as String?,
        imageUrl: (j['image_url'] as String?)?.trim().isEmpty ?? true ? null : (j['image_url'] as String).trim(),
        isCombo: j['is_combo'] == true,
        stockStatus: j['stock_status'] as String? ?? 'IN_STOCK',
        quantity: j['quantity'] == null ? null : asInt(j['quantity']),
        isSecret: j['is_secret'] == true,
        modifierGroupIds: asStrings(j['modifier_group_ids']),
      );

  final String id, groupId, name, description, artKey;
  final int priceCents, calories, spice;
  final List<String> diet, allergens, modifierGroupIds;
  final String? tag;
  /// The restaurant's photo (null = show the [artKey] drawing).
  final String? imageUrl;
  final bool isCombo, isSecret;
  final String stockStatus;
  final int? quantity;

  bool get soldOut => stockStatus == 'OUT_OF_STOCK';
  bool get lowStock => stockStatus == 'QUANTITY' && (quantity ?? 0) <= 5;
  bool fitsAllergies(Set<String> avoid) => allergens.every((a) => !avoid.contains(a.toLowerCase()));
}

class Offer {
  const Offer({required this.id, required this.title, required this.subtitle, required this.kind, required this.artKey, required this.variant, this.itemId, this.priceCents, this.minSubtotalCents = 0});
  factory Offer.fromJson(Json j) => Offer(
        id: j['id'] as String,
        title: j['title'] as String,
        subtitle: j['subtitle'] as String? ?? '',
        kind: j['kind'] as String? ?? '',
        artKey: j['art_key'] as String? ?? 'burger',
        variant: j['variant'] as String? ?? 'default',
        itemId: j['item_id'] as String?,
        priceCents: j['price_cents'] == null ? null : asInt(j['price_cents']),
        minSubtotalCents: asInt(j['min_subtotal_cents']),
      );
  final String id, title, subtitle, kind, artKey, variant;
  final String? itemId;
  final int? priceCents;
  final int minSubtotalCents;
}

class Reward {
  const Reward({required this.id, required this.name, required this.pointsCost, required this.itemId, required this.artKey});
  factory Reward.fromJson(Json j) => Reward(
        id: j['id'] as String,
        name: j['name'] as String,
        pointsCost: asInt(j['points_cost']),
        itemId: j['item_id'] as String? ?? '',
        artKey: j['art_key'] as String? ?? 'fries',
      );
  final String id, name, itemId, artKey;
  final int pointsCost;
}

/// Everything the customer app needs at launch (`customer_boot`).
class BootData {
  BootData(this.raw)
      : brandName = asJson(raw['brand'])['name'] as String? ?? 'Pip\'s',
        storeId = raw['store_id'] as String?,
        stores = [for (final s in asJsonList(raw['stores'])) StoreInfo.fromJson(s)],
        groups = [for (final g in asJsonList(raw['groups'])) MenuGroup(g['id'] as String, g['name'] as String)],
        items = [for (final i in asJsonList(raw['items'])) MenuItem.fromJson(i)],
        modifierGroups = [for (final g in asJsonList(raw['modifier_groups'])) ModifierGroup.fromJson(g)],
        premodifiers = [for (final p in asJsonList(raw['premodifiers'])) Premodifier.fromJson(p)],
        offers = [for (final o in asJsonList(raw['offers'])) Offer.fromJson(o)],
        rewards = [for (final r in asJsonList(asJson(raw['loyalty'])['rewards'])) Reward.fromJson(r)],
        flags = asJson(raw['flags']),
        me = raw['me'] == null ? null : asJson(raw['me']),
        theme = raw['theme'] == null ? null : asJson(raw['theme']);

  final Json raw;
  final String brandName;
  final String? storeId;
  final List<StoreInfo> stores;
  final List<MenuGroup> groups;
  final List<MenuItem> items;
  final List<ModifierGroup> modifierGroups;
  final List<Premodifier> premodifiers;
  final List<Offer> offers;
  final List<Reward> rewards;
  final Json flags;
  final Json? me;
  final Json? theme;

  late final ModifierEngine engine = ModifierEngine(groups: modifierGroups, premodifiers: premodifiers);
  Json get loyalty => asJson(raw['loyalty']);
  int get earnPerDollar => asInt(loyalty['earn_points_per_dollar'], 10);
  int get signupBonus => asInt(loyalty['signup_bonus_points'], 100);

  MenuItem? item(String id) => items.where((i) => i.id == id).firstOrNull;
  StoreInfo? store(String? id) => stores.where((s) => s.id == id).firstOrNull ?? stores.firstOrNull;
  bool flag(String key) => flags[key] == true;

  /// Free-item threshold offer ("Free fries on $15+").
  Offer? get thresholdOffer => offers.where((o) => o.kind == 'THRESHOLD_FREE_ITEM').firstOrNull;
}

/// Loyalty snapshot from `my_profile.loyalty`.
class LoyaltyInfo {
  const LoyaltyInfo({required this.balance, required this.held, required this.lifetime, required this.tier, required this.memberId, required this.ledger});
  factory LoyaltyInfo.fromJson(Json j) => LoyaltyInfo(
        balance: asInt(j['balance']),
        held: asInt(j['held']),
        lifetime: asInt(j['lifetime']),
        tier: j['tier'] as String? ?? 'MEMBER',
        memberId: j['member_id'] as String? ?? '',
        ledger: asJsonList(j['ledger']),
      );
  final int balance, held, lifetime;
  final String tier, memberId;
  final List<Json> ledger;
  int get available => balance - held;

  (String next, int needed, double progress) get nextTier => switch (tier) {
        'MEMBER' => ('Gold', (1500 - lifetime).clamp(0, 1500), (lifetime / 1500).clamp(0.0, 1.0)),
        'GOLD' => ('VIP', (5000 - lifetime).clamp(0, 5000), ((lifetime - 1500) / 3500).clamp(0.0, 1.0)),
        _ => ('VIP', 0, 1.0),
      };
}

const orderSteps = ['RECEIVED', 'PREPARING', 'READY', 'COMPLETED'];

String statusLabel(String status) => switch (status) {
      'PENDING_PAYMENT' => 'Paying',
      'RECEIVED' => 'Got it',
      'PREPARING' => 'Cooking',
      'READY' => 'Ready',
      'COMPLETED' => 'Picked up',
      'CANCELLED' => 'Cancelled',
      'REFUNDED' => 'Refunded',
      'FAILED_POS_HANDOFF' => 'Sending to kitchen',
      _ => status,
    };

String modeLabel(String mode) => switch (mode) {
      'PICKUP' => 'Pickup',
      'CURBSIDE' => 'Curbside',
      'DRIVE_THRU' => 'Drive-thru',
      'DELIVERY' => 'Delivery',
      'DINE_IN' => 'Dine in',
      _ => mode,
    };
