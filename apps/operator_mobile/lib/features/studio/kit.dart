// Building blocks for App studio: load a settings section, edit it, save it with a version
// check (two people editing never overwrite each other silently), see its history and roll
// back. Plus generic editors so every field the apps read can be changed here.
import 'dart:convert';

import 'package:api_contracts/api_contracts.dart';
import 'package:brand_kit/brand_kit.dart';
import 'package:design_tokens_kit/design_tokens_kit.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../../brand.dart';
import '../../pcd.dart';
import '../../state.dart';
import '../../widgets.dart';

Json deepCopy(Object? j) => j == null ? <String, dynamic>{} : asJson(jsonDecode(jsonEncode(j)));

/// Where the customer app's bundled pictures (`asset:<file>`) are served on the web.
const customerAssetBase = 'https://kuro-2.github.io/Restaurant-Operation-System-App/assets/assets/pcd/';

/// The live map stored at [parent][key], so edits land in [parent]. (asJson returns a copy.)
Json sub(Map parent, Object key) {
  final v = parent[key];
  if (v is Map<String, dynamic>) return v;
  final m = v is Map ? Map<String, dynamic>.from(v) : <String, dynamic>{};
  parent[key] = m;
  return m;
}

/// The live map at [list][i].
Json itemAt(List list, int i) {
  final v = list[i];
  if (v is Map<String, dynamic>) return v;
  final m = v is Map ? Map<String, dynamic>.from(v) : <String, dynamic>{};
  list[i] = m;
  return m;
}

String nice(String key) {
  final s = key.replaceAll('_', ' ').trim();
  return s.isEmpty ? s : s[0].toUpperCase() + s.substring(1);
}

void openPage(BuildContext context, Widget page) => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page));

// ---------------------------------------------------------------------------------------------
// Section page: load → edit → save (with version check) → history / restore

typedef SectionBuilder = List<Widget> Function(BuildContext context, Json data, VoidCallback touch);

class SectionPage extends ConsumerStatefulWidget {
  const SectionPage({super.key, required this.section, required this.title, this.sub, required this.builder, this.minRole = 'BRAND_HQ_ADMIN', this.prepare, this.beforeSave});
  final String section, title, minRole;
  final String? sub;
  final SectionBuilder builder;

  /// Shapes the loaded data for editing (e.g. merges in built-in defaults).
  final Json Function(Json loaded)? prepare;

  /// Shapes the data before it is saved.
  final Json Function(Json edited)? beforeSave;

  @override
  ConsumerState<SectionPage> createState() => _SectionPageState();
}

class _SectionPageState extends ConsumerState<SectionPage> {
  Json? data;
  int? version;
  bool dirty = false, saving = false, canEdit = false;
  Object? error;
  int rev = 0; // bumps on load/restore so text fields pick up new values

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final ctx = ref.read(storeContextProvider)!;
    setState(() => error = null);
    try {
      final c = await ref.read(opApiProvider).appConfig(ctx.brandId);
      final loaded = deepCopy(c[widget.section]);
      setState(() {
        data = widget.prepare == null ? loaded : widget.prepare!(loaded);
        version = asJson(c['versions'])[widget.section] as int?;
        canEdit = widget.section == 'holidays' ? c['can_edit_holidays'] == true : c['can_edit'] == true;
        dirty = false;
        rev++;
      });
    } catch (e) {
      setState(() => error = e);
    }
  }

  void _touch() => setState(() => dirty = true);

  Future<void> _save() async {
    final ctx = ref.read(storeContextProvider)!;
    setState(() => saving = true);
    final out = widget.beforeSave == null ? data! : widget.beforeSave!(deepCopy(data));
    final r = await act(context, () => ref.read(opApiProvider).saveAppConfig(ctx.brandId, widget.section, out, expectedVersion: version),
        done: 'Published. Phones pick it up within a few minutes (or on next open).');
    if (!mounted) return;
    setState(() {
      saving = false;
      if (r != null) {
        version = r['version'] as int?;
        dirty = false;
      }
    });
    if (r != null) kitchenBrand.refresh();
  }

  Future<void> _history() async {
    final ctx = ref.read(storeContextProvider)!;
    final api = ref.read(opApiProvider);
    final list = await act(context, () => api.appConfigHistory(ctx.brandId, widget.section));
    if (list == null || !mounted) return;
    final pick = await showModalBottomSheet<int>(
      context: context,
      showDragHandle: true,
      builder: (c) => ListView(shrinkWrap: true, padding: const EdgeInsets.fromLTRB(16, 0, 16, 24), children: [
        Text('Saved versions', style: Theme.of(c).textTheme.titleLarge),
        const SizedBox(height: 6),
        Text('Pick one to put it back live. The current version stays in this list.', style: Theme.of(c).textTheme.bodySmall),
        const SizedBox(height: 8),
        if (list.isEmpty) const Padding(padding: EdgeInsets.all(16), child: Text('Nothing saved yet.')),
        for (final h in list)
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text('Version ${h['version']}${h['version'] == version ? ' · live' : ''}'),
            subtitle: Text('${clock(DateTime.tryParse('${h['saved_at']}'))} · ${h['by'] ?? 'system'}${(h['note'] ?? '') != '' ? ' · ${h['note']}' : ''}'),
            trailing: h['version'] == version ? null : const Icon(Icons.restore),
            onTap: h['version'] == version ? null : () => Navigator.pop(c, h['version'] as int),
          ),
      ]),
    );
    if (pick == null || !mounted) return;
    final r = await act(context, () => api.restoreAppConfig(ctx.brandId, widget.section, pick), done: 'Version $pick is live again.');
    if (r != null) {
      kitchenBrand.refresh();
      _load();
    }
  }

  Future<bool> _confirmLeave() async {
    if (!dirty) return true;
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Leave without publishing?'),
        content: const Text('Your changes are not live yet.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Keep editing')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Discard')),
        ],
      ),
    );
    return ok == true;
  }

  @override
  Widget build(BuildContext context) {
    final t = context.qsr;
    return PopScope(
      canPop: !dirty,
      onPopInvokedWithResult: (did, _) async {
        if (did) return;
        if (await _confirmLeave() && context.mounted) Navigator.of(context).pop();
      },
      child: Scaffold(
        appBar: AppBar(
          title: PcdTitle(widget.title, sub: widget.sub),
          actions: [
            IconButton(tooltip: 'History', onPressed: data == null ? null : _history, icon: const Icon(Icons.history)),
            IconButton(tooltip: 'Reload', onPressed: _load, icon: const Icon(Icons.refresh)),
          ],
        ),
        body: error != null
            ? ErrorView(error: error!, onRetry: _load)
            : data == null
                ? const Center(child: CircularProgressIndicator())
                : AbsorbPointer(
                    absorbing: !canEdit,
                    child: Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 760),
                        child: ListView(
                          key: ValueKey(rev),
                          padding: const EdgeInsets.fromLTRB(16, 4, 16, 120),
                          children: [
                            if (!canEdit)
                              Padding(
                                padding: const EdgeInsets.only(bottom: 12),
                                child: QsrCard(color: t.blush, child: const Text('View only. Ask a Brand HQ admin to change these settings.')),
                              ),
                            ...widget.builder(context, data!, _touch),
                          ],
                        ),
                      ),
                    ),
                  ),
        bottomNavigationBar: !dirty
            ? null
            : SafeArea(
                child: Container(
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
                  decoration: BoxDecoration(color: t.surface, border: Border(top: BorderSide(color: t.line))),
                  child: Row(children: [
                    Expanded(child: Text('Unpublished changes', style: ts(13, w: w6, c: t.ink))),
                    TextButton(onPressed: saving ? null : _load, child: const Text('Discard')),
                    const SizedBox(width: 8),
                    FilledButton(onPressed: saving ? null : _save, child: Text(saving ? 'Publishing…' : 'Publish')),
                  ]),
                ),
              ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------------------------
// Field editors

class Field extends StatelessWidget {
  const Field({super.key, required this.label, required this.value, required this.onChanged, this.hint, this.lines = 1, this.number = false, this.helper});
  final String label;
  final String value;
  final ValueChanged<String> onChanged;
  final String? hint, helper;
  final int lines;
  final bool number;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: TextFormField(
          key: ValueKey(label), // a different field taking this slot gets a fresh box
          initialValue: value,
          minLines: lines > 1 ? 2 : 1,
          maxLines: lines,
          keyboardType: number ? const TextInputType.numberWithOptions(decimal: true) : (lines > 1 ? TextInputType.multiline : TextInputType.text),
          inputFormatters: number ? [FilteringTextInputFormatter.allow(RegExp(r'[0-9.\-]'))] : null,
          decoration: InputDecoration(labelText: label, hintText: hint, helperText: helper, helperMaxLines: 3),
          onChanged: onChanged,
        ),
      );
}

class Toggle extends StatelessWidget {
  const Toggle({super.key, required this.label, required this.value, required this.onChanged, this.sub});
  final String label;
  final String? sub;
  final bool value;
  final ValueChanged<bool> onChanged;
  @override
  Widget build(BuildContext context) => SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: Text(label),
        subtitle: sub == null ? null : Text(sub!),
        value: value,
        onChanged: onChanged,
      );
}

class Pick<T> extends StatelessWidget {
  const Pick({super.key, required this.label, required this.value, required this.items, required this.onChanged});
  final String label;
  final T value;
  final Map<T, String> items;
  final ValueChanged<T> onChanged;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: DropdownButtonFormField<T>(
          initialValue: items.containsKey(value) ? value : null,
          isExpanded: true,
          decoration: InputDecoration(labelText: label),
          items: [for (final e in items.entries) DropdownMenuItem(value: e.key, child: Text(e.value, overflow: TextOverflow.ellipsis))],
          onChanged: (v) => v == null ? null : onChanged(v),
        ),
      );
}

const _swatches = [
  '#F70206', '#D60005', '#C8102E', '#E8B007', '#F4A100', '#17804A', '#1E7B4A', '#0B6E99', '#3B5BDB', '#7B2CBF',
  '#C2185B', '#FF6F91', '#111111', '#171717', '#222222', '#3A3A3A', '#6B6B68', '#A3A3A0', '#F3F3F2', '#FFFFFF',
];

/// A colour slot: swatch, hex field and quick picks. Accepts #RRGGBB or #AARRGGBB.
class ColorField extends StatefulWidget {
  const ColorField({super.key, required this.label, required this.value, required this.onChanged});
  final String label;
  final String value;
  final ValueChanged<String> onChanged;
  @override
  State<ColorField> createState() => _ColorFieldState();
}

class _ColorFieldState extends State<ColorField> {
  late final ctl = TextEditingController(text: widget.value);
  String? err;

  void _set(String v) {
    v = v.trim().toUpperCase();
    if (!v.startsWith('#')) v = '#$v';
    final ok = RegExp(r'^#([0-9A-F]{6}|[0-9A-F]{8})$').hasMatch(v);
    setState(() => err = ok ? null : 'Use #RRGGBB');
    if (ok) widget.onChanged(v);
  }

  // "Reset to PCD colours" and "Use these colours in the other app" change the value from
  // outside: show it, so a later edit never saves a mix of old and new colours.
  @override
  void didUpdateWidget(ColorField old) {
    super.didUpdateWidget(old);
    if (widget.value != old.value && widget.value.toUpperCase() != ctl.text.trim().toUpperCase()) {
      ctl.text = widget.value;
      err = null;
    }
  }

  @override
  void dispose() {
    ctl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = hexColor(ctl.text) ?? Colors.transparent;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(children: [
        InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: () async {
            final v = await showDialog<String>(
              context: context,
              builder: (d) => AlertDialog(
                title: Text(widget.label),
                content: Wrap(spacing: 8, runSpacing: 8, children: [
                  for (final s in _swatches)
                    InkWell(
                      onTap: () => Navigator.pop(d, s),
                      child: Container(width: 36, height: 36, decoration: BoxDecoration(color: hexColor(s), borderRadius: BorderRadius.circular(8), border: Border.all(color: context.qsr.line))),
                    ),
                ]),
              ),
            );
            if (v != null) {
              ctl.text = v;
              _set(v);
            }
          },
          child: Container(width: 44, height: 44, decoration: BoxDecoration(color: c, borderRadius: BorderRadius.circular(10), border: Border.all(color: context.qsr.line))),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: TextField(
            controller: ctl,
            decoration: InputDecoration(labelText: widget.label, errorText: err, isDense: true),
            onChanged: _set,
          ),
        ),
      ]),
    );
  }
}

/// Upload a picture or video to the brand's public folder; returns its address.
Future<String?> uploadAsset(BuildContext context, WidgetRef ref, {bool video = false}) async {
  final ctx = ref.read(storeContextProvider)!;
  final x = video ? await ImagePicker().pickVideo(source: ImageSource.gallery) : await ImagePicker().pickImage(source: ImageSource.gallery, maxWidth: 2400, maxHeight: 2400, imageQuality: 88);
  if (x == null || !context.mounted) return null;
  final bytes = await x.readAsBytes();
  if (!context.mounted) return null;
  return act(context, () => ref.read(opApiProvider).uploadBrandAsset(ctx.brandId, bytes, fileName: x.name), done: 'Uploaded.');
}

/// Shows a stored picture: an uploaded address or a picture bundled with the apps.
class AssetThumb extends StatelessWidget {
  const AssetThumb(this.src, {super.key, this.size = 56, this.contain = false, this.dark = true});
  final String src;
  final double size;
  final bool contain, dark;
  @override
  Widget build(BuildContext context) {
    final fit = contain ? BoxFit.contain : BoxFit.cover;
    Widget img;
    if (src.isEmpty) {
      img = Icon(Icons.image_outlined, color: context.qsr.muted);
    } else if (src.toLowerCase().endsWith('.mp4')) {
      img = Icon(Icons.movie_outlined, color: context.qsr.muted);
    } else if (src.startsWith('http')) {
      img = Image.network(src, fit: fit, errorBuilder: (_, _, _) => Icon(Icons.broken_image_outlined, color: context.qsr.muted));
    } else {
      final f = src.startsWith('asset:') ? src.substring(6) : src;
      // Pictures the customer app ships with aren't all bundled here: show the copy on the hosted customer site.
      img = Image.asset('assets/pcd/$f',
          fit: fit,
          errorBuilder: (_, _, _) => Image.network('$customerAssetBase$f', fit: fit, errorBuilder: (_, _, _) => Icon(Icons.image_outlined, color: context.qsr.muted)));
    }
    return Container(
      width: size,
      height: size,
      clipBehavior: Clip.antiAlias,
      padding: contain ? const EdgeInsets.all(6) : EdgeInsets.zero,
      decoration: BoxDecoration(color: dark ? const Color(0xFF111111) : Colors.white, borderRadius: BorderRadius.circular(10), border: Border.all(color: context.qsr.line)),
      child: Center(child: img),
    );
  }
}

/// A picture slot: preview, address field and an Upload button.
class AssetField extends ConsumerStatefulWidget {
  const AssetField({super.key, required this.label, required this.value, required this.onChanged, this.video = false, this.contain = false});
  final String label, value;
  final ValueChanged<String> onChanged;
  final bool video, contain;
  @override
  ConsumerState<AssetField> createState() => _AssetFieldState();
}

class _AssetFieldState extends ConsumerState<AssetField> {
  late final ctl = TextEditingController(text: widget.value);
  @override
  void dispose() {
    ctl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: Row(children: [
          AssetThumb(ctl.text, contain: widget.contain),
          const SizedBox(width: 12),
          Expanded(
            child: TextField(
              controller: ctl,
              decoration: InputDecoration(labelText: widget.label, isDense: true, helperText: 'Upload, or paste an https address'),
              onChanged: (v) {
                setState(() {});
                widget.onChanged(v.trim());
              },
            ),
          ),
          const SizedBox(width: 8),
          IconButton.filledTonal(
            tooltip: 'Upload',
            onPressed: () async {
              final url = await uploadAsset(context, ref, video: widget.video);
              if (url == null) return;
              setState(() => ctl.text = url);
              widget.onChanged(url);
            },
            icon: const Icon(Icons.upload),
          ),
        ]),
      );
}

// ---------------------------------------------------------------------------------------------
// Generic JSON editing: every key of an object gets a field that fits its value.

const _longKeys = {'answer', 'body', 'desc', 'description', 'vibe', 'about', 'note', 'subtitle', 'fallback', 'greeting', 'picks', 'happy_hour', 'terms', 'where', 'label'};
const _assetKeys = {'img', 'image', 'image_url', 'poster', 'logo_url', 'mark_url', 'photo', 'icon'};
const _videoKeys = {'video'};
const _lineListKeys = {'questions', 'prompts', 'perks'};

/// Edits one JSON object in place. Strings, numbers, true/false, lists of words and
/// pictures get their own controls; anything deeper is edited as JSON text.
class JsonFields extends StatelessWidget {
  const JsonFields({super.key, required this.data, required this.touch, this.skip = const {}, this.labels = const {}, this.order = const []});
  final Json data;
  final VoidCallback touch;
  final Set<String> skip;
  final Map<String, String> labels;
  final List<String> order;

  @override
  Widget build(BuildContext context) {
    final keys = [
      for (final k in order) if (data.containsKey(k) && !skip.contains(k)) k,
      for (final k in data.keys) if (!order.contains(k) && !skip.contains(k)) k,
    ];
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [for (final k in keys) _field(context, k)]);
  }

  Widget _field(BuildContext context, String k) {
    final v = data[k];
    final label = labels[k] ?? nice(k);
    if (v is bool) {
      return Toggle(label: label, value: v, onChanged: (b) {
        data[k] = b;
        touch();
        (context as Element).markNeedsBuild();
      });
    }
    if (v is num) {
      return Field(label: label, value: '$v', number: true, onChanged: (s) {
        final n = num.tryParse(s);
        if (n != null) {
          data[k] = n is double && n == n.roundToDouble() && v is int ? n.toInt() : n;
          touch();
        }
      });
    }
    if (v is String && (_assetKeys.contains(k) || _videoKeys.contains(k))) {
      return AssetField(label: label, value: v, video: _videoKeys.contains(k), onChanged: (s) {
        data[k] = s;
        touch();
      });
    }
    if (v is String && v.startsWith('#') && hexColor(v) != null) {
      return ColorField(label: label, value: v, onChanged: (s) {
        data[k] = s;
        touch();
      });
    }
    if (v is String || v == null) {
      final s = (v ?? '') as String;
      return Field(label: label, value: s, lines: _longKeys.contains(k) || s.length > 60 ? 5 : 1, onChanged: (x) {
        data[k] = x;
        touch();
      });
    }
    if (v is List && v.every((e) => e is String || e is num)) {
      final lines = _lineListKeys.contains(k);
      return Field(
        label: label,
        value: v.join(lines ? '\n' : ', '),
        lines: lines ? 6 : 2,
        helper: lines ? 'One per line' : 'Separate with commas',
        onChanged: (x) {
          final parts = x.split(lines ? '\n' : ',').map((e) => e.trim()).where((e) => e.isNotEmpty);
          data[k] = v.isNotEmpty && v.first is num ? [for (final p in parts) num.tryParse(p) ?? 0] : parts.toList();
          touch();
        },
      );
    }
    // nested objects / lists of objects: JSON text (advanced)
    return _JsonText(label: label, value: v, onChanged: (j) {
      data[k] = j;
      touch();
    });
  }
}

class _JsonText extends StatefulWidget {
  const _JsonText({required this.label, required this.value, required this.onChanged});
  final String label;
  final Object? value;
  final ValueChanged<Object?> onChanged;
  @override
  State<_JsonText> createState() => _JsonTextState();
}

class _JsonTextState extends State<_JsonText> {
  String? err;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: TextFormField(
          initialValue: const JsonEncoder.withIndent('  ').convert(widget.value),
          minLines: 3,
          maxLines: 12,
          style: const TextStyle(fontFamily: 'monospace', fontSize: 12.5),
          decoration: InputDecoration(labelText: '${widget.label} (advanced)', errorText: err),
          onChanged: (s) {
            try {
              widget.onChanged(jsonDecode(s));
              setState(() => err = null);
            } catch (_) {
              setState(() => err = 'Not valid JSON yet');
            }
          },
        ),
      );
}

/// A list of objects: open one to edit it, add (copies the shape of the first), remove,
/// hide/show and reorder.
class ListEditor extends StatefulWidget {
  const ListEditor({super.key, required this.title, required this.items, required this.touch, this.titleOf, this.subOf, this.template, this.onRemoved, this.labels = const {}, this.order = const [], this.skip = const {}, this.canHide = true, this.help});
  final String title;
  final List<dynamic> items;
  final VoidCallback touch;
  final String Function(Json)? titleOf, subOf;
  final Json Function()? template;
  final void Function(Json removed)? onRemoved;
  final Map<String, String> labels;
  final List<String> order;
  final Set<String> skip;
  final bool canHide;
  final String? help;
  @override
  State<ListEditor> createState() => _ListEditorState();
}

class _ListEditorState extends State<ListEditor> {
  int rev = 0;

  String _title(Json j) => widget.titleOf?.call(j) ?? '${j['name'] ?? j['title'] ?? j['h1'] ?? j['key'] ?? j['id'] ?? j['q'] ?? 'Item'}';

  Json _blank() {
    if (widget.template != null) return widget.template!();
    if (widget.items.isEmpty) return {'name': ''};
    final first = asJson(widget.items.first);
    return {
      for (final e in first.entries)
        e.key: switch (e.value) {
          bool _ => false,
          num _ => 0,
          List _ => [],
          Map _ => <String, dynamic>{},
          _ => '',
        },
    };
  }

  void _changed() {
    widget.touch();
    setState(() => rev++);
  }

  @override
  Widget build(BuildContext context) {
    final t = context.qsr;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      SectionTitle(widget.title, action: 'Add', onAction: () {
        widget.items.add(_blank());
        _changed();
      }),
      if (widget.help != null) Padding(padding: const EdgeInsets.only(bottom: 8), child: Text(widget.help!, style: Theme.of(context).textTheme.bodySmall)),
      if (widget.items.isEmpty) Padding(padding: const EdgeInsets.only(bottom: 12), child: Text('None yet.', style: Theme.of(context).textTheme.bodySmall)),
      for (var i = 0; i < widget.items.length; i++)
        Builder(builder: (context) {
          final j = itemAt(widget.items, i);
          final hidden = j['hidden'] == true || j['deleted'] == true;
          final pic = '${j['img'] ?? j['image'] ?? j['poster'] ?? j['image_url'] ?? ''}';
          return Card(
            key: ValueKey('$rev-$i'),
            margin: const EdgeInsets.only(bottom: 8),
            child: ExpansionTile(
              shape: const Border(),
              leading: pic.isNotEmpty ? AssetThumb(pic, size: 40) : null,
              title: Text(_title(j).isEmpty ? '(untitled)' : _title(j), style: ts(14, w: w6, c: hidden ? t.muted : t.ink), maxLines: 1, overflow: TextOverflow.ellipsis),
              subtitle: widget.subOf == null && !hidden ? null : Text([if (hidden) 'Hidden', if (widget.subOf != null) widget.subOf!(j)].where((e) => e.isNotEmpty).join(' · '), maxLines: 1, overflow: TextOverflow.ellipsis),
              childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              children: [
                JsonFields(data: j, touch: widget.touch, labels: widget.labels, order: widget.order, skip: {'hidden', 'deleted', ...widget.skip}),
                Wrap(spacing: 4, children: [
                  if (i > 0)
                    TextButton.icon(onPressed: () {
                      final x = widget.items.removeAt(i);
                      widget.items.insert(i - 1, x);
                      _changed();
                    }, icon: const Icon(Icons.arrow_upward, size: 18), label: const Text('Up')),
                  if (i < widget.items.length - 1)
                    TextButton.icon(onPressed: () {
                      final x = widget.items.removeAt(i);
                      widget.items.insert(i + 1, x);
                      _changed();
                    }, icon: const Icon(Icons.arrow_downward, size: 18), label: const Text('Down')),
                  if (widget.canHide)
                    TextButton.icon(onPressed: () {
                      if (hidden) {
                        j.remove('hidden');
                      } else {
                        j['hidden'] = true;
                      }
                      _changed();
                    }, icon: Icon(hidden ? Icons.visibility : Icons.visibility_off, size: 18), label: Text(hidden ? 'Show' : 'Hide')),
                  TextButton.icon(
                    style: TextButton.styleFrom(foregroundColor: t.chili),
                    onPressed: () {
                      final x = asJson(widget.items.removeAt(i));
                      widget.onRemoved?.call(x);
                      _changed();
                    },
                    icon: const Icon(Icons.delete_outline, size: 18),
                    label: const Text('Remove'),
                  ),
                ]),
              ],
            ),
          );
        }),
      const SizedBox(height: 8),
    ]);
  }
}

/// Simple key → text editor (the apps' wording).
class StringsEditor extends StatefulWidget {
  const StringsEditor({super.key, required this.map, required this.touch, this.labels = const {}});
  final Json map;
  final VoidCallback touch;
  final Map<String, String> labels;
  @override
  State<StringsEditor> createState() => _StringsEditorState();
}

class _StringsEditorState extends State<StringsEditor> {
  @override
  Widget build(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        SectionTitle('Wording', action: 'Add', onAction: () async {
          final k = TextEditingController();
          final key = await showDialog<String>(
            context: context,
            builder: (c) => AlertDialog(
              title: const Text('New text'),
              content: TextField(controller: k, decoration: const InputDecoration(labelText: 'Key (e.g. home_greeting)')),
              actions: [TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')), FilledButton(onPressed: () => Navigator.pop(c, k.text.trim()), child: const Text('Add'))],
            ),
          );
          if (key == null || key.isEmpty) return;
          setState(() => widget.map[key.toLowerCase().replaceAll(RegExp(r'[^a-z0-9_]'), '_')] = '');
          widget.touch();
        }),
        for (final k in widget.map.keys.toList())
          Field(label: widget.labels[k] ?? nice(k), value: '${widget.map[k] ?? ''}', lines: '${widget.map[k]}'.length > 50 ? 3 : 1, onChanged: (v) {
            widget.map[k] = v;
            widget.touch();
          }),
      ]);
}
