import 'package:api_contracts/api_contracts.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:video_player/video_player.dart';

import '../brand.dart';
import '../pcd.dart';
import '../state.dart';
import '../widgets.dart';
import 'team.dart';

/// Always dark: the sign-in sits on the PCD video, whatever the app theme is.
ThemeData get _dark => pcdTheme(kitchenTokens(kitchenBrand.config, dark: true));

/// Full-bleed PCD video with the ribbed glass, used behind the sign-in and join screens.
class PcdVideoBackdrop extends StatefulWidget {
  const PcdVideoBackdrop({super.key, required this.child});
  final Widget child;
  @override
  State<PcdVideoBackdrop> createState() => _PcdVideoBackdropState();
}

class _PcdVideoBackdropState extends State<PcdVideoBackdrop> {
  VideoPlayerController? _vc;

  @override
  void initState() {
    super.initState();
    _start();
  }

  Future<void> _start() async {
    final c = VideoPlayerController.asset(A.video, videoPlayerOptions: VideoPlayerOptions(mixWithOthers: true));
    try {
      await c.initialize();
      await c.setVolume(0);
      await c.setLooping(true);
      await c.play();
    } catch (_) {
      c.dispose();
      return; // the poster stays up
    }
    if (!mounted) {
      c.dispose();
      return;
    }
    setState(() => _vc = c);
  }

  @override
  void dispose() {
    _vc?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Theme(
        data: _dark,
        child: Scaffold(
          backgroundColor: C.black,
          body: Stack(fit: StackFit.expand, children: [
            Image.asset(A.poster, fit: BoxFit.cover),
            if (_vc != null)
              FittedBox(fit: BoxFit.cover, clipBehavior: Clip.hardEdge, child: SizedBox(width: _vc!.value.size.width, height: _vc!.value.size.height, child: VideoPlayer(_vc!))),
            const Frosted(),
            SafeArea(
              child: LayoutBuilder(
                builder: (context, c) => SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(24, 20, 24, 24),
                  child: Align(
                    alignment: Alignment.topCenter,
                    child: ConstrainedBox(
                      constraints: BoxConstraints(maxWidth: 420, minHeight: c.maxHeight - 44),
                      child: IntrinsicHeight(child: widget.child),
                    ),
                  ),
                ),
              ),
            ),
          ]),
        ),
      );
}

/// Translucent field for use over the video.
InputDecoration glassField(String label, {Widget? suffix}) => InputDecoration(
      labelText: label,
      suffixIcon: suffix,
      filled: true,
      fillColor: const Color(0xB8171717),
      labelStyle: ts(14, c: C.dim),
      floatingLabelStyle: ts(13, w: w5, c: C.ink),
      enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: const BorderSide(color: Color(0x59FFFFFF))),
      focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: const BorderSide(color: C.ink)),
    );

class SignInScreen extends ConsumerStatefulWidget {
  const SignInScreen({super.key});
  @override
  ConsumerState<SignInScreen> createState() => _SignInScreenState();
}

class _SignInScreenState extends ConsumerState<SignInScreen> {
  final _email = TextEditingController(), _password = TextEditingController();
  bool _busy = false, _obscure = true;

  @override
  void dispose() {
    _email.dispose();
    _password.dispose();
    super.dispose();
  }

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
    return PcdVideoBackdrop(
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const Center(child: PcdLogo(height: 30)),
        const Spacer(),
        const SizedBox(height: 40),
        const Kicker('Restaurant team', color: C.mute),
        const SizedBox(height: 10),
        const PcdTitle('Back of house', size: 36),
        const SizedBox(height: 8),
        Text('Live orders, rush controls, menu and offers for every Prime Concepts kitchen.', style: ts(14, c: C.mute, h: 1.5)),
        const SizedBox(height: 28),
        AutofillGroup(
          child: Column(children: [
            TextField(
              controller: _email,
              style: ts(15, c: C.ink),
              keyboardType: TextInputType.emailAddress,
              autofillHints: const [AutofillHints.email],
              textInputAction: TextInputAction.next,
              decoration: glassField('Work email'),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _password,
              obscureText: _obscure,
              style: ts(15, c: C.ink),
              autofillHints: const [AutofillHints.password],
              onSubmitted: (_) => _go(),
              decoration: glassField(
                'Password',
                suffix: IconButton(
                  tooltip: _obscure ? 'Show password' : 'Hide password',
                  color: C.dim,
                  icon: Icon(_obscure ? Icons.visibility_outlined : Icons.visibility_off_outlined),
                  onPressed: () => setState(() => _obscure = !_obscure),
                ),
              ),
            ),
          ]),
        ),
        Align(
          alignment: Alignment.centerRight,
          child: TextButton(onPressed: () => showResetDialog(context, ref, _email.text), child: Text('Forgot password?', style: ts(13, c: C.mute))),
        ),
        const SizedBox(height: 6),
        SizedBox(
          height: 54,
          child: FilledButton(
            onPressed: _busy ? null : _go,
            child: _busy
                ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2, color: C.bg))
                : Text('SIGN IN', style: ts(14, w: w6, ls: 2)),
          ),
        ),
        const SizedBox(height: 12),
        SizedBox(
          height: 54,
          child: OutlinedButton(
            onPressed: () => showCreateAccountDialog(context, ref, _email.text),
            style: OutlinedButton.styleFrom(side: const BorderSide(color: C.ink)),
            child: Text('NEW TEAM MEMBER', style: ts(13, w: w6, ls: 2)),
          ),
        ),
        const SizedBox(height: 14),
        Text('Your manager adds you to the team and gives you an invite code.', style: ts(12, c: C.dim, h: 1.5), textAlign: TextAlign.center),
      ]),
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
