import 'package:api_contracts/api_contracts.dart';
import 'package:design_tokens_kit/design_tokens_kit.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../pcd.dart';
import '../state.dart';
import '../widgets.dart';
import 'menu_setup.dart' show confirm;
import 'sign_in.dart' show PcdVideoBackdrop, glassField;

const _dayNames = ['Sunday', 'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday'];

// ============================================================================================
// Team: list, invite, remove
// ============================================================================================
class TeamSection extends ConsumerWidget {
  const TeamSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tt = Theme.of(context).textTheme;
    return asyncBody(ref.watch(teamProvider), (team) {
      final members = asJsonList(team['members']);
      final canAdd = asStrings(team['can_add']);
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        SectionTitle('Team', action: canAdd.isEmpty ? null : 'Add', onAction: () => _invite(context, ref, canAdd)),
        if (canAdd.isNotEmpty) Text('Add someone, then give them the invite code. They create their account in this app with the same email.', style: tt.bodySmall),
        for (final m in members)
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Row(children: [
              Flexible(child: Text(m['name'] as String? ?? '', overflow: TextOverflow.ellipsis)),
              if (m['id'] == team['my_id']) ...[const SizedBox(width: 6), const QsrBadge('You')],
              if (m['pending'] == true) ...[
                const SizedBox(width: 6),
                QsrBadge(m['invite_expired'] == true ? 'Invite expired' : 'Invited', tone: m['invite_expired'] == true ? QsrTone.chili : QsrTone.gold),
              ],
            ]),
            subtitle: Text('${roleLabel(m['role'] as String)}${m['all_stores'] == true ? ' · all stores' : ''} · ${m['email']}'),
            trailing: m['can_remove'] == true
                ? PopupMenuButton<String>(
                    tooltip: 'More',
                    onSelected: (v) => v == 'remove'
                        ? _remove(context, ref, m)
                        : _invite(context, ref, canAdd, again: m),
                    itemBuilder: (_) => [
                      if (m['pending'] == true) const PopupMenuItem(value: 'again', child: Text('New invite code')),
                      const PopupMenuItem(value: 'remove', child: Text('Remove from team')),
                    ],
                  )
                : null,
          ),
      ]);
    }, retry: () => ref.invalidate(teamProvider));
  }

  Future<void> _invite(BuildContext context, WidgetRef ref, List<String> canAdd, {Json? again}) async {
    final name = TextEditingController(text: again?['name'] as String? ?? '');
    final email = TextEditingController(text: again?['email'] as String? ?? '');
    var role = again?['role'] as String? ?? (canAdd.contains('KITCHEN_STAFF') ? 'KITCHEN_STAFF' : canAdd.last);
    if (!canAdd.contains(role)) role = canAdd.last;
    final formKey = GlobalKey<FormState>();
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(again == null ? 'Add a team member' : 'New invite code'),
        content: Form(
          key: formKey,
          autovalidateMode: AutovalidateMode.onUserInteraction,
          child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              TextFormField(
                controller: name,
                maxLength: 60,
                textCapitalization: TextCapitalization.words,
                decoration: const InputDecoration(labelText: 'Name'),
                validator: (v) => (v ?? '').trim().length < 2 ? 'Enter their name' : null,
              ),
              TextFormField(
                controller: email,
                enabled: again == null,
                keyboardType: TextInputType.emailAddress,
                decoration: const InputDecoration(labelText: 'Email', helperText: 'They sign in with this email'),
                validator: (v) => RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch((v ?? '').trim()) ? null : 'Enter a valid email',
              ),
              const SizedBox(height: 8),
              DropdownButtonFormField<String>(
                initialValue: role,
                decoration: const InputDecoration(labelText: 'Role'),
                items: [for (final r in canAdd) DropdownMenuItem(value: r, child: Text(roleLabel(r)))],
                onChanged: (v) => role = v ?? role,
              ),
            ]),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(
            onPressed: () {
              if (formKey.currentState!.validate()) Navigator.pop(c, true);
            },
            child: const Text('Get invite code'),
          ),
        ],
      ),
    );
    if (ok != true || !context.mounted) return;
    final ctx = ref.read(storeContextProvider)!;
    final r = await act(context, () => ref.read(opApiProvider).addStaff(ctx.storeId, {'name': name.text.trim(), 'email': email.text.trim(), 'role': role}));
    ref.invalidate(teamProvider);
    ref.invalidate(adminProvider);
    if (r == null || !context.mounted) return;
    final code = r['code'] as String;
    final message = 'You\'re invited to ${ctx.brandName} (${ctx.store['name']}) as ${roleLabel(role)}.\n'
        '1. Open the restaurant app and tap "New team member? Create account".\n'
        '2. Use this email: ${r['email']}\n'
        '3. Enter invite code: $code (valid for 7 days)';
    await showDialog<void>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Invite code'),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Center(child: SelectableText(code, style: Theme.of(c).textTheme.displaySmall?.copyWith(letterSpacing: 2))),
          const SizedBox(height: 12),
          Text('Give this code to ${name.text.trim()} in person or by message. It works once, only with ${r['email']}, for 7 days. It isn\'t shown again.'),
        ]),
        actions: [
          TextButton.icon(
            onPressed: () {
              Clipboard.setData(ClipboardData(text: message));
              snack(c, 'Invite message copied.');
            },
            icon: const Icon(Icons.copy),
            label: const Text('Copy message'),
          ),
          FilledButton(onPressed: () => Navigator.pop(c), child: const Text('Done')),
        ],
      ),
    );
  }

  Future<void> _remove(BuildContext context, WidgetRef ref, Json m) async {
    if (!await confirm(context, 'Remove ${m['name']}?', 'They lose access to this restaurant right away. You can invite them again later.', yes: 'Remove')) return;
    if (!context.mounted) return;
    final ctx = ref.read(storeContextProvider)!;
    await act(context, () => ref.read(opApiProvider).removeStaff(ctx.storeId, m['id'] as String), done: '${m['name']} removed.');
    ref.invalidate(teamProvider);
    ref.invalidate(adminProvider);
  }
}

// ============================================================================================
// Opening hours editor
// ============================================================================================
class HoursEditor extends ConsumerStatefulWidget {
  const HoursEditor({super.key, required this.hours});
  final List<Json> hours;
  @override
  ConsumerState<HoursEditor> createState() => _HoursEditorState();
}

class _HoursEditorState extends ConsumerState<HoursEditor> {
  late final List<({bool open, TimeOfDay opens, TimeOfDay closes})> _days = [
    for (var d = 0; d < 7; d++)
      () {
        final h = widget.hours.where((h) => asInt(h['day']) == d).firstOrNull;
        return (
          open: h != null,
          opens: h == null ? const TimeOfDay(hour: 10, minute: 0) : _parse(h['opens'] as String),
          closes: h == null ? const TimeOfDay(hour: 22, minute: 0) : _parse(h['closes'] as String),
        );
      }(),
  ];
  bool _saving = false;

  static TimeOfDay _parse(String s) {
    final p = s.split(':');
    return TimeOfDay(hour: int.parse(p[0]), minute: int.parse(p[1]));
  }

  static String _fmt(TimeOfDay t) => '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
  static int _mins(TimeOfDay t) => t.hour * 60 + t.minute;

  Future<void> _time(int d, bool opening) async {
    final cur = opening ? _days[d].opens : _days[d].closes;
    final picked = await showTimePicker(context: context, initialTime: cur, helpText: '${_dayNames[d]}: ${opening ? 'opens' : 'closes'}');
    if (picked == null) return;
    setState(() => _days[d] = opening ? (open: true, opens: picked, closes: _days[d].closes) : (open: true, opens: _days[d].opens, closes: picked));
  }

  Future<void> _save() async {
    for (var d = 0; d < 7; d++) {
      if (_days[d].open && _mins(_days[d].opens) >= _mins(_days[d].closes)) {
        return snack(context, '${_dayNames[d]} closes before it opens. Closing must be later the same day (at the latest 23:59).');
      }
    }
    setState(() => _saving = true);
    final ctx = ref.read(storeContextProvider)!;
    final r = await act(
      context,
      () => ref.read(opApiProvider).setStoreHours(ctx.storeId, [
        for (var d = 0; d < 7; d++)
          if (_days[d].open) {'day': d, 'opens': _fmt(_days[d].opens), 'closes': _fmt(_days[d].closes)},
      ]),
      done: 'Opening hours saved. Customers see them now.',
    );
    if (mounted) setState(() => _saving = false);
    if (r == null || !mounted) return;
    ref.invalidate(adminProvider);
    ref.invalidate(dashboardProvider);
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final tt = Theme.of(context).textTheme;
    return Scaffold(
      appBar: AppBar(title: const PcdTitle('Opening hours')),
      bottomNavigationBar: SafeArea(
        child: Padding(padding: const EdgeInsets.fromLTRB(16, 8, 16, 12), child: FilledButton(onPressed: _saving ? null : _save, child: const Text('Save hours'))),
      ),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        Text('Online orders are taken only inside these hours (in the store\'s time zone). Use Rush controls on the Home tab to pause for a while.',
            style: tt.bodySmall),
        const SizedBox(height: 8),
        for (var d = 0; d < 7; d++)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Row(children: [
              SizedBox(width: 104, child: Text(_dayNames[d], style: tt.titleSmall)),
              Switch(
                value: _days[d].open,
                onChanged: (v) => setState(() => _days[d] = (open: v, opens: _days[d].opens, closes: _days[d].closes)),
              ),
              const SizedBox(width: 8),
              if (_days[d].open) ...[
                OutlinedButton(onPressed: () => _time(d, true), child: Text(_days[d].opens.format(context))),
                const Padding(padding: EdgeInsets.symmetric(horizontal: 6), child: Text('–')),
                OutlinedButton(onPressed: () => _time(d, false), child: Text(_days[d].closes.format(context))),
              ] else
                Text('Closed', style: tt.bodyMedium),
            ]),
          ),
      ]),
    );
  }
}

// ============================================================================================
// Joining a team: create an account, then enter the invite code
// ============================================================================================
Future<void> showCreateAccountDialog(BuildContext context, WidgetRef ref, String initialEmail) async {
  final email = TextEditingController(text: initialEmail.trim());
  final password = TextEditingController(), again = TextEditingController();
  final formKey = GlobalKey<FormState>();
  var busy = false;
  await showDialog<void>(
    context: context,
    builder: (dialogContext) => StatefulBuilder(
      builder: (context, setState) => AlertDialog(
        title: const Text('Create your account'),
        content: Form(
          key: formKey,
          autovalidateMode: AutovalidateMode.onUserInteraction,
          child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              const Text('Use the email your manager added. You\'ll enter your invite code next.'),
              const SizedBox(height: 12),
              TextFormField(
                controller: email,
                keyboardType: TextInputType.emailAddress,
                autofillHints: const [AutofillHints.email],
                decoration: const InputDecoration(labelText: 'Work email'),
                validator: (v) => RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch((v ?? '').trim()) ? null : 'Enter a valid email',
              ),
              const SizedBox(height: 8),
              TextFormField(
                controller: password,
                obscureText: true,
                autofillHints: const [AutofillHints.newPassword],
                decoration: const InputDecoration(labelText: 'Password', helperText: 'At least 8 characters'),
                validator: (v) => (v ?? '').length < 8 ? 'At least 8 characters' : null,
              ),
              const SizedBox(height: 8),
              TextFormField(
                controller: again,
                obscureText: true,
                decoration: const InputDecoration(labelText: 'Password again'),
                validator: (v) => v != password.text ? 'The passwords don\'t match' : null,
              ),
            ]),
          ),
        ),
        actions: [
          TextButton(onPressed: busy ? null : () => Navigator.pop(dialogContext), child: const Text('Cancel')),
          FilledButton(
            onPressed: busy
                ? null
                : () async {
                    if (!formKey.currentState!.validate()) return;
                    setState(() => busy = true);
                    try {
                      final signedIn = await ref.read(opApiProvider).signUp(email.text, password.text);
                      if (!dialogContext.mounted) return;
                      Navigator.pop(dialogContext);
                      if (!signedIn && context.mounted) {
                        await showDialog<void>(
                          context: context,
                          builder: (c) => AlertDialog(
                            title: const Text('Confirm your email'),
                            content: Text('We sent a link to ${email.text.trim()}. Open it, then come back and sign in. You\'ll enter your invite code after signing in.'),
                            actions: [FilledButton(onPressed: () => Navigator.pop(c), child: const Text('OK'))],
                          ),
                        );
                      }
                    } catch (e) {
                      if (context.mounted) snack(context, QsrApiException.from(e).friendly);
                    } finally {
                      if (context.mounted) setState(() => busy = false);
                    }
                  },
            child: const Text('Create account'),
          ),
        ],
      ),
    ),
  );
}

/// Shown to a signed-in account that is on no team yet.
class JoinTeamScreen extends ConsumerStatefulWidget {
  const JoinTeamScreen({super.key});
  @override
  ConsumerState<JoinTeamScreen> createState() => _JoinTeamScreenState();
}

class _JoinTeamScreenState extends ConsumerState<JoinTeamScreen> {
  final _code = TextEditingController();
  bool _busy = false;

  Future<void> _join() async {
    if (_code.text.replaceAll(RegExp('[^A-Za-z0-9]'), '').length != 8) return snack(context, 'Invite codes have 8 letters and numbers, like ABCD-2345.');
    setState(() => _busy = true);
    try {
      await ref.read(opApiProvider).acceptInvite(_code.text);
      ref.invalidate(bootstrapProvider);
    } catch (e) {
      if (mounted) snack(context, QsrApiException.from(e).friendly);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final email = ref.read(opApiProvider).currentUser?.email ?? '';
    return PcdVideoBackdrop(
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              const Center(child: PcdLogo(height: 30)),
              const Spacer(),
              const SizedBox(height: 40),
              const Kicker('Invite code', color: C.mute),
              const SizedBox(height: 10),
              const PcdTitle('Join your team', size: 34),
              const SizedBox(height: 8),
              Text('Signed in as $email. This account isn\'t on a team yet. Enter the invite code from your manager.', style: ts(14, c: C.mute, h: 1.5)),
              const SizedBox(height: 24),
              TextField(
                controller: _code,
                textCapitalization: TextCapitalization.characters,
                textAlign: TextAlign.center,
                style: ts(22, w: w6, c: C.ink, ls: 3),
                maxLength: 9,
                decoration: glassField('Invite code').copyWith(hintText: 'ABCD-2345', counterText: '', hintStyle: ts(20, c: C.faint, ls: 2)),
                onSubmitted: (_) => _join(),
              ),
              const SizedBox(height: 16),
              SizedBox(
                height: 54,
                child: FilledButton(
                  onPressed: _busy ? null : _join,
                  child: _busy ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2, color: C.bg)) : Text('JOIN TEAM', style: ts(14, w: w6, ls: 2)),
                ),
              ),
              const SizedBox(height: 8),
              TextButton(onPressed: () => ref.read(opApiProvider).signOut(), child: Text('Sign out', style: ts(13, c: C.mute))),
      ]),
    );
  }
}
