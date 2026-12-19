// Holiday decorations drawn over the app: falling snow, hearts, leaves, petals, confetti, rising
// lanterns, fireworks, twinkling sparkles, bats, shamrocks and diyas. They never block a tap, stay
// light on the battery (few particles, paused in the background) and stand still when the phone asks
// for reduced motion.
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'config.dart';

const holidayEffects = {
  'none': 'None',
  'snow': 'Snow',
  'hearts': 'Hearts',
  'fireworks': 'Fireworks',
  'confetti': 'Confetti',
  'leaves': 'Autumn leaves',
  'petals': 'Petals',
  'sparkles': 'Sparkles',
  'bats': 'Bats',
  'shamrocks': 'Shamrocks',
  'lanterns': 'Lanterns',
  'diyas': 'Diyas',
};

class _P {
  _P(this.x, this.y, this.vx, this.vy, this.size, this.rot, this.spin, this.phase, this.color, this.life);
  double x, y, vx, vy, size, rot, spin, phase, life;
  Color color;
}

class HolidayEffects extends StatefulWidget {
  const HolidayEffects({super.key, required this.theme, required this.child, this.enabled = true, this.density = 1});
  final HolidayTheme? theme;
  final Widget child;
  final bool enabled;
  final double density;
  @override
  State<HolidayEffects> createState() => _HolidayEffectsState();
}

class _HolidayEffectsState extends State<HolidayEffects> with SingleTickerProviderStateMixin {
  late final AnimationController _ctl = AnimationController(vsync: this, duration: const Duration(days: 1));
  final _rnd = math.Random(7);
  final _ps = <_P>[];
  Size _size = Size.zero;
  Duration _last = Duration.zero;
  String _effect = 'none';

  @override
  void initState() {
    super.initState();
    _ctl.addListener(_tick);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  @override
  void didUpdateWidget(HolidayEffects old) {
    super.didUpdateWidget(old);
    _sync();
  }

  bool get _still => MediaQuery.maybeDisableAnimationsOf(context) ?? false;

  void _sync() {
    final e = widget.enabled ? (widget.theme?.effect ?? 'none') : 'none';
    if (e != _effect) {
      _effect = e;
      _ps.clear();
    }
    if (_effect == 'none' || _still) {
      _ctl.stop();
    } else if (!_ctl.isAnimating) {
      _last = Duration.zero;
      _ctl.forward(from: 0);
    }
  }

  int get _count => (switch (_effect) {
            'snow' => 46,
            'confetti' => 40,
            'sparkles' => 26,
            'fireworks' => 0,
            'diyas' => 7,
            'lanterns' => 9,
            'bats' => 7,
            _ => 18,
          } *
          widget.density)
      .round();

  List<Color> get _colors {
    final t = widget.theme;
    final a = t?.accent ?? const Color(0xFFF70206), b = t?.accent2 ?? const Color(0xFFFFFFFF);
    return switch (_effect) {
      'snow' => [const Color(0xFFFFFFFF), const Color(0xE6F0F6FF)],
      'leaves' => [const Color(0xFFC0662B), const Color(0xFFE8B007), const Color(0xFF8F3B1B), a],
      'confetti' => [a, b, const Color(0xFFE8B007), const Color(0xFF2B4C9B), const Color(0xFF1F9D55)],
      _ => [a, b],
    };
  }

  _P _spawn({bool anywhere = false}) {
    final w = _size.width, h = _size.height;
    final cs = _colors;
    final c = cs[_rnd.nextInt(cs.length)];
    double r(double a, double b) => a + _rnd.nextDouble() * (b - a);
    switch (_effect) {
      case 'lanterns':
        return _P(r(0, w), anywhere ? r(0, h) : h + 30, r(-6, 6), r(-26, -14), r(14, 22), 0, 0, r(0, 6), c, 1);
      case 'sparkles':
        return _P(r(0, w), r(0, h), 0, 0, r(2, 5), 0, 0, r(0, 6), c, r(0.5, 1));
      case 'diyas':
        return _P(r(10, w - 10), h - r(6, 22), 0, 0, r(14, 18), 0, 0, r(0, 6), c, 1);
      case 'bats':
        return _P(anywhere ? r(0, w) : -30.0, r(40, h * 0.5), r(30, 60), r(-8, 8), r(14, 20), 0, 0, r(0, 6), c, 1);
      default:
        final fall = switch (_effect) { 'snow' => r(22, 55), 'confetti' => r(60, 110), 'hearts' => r(-38, -20), _ => r(30, 60) };
        final double y = anywhere ? r(0, h) : (fall < 0 ? h + 20.0 : -20.0);
        final size = switch (_effect) { 'snow' => r(1.5, 4), 'confetti' => r(4, 8), 'hearts' => r(9, 16), _ => r(8, 14) };
        return _P(r(0, w), y, r(-12, 12), fall, size, r(0, 6.28), r(-2, 2), r(0, 6.28), c, 1);
    }
  }

  // fireworks: bursts of sparks
  final _bursts = <List<_P>>[];
  double _nextBurst = 0;

  void _tick() {
    final now = _ctl.lastElapsedDuration ?? Duration.zero;
    final dt = _last == Duration.zero ? 0.016 : ((now - _last).inMicroseconds / 1e6).clamp(0.0, 0.05);
    _last = now;
    if (_size.isEmpty) return;
    final t = now.inMicroseconds / 1e6;
    if (_effect == 'fireworks') {
      if (t > _nextBurst && _bursts.length < 3) {
        final cs = _colors;
        final cx = _rnd.nextDouble() * _size.width, cy = 60 + _rnd.nextDouble() * _size.height * 0.35;
        final c = cs[_rnd.nextInt(cs.length)];
        _bursts.add([
          for (var i = 0; i < 26; i++)
            () {
              final a = i / 26 * math.pi * 2, sp = 50 + _rnd.nextDouble() * 50;
              return _P(cx, cy, math.cos(a) * sp, math.sin(a) * sp, 2.2, 0, 0, 0, c, 1);
            }(),
        ]);
        _nextBurst = t + 1.2 + _rnd.nextDouble() * 1.6;
      }
      for (final b in _bursts) {
        for (final p in b) {
          p.x += p.vx * dt;
          p.y += p.vy * dt;
          p.vy += 40 * dt;
          p.life -= dt * 0.55;
        }
      }
      _bursts.removeWhere((b) => b.first.life <= 0);
    } else {
      while (_ps.length < _count) {
        _ps.add(_spawn(anywhere: true));
      }
      for (var i = 0; i < _ps.length; i++) {
        final p = _ps[i];
        p.x += (p.vx + math.sin(t * 1.3 + p.phase) * (_effect == 'snow' ? 8 : 14)) * dt;
        p.y += p.vy * dt;
        p.rot += p.spin * dt;
        if (_effect == 'bats') p.y += math.sin(t * 6 + p.phase) * 0.6;
        final out = p.y > _size.height + 30 || p.y < -40 || p.x < -40 || p.x > _size.width + 40;
        if (out && _effect != 'sparkles' && _effect != 'diyas') _ps[i] = _spawn();
      }
    }
    setState(() {});
  }

  @override
  void dispose() {
    _ctl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_effect == 'none') return widget.child;
    return Stack(children: [
      widget.child,
      Positioned.fill(
        child: IgnorePointer(
          child: ExcludeSemantics(
            child: RepaintBoundary(
              child: LayoutBuilder(builder: (context, c) {
                if (c.biggest != _size) {
                  _size = c.biggest;
                  if (_ps.isNotEmpty) _ps.clear();
                }
                if (_still && _ps.isEmpty && _effect != 'fireworks') {
                  for (var i = 0; i < _count ~/ 2; i++) {
                    _ps.add(_spawn(anywhere: true));
                  }
                }
                final t = (_ctl.lastElapsedDuration?.inMicroseconds ?? 0) / 1e6;
                return CustomPaint(painter: _FxPainter(_effect, _ps, _bursts, t));
              }),
            ),
          ),
        ),
      ),
    ]);
  }
}

class _FxPainter extends CustomPainter {
  _FxPainter(this.effect, this.ps, this.bursts, this.t);
  final String effect;
  final List<_P> ps;
  final List<List<_P>> bursts;
  final double t;

  static final _glyphs = <String, TextPainter>{};
  TextPainter _glyph(String g, double size, Color c) {
    final key = '$g|${size.round()}|${c.toARGB32()}';
    return _glyphs.putIfAbsent(key, () {
      if (_glyphs.length > 200) _glyphs.clear();
      return TextPainter(text: TextSpan(text: g, style: TextStyle(fontSize: size, color: c, height: 1)), textDirection: TextDirection.ltr)..layout();
    });
  }

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint();
    if (effect == 'fireworks') {
      for (final b in bursts) {
        for (final p in b) {
          paint.color = p.color.withValues(alpha: p.life.clamp(0, 1) * 0.9);
          canvas.drawCircle(Offset(p.x, p.y), p.size, paint);
        }
      }
      return;
    }
    for (final p in ps) {
      switch (effect) {
        case 'snow':
          paint.color = p.color.withValues(alpha: 0.75);
          canvas.drawCircle(Offset(p.x, p.y), p.size, paint);
        case 'confetti':
          paint.color = p.color.withValues(alpha: 0.85);
          canvas.save();
          canvas.translate(p.x, p.y);
          canvas.rotate(p.rot);
          canvas.drawRect(Rect.fromCenter(center: Offset.zero, width: p.size, height: p.size * 0.45 * (1 + math.sin(t * 5 + p.phase).abs())), paint);
          canvas.restore();
        case 'leaves' || 'petals':
          paint.color = p.color.withValues(alpha: effect == 'petals' ? 0.6 : 0.8);
          canvas.save();
          canvas.translate(p.x, p.y);
          canvas.rotate(p.rot);
          canvas.drawOval(Rect.fromCenter(center: Offset.zero, width: p.size, height: p.size * (effect == 'petals' ? 0.7 : 0.5)), paint);
          canvas.restore();
        case 'sparkles':
          final a = (0.5 + 0.5 * math.sin(t * 2.4 + p.phase)) * p.life;
          paint
            ..color = p.color.withValues(alpha: a * 0.9)
            ..strokeWidth = 1.2;
          final s = p.size * (0.6 + a);
          canvas.drawLine(Offset(p.x - s, p.y), Offset(p.x + s, p.y), paint);
          canvas.drawLine(Offset(p.x, p.y - s), Offset(p.x, p.y + s), paint);
        default:
          final g = switch (effect) {
            'hearts' => '♥',
            'bats' => '🦇',
            'shamrocks' => '☘',
            'lanterns' => '🏮',
            'diyas' => '🪔',
            _ => '•',
          };
          final tp = _glyph(g, p.size, p.color.withValues(alpha: effect == 'hearts' ? 0.7 : 0.85));
          final glow = effect == 'diyas' ? 0.75 + 0.25 * math.sin(t * 3 + p.phase) : 1.0;
          canvas.saveLayer(null, Paint()..color = Color.fromRGBO(0, 0, 0, glow));
          tp.paint(canvas, Offset(p.x - tp.width / 2, p.y - tp.height / 2));
          canvas.restore();
      }
    }
  }

  @override
  bool shouldRepaint(_FxPainter old) => true;
}

/// The holiday banner (home screens). Tapping it follows the theme's button route.
class HolidayBanner extends StatelessWidget {
  const HolidayBanner({super.key, required this.theme, required this.textStyle, this.onTap, this.onClose, this.radius = 18});
  final HolidayTheme theme;
  final TextStyle textStyle;
  final VoidCallback? onTap, onClose;
  final double radius;
  @override
  Widget build(BuildContext context) {
    final a = theme.accent ?? const Color(0xFFF70206);
    final b = theme.accent2 ?? a;
    final onA = a.computeLuminance() > 0.55 ? const Color(0xFF111111) : const Color(0xFFFFFFFF);
    return Semantics(
      button: onTap != null,
      label: '${theme.name}. ${theme.title} ${theme.subtitle}',
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.fromLTRB(16, 14, 10, 14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(radius),
            gradient: LinearGradient(colors: [a, Color.lerp(a, b, 0.55)!], begin: Alignment.topLeft, end: Alignment.bottomRight),
          ),
          child: Row(children: [
            if (theme.emoji.isNotEmpty) Padding(padding: const EdgeInsets.only(right: 12), child: Text(theme.emoji, style: const TextStyle(fontSize: 26))),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                if (theme.title.isNotEmpty) Text(theme.title, style: textStyle.copyWith(color: onA, fontSize: 16, fontWeight: FontWeight.w700)),
                if (theme.subtitle.isNotEmpty)
                  Padding(padding: const EdgeInsets.only(top: 2), child: Text(theme.subtitle, style: textStyle.copyWith(color: onA.withValues(alpha: 0.88), fontSize: 12.5))),
              ]),
            ),
            if (theme.ctaLabel.isNotEmpty && onTap != null)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                decoration: BoxDecoration(color: onA, borderRadius: BorderRadius.circular(999)),
                child: Text(theme.ctaLabel, style: textStyle.copyWith(color: a, fontSize: 12, fontWeight: FontWeight.w600)),
              ),
            if (onClose != null)
              IconButton(
                onPressed: onClose,
                tooltip: 'Hide',
                visualDensity: VisualDensity.compact,
                icon: Icon(Icons.close_rounded, size: 18, color: onA.withValues(alpha: 0.8)),
              ),
          ]),
        ),
      ),
    );
  }
}
