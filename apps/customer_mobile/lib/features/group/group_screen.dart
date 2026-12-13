import 'dart:async';

import 'package:api_contracts/api_contracts.dart';
import 'package:design_tokens_kit/design_tokens_kit.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:toast_modifier_engine/toast_modifier_engine.dart';

import '../../state/providers.dart';
import '../../widgets/common.dart';

/// Group ordering: host shares a PIP-xxxx code, everyone adds their own items, host pays.
/// Each participant's bag is the app's normal bag; "Send my items" pushes it to the group.
class GroupScreen extends ConsumerStatefulWidget {
  const GroupScreen({super.key, this.joinCode});
  final String? joinCode;
  @override
  ConsumerState<GroupScreen> createState() => _GroupScreenState();
}

class _GroupScreenState extends ConsumerState<GroupScreen> {
  late final _code = TextEditingController(text: widget.joinCode ?? '');
  final _name = TextEditingController();
  Json? _group;
  Timer? _poll;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    final s = ref.read(sessionProvider);
    _name.text = s.guestName ?? '';
    final p = ref.read(profileProvider).value;
    if (p != null) _name.text = p['first_name'] as String? ?? '';
    if (ref.read(groupProvider) != null) _refresh();
    _poll = Timer.periodic(const Duration(seconds: 6), (_) {
      if (ref.read(groupProvider) != null) _refresh();
    });
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  Future<void> _refresh() async {
    final g = ref.read(groupProvider);
    if (g == null) return;
    try {
      final r = await ref.read(apiProvider).group(g.code, g.token);
      if (mounted) setState(() => _group = r);
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  Future<void> _run(Future<void> Function() f) async {
    setState(() => _busy = true);
    try {
      await f();
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final g = ref.watch(groupProvider);
    return Scaffold(
      appBar: AppBar(title: const Text('Group order')),
      body: g == null ? _start(context) : (_group == null ? const LoadingPip() : _room(context, g, _group!)),
    );
  }

  Widget _start(BuildContext context) {
    final tt = Theme.of(context).textTheme;
    final hasIdentity = ref.watch(hasIdentityProvider);
    return ListView(padding: const EdgeInsets.all(16), children: [
      const PipSays(text: 'Feeding the crew? Start a group, share the code, and everyone picks their own food. The host pays once.', size: 64),
      const SizedBox(height: 16),
      TextField(controller: _name, decoration: const InputDecoration(labelText: 'Your name')),
      const SizedBox(height: 20),
      Text('Host a group', style: tt.titleMedium),
      const SizedBox(height: 8),
      QsrPrimaryButton(
        label: 'Start a group order',
        icon: Icons.groups_2,
        busy: _busy,
        onPressed: () {
          if (!hasIdentity) {
            context.push('/guest?next=/group');
            return;
          }
          _run(() async {
            final boot = await ref.read(bootProvider.future);
            final storeId = ref.read(sessionProvider).storeId ?? boot.storeId!;
            final r = await ref.read(apiProvider).createGroup(storeId: storeId, hostName: _name.text.trim(), guestToken: ref.read(sessionProvider).guestToken);
            ref.read(groupProvider.notifier).set(GroupSession(code: r['code'] as String, token: r['participant_token'] as String, groupId: r['group_order_id'] as String, isHost: true));
            await _refresh();
          });
        },
      ),
      const SizedBox(height: 24),
      Text('Join with a code', style: tt.titleMedium),
      const SizedBox(height: 8),
      TextField(controller: _code, decoration: const InputDecoration(labelText: 'Group code', hintText: 'PIP-1234'), textCapitalization: TextCapitalization.characters),
      const SizedBox(height: 8),
      OutlinedButton(
        onPressed: _busy
            ? null
            : () => _run(() async {
                  if (_name.text.trim().isEmpty) throw QsrApiException('Enter your name first.');
                  final r = await ref.read(apiProvider).joinGroup(_code.text, _name.text.trim());
                  ref.read(groupProvider.notifier).set(GroupSession(code: r['code'] as String, token: r['participant_token'] as String, groupId: r['group_order_id'] as String, isHost: false));
                  if (r['store_id'] != null) ref.read(sessionProvider.notifier).setStore(r['store_id'] as String);
                  await _refresh();
                }),
        child: const Text('Join group'),
      ),
    ]);
  }

  Widget _room(BuildContext context, GroupSession g, Json group) {
    final t = context.qsr;
    final tt = Theme.of(context).textTheme;
    final cart = ref.watch(cartProvider);
    final status = group['status'] as String;
    final participants = asJsonList(group['participants']);
    final me = participants.where((p) => p['id'] == group['me']).firstOrNull;
    final submitted = group['submitted_order_id'] as String?;
    return RefreshIndicator(
      onRefresh: _refresh,
      child: ListView(padding: const EdgeInsets.all(16), children: [
        QsrCard(
          color: t.plum,
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('${group['host_name']}\'s group', style: tt.titleMedium?.copyWith(color: t.onPlum)),
            const SizedBox(height: 6),
            Row(children: [
              Expanded(child: SelectableText(g.code, style: tt.headlineMedium?.copyWith(color: t.onPlum, letterSpacing: 2))),
              IconButton(
                tooltip: 'Copy group code',
                color: t.onPlum,
                icon: const Icon(Icons.copy),
                onPressed: () {
                  Clipboard.setData(ClipboardData(text: g.code));
                  showSnack(context, 'Code copied. Share it with your group.');
                },
              ),
            ]),
            Text(status == 'OPEN' ? 'Open: friends can join and add items' : (status == 'LOCKED' ? 'Locked by the host' : status), style: tt.bodySmall?.copyWith(color: t.onPlum)),
          ]),
        ),
        const SizedBox(height: 16),
        if (submitted != null)
          QsrCard(
            color: t.success,
            onTap: () => context.push('/order/$submitted'),
            child: Text('The host placed the order! Tap to track it.', style: tt.titleSmall?.copyWith(color: t.onSuccess)),
          ),
        QsrSectionTitle('People (${participants.length})'),
        for (final p in participants)
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: Icon(p['is_done'] == true ? Icons.check_circle : Icons.hourglass_top, color: p['is_done'] == true ? t.success : t.muted),
            title: Text('${p['name']}${p['id'] == group['me'] ? ' (you)' : ''}'),
            subtitle: Text('${asJsonList(p['items']).fold<int>(0, (a, i) => a + asInt(i['quantity'], 1))} items · ${p['is_done'] == true ? 'done' : 'still choosing'}'),
            trailing: Text(formatCents(asInt(p['subtotal_cents']))),
          ),
        const Divider(),
        MoneyRow('Group subtotal', asInt(group['total_cents']), bold: true),
        const SizedBox(height: 16),
        if (status == 'OPEN' && submitted == null) ...[
          Text('Your items: ${cart.count} in your bag', style: tt.titleSmall),
          const SizedBox(height: 8),
          Row(children: [
            Expanded(child: OutlinedButton(onPressed: () => context.go('/menu'), child: const Text('Add from menu'))),
            const SizedBox(width: 8),
            Expanded(
              child: FilledButton(
                onPressed: _busy || cart.isEmpty
                    ? null
                    : () => _run(() async {
                          final r = await ref.read(apiProvider).setGroupItems(g.code, g.token, [for (final l in cart.lines) l.toPayload()], done: true);
                          setState(() => _group = r);
                          if (!g.isHost) ref.read(cartProvider.notifier).clear();
                          if (mounted) showSnack(this.context, 'Your items are in the group.');
                        }),
                child: Text(me?['is_done'] == true ? 'Update my items' : 'Send my items'),
              ),
            ),
          ]),
        ],
        if (g.isHost && submitted == null) ...[
          const SizedBox(height: 20),
          QsrPrimaryButton(
            label: status == 'OPEN' ? 'Lock group & check out' : 'Check out',
            busy: _busy,
            onPressed: () => _run(() async {
              final r = status == 'OPEN' ? await ref.read(apiProvider).lockGroup(g.code, g.token) : group;
              final boot = await ref.read(bootProvider.future);
              // Host's bag becomes everyone's items merged.
              final lines = <CartLine>[];
              for (final p in asJsonList(r['participants'])) {
                for (final it in asJsonList(p['items'])) {
                  final item = boot.item(it['catalog_item_id'] as String);
                  if (item == null) continue;
                  final sels = [for (final s in (it['selections'] as List? ?? const [])) Selection.fromJson(asJson(s))];
                  final ev = boot.engine.evaluate(item.modifierGroupIds, sels);
                  lines.add(CartLine(
                    id: '${p['id']}-${lines.length}',
                    itemId: item.id,
                    quantity: asInt(it['quantity'], 1),
                    selections: sels,
                    summary: [p['name'], if (ev.summary.isNotEmpty) ev.summary].join(' · '),
                    unitCents: item.priceCents + (ev.isValid ? ev.totalCents : 0),
                    note: it['special_instructions'] as String?,
                  ));
                }
              }
              final cartCtl = ref.read(cartProvider.notifier);
              cartCtl.replaceLines(lines);
              cartCtl.setGroup(g.groupId);
              if (mounted) this.context.push('/bag');
            }),
          ),
          if (status == 'LOCKED')
            TextButton(
              onPressed: () => _run(() async {
                final r = await ref.read(apiProvider).lockGroup(g.code, g.token, lock: false);
                if (mounted) setState(() => _group = r);
              }),
              child: const Text('Reopen the group'),
            ),
        ],
        const SizedBox(height: 12),
        TextButton(
          onPressed: () {
            ref.read(groupProvider.notifier).set(null);
            ref.read(cartProvider.notifier).setGroup(null);
            setState(() => _group = null);
          },
          child: Text(g.isHost ? 'Close this group' : 'Leave group'),
        ),
      ]),
    );
  }
}
