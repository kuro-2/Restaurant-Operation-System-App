// App studio: one place to change everything the customer and restaurant apps show.
import 'package:design_tokens_kit/design_tokens_kit.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../brand.dart';
import '../../pcd.dart';
import '../../roles.dart';
import '../../state.dart';
import 'branding.dart';
import 'concierge.dart';
import 'content.dart';
import 'holidays.dart';
import 'integrations.dart';
import 'kit.dart';
import 'members.dart';
import 'offers.dart';
import 'reservations.dart';
import 'rewards.dart';

class StudioScreen extends ConsumerWidget {
  const StudioScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ctx = ref.watch(storeContextProvider)!;
    final cfg = kitchenBrand.config;
    final holiday = cfg.holidayFor('customer');
    final t = context.qsr;
    final rows = <(IconData, String, String, Widget, String)>[
      (Icons.palette_outlined, 'Branding', 'Logo, fonts, corners, colours for both apps', const BrandingStudio(), 'BRAND_HQ_ADMIN'),
      (Icons.celebration_outlined, 'Holiday themes', holiday == null ? 'None showing now' : '${holiday.emoji} ${holiday.name} is showing', const HolidayStudio(), 'STORE_MANAGER'),
      (Icons.view_carousel_outlined, 'Home & content', 'Home reel, restaurants, The Edit, wording', const ContentStudio(), 'BRAND_HQ_ADMIN'),
      (Icons.toggle_on_outlined, 'Features', featureSummary(cfg), const FeatureStudio(), 'BRAND_HQ_ADMIN'),
      (Icons.support_agent_outlined, 'Concierge', 'What the assistant knows and says', const ConciergeStudio(), 'BRAND_HQ_ADMIN'),
      (Icons.workspace_premium_outlined, 'Rewards', 'Points per dollar, levels, bonuses, rewards', const RewardsStudio(), 'STORE_MANAGER'),
      (Icons.card_membership_outlined, 'Members', 'Invite guests to The Cut, see who joined', const MembersStudio(), Perm.inviteMember),
      (Icons.local_offer_outlined, 'Offers', 'Deals, promo codes, points boosts', const OffersStudio(), 'STORE_MANAGER'),
      (Icons.hub_outlined, 'Connections', 'Toast, Toast checkout, OpenTable, Guest 360', const IntegrationsStudio(), 'STORE_MANAGER'),
      (Icons.event_seat_outlined, 'Reservations', 'Today\'s bookings from the app, OpenTable and phone', const ReservationsBoard(), 'CURBSIDE_RUNNER'),
    ];
    return Scaffold(
      appBar: AppBar(title: const PcdTitle('App studio', sub: 'Change what guests and staff see')),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: ListView(padding: const EdgeInsets.fromLTRB(16, 4, 16, 32), children: [
            QsrCard(
              color: t.blush,
              child: Text(
                'Changes publish to every phone within a few minutes (or the next time the app opens), with no app update. '
                'Each page keeps its history so you can put an earlier version back.',
                style: ts(13, c: t.ink),
              ),
            ),
            const SizedBox(height: 8),
            for (final (icon, title, sub, page, role) in rows)
              if (ctx.atLeast(role))
                Card(
                  margin: const EdgeInsets.only(bottom: 8),
                  child: ListTile(
                    leading: Icon(icon),
                    title: Text(title, style: ts(15, w: w6, c: t.ink)),
                    subtitle: Text(sub),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => openPage(context, page),
                  ),
                ),
            if (ctx.atLeast('SHIFT_LEAD'))
              Card(
                child: ListTile(
                  leading: const Icon(Icons.qr_code_2),
                  title: Text('Redeem a voucher', style: ts(15, w: w6, c: t.ink)),
                  subtitle: const Text('Mark a guest\'s reward voucher as used'),
                  onTap: () => redeemVoucher(context, ref),
                ),
              ),
          ]),
        ),
      ),
    );
  }
}
