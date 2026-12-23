// Connections: Toast (menu, offers and prices in; orders out), card payments
// (the payment service; Toast's own checkout is parked until Toast opens it to us), OpenTable (tables in, bookings out, sync every 2–4 minutes) and Nexora Guest 360
// (guests, visits, orders and points out). Keys go into the server's vault and are never shown
// again; only the last four characters are displayed.
import 'package:api_contracts/api_contracts.dart';
import 'package:design_tokens_kit/design_tokens_kit.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../pcd.dart';
import '../../state.dart';
import '../../widgets.dart';
import 'cover_editor.dart';
import 'kit.dart';

final _intProvider = FutureProvider.autoDispose<Json>((ref) {
  final ctx = ref.watch(storeContextProvider)!;
  return ref.read(opApiProvider).integrations(ctx.brandId);
});

class _Provider {
  const _Provider(this.code, this.name, this.what, this.perStore, this.secrets, this.settings);
  final String code, name, what;
  final bool perStore;
  final List<(String, String)> secrets;
  final Map<String, Object> settings; // key → default
}

const _providers = [
  _Provider('TOAST', 'Toast POS', 'Reads the menu, prices, modifiers and discounts. Sends every app order to the kitchen through Toast.', true,
      [('client_id', 'Client ID'), ('client_secret', 'Client secret'), ('webhook_secret', 'Webhook secret')],
      {'restaurant_guid': '', 'api_host': 'https://ws-api.toasttab.com', 'oauth_url': '', 'menu_sync_minutes': 15, 'import_discounts': true, 'app_discount_guid': '', 'other_payment_guid': ''}),
  _Provider('PAYMENTS', 'Card payments', 'Guests pay by card, Apple Pay or Google Pay on a secure page. The money goes to the restaurant\'s own bank. Orders and deposits go ahead only after the payment is confirmed.', true,
      [('access_key', 'Access key'), ('signing_secret', 'Signing secret')], {'session_minutes': 15, 'price_check': true}),
  _Provider('TOAST_CHECKOUT', 'Toast checkout (parked)', 'Used only where Card payments is off. Keep it on Test until Toast opens its checkout to us.', false,
      [('client_id', 'Client ID'), ('client_secret', 'Client secret'), ('webhook_secret', 'Webhook secret')],
      {'session_minutes': 15, 'checkout_attaches_payment': true}),
  _Provider('OPENTABLE', 'OpenTable', 'Shows open tables, books, changes and cancels on OpenTable, and pulls OpenTable changes into the app every few minutes.', true,
      [('client_id', 'Client ID'), ('client_secret', 'Client secret')],
      {'rid': '', 'slot_minutes': 15, 'lead_minutes': 60, 'last_seating_before_close': 60}),
  _Provider('NEXORA', 'Nexora Guest 360', 'Sends guests, reservations, orders and points to the guest card in Nexora.', false,
      [('api_token', 'API token')],
      {'base_url': 'https://', 'source': 'pcd-app', 'default_location_id': ''}),
];

const _modes = {'OFF': 'Off', 'SIMULATED': 'Test (no real calls)', 'SANDBOX': 'Sandbox', 'PRODUCTION': 'Live'};

/// Card payments have no "no real calls" mode: while they are off, the Toast checkout's test mode is used.
Map<String, String> _modesFor(String code) => code == 'PAYMENTS' ? const {'OFF': 'Off', 'SANDBOX': 'Sandbox (test cards)', 'PRODUCTION': 'Live (real money)'} : _modes;

class IntegrationsStudio extends ConsumerWidget {
  const IntegrationsStudio({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) => Scaffold(
        appBar: AppBar(title: const PcdTitle('Connections', sub: 'Toast, card payments, OpenTable, Guest 360'), actions: [
          IconButton(tooltip: 'Refresh', onPressed: () => ref.invalidate(_intProvider), icon: const Icon(Icons.refresh)),
        ]),
        body: asyncBody(ref.watch(_intProvider), (d) => _Body(d: d), retry: () => ref.invalidate(_intProvider)),
      );
}

class _Body extends ConsumerWidget {
  const _Body({required this.d});
  final Json d;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.qsr;
    final conns = asJsonList(d['connections']);
    final stores = asJsonList(d['stores']);
    final runs = asJsonList(d['runs']);
    final g = asJson(d['guest360']);
    final can = d['can_edit'] == true;
    Json? conn(String p, String? store) => conns.where((c) => c['provider'] == p && c['store_id'] == store).firstOrNull;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 820),
        child: ListView(padding: const EdgeInsets.fromLTRB(16, 4, 16, 40), children: [
          if (d['functions_ready'] != true)
            QsrCard(
              color: t.blush,
              child: Text('Live connections need the server functions deployed (tools/deploy_functions.ps1). Test mode works without them.', style: ts(13, c: t.ink)),
            ),
          for (final p in _providers) ...[
            SectionTitle(p.name),
            Text(p.what, style: Theme.of(context).textTheme.bodySmall),
            const SizedBox(height: 8),
            _ConnCard(p: p, store: null, storeName: p.perStore ? 'All locations (defaults)' : 'Brand', c: conn(p.code, null), can: can, stores: stores),
            if (p.perStore)
              for (final s in stores) _ConnCard(p: p, store: '${s['id']}', storeName: '${s['name']}', c: conn(p.code, '${s['id']}'), can: can, inherit: conn(p.code, null), stores: stores),
            if (p.code == 'NEXORA')
              QsrCard(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('Guest 360 queue', style: ts(14, w: w6, c: t.ink)),
                  const SizedBox(height: 4),
                  Text('${g['sent'] ?? 0} sent · ${g['pending'] ?? 0} waiting · ${g['failed'] ?? 0} failed · ${g['skipped'] ?? 0} skipped'
                      '${g['last_sent_at'] != null ? ' · last ${ago(DateTime.tryParse('${g['last_sent_at']}'))}' : ''}'),
                  const SizedBox(height: 8),
                  Wrap(spacing: 8, children: [
                    OutlinedButton(onPressed: () async {
                      final ctx = ref.read(storeContextProvider)!;
                      await act(context, () => ref.read(opApiProvider).guest360PushNow(ctx.brandId), done: 'Sent what was waiting.');
                      ref.invalidate(_intProvider);
                    }, child: const Text('Send now')),
                    if (can)
                      OutlinedButton(onPressed: () async {
                        final ctx = ref.read(storeContextProvider)!;
                        final r = await act(context, () => ref.read(opApiProvider).guest360Backfill(ctx.brandId));
                        if (r != null && context.mounted) snack(context, '${r['queued']} records queued for Guest 360.');
                        ref.invalidate(_intProvider);
                      }, child: const Text('Send everything again')),
                  ]),
                ]),
              ),
          ],
          const SectionTitle('Recent activity'),
          if (runs.isEmpty) const Text('Nothing yet.'),
          for (final r in runs.take(40))
            ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: Icon(r['ok'] == true ? Icons.check_circle_outline : Icons.error_outline, color: r['ok'] == true ? t.success : t.chili, size: 20),
              title: Text('${r['provider']} · ${r['kind']} · ${r['summary'] ?? ''}', maxLines: 2, overflow: TextOverflow.ellipsis),
              subtitle: Text('${stores.where((s) => s['id'] == r['store_id']).firstOrNull?['name'] ?? 'Brand'} · ${_modes[r['mode']] ?? r['mode']} · ${ago(DateTime.tryParse('${r['created_at']}'))}'),
            ),
        ]),
      ),
    );
  }
}

class _ConnCard extends ConsumerStatefulWidget {
  const _ConnCard({required this.p, required this.store, required this.storeName, required this.c, required this.can, this.inherit, this.stores = const []});
  final _Provider p;
  final List<Json> stores;
  final String? store;
  final String storeName;
  final Json? c, inherit;
  final bool can;
  @override
  ConsumerState<_ConnCard> createState() => _ConnCardState();
}

class _ConnCardState extends ConsumerState<_ConnCard> {
  bool get _switchOnly => widget.p.code == 'PAYMENTS' && widget.store != null;
  late Json settings = {
    // a restaurant's own card payment row only switches it on or off; the rest comes from the row above it
    if (!_switchOnly) ...widget.p.settings.map((k, v) => MapEntry(k, v)),
    if (widget.store != null && widget.p.code == 'TOAST') 'restaurant_guid': '',
    ...asJson(widget.c?['settings']),
  };
  late String mode = '${widget.c?['mode'] ?? (widget.store != null ? 'INHERIT' : widget.p.code == 'PAYMENTS' ? 'OFF' : 'SIMULATED')}';
  late int interval = asInt(widget.c?['sync_interval_minutes'], 3);
  bool dirty = false;

  /// What stops a save: bad cover rules / events (OpenTable) or menu filters (Toast).
  List<String> get _errors => switch (widget.p.code) {
        'OPENTABLE' => coverSettingsErrors(settings),
        'TOAST' => menuFilterErrors(settings),
        _ => const [],
      };

  Future<void> _save() async {
    if (_errors.isNotEmpty) return;
    final ctx = ref.read(storeContextProvider)!;
    final r = await act(context, () => ref.read(opApiProvider).saveIntegration(ctx.brandId, widget.store, widget.p.code, mode: mode == 'INHERIT' ? '${widget.inherit?['mode'] ?? (widget.p.code == 'PAYMENTS' ? 'OFF' : 'SIMULATED')}' : mode, settings: settings, interval: widget.p.code == 'OPENTABLE' ? interval : null),
        done: 'Saved.');
    if (r != null) {
      setState(() => dirty = false);
      ref.invalidate(_intProvider);
    }
  }

  Future<void> _secret(String key, String label) async {
    final ctx = ref.read(storeContextProvider)!;
    final ctl = TextEditingController();
    final v = await showDialog<String>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('${widget.p.name}: $label'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(controller: ctl, obscureText: true, autocorrect: false, enableSuggestions: false, decoration: InputDecoration(labelText: label)),
          const SizedBox(height: 8),
          Text('Stored in the server vault. It is never shown again; leave empty and save to remove it.', style: Theme.of(c).textTheme.bodySmall),
        ]),
        actions: [TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')), FilledButton(onPressed: () => Navigator.pop(c, ctl.text), child: const Text('Save'))],
      ),
    );
    ctl.dispose();
    if (v == null || !mounted) return;
    await act(context, () => ref.read(opApiProvider).setIntegrationSecret(ctx.brandId, widget.store, widget.p.code, key, v.trim()), done: v.trim().isEmpty ? 'Removed.' : 'Saved to the vault.');
    ref.invalidate(_intProvider);
  }

  @override
  Widget build(BuildContext context) {
    final t = context.qsr;
    final c = widget.c;
    final secrets = asJson(c?['secrets']);
    final status = '${c?['status'] ?? (widget.store != null ? 'Uses the defaults above' : 'Not set up')}';
    final ok = (c ?? widget.inherit)?['status'] == 'CONNECTED';
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: ExpansionTile(
        shape: const Border(),
        leading: Icon(ok ? Icons.link : Icons.link_off, color: ok ? t.success : t.muted),
        title: Text(widget.storeName, style: ts(14, w: w6, c: t.ink)),
        subtitle: Text([
          _modes[c?['mode']] ?? (widget.store != null ? 'Same as all locations' : 'Off'),
          status.replaceAll('_', ' ').toLowerCase(),
          if (c?['last_sync_at'] != null) 'synced ${ago(DateTime.tryParse('${c!['last_sync_at']}'))}',
          if ((c?['last_error'] ?? '') != '') '${c!['last_error']}',
        ].join(' · '), maxLines: 2, overflow: TextOverflow.ellipsis),
        childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
        children: [
          AbsorbPointer(
            absorbing: !widget.can,
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Pick<String>(
                label: 'Mode',
                value: mode,
                items: {if (widget.store != null) 'INHERIT': 'Same as all locations', ..._modesFor(widget.p.code)},
                onChanged: (v) => setState(() {
                  mode = v;
                  dirty = true;
                }),
              ),
              if (widget.p.code == 'OPENTABLE')
                Pick<int>(
                  label: 'Sync with OpenTable every',
                  value: interval,
                  items: const {2: '2 minutes', 3: '3 minutes', 4: '4 minutes'},
                  onChanged: (v) => setState(() {
                    interval = v;
                    dirty = true;
                  }),
                ),
              JsonFields(
                data: settings,
                skip: const {'locations', 'restaurants', ...coverKeys, ...menuFilterKeys},
                order: const ['base_url', 'source', 'default_location_id'],
                touch: () => setState(() => dirty = true),
                labels: const {
                  'restaurant_guid': 'Toast restaurant GUID',
                  'api_host': 'Toast API address',
                  'oauth_url': 'Toast sign-in address (optional)',
                  'menu_sync_minutes': 'Read the menu every (minutes)',
                  'import_discounts': 'Bring in Toast discounts as offers',
                  'app_discount_guid': 'Toast discount GUID for app offers',
                  'other_payment_guid': 'Toast "other" payment GUID for app payments',
                  'dining_options': 'Toast dining option GUIDs (pickup, delivery, dine-in)',
                  'session_minutes': 'Payment page expires after (minutes)',
                  'price_check': 'Check the total with Toast before charging the card',
                  'checkout_attaches_payment': 'Toast attaches the payment to the order',
                  'rid': 'OpenTable restaurant ID (RID)',
                  'slot_minutes': 'Time slots every (minutes)',
                  'lead_minutes': 'Book at least (minutes ahead)',
                  'last_seating_before_close': 'Last seating (minutes before close)',
                  'service_hours': 'Reservation hours by weekday (0 = Sunday): opens, closes',
                  'base_url': 'Nexora address',
                  'source': 'Source name in Nexora',
                  'default_location_id': 'Nexora store for a restaurant not listed below (optional)',
                },
              ),
              if (widget.p.code == 'OPENTABLE') CoverSettingsEditor(settings: settings, touch: () => setState(() => dirty = true)),
              if (widget.p.code == 'TOAST')
                MenuFilterEditor(settings: settings, touch: () => setState(() => dirty = true), stores: widget.store == null ? widget.stores : const []),
              if (widget.p.code == 'NEXORA') ...[
                const Kicker('Nexora store for each restaurant'),
                Text('The store ID each restaurant has in Nexora (Guest 360 → Stores). Guests, bookings and orders wait until their restaurant has one, then go by themselves.',
                    style: Theme.of(context).textTheme.bodySmall),
                const SizedBox(height: 6),
                for (final st in widget.stores)
                  Field(
                    label: '${st['name']}',
                    value: '${sub(settings, 'locations')['${st['id']}'] ?? ''}',
                    onChanged: (v) {
                      final m = sub(settings, 'locations');
                      v.trim().isEmpty ? m.remove('${st['id']}') : m['${st['id']}'] = v.trim();
                      dirty = true;
                      setState(() {});
                    },
                  ),
              ],
              if (widget.p.code == 'PAYMENTS' && !_switchOnly) ...[
                const Kicker('Payment name of each restaurant'),
                Text('From the payments page ("Name for apps"), for example prime-29. A restaurant without one can\'t take cards.', style: Theme.of(context).textTheme.bodySmall),
                const SizedBox(height: 6),
                for (final st in widget.stores)
                  Field(
                    label: '${st['name']}',
                    value: '${sub(settings, 'restaurants')['${st['id']}'] ?? ''}',
                    onChanged: (v) {
                      final m = sub(settings, 'restaurants');
                      v.trim().isEmpty ? m.remove('${st['id']}') : m['${st['id']}'] = v.trim();
                      dirty = true;
                      setState(() {});
                    },
                  ),
                const Kicker('Address for updates'),
                Text('Give this to the payments page (Apps → PCD):', style: Theme.of(context).textTheme.bodySmall),
                SelectableText('${QsrConfig.supabaseUrl}/functions/v1/pcd-pay?action=update', style: Theme.of(context).textTheme.bodySmall),
              ],
              if (!_switchOnly) const Kicker('Keys'),
              for (final (k, label) in _switchOnly ? const <(String, String)>[] : widget.p.secrets)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(label),
                  subtitle: Text(secrets[k] == null ? 'Not set' : 'Set ${secrets[k]}'),
                  trailing: TextButton(onPressed: () => _secret(k, label), child: Text(secrets[k] == null ? 'Add' : 'Replace')),
                ),
            ]),
          ),
          Wrap(spacing: 8, runSpacing: 8, children: [
            if (widget.can) FilledButton(onPressed: dirty && _errors.isEmpty ? _save : null, child: const Text('Save')),
            if (widget.store != null && widget.p.code == 'TOAST')
              OutlinedButton(onPressed: () async {
                final r = await act(context, () => ref.read(opApiProvider).syncToastMenu(widget.store!));
                if (r != null && context.mounted) snack(context, r['queued'] == true ? 'Started. Toast is sending the menu; check Recent activity in a minute.' : '${r['summary'] ?? r['message'] ?? 'Menu read from Toast.'}');
                ref.invalidate(_intProvider);
              }, child: const Text('Read menu now')),
            if (widget.store != null && widget.p.code == 'OPENTABLE')
              OutlinedButton(onPressed: () async {
                final r = await act(context, () => ref.read(opApiProvider).syncOpenTable(widget.store!));
                if (r != null && context.mounted) snack(context, r['queued'] == true ? 'Started. OpenTable is syncing; check Recent activity in a minute.' : '${r['summary'] ?? r['message'] ?? 'Synced with OpenTable.'}');
                ref.invalidate(_intProvider);
              }, child: const Text('Sync now')),
          ]),
        ],
      ),
    );
  }
}
