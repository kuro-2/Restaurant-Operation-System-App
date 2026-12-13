import 'package:api_contracts/api_contracts.dart';
import 'package:design_tokens_kit/design_tokens_kit.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/providers.dart';
import '../../widgets/common.dart';

/// Shared scaffold for the access flow: Pip on a blush stage + a form.
class _AccessScaffold extends StatelessWidget {
  const _AccessScaffold({required this.title, required this.pipLine, required this.child, this.mood = PipMood.happy});
  final String title, pipLine;
  final Widget child;
  final PipMood mood;


  @override
  Widget build(BuildContext context) {
    final t = context.qsr;
    return Scaffold(
      appBar: AppBar(title: Text(title)),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 480),
            child: ListView(padding: const EdgeInsets.all(QsrTokens.space16), children: [
              Container(
                padding: const EdgeInsets.all(QsrTokens.space16),
                decoration: BoxDecoration(color: t.blush, borderRadius: BorderRadius.circular(t.radiusLg)),
                child: PipSays(text: pipLine, mood: mood, size: 76),
              ),
              const SizedBox(height: QsrTokens.space24),
              child,
            ]),
          ),
        ),
      ),
    );
  }
}

class WelcomeScreen extends ConsumerWidget {
  const WelcomeScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.qsr;
    final tt = Theme.of(context).textTheme;
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 480),
            child: Padding(
              padding: const EdgeInsets.all(QsrTokens.space24),
              child: Column(children: [
                const Spacer(),
                Container(
                  width: 190,
                  height: 190,
                  decoration: BoxDecoration(color: t.blush, shape: BoxShape.circle),
                  alignment: Alignment.center,
                  child: const PipMascot(mood: PipMood.excited, size: 150),
                ),
                const SizedBox(height: QsrTokens.space24),
                Semantics(header: true, child: Text("Hi, I'm Pip!", style: tt.displaySmall, textAlign: TextAlign.center)),
                const SizedBox(height: 8),
                Text('Hot food, happy bag. Order ahead, skip the line and earn Pip Points on every order.',
                    style: tt.bodyLarge?.copyWith(color: t.muted), textAlign: TextAlign.center),
                const SizedBox(height: QsrTokens.space16),
                Wrap(spacing: 8, runSpacing: 8, alignment: WrapAlignment.center, children: const [
                  QsrBadge('100 pts when you join', tone: QsrTone.gold, icon: Icons.star_rounded),
                  QsrBadge('Free fries on \$15+', tone: QsrTone.neutral, icon: Icons.local_offer_outlined),
                ]),
                const Spacer(),
                QsrPrimaryButton(label: 'Create account', icon: Icons.person_add_alt_1, onPressed: () => context.push('/signup')),
                const SizedBox(height: 10),
                SizedBox(width: double.infinity, child: OutlinedButton(onPressed: () => context.push('/signin'), child: const Text('Sign in'))),
                const SizedBox(height: 4),
                TextButton(onPressed: () => context.push('/guest'), child: const Text('Order as a guest')),
                Text('Guests can order in seconds. Your points wait for you if you join later.',
                    style: tt.bodySmall, textAlign: TextAlign.center),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}

class SignInScreen extends ConsumerStatefulWidget {
  const SignInScreen({super.key});
  @override
  ConsumerState<SignInScreen> createState() => _SignInScreenState();
}

class _SignInScreenState extends ConsumerState<SignInScreen> {
  final _form = GlobalKey<FormState>();
  final _email = TextEditingController();
  final _password = TextEditingController();
  bool _busy = false, _obscure = true;

  Future<void> _submit() async {
    if (!_form.currentState!.validate()) return;
    setState(() => _busy = true);
    try {
      await ref.read(apiProvider).signIn(_email.text, _password.text);
      await ref.read(sessionProvider.notifier).afterSignIn();
      ref.invalidate(profileProvider);
      if (mounted) context.go('/menu');
    } catch (e) {
      final err = QsrApiException.from(e);
      if (!mounted) return;
      if (err.code == 'email_not_confirmed') {
        context.push('/verify?email=${Uri.encodeComponent(_email.text.trim())}');
      } else {
        showError(context, err);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return _AccessScaffold(
      title: 'Sign in',
      pipLine: 'Welcome back! Your usual is waiting.',
      child: Form(
        key: _form,
        child: AutofillGroup(
          child: Column(children: [
            TextFormField(
              controller: _email,
              decoration: const InputDecoration(labelText: 'Email'),
              keyboardType: TextInputType.emailAddress,
              autofillHints: const [AutofillHints.email],
              textInputAction: TextInputAction.next,
              validator: validateEmail,
            ),
            const SizedBox(height: 12),
            TextFormField(
              controller: _password,
              obscureText: _obscure,
              decoration: InputDecoration(
                labelText: 'Password',
                suffixIcon: IconButton(
                  tooltip: _obscure ? 'Show password' : 'Hide password',
                  icon: Icon(_obscure ? Icons.visibility_outlined : Icons.visibility_off_outlined),
                  onPressed: () => setState(() => _obscure = !_obscure),
                ),
              ),
              autofillHints: const [AutofillHints.password],
              onFieldSubmitted: (_) => _submit(),
              validator: (v) => (v ?? '').isEmpty ? 'Enter your password.' : null,
            ),
            Align(alignment: Alignment.centerRight, child: TextButton(onPressed: () => context.push('/forgot'), child: const Text('Forgot password?'))),
            const SizedBox(height: 8),
            QsrPrimaryButton(label: 'Sign in', busy: _busy, onPressed: _submit),
            const SizedBox(height: 12),
            TextButton(onPressed: () => context.pushReplacement('/signup'), child: const Text('New here? Create an account')),
          ]),
        ),
      ),
    );
  }
}

class SignUpScreen extends ConsumerStatefulWidget {
  const SignUpScreen({super.key});
  @override
  ConsumerState<SignUpScreen> createState() => _SignUpScreenState();
}

class _SignUpScreenState extends ConsumerState<SignUpScreen> {
  final _form = GlobalKey<FormState>();
  final _first = TextEditingController(), _last = TextEditingController(), _email = TextEditingController();
  final _phone = TextEditingController(), _zip = TextEditingController(), _password = TextEditingController(), _referral = TextEditingController();
  bool _busy = false, _obscure = true, _sms = false, _emailOptIn = false, _terms = false;

  Future<void> _submit() async {
    if (!_form.currentState!.validate()) return;
    if (!_terms) {
      showSnack(context, 'Please agree to the Terms and Privacy Policy.');
      return;
    }
    setState(() => _busy = true);
    try {
      final signedIn = await ref.read(apiProvider).signUp(
            email: _email.text,
            password: _password.text,
            firstName: _first.text,
            lastName: _last.text,
            phone: _phone.text,
            postalCode: _zip.text,
            referralCode: _referral.text,
            marketingEmail: _emailOptIn,
            marketingSms: _sms,
          );
      if (!mounted) return;
      if (signedIn) {
        final profile = await ref.read(sessionProvider.notifier).afterSignIn();
        ref.invalidate(profileProvider);
        final pts = asInt(asJson(profile?['loyalty'])['balance'], 100);
        if (mounted) context.go('/hello?points=$pts');
      } else {
        context.push('/verify?email=${Uri.encodeComponent(_email.text.trim())}');
      }
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = context.qsr;
    final score = passwordScore(_password.text);
    const labels = ['Too short', 'Weak', 'Okay', 'Good', 'Strong'];
    final colors = [t.chili, t.chili, t.gold, t.success, t.success];
    return _AccessScaffold(
      title: 'Create account',
      pipLine: 'Join Pip Points and I\'ll drop 100 points in your bag right away!',
      mood: PipMood.excited,
      child: Form(
        key: _form,
        child: AutofillGroup(
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Row(children: [
              Expanded(
                child: TextFormField(
                  controller: _first,
                  decoration: const InputDecoration(labelText: 'First name'),
                  autofillHints: const [AutofillHints.givenName],
                  textCapitalization: TextCapitalization.words,
                  validator: (v) => (v ?? '').trim().isEmpty ? 'Required' : null,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: TextFormField(
                  controller: _last,
                  decoration: const InputDecoration(labelText: 'Last name'),
                  autofillHints: const [AutofillHints.familyName],
                  textCapitalization: TextCapitalization.words,
                ),
              ),
            ]),
            const SizedBox(height: 12),
            TextFormField(controller: _email, decoration: const InputDecoration(labelText: 'Email'), keyboardType: TextInputType.emailAddress, autofillHints: const [AutofillHints.email], validator: validateEmail),
            const SizedBox(height: 12),
            TextFormField(
              controller: _phone,
              decoration: const InputDecoration(labelText: 'Mobile number', helperText: 'For order texts. US 10-digit.'),
              keyboardType: TextInputType.phone,
              autofillHints: const [AutofillHints.telephoneNumber],
              validator: validatePhone,
            ),
            const SizedBox(height: 12),
            TextFormField(
              controller: _zip,
              decoration: const InputDecoration(labelText: 'ZIP code (optional)'),
              keyboardType: TextInputType.number,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(5)],
              autofillHints: const [AutofillHints.postalCode],
            ),
            const SizedBox(height: 12),
            TextFormField(
              controller: _password,
              obscureText: _obscure,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                labelText: 'Password',
                suffixIcon: IconButton(
                  tooltip: _obscure ? 'Show password' : 'Hide password',
                  icon: Icon(_obscure ? Icons.visibility_outlined : Icons.visibility_off_outlined),
                  onPressed: () => setState(() => _obscure = !_obscure),
                ),
              ),
              autofillHints: const [AutofillHints.newPassword],
              validator: (v) => (v ?? '').length < 8 ? 'Use at least 8 characters.' : null,
            ),
            const SizedBox(height: 8),
            Semantics(
              label: 'Password strength: ${labels[score]}',
              child: ExcludeSemantics(
                child: Row(children: [
                  for (var i = 0; i < 4; i++)
                    Expanded(
                      child: Container(
                        height: 6,
                        margin: const EdgeInsets.only(right: 4),
                        decoration: BoxDecoration(color: i < score ? colors[score] : t.line, borderRadius: BorderRadius.circular(3)),
                      ),
                    ),
                  const SizedBox(width: 6),
                  Text(_password.text.isEmpty ? '' : labels[score], style: Theme.of(context).textTheme.labelSmall),
                ]),
              ),
            ),
            const SizedBox(height: 12),
            TextFormField(controller: _referral, decoration: const InputDecoration(labelText: 'Referral code (optional)'), textCapitalization: TextCapitalization.characters),
            const SizedBox(height: 8),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              value: _emailOptIn,
              onChanged: (v) => setState(() => _emailOptIn = v),
              title: const Text('Email me offers and rewards news'),
              subtitle: const Text('Unsubscribe any time.'),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              value: _sms,
              onChanged: (v) => setState(() => _sms = v),
              title: const Text('Text me deals'),
              subtitle: const Text('Recurring automated marketing texts. Consent is not a condition of purchase. Msg & data rates may apply. Reply STOP to cancel.'),
            ),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              value: _terms,
              onChanged: (v) => setState(() => _terms = v ?? false),
              title: const Text('I agree to the Terms of Use and Privacy Policy'),
            ),
            const SizedBox(height: 8),
            QsrPrimaryButton(label: 'Create account', busy: _busy, onPressed: _submit),
            const SizedBox(height: 8),
            TextButton(onPressed: () => context.pushReplacement('/signin'), child: const Text('Already a member? Sign in')),
          ]),
        ),
      ),
    );
  }
}

class VerifyScreen extends ConsumerStatefulWidget {
  const VerifyScreen({super.key, required this.email});
  final String email;
  @override
  ConsumerState<VerifyScreen> createState() => _VerifyScreenState();
}

class _VerifyScreenState extends ConsumerState<VerifyScreen> {
  final _code = TextEditingController();
  bool _busy = false;

  Future<void> _verify() async {
    if (_code.text.trim().length < 6) {
      showSnack(context, 'Enter the 6-digit code from your email.');
      return;
    }
    setState(() => _busy = true);
    try {
      await ref.read(apiProvider).verifyEmailCode(widget.email, _code.text);
      final profile = await ref.read(sessionProvider.notifier).afterSignIn();
      ref.invalidate(profileProvider);
      final pts = asInt(asJson(profile?['loyalty'])['balance'], 100);
      if (mounted) context.go('/hello?points=$pts');
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final tt = Theme.of(context).textTheme;
    return _AccessScaffold(
      title: 'Check your email',
      pipLine: 'I sent a 6-digit code to ${widget.email}. Pop it in below!',
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        TextField(
          controller: _code,
          autofocus: true,
          textAlign: TextAlign.center,
          style: tt.headlineMedium?.copyWith(letterSpacing: 12),
          keyboardType: TextInputType.number,
          autofillHints: const [AutofillHints.oneTimeCode],
          inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(6)],
          decoration: const InputDecoration(hintText: '••••••', labelText: '6-digit code'),
          onChanged: (v) {
            if (v.length == 6) _verify();
          },
        ),
        const SizedBox(height: 16),
        QsrPrimaryButton(label: 'Verify', busy: _busy, onPressed: _verify),
        const SizedBox(height: 8),
        TextButton(
          onPressed: () async {
            try {
              await ref.read(apiProvider).resendCode(widget.email);
              if (context.mounted) showSnack(context, 'New code sent.');
            } catch (e) {
              if (context.mounted) showError(context, e);
            }
          },
          child: const Text('Send a new code'),
        ),
        Text('No email? Check spam. If your project has email confirmation turned off you will never need this screen.',
            style: tt.bodySmall, textAlign: TextAlign.center),
      ]),
    );
  }
}

class ForgotScreen extends ConsumerStatefulWidget {
  const ForgotScreen({super.key});
  @override
  ConsumerState<ForgotScreen> createState() => _ForgotScreenState();
}

class _ForgotScreenState extends ConsumerState<ForgotScreen> {
  final _email = TextEditingController(), _code = TextEditingController(), _password = TextEditingController();
  bool _busy = false, _sent = false, _obscure = true;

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

  Future<void> _send() async {
    final err = validateEmail(_email.text);
    if (err != null) return showSnack(context, err);
    await _run(() async {
      await ref.read(apiProvider).sendPasswordReset(_email.text);
      if (mounted) setState(() => _sent = true);
    });
  }

  Future<void> _reset() async {
    if (_code.text.trim().length != 6) return showSnack(context, 'Enter the 6-digit code from the email.');
    if (passwordScore(_password.text) < 2) return showSnack(context, 'Use at least 8 characters with a mix of letters and numbers.');
    await _run(() async {
      await ref.read(apiProvider).resetPasswordWithCode(_email.text, _code.text, _password.text);
      await ref.read(sessionProvider.notifier).afterSignIn();
      if (!mounted) return;
      showSnack(context, 'Password changed. You\'re signed in.');
      context.go('/menu');
    });
  }

  @override
  Widget build(BuildContext context) {
    return _AccessScaffold(
      title: 'Reset password',
      pipLine: _sent ? 'Check your email for a 6-digit code, then pick a new password.' : 'No worries, it happens. What\'s your email?',
      mood: _sent ? PipMood.excited : PipMood.happy,
      child: AutofillGroup(
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          TextField(
            controller: _email,
            enabled: !_sent,
            decoration: const InputDecoration(labelText: 'Email'),
            keyboardType: TextInputType.emailAddress,
            autofillHints: const [AutofillHints.email],
          ),
          if (_sent) ...[
            const SizedBox(height: 12),
            TextField(
              controller: _code,
              decoration: const InputDecoration(labelText: '6-digit code', counterText: ''),
              keyboardType: TextInputType.number,
              maxLength: 6,
              autofillHints: const [AutofillHints.oneTimeCode],
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _password,
              obscureText: _obscure,
              autofillHints: const [AutofillHints.newPassword],
              decoration: InputDecoration(
                labelText: 'New password',
                helperText: 'At least 8 characters, letters and numbers',
                suffixIcon: IconButton(
                  tooltip: _obscure ? 'Show password' : 'Hide password',
                  icon: Icon(_obscure ? Icons.visibility_outlined : Icons.visibility_off_outlined),
                  onPressed: () => setState(() => _obscure = !_obscure),
                ),
              ),
            ),
          ],
          const SizedBox(height: 16),
          QsrPrimaryButton(label: _sent ? 'Set new password' : 'Send code', busy: _busy, onPressed: _sent ? _reset : _send),
          if (_sent)
            TextButton(onPressed: _busy ? null : _send, child: const Text('Send the code again')),
        ]),
      ),
    );
  }
}

class GuestScreen extends ConsumerStatefulWidget {
  const GuestScreen({super.key, this.next});
  final String? next;
  @override
  ConsumerState<GuestScreen> createState() => _GuestScreenState();
}

class _GuestScreenState extends ConsumerState<GuestScreen> {
  final _form = GlobalKey<FormState>();
  final _name = TextEditingController(), _phone = TextEditingController(), _email = TextEditingController();
  bool _busy = false;

  Future<void> _go() async {
    if (!_form.currentState!.validate()) return;
    setState(() => _busy = true);
    try {
      await ref.read(sessionProvider.notifier).startGuest(name: _name.text.trim(), phone: _phone.text, email: _email.text.trim().isEmpty ? null : _email.text.trim());
      if (mounted) context.go(widget.next ?? '/menu');
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return _AccessScaffold(
      title: 'Order as a guest',
      pipLine: 'Just a name and number so the crew knows whose bag is whose!',
      child: Form(
        key: _form,
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          TextFormField(
            controller: _name,
            decoration: const InputDecoration(labelText: 'Name for the order'),
            textCapitalization: TextCapitalization.words,
            autofillHints: const [AutofillHints.name],
            validator: (v) => (v ?? '').trim().length < 2 ? 'Enter your name.' : null,
          ),
          const SizedBox(height: 12),
          TextFormField(
            controller: _phone,
            decoration: const InputDecoration(labelText: 'Mobile number', helperText: 'We text you when it\'s ready.'),
            keyboardType: TextInputType.phone,
            autofillHints: const [AutofillHints.telephoneNumber],
            validator: validatePhone,
          ),
          const SizedBox(height: 12),
          TextFormField(controller: _email, decoration: const InputDecoration(labelText: 'Email for receipt (optional)'), keyboardType: TextInputType.emailAddress),
          const SizedBox(height: 16),
          QsrPrimaryButton(label: 'Start my order', busy: _busy, onPressed: _go),
          const SizedBox(height: 12),
          QsrCard(
            color: context.qsr.blush,
            child: Row(children: [
              Icon(Icons.stars_rounded, color: context.qsr.accent),
              const SizedBox(width: 10),
              const Expanded(child: Text('Guests earn Shadow Points. Create an account later and they move to your Pip Points.')),
            ]),
          ),
        ]),
      ),
    );
  }
}

class WelcomeAboardScreen extends StatelessWidget {
  const WelcomeAboardScreen({super.key, required this.points});
  final int points;

  @override
  Widget build(BuildContext context) {
    final t = context.qsr;
    final tt = Theme.of(context).textTheme;
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(QsrTokens.space24),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              const PipMascot(mood: PipMood.excited, size: 150),
              const SizedBox(height: 16),
              Semantics(header: true, child: Text("You're in!", style: tt.displaySmall)),
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
                decoration: BoxDecoration(color: t.gold, borderRadius: BorderRadius.circular(QsrTokens.radiusPill)),
                child: Text('+$points Pip Points', style: tt.titleLarge?.copyWith(color: t.onGold)),
              ),
              const SizedBox(height: 12),
              Text('Points are in your bag. 300 points gets you free fries.', style: tt.bodyLarge?.copyWith(color: t.muted), textAlign: TextAlign.center),
              const SizedBox(height: 24),
              QsrPrimaryButton(label: "Let's eat", onPressed: () => context.go('/menu'), expand: false),
            ]),
          ),
        ),
      ),
    );
  }
}
