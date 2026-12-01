import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

/// Sound events. The engine names them; the UI plays them.
enum SoundEvent { message, attention, received, sent, error }

/// Plays short notification sounds without an audio plugin:
/// PlaySound on Windows, afplay on macOS, paplay or aplay on Linux.
class SoundPlayer {
  SoundPlayer._(this._files);

  final Map<SoundEvent, String> _files;
  bool enabled = true;

  /// Copies the sound files from the app bundle to a temp folder, so the
  /// OS players can read them.
  static Future<SoundPlayer> load() async {
    final dir = Directory(p.join(Directory.systemTemp.path, 'popayap_sounds_v1'));
    await dir.create(recursive: true);
    final files = <SoundEvent, String>{};
    for (final e in SoundEvent.values) {
      final path = p.join(dir.path, '${e.name}.wav');
      try {
        final data = await rootBundle.load('assets/sounds/${e.name}.wav');
        await File(path).writeAsBytes(data.buffer.asUint8List(), flush: true);
        files[e] = path;
      } catch (_) {/* No sound for this event. */}
    }
    return SoundPlayer._(files);
  }

  Future<void> play(SoundEvent e) async {
    if (!enabled) return;
    final path = _files[e];
    if (path == null) return;
    try {
      if (Platform.isWindows) {
        _playWindows(path);
      } else if (Platform.isMacOS) {
        await Process.start('afplay', [path]);
      } else {
        try {
          await Process.start('paplay', [path]);
        } catch (_) {
          await Process.start('aplay', ['-q', path]);
        }
      }
    } catch (_) {/* Sound is optional. */}
  }
}

typedef _PlaySoundNative = Int32 Function(Pointer<Utf16> sound, IntPtr module, Uint32 flags);
typedef _PlaySoundDart = int Function(Pointer<Utf16> sound, int module, int flags);
_PlaySoundDart? _playSound;

void _playWindows(String path) {
  _playSound ??= DynamicLibrary.open('winmm.dll')
      .lookupFunction<_PlaySoundNative, _PlaySoundDart>('PlaySoundW');
  const sndAsync = 0x0001, sndNoDefault = 0x0002, sndFilename = 0x00020000;
  final s = path.toNativeUtf16();
  // With SND_ASYNC, PlaySound copies what it needs before it returns.
  _playSound!(s, 0, sndAsync | sndNoDefault | sndFilename);
  calloc.free(s);
}
