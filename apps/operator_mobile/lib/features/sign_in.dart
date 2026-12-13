import 'package:api_contracts/api_contracts.dart';
import 'package:design_tokens_kit/design_tokens_kit.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../state.dart';
import '../widgets.dart';

class SignInScreen extends ConsumerStatefulWidget {
  const SignInScreen({super.key});
  @override
  ConsumerState<SignInScreen> createState() => _SignInScreenState();
}

class _SignInScreenState extends ConsumerState<SignInScreen> {
  final _email = TextEditingController(), _password = TextEditingController();
  bool _busy = false, _obscure = true;

  Future<void> _go() async {
    if (_email.text.trim().isEmpty || _password.text.isEmpty) return snack(context, 'Enter your work email and password.');
    setState(() => _busy = true);
    try {
      await ref.read(opApiProvider).signIn(_email.text, _password.text);
      ref.invalidate(bootstrapProvider);
    } catch (e) {
      if (mounted) snack(context, QsrApiException.from(e).friendly);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = context.qsr;
    final tt = Theme.of(context).textTheme;
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 440),
            child: ListView(shrinkWrap: true, padding: const EdgeInsets.all(24), children: [
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(color: t.plum, borderRadius: BorderRadius.circular(t.radiusLg)),
                child: Row(children: [
                  const PipMascot(mood: PipMood.cooking, size: 72),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text('Pip\'s Restaurant', style: tt.headlineSmall?.copyWith(color: t.onPlum)),
                      Text('Kitchen, rush controls, menu & offers', style: tt.bodySmall?.copyWith(color: t.onPlum)),
                    ]),
                  ),
                ]),
              ),
              const SizedBox(height: 24),
              AutofillGroup(
                child: Column(children: [
                  TextField(controller: _email, decoration: const InputDecoration(labelText: 'Work email'), keyboardType: TextInputType.emailAddress, autofillHints: const [AutofillHints.email]),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _password,
                    obscureText: _obscure,
                    autofillHints: const [AutofillHints.password],
                    onSubmitted: (_) => _go(),
                    decoration: InputDecoration(
                      labelText: 'Password',
                      suffixIcon: IconButton(
                        tooltip: _obscure ? 'Show password' : 'Hide password',
                        icon: Icon(_obscure ? Icons.visibility_outlined : Icons.visibility_off_outlined),
                        onPressed: () => setState(() => _obscure = !_obscure),
                      ),
                    ),
                  ),
                ]),
              ),
              const SizedBox(height: 16),
              QsrPrimaryButton(label: 'Sign in', busy: _busy, onPressed: _go),
              TextButton(
                onPressed: () => act(context, () => ref.read(opApiProvider).sendPasswordReset(_email.text), done: 'If that email is on a team, a reset link is on its way.'),
                child: const Text('Forgot password?'),
              ),
              const SizedBox(height: 8),
              Text('Team accounts are created by your manager. Test accounts are listed in TESTING.md.', style: tt.bodySmall, textAlign: TextAlign.center),
            ]),
          ),
        ),
      ),
    );
  }
}
