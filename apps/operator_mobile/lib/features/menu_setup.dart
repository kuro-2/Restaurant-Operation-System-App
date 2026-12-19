import 'dart:convert';

import 'package:api_contracts/api_contracts.dart';
import 'package:design_tokens_kit/design_tokens_kit.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../pcd.dart';
import '../state.dart';
import '../widgets.dart';

/// The US "Big 9" allergens, spelled the way the customer app's allergy filter expects.
const kAllergens = ['Dairy', 'Egg', 'Gluten', 'Soy', 'Sesame', 'Peanut', 'Tree nut', 'Fish', 'Shellfish'];
const kArtKeys = ['plate', 'burger', 'chicken', 'fries', 'shake', 'salad', 'bowl'];
const kArtLabels = {'plate': 'Dish', 'burger': 'Burger', 'chicken': 'Chicken', 'fries': 'Fries', 'shake': 'Drink', 'salad': 'Salad', 'bowl': 'Bowl'};

void _copy(BuildContext context, String text, String what) {
  Clipboard.setData(ClipboardData(text: text));
  snack(context, '$what copied.');
}

// ============================================================================================
// Menu setup: choose the method, then manage categories & options (manual) or keys (API)
// ============================================================================================
class MenuSetupScreen extends ConsumerWidget {
  const MenuSetupScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Scaffold(
      appBar: AppBar(
        title: const PcdTitle('Menu setup'),
        actions: [IconButton(tooltip: 'Refresh', onPressed: () => refreshMenu(ref), icon: const Icon(Icons.refresh))],
      ),
      body: asyncBody(ref.watch(menuSetupProvider), (s) => _SetupBody(setup: s), retry: () => ref.invalidate(menuSetupProvider)),
    );
  }
}

class _SetupBody extends ConsumerWidget {
  const _SetupBody({required this.setup});
  final Json setup;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tt = Theme.of(context).textTheme;
    final t = context.qsr;
    final mode = setup['mode'] as String? ?? 'POS_API';
    final canEdit = setup['can_edit'] == true;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 760),
        child: ListView(padding: const EdgeInsets.fromLTRB(16, 12, 16, 40), children: [
          Text('How do you add your menu?', style: tt.titleLarge),
          const SizedBox(height: 4),
          Text('Pick one. Only the method you pick can change the menu, so there is never a mix of two sources.', style: tt.bodyMedium?.copyWith(color: t.muted)),
          const SizedBox(height: 12),
          _MethodCard(
            selected: mode == 'POS_API',
            icon: Icons.point_of_sale,
            title: 'Connect my POS (API)',
            body: 'Your POS or your own system sends the menu here. Names, descriptions, prices, photos and options are changed '
                'in the POS only, and orders are sent into the POS.',
            onTap: canEdit && mode != 'POS_API' ? () => _switch(context, ref, 'POS_API') : null,
          ),
          const SizedBox(height: 10),
          _MethodCard(
            selected: mode == 'MANUAL',
            icon: Icons.edit_note,
            title: 'Add it myself (manual)',
            body: 'Build the menu in this app: categories, items with descriptions, photos, allergens and options. No POS needed: '
                'orders go straight to the kitchen board in this app.',
            onTap: canEdit && mode != 'MANUAL' ? () => _switch(context, ref, 'MANUAL') : null,
          ),
          const SizedBox(height: 10),
          QsrCard(
            color: t.gold,
            padding: const EdgeInsets.all(12),
            semanticLabel: 'Tip: if your restaurant has a POS, choose the API method.',
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Icon(Icons.info_outline, color: t.onGold),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Have a POS at your restaurant (Toast, Square, Clover or similar)? Choose the API method. Your POS stays the one place '
                  'you change the menu, and online orders go into it. Choose manual only if you don\'t use a POS.',
                  style: tt.bodyMedium?.copyWith(color: t.onGold),
                ),
              ),
            ]),
          ),
          if (!canEdit) ...[
            const SizedBox(height: 8),
            Text('Only Brand HQ can change the method or the menu. You can still mark items sold out and set this store\'s prices in the Menu tab.',
                style: tt.bodySmall),
          ],
          const SizedBox(height: 24),
          if (mode == 'MANUAL') _ManualSection(setup: setup, canEdit: canEdit) else _ApiSection(setup: setup, canEdit: canEdit),
        ]),
      ),
    );
  }

  Future<void> _switch(BuildContext context, WidgetRef ref, String to) async {
    final toManual = to == 'MANUAL';
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(toManual ? 'Switch to the manual menu?' : 'Switch to the API method?'),
        content: Text(toManual
            ? '• Imports from your POS stop. The menu can only be changed in this app.\n'
                '• Your current items stay, so you can start from them.\n'
                '• Orders are no longer sent to a POS. They go straight to the kitchen board.\n\n'
                'If your restaurant has a POS, keep the API method.'
            : '• Editing the menu in this app switches off.\n'
                '• Your POS sends the menu with an API key (shown on the next screen). A full import replaces the menu: '
                'items the POS does not send are taken off.\n'
                '• Orders are sent to your POS again.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: Text(toManual ? 'Use manual menu' : 'Use API')),
        ],
      ),
    );
    if (ok != true || !context.mounted) return;
    final ctx = ref.read(storeContextProvider)!;
    await act(context, () => ref.read(opApiProvider).setMenuSource(ctx.storeId, to), done: toManual ? 'Manual menu is on.' : 'API method is on.');
    refreshMenu(ref);
    ref.invalidate(posProvider);
  }
}

class _MethodCard extends StatelessWidget {
  const _MethodCard({required this.selected, required this.icon, required this.title, required this.body, this.onTap});
  final bool selected;
  final IconData icon;
  final String title, body;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final t = context.qsr;
    final tt = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;
    return Semantics(
      selected: selected,
      button: onTap != null,
      child: Material(
        color: selected ? cs.primaryContainer : t.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: selected ? cs.primary : t.line, width: selected ? 2 : 1),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Icon(icon, size: 28, color: selected ? cs.onPrimaryContainer : t.ink),
              const SizedBox(width: 12),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Row(children: [
                    Expanded(child: Text(title, style: tt.titleMedium?.copyWith(color: selected ? cs.onPrimaryContainer : t.ink))),
                    if (selected) const QsrBadge('In use', tone: QsrTone.success, icon: Icons.check),
                  ]),
                  const SizedBox(height: 4),
                  Text(body, style: tt.bodyMedium?.copyWith(color: selected ? cs.onPrimaryContainer : t.muted)),
                  if (onTap != null) ...[
                    const SizedBox(height: 6),
                    Text('Tap to switch', style: tt.labelLarge?.copyWith(color: cs.primary)),
                  ],
                ]),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------- manual -------------------
class _ManualSection extends ConsumerWidget {
  const _ManualSection({required this.setup, required this.canEdit});
  final Json setup;
  final bool canEdit;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tt = Theme.of(context).textTheme;
    final ctx = ref.watch(storeContextProvider)!;
    final api = ref.read(opApiProvider);
    final cats = asJsonList(setup['categories']);
    final groups = asJsonList(setup['option_groups']);
    final removed = asJsonList(setup['removed_items']);
    void open(Widget page) => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page));

    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (canEdit)
        FilledButton.icon(
          onPressed: () => open(ItemEditorScreen(setup: setup)),
          icon: const Icon(Icons.add),
          label: const Text('Add a menu item'),
        ),
      const SizedBox(height: 20),
      SectionTitle('Categories', action: canEdit ? 'Add' : null, onAction: () => editCategory(context, ref)),
      Text('The sections customers scroll through, in this order.', style: tt.bodySmall),
      const SizedBox(height: 6),
      if (cats.isEmpty) Text('No categories yet. Add one (for example "Burgers" or "Drinks") before adding items.', style: tt.bodyMedium),
      for (var i = 0; i < cats.length; i++)
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(cats[i]['name'] as String),
          subtitle: Text('${cats[i]['items']} item${cats[i]['items'] == 1 ? '' : 's'}'),
          onTap: canEdit ? () => editCategory(context, ref, cats[i]) : null,
          trailing: canEdit
              ? Row(mainAxisSize: MainAxisSize.min, children: [
                  IconButton(
                    tooltip: 'Move up',
                    onPressed: i == 0 ? null : () => _move(context, ref, cats, i, -1),
                    icon: const Icon(Icons.arrow_upward),
                  ),
                  IconButton(
                    tooltip: 'Move down',
                    onPressed: i == cats.length - 1 ? null : () => _move(context, ref, cats, i, 1),
                    icon: const Icon(Icons.arrow_downward),
                  ),
                  IconButton(
                    tooltip: 'Delete category',
                    onPressed: () async {
                      if (asInt(cats[i]['items']) > 0) {
                        return snack(context, 'Move or remove the items in "${cats[i]['name']}" first.');
                      }
                      if (!await confirm(context, 'Delete "${cats[i]['name']}"?', 'It has no items, so nothing on the menu changes.')) return;
                      if (!context.mounted) return;
                      await act(context, () => api.removeMenuCategory(ctx.storeId, cats[i]['id'] as String), done: 'Category deleted.');
                      refreshMenu(ref);
                    },
                    icon: const Icon(Icons.delete_outline),
                  ),
                ])
              : null,
        ),
      const SizedBox(height: 20),
      SectionTitle('Option groups', action: canEdit ? 'Add' : null, onAction: () => open(const OptionGroupEditor())),
      Text('Choices customers make, like size, sauce or add-ons. Attach them to items in the item editor.', style: tt.bodySmall),
      const SizedBox(height: 6),
      if (groups.isEmpty) Text('No option groups yet.', style: tt.bodyMedium),
      for (final g in groups)
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(g['name'] as String),
          subtitle: Text(
            '${optionRule(asInt(g['min']), asInt(g['max']))} · '
            '${asJsonList(g['options']).map((o) => asInt(o['price_cents']) > 0 ? '${o['name']} +${formatCents(asInt(o['price_cents']))}' : o['name']).join(', ')}'
            ' · on ${g['used_by']} item${g['used_by'] == 1 ? '' : 's'}',
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          trailing: canEdit ? const Icon(Icons.chevron_right) : null,
          onTap: canEdit ? () => open(OptionGroupEditor(group: g)) : null,
        ),
      if (removed.isNotEmpty) ...[
        const SizedBox(height: 20),
        const SectionTitle('Removed items'),
        Text('Items that were ordered before are kept here for order history. Bring one back any time.', style: tt.bodySmall),
        for (final i in removed)
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: ItemThumb(url: i['image_url'] as String?, name: i['name'] as String? ?? '', size: 40, radius: 8),
            title: Text(i['name'] as String),
            trailing: canEdit
                ? TextButton(
                    onPressed: () async {
                      await act(context, () => api.restoreMenuItem(ctx.storeId, i['id'] as String), done: '${i['name']} is back on the menu.');
                      refreshMenu(ref);
                    },
                    child: const Text('Restore'),
                  )
                : null,
          ),
      ],
    ]);
  }

  Future<void> _move(BuildContext context, WidgetRef ref, List<Json> cats, int i, int by) async {
    final ids = cats.map((c) => c['id'] as String).toList();
    final id = ids.removeAt(i);
    ids.insert(i + by, id);
    final ctx = ref.read(storeContextProvider)!;
    await act(context, () => ref.read(opApiProvider).reorderMenuCategories(ctx.storeId, ids));
    refreshMenu(ref);
  }
}

String optionRule(int min, int max) {
  if (max <= 1) return min >= 1 ? 'Pick 1 (required)' : 'Pick up to 1 (optional)';
  return min >= 1 ? 'Pick $min to $max' : 'Pick up to $max (optional)';
}

Future<bool> confirm(BuildContext context, String title, String body, {String yes = 'Delete'}) async =>
    await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(title),
        content: Text(body),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: Text(yes)),
        ],
      ),
    ) ==
    true;

/// Add or rename a category. Returns the saved category's id.
Future<String?> editCategory(BuildContext context, WidgetRef ref, [Json? cat]) async {
  final name = TextEditingController(text: cat?['name'] as String? ?? '');
  final formKey = GlobalKey<FormState>();
  final ok = await showDialog<bool>(
    context: context,
    builder: (c) => AlertDialog(
      title: Text(cat == null ? 'New category' : 'Rename category'),
      content: Form(
        key: formKey,
        autovalidateMode: AutovalidateMode.onUserInteraction,
        child: TextFormField(
          controller: name,
          autofocus: true,
          maxLength: 40,
          textCapitalization: TextCapitalization.words,
          decoration: const InputDecoration(labelText: 'Name', hintText: 'Burgers, Sides, Drinks…'),
          validator: (v) => (v ?? '').trim().length < 2 ? 'At least 2 characters' : null,
          onFieldSubmitted: (_) {
            if (formKey.currentState!.validate()) Navigator.pop(c, true);
          },
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
        FilledButton(
          onPressed: () {
            if (formKey.currentState!.validate()) Navigator.pop(c, true);
          },
          child: const Text('Save'),
        ),
      ],
    ),
  );
  if (ok != true || !context.mounted) return null;
  final ctx = ref.read(storeContextProvider)!;
  final r = await act(
    context,
    () => ref.read(opApiProvider).saveMenuCategory(ctx.storeId, {if (cat != null) 'id': cat['id'], 'name': name.text.trim()}),
    done: cat == null ? 'Category added.' : 'Category renamed.',
  );
  refreshMenu(ref);
  return r?['id'] as String?;
}

// ---------------------------------------------------------------- API ----------------------
class _ApiSection extends ConsumerWidget {
  const _ApiSection({required this.setup, required this.canEdit});
  final Json setup;
  final bool canEdit;

  static const _example = {
    'mode': 'full',
    'categories': [
      {'id': 'burgers', 'name': 'Burgers', 'sort': 1},
      {'id': 'drinks', 'name': 'Drinks', 'sort': 2},
    ],
    'option_groups': [
      {
        'id': 'cheese',
        'name': 'Cheese',
        'min': 0,
        'max': 1,
        'options': [
          {'id': 'american', 'name': 'American', 'price_cents': 0, 'default': true},
          {'id': 'pepperjack', 'name': 'Pepper jack', 'price_cents': 50},
        ],
      },
    ],
    'items': [
      {
        'id': 'POS-1001',
        'name': 'Classic Burger',
        'description': 'Beef patty, lettuce, tomato and house sauce on a toasted bun.',
        'category': 'burgers',
        'price_cents': 899,
        'calories': 720,
        'allergens': ['Gluten', 'Dairy', 'Egg'],
        'diet': [],
        'spice': 0,
        'image_url': 'https://your-cdn.example/classic-burger.jpg',
        'option_groups': ['cheese'],
        'available': true,
      },
    ],
  };

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tt = Theme.of(context).textTheme;
    final t = context.qsr;
    final keys = asJsonList(setup['api_keys']);
    final imports = asJsonList(setup['imports']);
    final pos = asJson(setup['pos']);
    final example = const JsonEncoder.withIndent('  ').convert(_example);
    final body = '{\n  "p_api_key": "YOUR_MENU_API_KEY",\n  "p_menu": ${example.replaceAll('\n', '\n  ')}\n}';

    Widget mono(String text) => Container(
          width: double.infinity,
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(color: t.blush, borderRadius: BorderRadius.circular(10)),
          child: SelectableText(text, style: tt.bodySmall?.copyWith(fontFamily: 'monospace', color: t.ink)),
        );

    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (pos.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Text('POS at this store: ${pos['provider']} · ${(pos['connection_status'] as String? ?? '').replaceAll('_', ' ').toLowerCase()}',
              style: tt.bodyMedium),
        ),
      if (!canEdit)
        Text('Your menu comes from the POS. To change an item, change it in the POS. Brand HQ manages the API keys.', style: tt.bodyMedium)
      else ...[
        const SectionTitle('1. Create an API key'),
        Text('Give the key to whoever runs your POS connection. Keep it secret: anyone with it can replace your menu.', style: tt.bodySmall),
        const SizedBox(height: 6),
        for (final k in keys)
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: Icon(k['revoked_at'] == null ? Icons.key : Icons.key_off),
            title: Text('${k['label']} · ••••${k['last4']}'),
            subtitle: Text(k['revoked_at'] != null
                ? 'Revoked ${ago(asDate(k['revoked_at']))}'
                : k['last_used_at'] == null
                    ? 'Created ${ago(asDate(k['created_at']))} · not used yet'
                    : 'Last used ${ago(asDate(k['last_used_at']))}'),
            trailing: k['revoked_at'] == null
                ? TextButton(onPressed: () => _revoke(context, ref, k), child: const Text('Revoke'))
                : null,
          ),
        Align(
          alignment: Alignment.centerLeft,
          child: FilledButton.tonalIcon(onPressed: () => _create(context, ref), icon: const Icon(Icons.add), label: const Text('Create API key')),
        ),
        const SizedBox(height: 20),
        const SectionTitle('2. Send your menu'),
        Text('Your POS (or your developer) sends the whole menu as JSON with an HTTP POST:', style: tt.bodySmall),
        const SizedBox(height: 6),
        Row(children: [
          Expanded(child: mono('POST ${OperatorApi.menuImportUrl}')),
          IconButton(tooltip: 'Copy address', onPressed: () => _copy(context, OperatorApi.menuImportUrl, 'Address'), icon: const Icon(Icons.copy)),
        ]),
        const SizedBox(height: 6),
        Row(children: [
          Expanded(child: mono('apikey: ${QsrConfig.publishableKey}\nContent-Type: application/json')),
          IconButton(tooltip: 'Copy headers', onPressed: () => _copy(context, 'apikey: ${QsrConfig.publishableKey}\nContent-Type: application/json', 'Headers'), icon: const Icon(Icons.copy)),
        ]),
        const SizedBox(height: 4),
        Text('That "apikey" is the app\'s public key. Your menu API key goes in the body.', style: tt.bodySmall),
        const SizedBox(height: 10),
        ExpansionTile(
          tilePadding: EdgeInsets.zero,
          title: const Text('Example body'),
          children: [
            mono(body),
            Align(alignment: Alignment.centerRight, child: TextButton.icon(onPressed: () => _copy(context, body, 'Example'), icon: const Icon(Icons.copy), label: const Text('Copy example'))),
          ],
        ),
        ExpansionTile(
          tilePadding: EdgeInsets.zero,
          title: const Text('Fields'),
          expandedCrossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '"mode": "full" replaces the whole menu (items you don\'t send are taken off). "partial" only adds and updates.\n\n'
              'categories: id, name, sort\n'
              'option_groups: id, name, min, max, options [id, name, price_cents, default]\n'
              'items: id (your POS item code), name, description (up to 300 characters), category (a category id), price_cents, '
              'calories, allergens, diet, spice (0–3), image_url (https), tag (up to 20 characters), prep (1–5, kitchen effort), '
              'option_groups (ids), available (true/false)\n\n'
              'allergens: ${kAllergens.join(', ')}\n'
              'diet: v (vegetarian), vg (vegan), ch (chicken)\n\n'
              'The whole menu is checked first. If anything is wrong, nothing changes and the reply lists every problem. '
              'Limits: 500 items, 1 MB, 30 imports per key per hour.',
              style: tt.bodySmall,
            ),
            const SizedBox(height: 8),
          ],
        ),
        const SizedBox(height: 12),
      ],
      const SectionTitle('Recent imports'),
      if (imports.isEmpty) Text('Nothing received yet.', style: tt.bodyMedium),
      for (final r in imports)
        ExpansionTile(
          tilePadding: EdgeInsets.zero,
          leading: Icon(r['status'] == 'SUCCEEDED' ? Icons.check_circle : Icons.error, color: r['status'] == 'SUCCEEDED' ? t.success : t.chili),
          title: Text(r['status'] == 'SUCCEEDED'
              ? '${(r['mode'] as String).toLowerCase()} import · ${r['items_created']} new, ${r['items_updated']} updated, ${r['items_removed']} removed'
              : 'Rejected · ${((r['errors'] as List?)?.length ?? 0)} problem${((r['errors'] as List?)?.length ?? 0) == 1 ? '' : 's'}'),
          subtitle: Text(ago(asDate(r['created_at']))),
          expandedCrossAxisAlignment: CrossAxisAlignment.start,
          children: [for (final e in (r['errors'] as List? ?? const [])) Text('• $e', style: tt.bodySmall)],
        ),
    ]);
  }

  Future<void> _create(BuildContext context, WidgetRef ref) async {
    final label = TextEditingController(text: 'POS');
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('New API key'),
        content: TextField(controller: label, autofocus: true, maxLength: 40, decoration: const InputDecoration(labelText: 'What is it for?', hintText: 'Toast, Square, our website…')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Create')),
        ],
      ),
    );
    if (ok != true || !context.mounted) return;
    final ctx = ref.read(storeContextProvider)!;
    final r = await act(context, () => ref.read(opApiProvider).createMenuApiKey(ctx.storeId, label.text.trim()));
    ref.invalidate(menuSetupProvider);
    if (r == null || !context.mounted) return;
    final key = r['key'] as String;
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (c) => AlertDialog(
        title: const Text('Copy your key now'),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          SelectableText(key, style: const TextStyle(fontFamily: 'monospace')),
          const SizedBox(height: 12),
          const Text('This is the only time the full key is shown. Store it somewhere safe. If it is lost or leaked, revoke it and create a new one.'),
        ]),
        actions: [
          TextButton.icon(onPressed: () => _copy(c, key, 'Key'), icon: const Icon(Icons.copy), label: const Text('Copy')),
          FilledButton(onPressed: () => Navigator.pop(c), child: const Text('I saved it')),
        ],
      ),
    );
  }

  Future<void> _revoke(BuildContext context, WidgetRef ref, Json k) async {
    if (!await confirm(context, 'Revoke "${k['label']}"?', 'Anything using this key can no longer send your menu. This can\'t be undone.', yes: 'Revoke')) return;
    if (!context.mounted) return;
    final ctx = ref.read(storeContextProvider)!;
    await act(context, () => ref.read(opApiProvider).revokeMenuApiKey(ctx.storeId, k['id'] as String), done: 'Key revoked.');
    ref.invalidate(menuSetupProvider);
  }
}

// ============================================================================================
// Item editor (manual menu, Brand HQ)
// ============================================================================================
class ItemEditorScreen extends ConsumerStatefulWidget {
  const ItemEditorScreen({super.key, required this.setup, this.item, this.categoryId});

  /// The menu setup (categories and option groups).
  final Json setup;

  /// The item from the Menu tab (null = a new item).
  final Json? item;
  final String? categoryId;

  @override
  ConsumerState<ItemEditorScreen> createState() => _ItemEditorState();
}

class _ItemEditorState extends ConsumerState<ItemEditorScreen> {
  final _form = GlobalKey<FormState>();
  late final _name = TextEditingController(text: widget.item?['name'] as String? ?? '');
  late final _desc = TextEditingController(text: widget.item?['description'] as String? ?? '');
  late final _price = TextEditingController(
      text: widget.item == null ? '' : (asInt(widget.item!['base_price_cents']) / 100).toStringAsFixed(2));
  late final _cal = TextEditingController(text: widget.item == null || asInt(widget.item!['calories']) == 0 ? '' : '${widget.item!['calories']}');
  late final _tag = TextEditingController(text: widget.item?['promo_tag'] as String? ?? '');
  late String? _category = widget.item?['group_id'] as String? ?? widget.categoryId;
  late String? _imageUrl = widget.item?['image_url'] as String?;
  late String _art = widget.item?['art_key'] as String? ?? 'plate';
  late final Set<String> _allergens = {...asStrings(widget.item?['allergens'])};
  late final Set<String> _diet = {...asStrings(widget.item?['dietary_tags'])};
  late int _spice = asInt(widget.item?['spice_level']);
  late int _prep = widget.item == null ? 2 : asInt(widget.item!['prep']).clamp(1, 5);
  late final List<String> _groups = [...asStrings(widget.item?['option_group_ids'])];
  late List<Json> _cats = asJsonList(widget.setup['categories']);
  late List<Json> _optionGroups = asJsonList(widget.setup['option_groups']);
  final _uploaded = <String>[]; // photos uploaded in this session (deleted again if not kept)
  bool _uploading = false, _saving = false, _dirty = false;

  bool get _isNew => widget.item == null;

  @override
  void initState() {
    super.initState();
    for (final c in [_name, _desc, _price, _cal, _tag]) {
      c.addListener(_touch);
    }
  }

  void _touch() {
    if (!_dirty) setState(() => _dirty = true);
  }

  @override
  void dispose() {
    for (final c in [_name, _desc, _price, _cal, _tag]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _reloadSetup() async {
    final s = await ref.refresh(menuSetupProvider.future);
    if (!mounted) return;
    setState(() {
      _cats = asJsonList(s['categories']);
      _optionGroups = asJsonList(s['option_groups']);
    });
  }

  Future<void> _pick(ImageSource source) async {
    final ctx = ref.read(storeContextProvider)!;
    try {
      final x = await ImagePicker().pickImage(source: source, maxWidth: 1200, maxHeight: 1200, imageQuality: 82);
      if (x == null || !mounted) return;
      setState(() => _uploading = true);
      final bytes = await x.readAsBytes();
      final url = await ref.read(opApiProvider).uploadMenuPhoto(ctx.brandId, bytes);
      if (!mounted) return;
      setState(() {
        _imageUrl = url;
        _uploaded.add(url);
        _dirty = true;
      });
    } catch (e) {
      if (mounted) snack(context, QsrApiException.from(e).friendly);
    } finally {
      if (mounted) setState(() => _uploading = false);
    }
  }

  /// Photos uploaded here that the saved item does not use.
  Future<void> _cleanUp({String? keep}) async {
    final api = ref.read(opApiProvider);
    for (final u in _uploaded.where((u) => u != keep)) {
      await api.deleteMenuPhoto(u);
    }
    _uploaded.clear();
  }

  Future<void> _save() async {
    if (!_form.currentState!.validate()) {
      snack(context, 'Check the highlighted fields.');
      return;
    }
    if (_category == null) return snack(context, 'Pick a category.');
    setState(() => _saving = true);
    final ctx = ref.read(storeContextProvider)!;
    final api = ref.read(opApiProvider);
    final old = widget.item?['image_url'] as String?;
    final payload = <String, Object?>{
      if (!_isNew) 'id': widget.item!['id'],
      'category_id': _category,
      'name': _name.text.trim(),
      'description': _desc.text.trim(),
      'price_cents': parseCents(_price.text),
      'calories': int.tryParse(_cal.text.trim()) ?? 0,
      'allergens': _allergens.toList(),
      'diet': _diet.toList(),
      'spice': _spice,
      'prep': _prep,
      'tag': _tag.text.trim(),
      'art': _art,
      'image_url': _imageUrl ?? '',
      'option_groups': _groups,
    };
    try {
      await api.saveMenuItem(ctx.storeId, payload);
      await _cleanUp(keep: _imageUrl);
      if (old != null && old != _imageUrl) await api.deleteMenuPhoto(old);
      refreshMenu(ref);
      if (!mounted) return;
      _dirty = false;
      snack(context, _isNew ? '${_name.text.trim()} is on the menu.' : 'Saved. Customers see it right away.');
      Navigator.of(context).pop();
    } catch (e) {
      if (mounted) snack(context, QsrApiException.from(e).friendly);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _remove() async {
    final name = widget.item!['name'] as String;
    if (!await confirm(context, 'Take $name off the menu?',
        'Customers stop seeing it right away. If it was ordered before, it is kept under Menu setup → Removed items and can be restored.',
        yes: 'Remove')) {
      return;
    }
    if (!mounted) return;
    final ctx = ref.read(storeContextProvider)!;
    final api = ref.read(opApiProvider);
    final r = await act(context, () => api.removeMenuItem(ctx.storeId, widget.item!['id'] as String), done: '$name removed.');
    if (r == null) return;
    await _cleanUp();
    if (r['removed'] == 'deleted') await api.deleteMenuPhoto(r['image_url'] as String?);
    refreshMenu(ref);
    _dirty = false;
    if (mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final tt = Theme.of(context).textTheme;
    final t = context.qsr;
    final previewPrice = parseCents(_price.text);
    return PopScope(
      canPop: !_dirty,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        final leave = await confirm(context, 'Discard changes?', 'Your edits to this item will be lost.', yes: 'Discard');
        if (!leave || !mounted) return;
        await _cleanUp();
        _dirty = false;
        if (context.mounted) Navigator.of(context).pop();
      },
      child: Scaffold(
        appBar: AppBar(
          title: PcdTitle(_isNew ? 'New menu item' : 'Edit item'),
          actions: [
            if (!_isNew) IconButton(tooltip: 'Remove from menu', onPressed: _saving ? null : _remove, icon: const Icon(Icons.delete_outline)),
          ],
        ),
        bottomNavigationBar: SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
            child: FilledButton(
              onPressed: _saving || _uploading ? null : _save,
              child: _saving
                  ? const SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2))
                  : Text(_isNew ? 'Add to menu' : 'Save changes'),
            ),
          ),
        ),
        body: Form(
          key: _form,
          autovalidateMode: AutovalidateMode.onUserInteraction,
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: ListView(padding: const EdgeInsets.fromLTRB(16, 12, 16, 32), children: [
                // ---- how customers will see it
                Text('Customer preview', style: tt.labelLarge?.copyWith(color: t.muted)),
                const SizedBox(height: 6),
                QsrCard(
                  padding: const EdgeInsets.all(10),
                  child: Row(children: [
                    Container(
                      width: 84,
                      height: 84,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(color: t.blush, borderRadius: BorderRadius.circular(14)),
                      child: MenuImage(url: _imageUrl, artKey: _art, size: _imageUrl == null ? 72 : 84, radius: 14),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Row(children: [
                          Expanded(
                            child: Text(_name.text.trim().isEmpty ? 'Item name' : _name.text.trim(),
                                style: tt.titleMedium, maxLines: 1, overflow: TextOverflow.ellipsis),
                          ),
                          for (final d in _diet) Padding(padding: const EdgeInsets.only(left: 4), child: DietMark(d, size: 16)),
                        ]),
                        Text(_desc.text.trim().isEmpty ? 'Description' : _desc.text.trim(),
                            style: tt.bodySmall?.copyWith(color: t.muted), maxLines: 2, overflow: TextOverflow.ellipsis),
                        const SizedBox(height: 4),
                        Row(children: [
                          Text(previewPrice == null ? '\$0.00' : formatCents(previewPrice), style: tt.titleSmall),
                          if (_tag.text.trim().isNotEmpty) ...[const SizedBox(width: 8), QsrBadge(_tag.text.trim(), tone: QsrTone.gold)],
                        ]),
                      ]),
                    ),
                  ]),
                ),
                const SizedBox(height: 20),

                // ---- photo
                Text('Photo', style: tt.titleSmall),
                const SizedBox(height: 6),
                Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
                  FilledButton.tonalIcon(
                    onPressed: _uploading ? null : () => _pick(ImageSource.gallery),
                    icon: const Icon(Icons.photo_library_outlined),
                    label: Text(_imageUrl == null ? 'Choose photo' : 'Change photo'),
                  ),
                  if (!kIsWeb)
                    OutlinedButton.icon(
                      onPressed: _uploading ? null : () => _pick(ImageSource.camera),
                      icon: const Icon(Icons.photo_camera_outlined),
                      label: const Text('Take photo'),
                    ),
                  if (_imageUrl != null)
                    TextButton(onPressed: _uploading ? null : () => setState(() { _imageUrl = null; _dirty = true; }), child: const Text('Remove photo')),
                  if (_uploading) const SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2)),
                ]),
                const SizedBox(height: 4),
                Text('JPG, PNG or WebP. A square, well-lit photo looks best. Large photos are shrunk before upload.', style: tt.bodySmall),
                const SizedBox(height: 12),
                Text(_imageUrl == null ? 'Picture to show (no photo yet)' : 'Picture if the photo can\'t load', style: tt.titleSmall),
                const SizedBox(height: 6),
                Wrap(spacing: 8, runSpacing: 8, children: [
                  for (final k in kArtKeys)
                    ChoiceChip(
                      selected: _art == k,
                      onSelected: (_) => setState(() { _art = k; _dirty = true; }),
                      avatar: FoodArt(k, size: 22),
                      label: Text(kArtLabels[k]!),
                    ),
                ]),
                const SizedBox(height: 20),

                // ---- basics
                TextFormField(
                  controller: _name,
                  maxLength: 60,
                  textCapitalization: TextCapitalization.words,
                  decoration: const InputDecoration(labelText: 'Name *', hintText: 'Classic Cheeseburger'),
                  validator: (v) => (v ?? '').trim().length < 2 ? 'Give the item a name (at least 2 characters)' : null,
                  onChanged: (_) => setState(() {}),
                ),
                const SizedBox(height: 8),
                TextFormField(
                  controller: _desc,
                  maxLength: 300,
                  minLines: 3,
                  maxLines: 6,
                  textCapitalization: TextCapitalization.sentences,
                  decoration: const InputDecoration(
                    labelText: 'Description *',
                    hintText: 'What\'s in it and how it\'s made. Customers read this before ordering.',
                    alignLabelWithHint: true,
                  ),
                  validator: (v) => (v ?? '').trim().length < 10 ? 'Describe the item (at least 10 characters)' : null,
                  onChanged: (_) => setState(() {}),
                ),
                const SizedBox(height: 8),
                Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Expanded(
                    child: DropdownButtonFormField<String>(
                      initialValue: _cats.any((c) => c['id'] == _category) ? _category : null,
                      isExpanded: true,
                      decoration: const InputDecoration(labelText: 'Category *'),
                      items: [for (final c in _cats) DropdownMenuItem(value: c['id'] as String, child: Text(c['name'] as String))],
                      onChanged: (v) => setState(() { _category = v; _dirty = true; }),
                      validator: (v) => v == null ? 'Pick a category' : null,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: TextButton.icon(
                      onPressed: () async {
                        final id = await editCategory(context, ref);
                        if (id == null) return;
                        await _reloadSetup();
                        if (mounted) setState(() { _category = id; _dirty = true; });
                      },
                      icon: const Icon(Icons.add),
                      label: const Text('New'),
                    ),
                  ),
                ]),
                const SizedBox(height: 12),
                Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Expanded(
                    child: TextFormField(
                      controller: _price,
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      decoration: const InputDecoration(labelText: 'Price *', prefixText: '\$ '),
                      validator: (v) {
                        final c = parseCents(v ?? '');
                        if (c == null) return 'Enter a price like 8.99';
                        if (c > 100000) return 'Up to \$1000';
                        return null;
                      },
                      onChanged: (_) => setState(() {}),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: TextFormField(
                      controller: _cal,
                      keyboardType: TextInputType.number,
                      inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(4)],
                      decoration: const InputDecoration(labelText: 'Calories', suffixText: 'cal'),
                    ),
                  ),
                ]),
                const SizedBox(height: 8),
                TextFormField(
                  controller: _tag,
                  maxLength: 20,
                  decoration: const InputDecoration(labelText: 'Label (optional)', hintText: 'New, Popular, Limited time…'),
                  validator: (v) => RegExp(r'guaranteed|best in|cheapest|#1|lowest price', caseSensitive: false).hasMatch(v ?? '')
                      ? 'Claims like "#1" or "cheapest" aren\'t allowed'
                      : null,
                  onChanged: (_) => setState(() {}),
                ),
                const SizedBox(height: 16),

                // ---- allergens & diet
                Text('Allergens', style: tt.titleSmall),
                Text('Tick every allergen in this item. Customers with allergies filter the menu by these, so be complete.', style: tt.bodySmall),
                const SizedBox(height: 6),
                Wrap(spacing: 8, runSpacing: 4, children: [
                  for (final a in kAllergens)
                    FilterChip(
                      label: Text(a),
                      selected: _allergens.contains(a),
                      onSelected: (v) => setState(() { v ? _allergens.add(a) : _allergens.remove(a); _dirty = true; }),
                    ),
                ]),
                if (_allergens.isEmpty) Padding(padding: const EdgeInsets.only(top: 4), child: Text('None ticked: the item is shown as free of these 9 allergens.', style: tt.bodySmall?.copyWith(color: t.muted))),
                const SizedBox(height: 16),
                Text('Diet marks', style: tt.titleSmall),
                const SizedBox(height: 6),
                Wrap(spacing: 8, runSpacing: 4, children: [
                  for (final (k, label) in [('v', 'Vegetarian'), ('vg', 'Vegan'), ('ch', 'Contains chicken')])
                    FilterChip(
                      avatar: DietMark(k, size: 18),
                      label: Text(label),
                      selected: _diet.contains(k),
                      onSelected: (v) => setState(() {
                        _dirty = true;
                        if (!v) {
                          _diet.remove(k);
                          if (k == 'v') _diet.remove('vg'); // vegan is always vegetarian
                          return;
                        }
                        _diet.add(k);
                        if (k == 'vg') _diet.add('v');
                        if (k == 'ch') _diet.removeAll(['v', 'vg']);
                        if (k == 'v' || k == 'vg') _diet.remove('ch');
                      }),
                    ),
                ]),
                const SizedBox(height: 16),
                Text('Spice', style: tt.titleSmall),
                const SizedBox(height: 6),
                SegmentedButton<int>(
                  segments: const [
                    ButtonSegment(value: 0, label: Text('None')),
                    ButtonSegment(value: 1, label: Text('Mild')),
                    ButtonSegment(value: 2, label: Text('Medium')),
                    ButtonSegment(value: 3, label: Text('Hot')),
                  ],
                  selected: {_spice},
                  onSelectionChanged: (v) => setState(() { _spice = v.first; _dirty = true; }),
                ),
                const SizedBox(height: 16),
                Text('Kitchen effort: ${const ['', 'very quick', 'quick', 'average', 'slow', 'very slow'][_prep]}', style: tt.titleSmall),
                Text('Used to pace orders when the kitchen is busy.', style: tt.bodySmall),
                Slider(
                  value: _prep.toDouble(),
                  min: 1,
                  max: 5,
                  divisions: 4,
                  label: '$_prep',
                  onChanged: (v) => setState(() { _prep = v.round(); _dirty = true; }),
                ),
                const SizedBox(height: 8),

                // ---- options
                Row(children: [
                  Expanded(child: Text('Options customers choose', style: tt.titleSmall)),
                  TextButton.icon(
                    onPressed: () async {
                      final id = await Navigator.of(context).push<String>(MaterialPageRoute(builder: (_) => const OptionGroupEditor()));
                      await _reloadSetup();
                      if (id != null && mounted) setState(() { _groups.add(id); _dirty = true; });
                    },
                    icon: const Icon(Icons.add),
                    label: const Text('New group'),
                  ),
                ]),
                if (_optionGroups.isEmpty) Text('No option groups yet. Add one for sizes, sauces or extras.', style: tt.bodySmall),
                for (final g in _optionGroups)
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.leading,
                    value: _groups.contains(g['id']),
                    onChanged: (v) => setState(() {
                      _dirty = true;
                      v == true ? _groups.add(g['id'] as String) : _groups.remove(g['id']);
                    }),
                    title: Text(g['name'] as String),
                    subtitle: Text('${optionRule(asInt(g['min']), asInt(g['max']))} · ${asJsonList(g['options']).map((o) => o['name']).join(', ')}',
                        maxLines: 1, overflow: TextOverflow.ellipsis),
                  ),
                if (_groups.length > 10) Text('An item can have at most 10 option groups.', style: tt.bodySmall?.copyWith(color: t.chili)),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}

// ============================================================================================
// Option group editor
// ============================================================================================
class OptionGroupEditor extends ConsumerStatefulWidget {
  const OptionGroupEditor({super.key, this.group});
  final Json? group;

  @override
  ConsumerState<OptionGroupEditor> createState() => _OptionGroupEditorState();
}

class _Opt {
  _Opt({this.id, String name = '', int cents = 0, this.isDefault = false})
      : name = TextEditingController(text: name),
        price = TextEditingController(text: cents == 0 ? '' : (cents / 100).toStringAsFixed(2));
  final String? id;
  final TextEditingController name, price;
  bool isDefault;
}

class _OptionGroupEditorState extends ConsumerState<OptionGroupEditor> {
  final _form = GlobalKey<FormState>();
  late final _name = TextEditingController(text: widget.group?['name'] as String? ?? '');
  late bool _required = asInt(widget.group?['min']) >= 1;
  late bool _many = asInt(widget.group?['max'] ?? 1) > 1;
  late int _upTo = asInt(widget.group?['max'] ?? 2).clamp(2, 20);
  late final List<_Opt> _opts = widget.group == null
      ? [_Opt(), _Opt()]
      : [
          for (final o in asJsonList(widget.group!['options']))
            _Opt(id: o['id'] as String?, name: o['name'] as String, cents: asInt(o['price_cents']), isDefault: o['is_default'] == true),
        ];
  bool _saving = false;

  @override
  void dispose() {
    _name.dispose();
    for (final o in _opts) {
      o.name.dispose();
      o.price.dispose();
    }
    super.dispose();
  }

  int get _max => _many ? _upTo.clamp(2, _opts.length < 2 ? 2 : _opts.length) : 1;

  Future<void> _save() async {
    if (!_form.currentState!.validate()) return;
    final names = _opts.map((o) => o.name.text.trim().toLowerCase()).toList();
    if (names.toSet().length != names.length) return snack(context, 'Two options have the same name.');
    if (_many && _opts.length < 2) return snack(context, 'Add at least 2 options, or switch to "Pick one".');
    final defaults = _opts.where((o) => o.isDefault).length;
    if (defaults > _max) return snack(context, 'Pre-select at most $_max option${_max == 1 ? '' : 's'}.');
    setState(() => _saving = true);
    final ctx = ref.read(storeContextProvider)!;
    final r = await act(
      context,
      () => ref.read(opApiProvider).saveOptionGroup(ctx.storeId, {
        if (widget.group != null) 'id': widget.group!['id'],
        'name': _name.text.trim(),
        'min': _required ? 1 : 0,
        'max': _max,
        'options': [
          for (final o in _opts)
            {if (o.id != null) 'id': o.id, 'name': o.name.text.trim(), 'price_cents': parseCents(o.price.text.isEmpty ? '0' : o.price.text) ?? 0, 'is_default': o.isDefault},
        ],
      }),
      done: 'Option group saved.',
    );
    if (mounted) setState(() => _saving = false);
    if (r == null || !mounted) return;
    refreshMenu(ref);
    Navigator.of(context).pop(r['id'] as String?);
  }

  Future<void> _delete() async {
    if (!await confirm(context, 'Delete "${widget.group!['name']}"?', 'Only possible when no item uses it.')) return;
    if (!mounted) return;
    final ctx = ref.read(storeContextProvider)!;
    final r = await act(context, () => ref.read(opApiProvider).removeOptionGroup(ctx.storeId, widget.group!['id'] as String), done: 'Option group deleted.');
    if (r == null || !mounted) return;
    refreshMenu(ref);
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final tt = Theme.of(context).textTheme;
    return Scaffold(
      appBar: AppBar(
        title: PcdTitle(widget.group == null ? 'New option group' : 'Edit option group'),
        actions: [if (widget.group != null) IconButton(tooltip: 'Delete', onPressed: _delete, icon: const Icon(Icons.delete_outline))],
      ),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
          child: FilledButton(onPressed: _saving ? null : _save, child: const Text('Save')),
        ),
      ),
      body: Form(
        key: _form,
        autovalidateMode: AutovalidateMode.onUserInteraction,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 640),
            child: ListView(padding: const EdgeInsets.all(16), children: [
              TextFormField(
                controller: _name,
                maxLength: 40,
                textCapitalization: TextCapitalization.words,
                decoration: const InputDecoration(labelText: 'Group name *', hintText: 'Size, Sauce, Extras…'),
                validator: (v) => (v ?? '').trim().length < 2 ? 'At least 2 characters' : null,
              ),
              const SizedBox(height: 8),
              SegmentedButton<bool>(
                segments: const [ButtonSegment(value: false, label: Text('Pick one')), ButtonSegment(value: true, label: Text('Pick several'))],
                selected: {_many},
                onSelectionChanged: (v) => setState(() => _many = v.first),
              ),
              if (_many)
                Row(children: [
                  Text('Up to', style: tt.bodyLarge),
                  IconButton(onPressed: _upTo > 2 ? () => setState(() => _upTo--) : null, icon: const Icon(Icons.remove_circle_outline), tooltip: 'Fewer'),
                  Text('$_max', style: tt.titleMedium),
                  IconButton(onPressed: _upTo < _opts.length ? () => setState(() => _upTo++) : null, icon: const Icon(Icons.add_circle_outline), tooltip: 'More'),
                ]),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                value: _required,
                onChanged: (v) => setState(() => _required = v),
                title: const Text('Required'),
                subtitle: Text(_required ? 'Customers must choose before adding to the bag.' : 'Customers can skip this.'),
              ),
              Text(optionRule(_required ? 1 : 0, _max), style: tt.labelLarge),
              const SizedBox(height: 16),
              Text('Options', style: tt.titleSmall),
              const SizedBox(height: 6),
              for (var i = 0; i < _opts.length; i++)
                Padding(
                  key: ObjectKey(_opts[i]),
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Expanded(
                      flex: 3,
                      child: TextFormField(
                        controller: _opts[i].name,
                        maxLength: 40,
                        textCapitalization: TextCapitalization.sentences,
                        decoration: InputDecoration(labelText: 'Option ${i + 1}', counterText: '', isDense: true),
                        validator: (v) => (v ?? '').trim().isEmpty ? 'Name it' : null,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      flex: 2,
                      child: TextFormField(
                        controller: _opts[i].price,
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        decoration: const InputDecoration(labelText: 'Extra', prefixText: '+\$', isDense: true, hintText: '0.00'),
                        validator: (v) {
                          if ((v ?? '').trim().isEmpty) return null;
                          final c = parseCents(v!);
                          return c == null || c > 10000 ? '0 to 100' : null;
                        },
                      ),
                    ),
                    Tooltip(
                      message: 'Selected by default',
                      child: Checkbox(value: _opts[i].isDefault, onChanged: (v) => setState(() => _opts[i].isDefault = v == true)),
                    ),
                    IconButton(
                      tooltip: 'Remove option',
                      onPressed: _opts.length <= 1
                          ? null
                          : () {
                              final o = _opts.removeAt(i);
                              setState(() {});
                              WidgetsBinding.instance.addPostFrameCallback((_) {
                                o.name.dispose();
                                o.price.dispose();
                              });
                            },
                      icon: const Icon(Icons.close),
                    ),
                  ]),
                ),
              Text('Tick the box to pre-select an option (for example the regular size).', style: tt.bodySmall),
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerLeft,
                child: OutlinedButton.icon(
                  onPressed: _opts.length >= 20 ? null : () => setState(() => _opts.add(_Opt())),
                  icon: const Icon(Icons.add),
                  label: const Text('Add option'),
                ),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}
