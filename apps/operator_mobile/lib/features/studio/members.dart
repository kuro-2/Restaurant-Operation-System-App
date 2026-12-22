// The Cut is invitation-only: a store manager (or above) invites a guest by email and hands them
// a one-time code (op_invite_member). The guest enters it in the PCD app to become a member. The
// code is shown once, right after the invite, with Share and Copy; the list (op_member_invitations)
// never shows codes again, only who was invited and whether they joined.
import 'package:api_contracts/api_contracts.dart';
import 'package:design_tokens_kit/design_tokens_kit.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:share_plus/share_plus.dart';

import '../../kitchen.dart';
import '../../pcd.dart';
import '../../state.dart';
import '../../widgets.dart';

/// The phone's own share sheet (share_plus). Tests swap it.
Future<void> Function(ShareParams p) memberShare = (p) => SharePlus.instance.share(p);

final memberInvitationsProvider = FutureProvider.autoDispose<List<Json>>((ref) {
  final ctx = ref.watch(storeContextProvider)!;
  return ref.read(opApiProvider).memberInvitations(ctx.brandId);
});

/// Where an invitation stands: joined, expired or still waiting.
(String, QsrTone) invitationStatus(Json x, DateTime now) {
  if (x['used_at'] != null || x['customer_id'] != null) return ('Joined', QsrTone.success);
  final until = asDate(x['expires_at']);
  if (until != null && now.isAfter(until)) return ('Expired', QsrTone.neutral);
  return ('Waiting', QsrTone.gold);
}

/// The invite form's check, or null when it can be sent. Pure for tests.
String? memberInviteError(String email) {
  final e = email.trim();
  if (e.isEmpty) return 'Enter the guest\'s email.';
  if (!RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(e)) return 'That email does not look right.';
  return null;
}

/// The message staff send with the code.
String memberInviteMessage({required String brand, required String email, required String code, DateTime? expires}) =>
    'You\'re invited to The Cut at $brand.\n'
    '1. Open the $brand app and sign in (or create an account) with $email.\n'
    '2. Go to The Cut and tap "Invited? Activate it".\n'
    '3. Enter code: $code${expires == null ? '' : ' (valid until ${_date(expires)})'}';

String _date(DateTime d) {
  const mo = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  final l = d.toLocal();
  return '${mo[l.month - 1]} ${l.day}, ${l.year}';
}

class MembersStudio extends ConsumerWidget {
  const MembersStudio({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.qsr;
    final now = ref.watch(nowProvider)();
    return Scaffold(
      appBar: AppBar(
        title: const PcdTitle('Members', sub: 'The Cut is by invitation'),
        actions: [IconButton(tooltip: 'Refresh', onPressed: () => ref.invalidate(memberInvitationsProvider), icon: const Icon(Icons.refresh))],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => inviteMember(context, ref),
        icon: const Icon(Icons.person_add_alt_1_outlined),
        label: const Text('INVITE MEMBER'),
      ),
      body: asyncBody(ref.watch(memberInvitationsProvider), (list) {
        if (list.isEmpty) {
          return const QsrEmptyState(title: 'No invitations yet', message: 'Invite a guest to The Cut. They get a code to enter in the app.');
        }
        return RefreshIndicator(
          onRefresh: () => ref.refresh(memberInvitationsProvider.future),
          child: ListView(padding: const EdgeInsets.fromLTRB(16, 4, 16, 100), children: [
            for (final x in list)
              Builder(builder: (context) {
                final (label, tone) = invitationStatus(x, now);
                final name = '${x['name'] ?? ''}'.trim();
                final by = '${x['invited_by'] ?? ''}'.trim();
                final until = asDate(x['expires_at']);
                return Card(
                  margin: const EdgeInsets.only(bottom: 8),
                  child: ListTile(
                    leading: Icon(Icons.workspace_premium_outlined, color: label == 'Joined' ? t.ink : t.muted),
                    title: Text(name.isEmpty ? '${x['email']}' : '$name · ${x['email']}', style: ts(14, w: w6, c: t.ink)),
                    subtitle: Text([
                      if (x['created_at'] != null) 'Invited ${ago(asDate(x['created_at']))}',
                      if (by.isNotEmpty) 'by $by',
                      if (label == 'Waiting' && until != null) 'code valid until ${_date(until)}',
                    ].join(' · ')),
                    trailing: QsrBadge(label, tone: tone),
                  ),
                );
              }),
          ]),
        );
      }, retry: () => ref.invalidate(memberInvitationsProvider)),
    );
  }
}

/// Asks for the guest's email and name, creates the invitation and shows the code once.
Future<void> inviteMember(BuildContext context, WidgetRef ref) async {
  final email = TextEditingController(), name = TextEditingController();
  String? error;
  final ok = await showDialog<bool>(
    context: context,
    builder: (c) => StatefulBuilder(
      builder: (c, set) => AlertDialog(
        title: const Text('Invite to The Cut'),
        content: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('They must sign in to the app with this email to use the code.'),
            const SizedBox(height: 12),
            TextField(
              key: const ValueKey('member-email'),
              controller: email,
              autofocus: true,
              keyboardType: TextInputType.emailAddress,
              decoration: const InputDecoration(labelText: 'Guest email'),
            ),
            const SizedBox(height: 12),
            TextField(
              key: const ValueKey('member-name'),
              controller: name,
              textCapitalization: TextCapitalization.words,
              decoration: const InputDecoration(labelText: 'Name (optional)'),
            ),
            if (error != null) ...[
              const SizedBox(height: 10),
              Text(error!, style: Theme.of(c).textTheme.bodySmall?.copyWith(color: c.qsr.chili)),
            ],
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(
            onPressed: () {
              final e = memberInviteError(email.text);
              if (e != null) return set(() => error = e);
              Navigator.pop(c, true);
            },
            child: const Text('Get invite code'),
          ),
        ],
      ),
    ),
  );
  if (ok != true || !context.mounted) return;
  final ctx = ref.read(storeContextProvider)!;
  final to = email.text.trim().toLowerCase();
  final who = name.text.trim();
  final r = await act(context, () => ref.read(opApiProvider).inviteMember(ctx.brandId, to, name: who));
  ref.invalidate(memberInvitationsProvider);
  if (r == null || !context.mounted) return;
  final code = '${r['code']}';
  final expires = asDate(r['expires_at']);
  final message = memberInviteMessage(brand: ctx.brandName, email: to, code: code, expires: expires);
  await showDialog<void>(
    context: context,
    builder: (c) => AlertDialog(
      title: const Text('Member invite code'),
      content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        Center(child: SelectableText(code, style: Theme.of(c).textTheme.displaySmall?.copyWith(letterSpacing: 2))),
        const SizedBox(height: 12),
        Text('Give this code to ${who.isEmpty ? to : who}. It works once, only with $to'
            '${expires == null ? '' : ', until ${_date(expires)}'}. It isn\'t shown again.'),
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
        TextButton.icon(
          onPressed: () async {
            try {
              await memberShare(ShareParams(text: message, subject: 'Your invitation to The Cut'));
            } catch (_) {
              if (c.mounted) snack(c, 'Couldn\'t open sharing. Use Copy message.');
            }
          },
          icon: const Icon(Icons.ios_share),
          label: const Text('Share'),
        ),
        FilledButton(onPressed: () => Navigator.pop(c), child: const Text('Done')),
      ],
    ),
  );
}
