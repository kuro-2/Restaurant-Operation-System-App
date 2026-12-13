// Renders Pip app icons + splash images for both apps from the design-system mascot SVG.
//
//   cd packages/design_tokens_kit
//   flutter test tool/render_app_icons_test.dart
//
// Writes straight into apps/*/android, apps/*/ios and apps/*/web. Icons are written as opaque RGB PNGs
// (the App Store rejects icons with an alpha channel); splash images keep transparency.
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:design_tokens_kit/design_tokens_kit.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';

class IconStyle {
  const IconStyle(this.background, this.mood, this.ink);
  final ui.Color? background; // null = transparent
  final PipMood mood;
  final String ink;
}

const customer = IconStyle(ui.Color(0xFFFFEBD9), PipMood.excited, '#2b1a14');
const operator = IconStyle(ui.Color(0xFF2B1A14), PipMood.cooking, '#ffb703');

Future<Uint8List> render(IconStyle style, int size, {double scale = .8, bool transparent = false}) async {
  final svg = PipMascot.svg(style.mood, magenta: '#c2107a', onMagenta: '#ffffff', ink: style.ink);
  final info = await vg.loadPicture(SvgStringLoader(svg), null);
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  if (!transparent && style.background != null) {
    canvas.drawRect(ui.Rect.fromLTWH(0, 0, size.toDouble(), size.toDouble()), ui.Paint()..color = style.background!);
  }
  final box = size * scale;
  final k = box / info.size.width;
  canvas.translate((size - box) / 2, (size - box) / 2 + size * .02);
  canvas.scale(k, k);
  canvas.drawPicture(info.picture);
  final image = await recorder.endRecording().toImage(size, size);
  final rgba = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!.buffer.asUint8List();
  info.picture.dispose();
  return encodePng(rgba, size, size, alpha: transparent);
}

// ---------- minimal PNG encoder (RGB or RGBA, filter 0) ----------
final _crcTable = List<int>.generate(256, (n) {
  var c = n;
  for (var k = 0; k < 8; k++) {
    c = (c & 1) != 0 ? 0xEDB88320 ^ (c >> 1) : c >> 1;
  }
  return c;
});

int _crc(List<int> bytes) {
  var c = 0xFFFFFFFF;
  for (final b in bytes) {
    c = _crcTable[(c ^ b) & 0xFF] ^ (c >> 8);
  }
  return c ^ 0xFFFFFFFF;
}

Uint8List encodePng(Uint8List rgba, int w, int h, {required bool alpha}) {
  final channels = alpha ? 4 : 3;
  final raw = BytesBuilder();
  for (var y = 0; y < h; y++) {
    raw.addByte(0);
    for (var x = 0; x < w; x++) {
      final i = (y * w + x) * 4;
      raw.add(rgba.sublist(i, i + channels));
    }
  }
  final out = BytesBuilder()..add([137, 80, 78, 71, 13, 10, 26, 10]);
  void chunk(String type, List<int> data) {
    final td = [...type.codeUnits, ...data];
    out
      ..add((ByteData(4)..setUint32(0, data.length)).buffer.asUint8List())
      ..add(td)
      ..add((ByteData(4)..setUint32(0, _crc(td))).buffer.asUint8List());
  }

  final ihdr = ByteData(13)
    ..setUint32(0, w)
    ..setUint32(4, h)
    ..setUint8(8, 8)
    ..setUint8(9, alpha ? 6 : 2);
  chunk('IHDR', ihdr.buffer.asUint8List());
  chunk('IDAT', ZLibCodec(level: 9).encode(raw.takeBytes()));
  chunk('IEND', const []);
  return out.takeBytes();
}

Future<void> write(String path, Future<Uint8List> bytes) async {
  final f = File(path);
  await f.parent.create(recursive: true);
  await f.writeAsBytes(await bytes);
}

void main() {
  testWidgets('render app icons and splash images', (tester) async {
    await tester.runAsync(() async {
      for (final (app, style) in [('customer_mobile', customer), ('operator_mobile', operator)]) {
        final root = '../../apps/$app';
        // Android launcher icons
        for (final (dir, px) in [('mdpi', 48), ('hdpi', 72), ('xhdpi', 96), ('xxhdpi', 144), ('xxxhdpi', 192)]) {
          await write('$root/android/app/src/main/res/mipmap-$dir/ic_launcher.png', render(style, px));
        }
        // Android splash: pre-12 centered bitmap, 12+ splash icon (240dp box, artwork inside the 160dp circle)
        await write('$root/android/app/src/main/res/drawable-xxhdpi/splash_pip.png', render(style, 384, scale: .9, transparent: true));
        await write('$root/android/app/src/main/res/drawable-xxhdpi/splash_icon.png', render(style, 720, scale: .5, transparent: true));
        // iOS app icons (opaque)
        final ios = '$root/ios/Runner/Assets.xcassets/AppIcon.appiconset';
        for (final (name, px) in [
          ('20x20@1x', 20), ('20x20@2x', 40), ('20x20@3x', 60), ('29x29@1x', 29), ('29x29@2x', 58), ('29x29@3x', 87),
          ('40x40@1x', 40), ('40x40@2x', 80), ('40x40@3x', 120), ('60x60@2x', 120), ('60x60@3x', 180),
          ('76x76@1x', 76), ('76x76@2x', 152), ('83.5x83.5@2x', 167), ('1024x1024@1x', 1024),
        ]) {
          await write('$ios/Icon-App-$name.png', render(style, px));
        }
        // iOS launch image (transparent, centered on the storyboard's brand color)
        final launch = '$root/ios/Runner/Assets.xcassets/LaunchImage.imageset';
        await write('$launch/LaunchImage.png', render(style, 128, scale: .95, transparent: true));
        await write('$launch/LaunchImage@2x.png', render(style, 256, scale: .95, transparent: true));
        await write('$launch/LaunchImage@3x.png', render(style, 384, scale: .95, transparent: true));
        // Web / PWA
        await write('$root/web/favicon.png', render(style, 64, scale: .9));
        await write('$root/web/icons/Icon-192.png', render(style, 192));
        await write('$root/web/icons/Icon-512.png', render(style, 512));
        await write('$root/web/icons/Icon-maskable-192.png', render(style, 192, scale: .6));
        await write('$root/web/icons/Icon-maskable-512.png', render(style, 512, scale: .6));
        await write('$root/web/icons/splash.png', render(style, 256, scale: .95, transparent: true));
      }
    });
  });
}
