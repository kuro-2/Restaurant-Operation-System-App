// The Cut. Socials RSVP (SocialRSVP.dc.html): event details, the registration form and
// the "You're on the list" confirmation.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../live.dart';
import '../state.dart';
import '../ui.dart';
import 'reserve.dart' show calendarSheet;

class SocialRsvpScreen extends ConsumerStatefulWidget {
  const SocialRsvpScreen({super.key});
  @override
  ConsumerState<SocialRsvpScreen> createState() => _SocialState();
}

class _SocialState extends ConsumerState<SocialRsvpScreen> {
  int step = 0;
  bool guest = true, release = true;

  void _leave() => context.canPop() ? context.pop() : context.go('/reserve?view=events');

  Widget _label(String label, Widget field) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [Tx(label, size: 12, c: C.dim), const SizedBox(height: 4), field]);

  @override
  Widget build(BuildContext context) {
    final l = ref.watch(liveProvider);
    final who = l.signedIn ? '${l.fullName} · ${l.tierName}' : (l.fullName.isEmpty ? 'Guest' : l.fullName);
    final first = l.first.isEmpty ? 'there' : l.first;
    return Scaffold(
      backgroundColor: C.bg,
      body: AnimatedSwitcher(
        duration: const Duration(milliseconds: 240),
        child: step == 2 ? _done(context, first, key: const ValueKey('d')) : _form(context, who, key: const ValueKey('f')),
      ),
    );
  }

  Widget _form(BuildContext context, String who, {Key? key}) {
    Widget info(String icon, String k, String v, {bool last = false}) => Container(
          padding: const EdgeInsets.symmetric(vertical: 11),
          decoration: BoxDecoration(border: Border(bottom: BorderSide(color: last ? Colors.transparent : C.line))),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Padding(padding: const EdgeInsets.only(top: 2), child: Ic(icon, size: 18, color: C.dim)),
            const SizedBox(width: 12),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Tx(k, size: 11, w: w6, ls: 2, c: C.dim, upper: true), Tx(v, size: 14, w: w5, h: 1.4)])),
          ]),
        );
    return ListView(key: key, padding: EdgeInsets.zero, children: [
      SizedBox(
        height: 240,
        child: Stack(fit: StackFit.expand, children: [
          Semantics(label: 'Members on the dance floor at The Cut. Socials', image: true, child: Pic('5897cec3913d7adad3ec36a1ad4f7a40.jpg')),
          Positioned(
            top: topPad(context) - 4,
            left: 16,
            child: RoundBtn(icon: Ic.chevronLeft, label: 'Back to Events', fill: const Color(0x73000000), border: const Color(0x66FFFFFF), onTap: _leave),
          ),
        ]),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 36),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Tx('Members Only · Vol. 01', size: 11, w: w7, ls: 3, c: C.red, upper: true),
          const SizedBox(height: 2),
          Tx('The Cut. Socials', size: 30, w: w7, h: 1.15),
          const SizedBox(height: 10),
          Container(
            decoration: const BoxDecoration(border: Border(top: BorderSide(color: C.line))),
            child: Column(children: [
              info(Ic.calendar, 'When', 'Friday, January 15 · 8:00 PM–Midnight'),
              info(Ic.pin, 'Where', 'II, the second floor at Sexy Steak\n1942 Grand River Ave, Detroit, MI 48226'),
              info(Ic.tie, 'Dress code', 'Cocktail attire · all black encouraged'),
              info(Ic.clock, 'RSVP closes', 'Friday, January 8 at 5:00 PM · 24 spots left', last: true),
            ]),
          ),
          const SizedBox(height: 10),
          Tx('Members only. Your name is on the list, and you may bring one guest.', size: 12, c: C.dim, h: 1.5),
          const SizedBox(height: 22),
          const Kicker('Register'),
          const SizedBox(height: 6),
          Tx('Filled in from your member profile.', size: 12, c: C.dim),
          const SizedBox(height: 14),
          _label(
            'Member',
            Container(
              height: 46,
              padding: const EdgeInsets.symmetric(horizontal: 14),
              alignment: Alignment.centerLeft,
              decoration: BoxDecoration(color: C.card, borderRadius: BorderRadius.circular(12), border: Border.all(color: C.border)),
              child: Tx(who, size: 14, c: C.mute),
            ),
          ),
          const SizedBox(height: 14),
          _label('Mobile for event updates', const Field(hint: '(000) 000-0000', h: 46, keyboard: TextInputType.phone, autofill: [AutofillHints.telephoneNumber])),
          const SizedBox(height: 14),
          Tx('Bringing a guest?', size: 12, c: C.dim),
          const SizedBox(height: 6),
          Container(
            padding: const EdgeInsets.all(4),
            decoration: BoxDecoration(color: C.card, borderRadius: BorderRadius.circular(999), border: Border.all(color: C.border)),
            child: Row(children: [
              for (final (label, v) in const [('Yes, +1', true), ('Just me', false)])
                Expanded(
                  child: Tap(
                    onTap: () => setState(() => guest = v),
                    label: label,
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 160),
                      height: 40,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(color: guest == v ? C.ink : Colors.transparent, borderRadius: BorderRadius.circular(999)),
                      child: Tx(label, size: 13, w: w6, c: guest == v ? C.bg : C.ink),
                    ),
                  ),
                ),
            ]),
          ),
          const SizedBox(height: 14),
          Tap(
            onTap: () => context.push('/concierge'),
            child: Text.rich(TextSpan(style: ts(12, c: C.dim), children: [
              const TextSpan(text: 'One guest per member. Bringing a bigger group? '),
              TextSpan(text: 'Ask the Concierge', style: ts(12, w: w6, c: C.ink, deco: TextDecoration.underline)),
            ])),
          ),
          AnimatedSize(
            duration: const Duration(milliseconds: 200),
            child: guest
                ? Padding(
                    padding: const EdgeInsets.only(top: 14),
                    child: Column(children: [
                      _label('Guest\'s full name', const Field(hint: 'As it should appear on the guest list', h: 46)),
                      const SizedBox(height: 14),
                      _label('Guest\'s phone or email', const Field(hint: 'We\'ll send their personal invite', h: 46)),
                    ]),
                  )
                : const SizedBox(width: double.infinity),
          ),
          const SizedBox(height: 14),
          _label('Anything we should know?', const Field(hint: 'Allergies, a celebration, seating', h: 46)),
          const SizedBox(height: 14),
          Semantics(
            checked: release,
            child: Tap(
              onTap: () => setState(() => release = !release),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Container(
                  width: 18,
                  height: 18,
                  margin: const EdgeInsets.only(top: 1),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(color: release ? C.red : Colors.transparent, borderRadius: BorderRadius.circular(4), border: Border.all(color: release ? C.red : C.faint, width: 1.5)),
                  child: release ? const Ic(Ic.check, size: 13, color: C.white, stroke: 3) : null,
                ),
                const SizedBox(width: 10),
                Expanded(child: Tx('I\'ll release my spot by the RSVP close date if I can\'t make it, so another member can come.', size: 12, c: C.mute, h: 1.5)),
              ]),
            ),
          ),
          const SizedBox(height: 14),
          Pill('Confirm RSVP', h: 52, size: 13, w: w7, onTap: () {
            ref.read(pcdProvider.notifier).edit((d) => d['rsvp'] = {'guest': guest});
            setState(() => step = 2);
          }),
        ]),
      ),
    ]);
  }

  Widget _done(BuildContext context, String first, {Key? key}) => Padding(
        key: key,
        padding: EdgeInsets.fromLTRB(20, topPad(context) + 34, 20, 30),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Container(
            width: 64,
            height: 64,
            alignment: Alignment.center,
            decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: C.ink, width: 2)),
            child: const Ic(Ic.check, size: 30, stroke: 2.2),
          ),
          const SizedBox(height: 18),
          const DotTitle('You\'re on the list', size: 30, h: 1.15),
          const SizedBox(height: 4),
          Tx('The Cut. Socials · Vol. 01', size: 14, c: C.mute),
          const SizedBox(height: 18),
          Stack(children: [
            Positioned.fill(child: ClipRRect(borderRadius: BorderRadius.circular(16), child: const ColoredBox(color: C.black, child: Stripes(alpha: 0.04)))),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
              decoration: BoxDecoration(borderRadius: BorderRadius.circular(16), border: Border.all(color: C.border)),
              child: Column(children: [
                KV('When', 'Fri, Jan 15 · 8:00 PM', kColor: C.dim, size: 13, pad: 10),
                KV('Where', 'II at Sexy Steak', kColor: C.dim, size: 13, pad: 10),
                KV('Party', guest ? '$first + 1 guest' : first, kColor: C.dim, size: 13, pad: 10, last: true),
              ]),
            ),
          ]),
          const SizedBox(height: 18),
          Tx(guest ? 'Give your name at the door. Your guest’s invite is on its way; they check in with you.' : 'Give your name at the door.', size: 13, c: C.mute, h: 1.5),
          const SizedBox(height: 18),
          Tap(
            onTap: () => calendarSheet(context, 'The Cut. Socials · Vol. 01', 'Fri, Jan 15 · 8:00 PM', 'Sexy Steak, 1942 Grand River Ave, Detroit, MI 48226'),
            child: Tx('Add to calendar', size: 13, w: w6, deco: TextDecoration.underline),
          ),
          const Spacer(),
          Pill('Done', h: 52, size: 13, w: w7, onTap: _leave),
          const SizedBox(height: 18),
          Center(child: Tap(onTap: () => setState(() => step = 0), child: SizedBox(height: 44, child: Center(child: Tx('Change RSVP', size: 13, c: C.mute, deco: TextDecoration.underline))))),
        ]),
      );
}
