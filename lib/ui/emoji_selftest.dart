import 'dart:io';
import 'dart:ui' as ui;

import 'package:path/path.dart' as p;

/// `popayap --emoji-selftest <folder>`: draws sample emojis with each emoji
/// font, saves PNGs and counts coloured pixels, then quits. CI runs it on
/// Windows, because a font that the system cannot draw shows nothing there
/// (Windows 10 draws COLRv1 fonts as blanks).
const _sample = '🫠👍🏽❤️😀🐦‍🔥🇮🇳';

Future<void> runEmojiSelfTest(String outDir) async {
  await Directory(outDir).create(recursive: true);
  final report = StringBuffer();
  for (final (name, fallback) in [
    ('system', const <String>[]),
    ('noto', const ['NotoColorEmoji']),
    ('twemoji', const ['TwemojiMozilla']),
  ]) {
    try {
      final b = ui.ParagraphBuilder(ui.ParagraphStyle(fontSize: 48))
        ..pushStyle(ui.TextStyle(fontSize: 48, color: const ui.Color(0xFF000000), fontFamilyFallback: fallback))
        ..addText(_sample);
      final para = b.build()..layout(const ui.ParagraphConstraints(width: 800));
      final rec = ui.PictureRecorder();
      ui.Canvas(rec)
        ..drawColor(const ui.Color(0xFFFFFFFF), ui.BlendMode.src)
        ..drawParagraph(para, ui.Offset.zero);
      final img = await rec.endRecording().toImage(800, 80);
      final rgba = (await img.toByteData(format: ui.ImageByteFormat.rawRgba))!;
      var colored = 0;
      for (var i = 0; i < rgba.lengthInBytes; i += 4) {
        final r = rgba.getUint8(i), g = rgba.getUint8(i + 1), bl = rgba.getUint8(i + 2);
        final hi = [r, g, bl].reduce((a, x) => a > x ? a : x), lo = [r, g, bl].reduce((a, x) => a < x ? a : x);
        if (hi - lo > 60) colored++;
      }
      final png = (await img.toByteData(format: ui.ImageByteFormat.png))!;
      await File(p.join(outDir, '$name.png')).writeAsBytes(png.buffer.asUint8List());
      report.writeln('$name $colored');
    } catch (e) {
      report.writeln('$name error $e');
    }
  }
  await File(p.join(outDir, 'result.txt')).writeAsString(report.toString());
  exit(0);
}
