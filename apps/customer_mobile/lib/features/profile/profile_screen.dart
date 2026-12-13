import 'package:api_contracts/api_contracts.dart';
import 'package:design_tokens_kit/design_tokens_kit.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/providers.dart';
import '../../widgets/common.dart';

const allergenOptions = ['dairy', 'egg', 'gluten', 'soy', 'sesame', 'peanut', 'tree nut', 'fish', 'shellfish'];

class ProfileScreen extends ConsumerWidget {
  const ProfileScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.qsr;
    final tt = Theme.of(context).textTheme;
    final session = ref.watch(sessionProvider);
    final isMember = ref.watch(authUserProvider).value != null;
    final profile = ref.watch(profileProvider).value;
    final avoid = ref.watch(allergenAvoidProvider);
    final name = isMember ? '${profile?['first_name'] ?? ''} ${profile?['last_name'] ?? ''}'.trim() : (session.guestName ?? 'Guest');

    return Scaffold(
      appBar: AppBar(title: const Text('Me')),
      body: ListView(padding: const EdgeInsets.fromLTRB(16, 0, 16, 32), children: [
        QsrCard(
          child: Row(children: [
            CircleAvatar(radius: 28, backgroundColor: t.blush, child: Text(name.isEmpty ? '?' : name[0].toUpperCase(), style: tt.titleLarge?.copyWith(color: t.ink))),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(name.isEmpty ? 'Pip fan' : name, style: tt.titleMedium),
                Text(isMember ? (profile?['email'] as String? ?? '') : 'Ordering as a guest', style: tt.bodySmall),
              ]),
            ),
            if (isMember) IconButton(tooltip: 'Edit profile', icon: const Icon(Icons.edit_outlined), onPressed: profile == null ? null : () => _edit(context, ref, profile)),
          ]),
        ),
        if (!isMember) ...[
          const SizedBox(height: 12),
          QsrCard(
            color: t.blush,
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const PipSays(text: 'Join Pip Points to keep your faves, earn free food and claim your guest points!', size: 56, compact: true),
              const SizedBox(height: 8),
              Row(children: [
                Expanded(child: QsrPrimaryButton(label: 'Create account', onPressed: () => context.push('/signup'))),
                const SizedBox(width: 8),
                OutlinedButton(onPressed: () => context.push('/signin'), child: const Text('Sign in')),
              ]),
            ]),
          ),
        ],
        const SizedBox(height: 16),
        QsrSectionTitle('Allergies'),
        Text('We\'ll mark items that fit and warn you about the rest. Always tell the crew about serious allergies.', style: tt.bodySmall),
        const SizedBox(height: 8),
        Wrap(spacing: 8, runSpacing: 4, children: [
          for (final a in allergenOptions)
            QsrChoiceChip(
              label: a[0].toUpperCase() + a.substring(1),
              selected: avoid.contains(a),
              onSelected: (v) async {
                final next = {...avoid};
                v ? next.add(a) : next.remove(a);
                if (isMember) {
                  try {
                    await ref.read(apiProvider).updateProfile({'allergens': next.toList()});
                    ref.invalidate(profileProvider);
                  } catch (e) {
                    if (context.mounted) showError(context, e);
                  }
                } else {
                  ref.read(sessionProvider.notifier).setGuestAllergens(next);
                }
              },
            ),
        ]),
        if (isMember && profile != null) ...[
          const SizedBox(height: 16),
          QsrSectionTitle('Messages'),
          _ConsentSwitch(profile: profile, channel: 'EMAIL_MARKETING', title: 'Offer emails'),
          _ConsentSwitch(profile: profile, channel: 'SMS_MARKETING', title: 'Deal texts', subtitle: 'Recurring automated marketing texts. Reply STOP to cancel.'),
          _ConsentSwitch(profile: profile, channel: 'SMS_TRANSACTIONAL', title: 'Order-ready texts'),
          _ConsentSwitch(profile: profile, channel: 'PUSH_MARKETING', title: 'Push notifications'),
          _ConsentSwitch(profile: profile, channel: 'GEOFENCE_CURBSIDE', title: 'Auto curbside check-in', subtitle: 'Uses your location only while an order is active.'),
        ],
        const SizedBox(height: 16),
        QsrSectionTitle('Appearance'),
        SegmentedButton<ThemeMode>(
          segments: const [
            ButtonSegment(value: ThemeMode.system, label: Text('Auto'), icon: Icon(Icons.brightness_auto)),
            ButtonSegment(value: ThemeMode.light, label: Text('Light'), icon: Icon(Icons.light_mode)),
            ButtonSegment(value: ThemeMode.dark, label: Text('Dark'), icon: Icon(Icons.dark_mode)),
          ],
          selected: {session.themeMode},
          onSelectionChanged: (v) => ref.read(sessionProvider.notifier).setThemeMode(v.first),
        ),
        const SizedBox(height: 16),
        QsrSectionTitle('More'),
        ListTile(contentPadding: EdgeInsets.zero, leading: const Icon(Icons.groups_2_outlined), title: const Text('Start or join a group order'), onTap: () => context.push('/group')),
        ListTile(contentPadding: EdgeInsets.zero, leading: const Icon(Icons.chat_bubble_outline), title: const Text('Ask Pip'), onTap: () => context.push('/ask')),
        ListTile(contentPadding: EdgeInsets.zero, leading: const Icon(Icons.privacy_tip_outlined), title: const Text('Privacy & data'), onTap: () => context.push('/privacy')),
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.logout),
          title: Text(isMember ? 'Sign out' : 'Stop guest session'),
          onTap: () async {
            ref.read(cartProvider.notifier).clear();
            if (isMember) {
              await ref.read(sessionProvider.notifier).signOut();
            } else {
              ref.read(sessionProvider.notifier).forgetGuest();
            }
            ref.invalidate(profileProvider);
            if (context.mounted) context.go('/welcome');
          },
        ),
        const SizedBox(height: 12),
        Text('Pip\'s test build · payments are simulated', style: tt.bodySmall, textAlign: TextAlign.center),
      ]),
    );
  }

  Future<void> _edit(BuildContext context, WidgetRef ref, Json profile) async {
    final first = TextEditingController(text: profile['first_name'] as String? ?? '');
    final last = TextEditingController(text: profile['last_name'] as String? ?? '');
    final phone = TextEditingController(text: profile['phone'] as String? ?? '');
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Edit profile'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(controller: first, decoration: const InputDecoration(labelText: 'First name')),
          const SizedBox(height: 8),
          TextField(controller: last, decoration: const InputDecoration(labelText: 'Last name')),
          const SizedBox(height: 8),
          TextField(controller: phone, decoration: const InputDecoration(labelText: 'Mobile number'), keyboardType: TextInputType.phone),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Save')),
        ],
      ),
    );
    if (ok != true) return;
    final phoneErr = phone.text.trim().isEmpty ? null : validatePhone(phone.text);
    if (phoneErr != null) {
      if (context.mounted) showSnack(context, phoneErr);
      return;
    }
    try {
      await ref.read(apiProvider).updateProfile({'first_name': first.text.trim(), 'last_name': last.text.trim(), 'phone': phone.text.trim()});
      ref.invalidate(profileProvider);
      ref.invalidate(bootProvider);
      if (context.mounted) showSnack(context, 'Saved.');
    } catch (e) {
      if (context.mounted) showError(context, e);
    }
  }
}

class _ConsentSwitch extends ConsumerWidget {
  const _ConsentSwitch({required this.profile, required this.channel, required this.title, this.subtitle});
  final Json profile;
  final String channel, title;
  final String? subtitle;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final on = asJson(profile['consents'])[channel] == 'OPT_IN';
    return SwitchListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(title),
      subtitle: subtitle == null ? null : Text(subtitle!),
      value: on,
      onChanged: (v) async {
        try {
          await ref.read(apiProvider).recordConsent(channel, v);
          ref.invalidate(profileProvider);
        } catch (e) {
          if (context.mounted) showError(context, e);
        }
      },
    );
  }
}

class PrivacyScreen extends ConsumerWidget {
  const PrivacyScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tt = Theme.of(context).textTheme;
    final t = context.qsr;
    final isMember = ref.watch(authUserProvider).value != null;
    return Scaffold(
      appBar: AppBar(title: const Text('Privacy & data')),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        Text('What we keep', style: tt.titleMedium),
        const SizedBox(height: 6),
        const Text('Your name, contact details, allergies, favorites, order history, points and consent choices. '
            'Payments are tokenized by the payment provider; we never store card numbers.'),
        const SizedBox(height: 16),
        Text('Your choices', style: tt.titleMedium),
        const SizedBox(height: 6),
        const Text('Change marketing texts, emails and push in Me → Messages at any time. '
            'Each change is recorded with a timestamp so we can prove we honored it.'),
        const SizedBox(height: 16),
        Text('Delete my account', style: tt.titleMedium),
        const SizedBox(height: 6),
        const Text('This erases your personal details, addresses, favorites and sign-in. '
            'Financial records (payments, refunds, points ledger) are kept without your name, as the law requires. This can\'t be undone.'),
        const SizedBox(height: 12),
        if (isMember)
          OutlinedButton.icon(
            style: OutlinedButton.styleFrom(foregroundColor: t.chili, side: BorderSide(color: t.chili)),
            icon: const Icon(Icons.delete_forever),
            label: const Text('Delete my account'),
            onPressed: () async {
              final ok = await showDialog<bool>(
                context: context,
                builder: (c) => AlertDialog(
                  title: const Text('Delete your account?'),
                  content: const Text('Your points and saved details will be gone for good.'),
                  actions: [
                    TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Keep my account')),
                    TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('Delete')),
                  ],
                ),
              );
              if (ok != true) return;
              try {
                await ref.read(apiProvider).requestErasure();
                await ref.read(sessionProvider.notifier).signOut().catchError((_) {});
                ref.read(cartProvider.notifier).clear();
                if (context.mounted) {
                  showSnack(context, 'Your account was deleted.');
                  context.go('/welcome');
                }
              } catch (e) {
                if (context.mounted) showError(context, e);
              }
            },
          )
        else
          const Text('Guests: your guest details are removed automatically after 90 days.'),
      ]),
    );
  }
}
