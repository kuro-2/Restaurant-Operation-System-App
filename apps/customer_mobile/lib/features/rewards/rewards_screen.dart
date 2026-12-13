import 'package:api_contracts/api_contracts.dart';
import 'package:design_tokens_kit/design_tokens_kit.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/providers.dart';
import '../../widgets/common.dart';

class RewardsScreen extends ConsumerWidget {
  const RewardsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isMember = ref.watch(authUserProvider).value != null;
    if (!isMember) return const _JoinPitch();
    final profile = ref.watch(profileProvider);
    return Scaffold(
      appBar: AppBar(title: const Text('Pip Points')),
      body: profile.when(
        loading: () => const LoadingPip(),
        error: (e, _) => ErrorRetry(error: e, onRetry: () => ref.invalidate(profileProvider)),
        data: (p) => p == null ? const _JoinPitch() : _MemberRewards(profile: p),
      ),
    );
  }
}

class _JoinPitch extends StatelessWidget {
  const _JoinPitch();
  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Pip Points')),
        body: QsrEmptyState(
          mascot: const PipMascot(mood: PipMood.excited, size: 110),
          title: 'Earn free food',
          message: '10 points for every \$1. 100 bonus points when you join. Free fries at 300.',
          action: 'Create account',
          onAction: () => context.push('/signup'),
        ),
      );
}

class _MemberRewards extends ConsumerWidget {
  const _MemberRewards({required this.profile});
  final Json profile;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.qsr;
    final tt = Theme.of(context).textTheme;
    final boot = ref.watch(bootProvider).value;
    final l = LoyaltyInfo.fromJson(asJson(profile['loyalty']));
    final (next, needed, progress) = l.nextTier;
    final referral = profile['referral_code'] as String?;
    return RefreshIndicator(
      onRefresh: () => ref.refresh(profileProvider.future),
      child: ListView(padding: const EdgeInsets.fromLTRB(16, 0, 16, 32), children: [
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(color: t.plum, borderRadius: BorderRadius.circular(t.radiusLg)),
          child: Row(children: [
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                QsrBadge('${l.tier[0]}${l.tier.substring(1).toLowerCase()} member', tone: QsrTone.gold, icon: Icons.workspace_premium),
                const SizedBox(height: 8),
                Semantics(
                  label: '${l.available} points available',
                  excludeSemantics: true,
                  child: Text('${l.available}', style: tt.displayMedium?.copyWith(color: t.onPlum)),
                ),
                Text('points available${l.held > 0 ? ' · ${l.held} on hold' : ''}', style: tt.bodySmall?.copyWith(color: t.onPlum)),
                const SizedBox(height: 10),
                if (needed > 0) ...[
                  QsrMeter(value: progress, label: 'Progress to $next tier', color: t.gold),
                  const SizedBox(height: 4),
                  Text('$needed more lifetime points to $next', style: tt.labelSmall?.copyWith(color: t.onPlum)),
                ] else
                  Text('Top tier unlocked. Secret menu is yours!', style: tt.labelSmall?.copyWith(color: t.onPlum)),
              ]),
            ),
            const PipMascot(mood: PipMood.excited, size: 84),
          ]),
        ),
        const SizedBox(height: 8),
        Text('Member ID ${l.memberId}', style: tt.bodySmall, textAlign: TextAlign.center),
        const SizedBox(height: 16),
        QsrSectionTitle('Redeem'),
        if (boot != null)
          for (final r in boot.rewards)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: QsrCard(
                padding: const EdgeInsets.all(12),
                child: Row(children: [
                  Container(width: 56, height: 56, decoration: BoxDecoration(color: t.blush, borderRadius: BorderRadius.circular(t.radiusMd)), child: MenuImage(url: boot.item(r.itemId)?.imageUrl, artKey: r.artKey, size: 56, artSize: 46, radius: t.radiusMd)),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(r.name, style: tt.titleSmall),
                      Text('${r.pointsCost} points', style: tt.bodySmall),
                      const SizedBox(height: 4),
                      QsrMeter(value: (l.available / r.pointsCost).clamp(0, 1).toDouble(), label: '${r.name} progress'),
                    ]),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    onPressed: l.available < r.pointsCost
                        ? null
                        : () {
                            ref.read(cartProvider.notifier).setReward(r.id);
                            showSnack(context, '${r.name} will be added at checkout.', action: 'View bag', onAction: () => context.push('/bag'));
                          },
                    child: Text(l.available < r.pointsCost ? '${r.pointsCost - l.available} to go' : 'Use'),
                  ),
                ]),
              ),
            ),
        const SizedBox(height: 8),
        QsrSectionTitle('Invite friends'),
        QsrCard(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Give your code to a friend. When they join, you both get bonus points.', style: tt.bodyMedium),
            const SizedBox(height: 8),
            Row(children: [
              Expanded(child: SelectableText(referral ?? '—', style: tt.headlineSmall?.copyWith(letterSpacing: 2))),
              IconButton(
                tooltip: 'Copy referral code',
                icon: const Icon(Icons.copy),
                onPressed: referral == null
                    ? null
                    : () {
                        Clipboard.setData(ClipboardData(text: referral));
                        showSnack(context, 'Code copied.');
                      },
              ),
            ]),
            Text('${profile['referrals'] ?? 0} friends joined so far', style: tt.bodySmall),
          ]),
        ),
        const SizedBox(height: 16),
        QsrSectionTitle('Wallet & gift cards'),
        Wrap(spacing: 8, runSpacing: 8, children: [
          OutlinedButton.icon(icon: const Icon(Icons.wallet), label: const Text('Add to Apple Wallet'), onPressed: () => _wallet(context, ref, 'APPLE_WALLET')),
          OutlinedButton.icon(icon: const Icon(Icons.wallet), label: const Text('Add to Google Wallet'), onPressed: () => _wallet(context, ref, 'GOOGLE_WALLET')),
          OutlinedButton.icon(icon: const Icon(Icons.card_giftcard), label: const Text('Check gift card balance'), onPressed: () => _giftCard(context, ref)),
        ]),
        const SizedBox(height: 16),
        QsrSectionTitle('History'),
        if (l.ledger.isEmpty) Text('No points activity yet.', style: tt.bodyMedium),
        for (final e in l.ledger)
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(_ledgerLabel(e)),
            subtitle: Text(dateLabel(asDate(e['created_at']))),
            trailing: Text(
              asInt(e['points_delta']) != 0 ? '${asInt(e['points_delta']) > 0 ? '+' : ''}${e['points_delta']}' : (asInt(e['held_delta']) > 0 ? 'hold ${e['held_delta']}' : 'released'),
              style: tt.titleSmall?.copyWith(color: asInt(e['points_delta']) > 0 ? t.success : t.ink),
            ),
          ),
      ]),
    );
  }

  static String _ledgerLabel(Json e) {
    final reason = e['reason'] as String?;
    if (reason != null && reason.isNotEmpty) return reason;
    return switch (e['entry_type']) {
      'EARN' => 'Points earned',
      'REDEEM_COMMIT' => 'Reward redeemed',
      'HOLD_RESERVE' => 'Reward on hold',
      'HOLD_RELEASE' => 'Hold released',
      'OPERATOR_ADJUST' => 'Adjustment by the store',
      'MAKE_GOOD_CREDIT' => 'Sorry credit',
      'SHADOW_CLAIM' => 'Guest points claimed',
      'SIGNUP_BONUS' => 'Welcome bonus',
      'REFERRAL_BONUS' => 'Referral bonus',
      'REVERSE' => 'Points reversed (refund)',
      'EXPIRE' => 'Points expired',
      _ => '${e['entry_type']}',
    };
  }

  Future<void> _wallet(BuildContext context, WidgetRef ref, String platform) async {
    try {
      final r = await ref.read(apiProvider).issueWalletPass(platform);
      if (!context.mounted) return;
      await showDialog<void>(
        context: context,
        builder: (c) => AlertDialog(
          title: Text(platform == 'APPLE_WALLET' ? 'Apple Wallet pass' : 'Google Wallet pass'),
          content: Text('Your pass is ready on our side (serial ${r['serial']}, ${r['points']} points).\n\n'
              'Signed passes need the brand\'s Apple/Google wallet certificates, which are not set up in this test build.'),
          actions: [TextButton(onPressed: () => Navigator.pop(c), child: const Text('OK'))],
        ),
      );
    } catch (e) {
      if (context.mounted) showError(context, e);
    }
  }

  Future<void> _giftCard(BuildContext context, WidgetRef ref) async {
    final number = TextEditingController(), pin = TextEditingController();
    await showDialog<void>(
      context: context,
      builder: (c) {
        String? result;
        return StatefulBuilder(
          builder: (c, set) => AlertDialog(
            title: const Text('Gift card balance'),
            content: Column(mainAxisSize: MainAxisSize.min, children: [
              TextField(controller: number, decoration: const InputDecoration(labelText: 'Card number'), keyboardType: TextInputType.number),
              const SizedBox(height: 8),
              TextField(controller: pin, decoration: const InputDecoration(labelText: 'PIN'), keyboardType: TextInputType.number, obscureText: true),
              if (result != null) Padding(padding: const EdgeInsets.only(top: 12), child: Semantics(liveRegion: true, child: Text(result!))),
            ]),
            actions: [
              TextButton(onPressed: () => Navigator.pop(c), child: const Text('Close')),
              FilledButton(
                onPressed: () async {
                  try {
                    final r = await ref.read(apiProvider).checkGiftCard(number.text, pin.text);
                    set(() => result = 'Card ending ${r['last4']}: ${formatCents(asInt(r['balance_cents']))} (${(r['status'] as String).toLowerCase()})');
                  } catch (e) {
                    set(() => result = QsrApiException.from(e).friendly);
                  }
                },
                child: const Text('Check'),
              ),
            ],
          ),
        );
      },
    );
  }
}
