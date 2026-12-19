// Keeps the restaurant's settings on the device: shows the last saved copy at once (works offline),
// refreshes from the server at start, when the app comes back to the foreground and every few
// minutes, and tells the app to repaint when anything changed.
import 'dart:async';
import 'dart:convert';

import 'package:google_fonts/google_fonts.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'config.dart';

typedef ConfigFetcher = Future<Map<String, dynamic>> Function();

class BrandStore extends ChangeNotifier with WidgetsBindingObserver {
  BrandStore({required this.slug, required this.fetch, Map<String, dynamic>? defaults, this.every = const Duration(minutes: 3)})
      : _config = BrandConfig(defaults ?? const {});

  final String slug;
  final ConfigFetcher fetch;
  final Duration every;
  BrandConfig _config;
  Map<String, dynamic>? _preview;
  Timer? _timer;
  bool _started = false;
  String _lastJson = '';

  /// What the app should show (a preview from the editor wins while it is open).
  BrandConfig get config => _preview == null ? _config : BrandConfig(_preview!);
  BrandConfig get saved => _config;
  String get _key => 'brandConfig:$slug';

  Future<void> start() async {
    if (_started) return;
    _started = true;
    try {
      final p = await SharedPreferences.getInstance();
      final cached = p.getString(_key);
      if (cached != null) {
        _set(Map<String, dynamic>.from(jsonDecode(cached) as Map), save: false);
      }
    } catch (_) {}
    WidgetsBinding.instance.addObserver(this);
    unawaited(refresh());
    _timer = Timer.periodic(every, (_) => refresh());
  }

  Future<void> refresh() async {
    try {
      final j = await fetch();
      if (j.isNotEmpty) _set(j);
    } catch (_) {
      // offline: keep what we have
    }
  }

  void _set(Map<String, dynamic> j, {bool save = true}) {
    // server_time changes on every call; ignore it when deciding whether anything changed
    final cmp = jsonEncode({...j}..remove('server_time'));
    if (cmp == _lastJson) return;
    _lastJson = cmp;
    _config = BrandConfig(j);
    if (save) SharedPreferences.getInstance().then((p) => p.setString(_key, jsonEncode(j))).ignore();
    preloadFonts(_config);
    notifyListeners();
  }

  /// Show unsaved settings (the editor's live preview). Pass null to go back to the saved ones.
  void preview(Map<String, dynamic>? j) {
    _preview = j;
    notifyListeners();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) refresh();
  }

  @override
  void dispose() {
    _timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }
}

/// Fonts the restaurant can pick (all from Google Fonts).
const brandFonts = [
  'Poppins', 'Inter', 'Montserrat', 'Playfair Display', 'Lora', 'DM Sans', 'Manrope', 'Raleway', 'Cormorant Garamond', 'Oswald',
  'Bebas Neue', 'Libre Baskerville', 'Work Sans', 'Nunito', 'Josefin Sans', 'Archivo', 'Space Grotesk', 'Outfit', 'Plus Jakarta Sans',
  'Cinzel', 'Merriweather', 'Rubik', 'Lato', 'Open Sans', 'Roboto', 'Prata', 'Syne', 'Urbanist', 'Fraunces', 'Abril Fatface',
];

/// A text style in one of the brand fonts; falls back to Poppins for a name Google Fonts doesn't know.
TextStyle brandFont(String family, TextStyle style) {
  try {
    return GoogleFonts.getFont(family, textStyle: style);
  } catch (_) {
    return GoogleFonts.poppins(textStyle: style);
  }
}

void preloadFonts(BrandConfig c) {
  for (final f in {c.displayFont, c.bodyFont}) {
    try {
      for (final w in const [FontWeight.w400, FontWeight.w500, FontWeight.w600, FontWeight.w700]) {
        GoogleFonts.getFont(f, fontWeight: w);
      }
    } catch (_) {}
  }
}

/// Repaints every widget (after the colours or fonts changed) without losing screen state.
void repaintAll(BuildContext context) {
  void walk(Element e) {
    e.markNeedsBuild();
    e.visitChildren(walk);
  }

  if (context is Element) context.visitChildren(walk);
}
