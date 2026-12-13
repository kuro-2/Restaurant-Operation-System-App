import 'package:api_contracts/api_contracts.dart';
import 'package:design_tokens_kit/design_tokens_kit.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../state.dart';
import '../widgets.dart';
import 'team.dart';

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
                onPressed: () => showResetDialog(context, ref, _email.text),
                child: const Text('Forgot password?'),
              ),
              const Divider(height: 24),
              OutlinedButton(
                onPressed: () => showCreateAccountDialog(context, ref, _email.text),
                child: const Text('New team member? Create account'),
              ),
              const SizedBox(height: 8),
              Text('Your manager adds you to the team and gives you an invite code.', style: tt.bodySmall, textAlign: TextAlign.center),
            ]),
          ),
        ),
      ),
    );
  }
}


/// Password reset with the 6-digit code from the email (no deep link needed on phones).
Future<void> showResetDialog(BuildContext context, WidgetRef ref, String initialEmail) async {
  final email = TextEditingController(text: initialEmail.trim());
  final code = TextEditingController(), password = TextEditingController();
  var sent = false, busy = false;
  await showDialog<void>(
    context: context,
    builder: (dialogContext) => StatefulBuilder(builder: (context, setState) {
      Future<void> run(Future<void> Function() f) async {
        setState(() => busy = true);
        try {
          await f();
        } catch (e) {
          if (context.mounted) snack(context, e.toString());
        } finally {
          if (context.mounted) setState(() => busy = false);
        }
      }

      return AlertDialog(
        title: const Text('Reset password'),
        content: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text(sent ? 'We emailed a 6-digit code to your work email.' : 'We will email you a 6-digit code.'),
            const SizedBox(height: 12),
            TextField(controller: email, enabled: !sent, keyboardType: TextInputType.emailAddress, decoration: const InputDecoration(labelText: 'Work email')),
            if (sent) ...[
              const SizedBox(height: 8),
              TextField(controller: code, keyboardType: TextInputType.number, maxLength: 6, decoration: const InputDecoration(labelText: '6-digit code', counterText: '')),
              const SizedBox(height: 8),
              TextField(controller: password, obscureText: true, decoration: const InputDecoration(labelText: 'New password', helperText: 'At least 8 characters')),
            ],
          ]),
        ),
        actions: [
          TextButton(onPressed: busy ? null : () => Navigator.pop(dialogContext), child: const Text('Cancel')),
          FilledButton(
            onPressed: busy
                ? null
                : () => run(() async {
                      final api = ref.read(opApiProvider);
                      if (!sent) {
                        if (!email.text.contains('@')) throw const QsrApiException('Enter your work email.');
                        await api.sendPasswordReset(email.text);
                        setState(() => sent = true);
                        return;
                      }
                      if (code.text.trim().length != 6) throw const QsrApiException('Enter the 6-digit code.');
                      if (password.text.length < 8) throw const QsrApiException('Use at least 8 characters.');
                      await api.resetPasswordWithCode(email.text, code.text, password.text);
                      if (dialogContext.mounted) Navigator.pop(dialogContext);
                    }),
            child: Text(sent ? 'Set password' : 'Send code'),
          ),
        ],
      );
    }),
  );
}
