import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Saves a pasted image (for example a screenshot) as a file, so it can be
/// sent like any other file. The file stays until it was sent: the send
/// queue keeps a reference to it, not a copy.
///
/// Files older than 30 days in the folder are removed.
Future<String> savePastedImage(Uint8List bytes) async {
  final dataDir = Platform.environment['POPAYAP_DATA_DIR'] ?? (await getApplicationSupportDirectory()).path;
  final dir = await Directory(p.join(dataDir, 'Pasted')).create(recursive: true);
  await _cleanOld(dir);

  var data = bytes;
  var ext = _extension(bytes);
  if (ext != 'png' && ext != 'jpg') {
    // Windows gives a bitmap (BMP). Store PNG, which is much smaller.
    try {
      final codec = await ui.instantiateImageCodec(bytes);
      final frame = await codec.getNextFrame();
      final png = await frame.image.toByteData(format: ui.ImageByteFormat.png);
      if (png != null) {
        data = png.buffer.asUint8List();
        ext = 'png';
      }
    } catch (_) {}
  }
  final now = DateTime.now();
  String two(int v) => v.toString().padLeft(2, '0');
  final stamp = '${now.year}-${two(now.month)}-${two(now.day)} ${two(now.hour)}.${two(now.minute)}.${two(now.second)}';
  var path = p.join(dir.path, 'Pasted image $stamp.$ext');
  var i = 2;
  while (await File(path).exists()) {
    path = p.join(dir.path, 'Pasted image $stamp ($i).$ext');
    i++;
  }
  await File(path).writeAsBytes(data, flush: true);
  return path;
}

String _extension(Uint8List b) {
  bool starts(List<int> sig) =>
      b.length >= sig.length && [for (var i = 0; i < sig.length; i++) b[i]].join(',') == sig.join(',');
  if (starts([0x89, 0x50, 0x4E, 0x47])) return 'png';
  if (starts([0xFF, 0xD8, 0xFF])) return 'jpg';
  if (starts([0x42, 0x4D])) return 'bmp';
  if (starts([0x49, 0x49, 0x2A, 0x00]) || starts([0x4D, 0x4D, 0x00, 0x2A])) return 'tiff';
  return 'png';
}

Future<void> _cleanOld(Directory dir) async {
  final limit = DateTime.now().subtract(const Duration(days: 30));
  try {
    await for (final e in dir.list()) {
      if (e is File && (await e.lastModified()).isBefore(limit)) await e.delete();
    }
  } catch (_) {}
}
