import 'dart:io';
import 'dart:math';

import 'package:flutter_webrtc/flutter_webrtc.dart';

import '../core/engine.dart';

/// Microphone and speaker choice for calls (Settings > Test camera,
/// microphone and call speed). Stored as the settings 'micId' and
/// 'speakerId'; empty means automatic.
///
/// Why this exists: on Windows, flutter_webrtc with `audio: true` records
/// from the FIRST microphone in the device list, not from the Windows
/// default. On a laptop the first one can be a silent input (for example
/// "Stereo Mix" or an unplugged jack), so the other side hears nothing.
class AudioDevices {
  static const micKey = 'micId', speakerKey = 'speakerId', echoKey = 'echoCancel';

  /// Echo cancellation, on unless the user turned it off. On Windows the
  /// call library may hand echo cancellation to the Windows "voice
  /// capture" filter, which records nothing with some sound drivers; then
  /// turning it off makes the microphone work.
  static bool echoCancel(EngineClient node) => node.store.getSetting(echoKey) != 'off';

  static Future<List<MediaDeviceInfo>> _all() async {
    try {
      return await navigator.mediaDevices.enumerateDevices();
    } catch (_) {
      return const [];
    }
  }

  static Future<List<MediaDeviceInfo>> inputs() async =>
      (await _all()).where((d) => d.kind == 'audioinput').toList();

  static Future<List<MediaDeviceInfo>> outputs() async =>
      (await _all()).where((d) => d.kind == 'audiooutput').toList();

  static String? saved(EngineClient node, String key) {
    final v = node.store.getSetting(key);
    return (v == null || v.isEmpty) ? null : v;
  }

  /// Labels that are almost never a real microphone.
  static final _notAMic = RegExp(r'stereo mix|what u hear|wave out|line in|cable output|virtual|loopback',
      caseSensitive: false);

  /// The microphone to record from: the saved one if it is still there,
  /// else (Windows only) the first input that looks like a microphone.
  /// Null means "leave it to the system".
  static Future<String?> pickMic(EngineClient node) async {
    final list = await inputs();
    final want = saved(node, micKey);
    if (want != null && list.any((d) => d.deviceId == want)) return want;
    if (!Platform.isWindows || list.isEmpty) return null;
    final real = list.where((d) => !_notAMic.hasMatch(d.label)).toList();
    final mic = real.where((d) => d.label.toLowerCase().contains('mic')).toList();
    return (mic.isNotEmpty ? mic.first : (real.isNotEmpty ? real.first : list.first)).deviceId;
  }

  /// getUserMedia 'audio' value for [micId]. Windows reads the input from
  /// optional.sourceId; macOS reads it from deviceId.
  static Object audioConstraint(String? micId, {bool echoCancel = true}) {
    if (micId == null && echoCancel) return true;
    return {
      if (micId != null && Platform.isWindows)
        'optional': [
          {'sourceId': micId}
        ],
      if (micId != null && !Platform.isWindows) 'deviceId': micId,
      'echoCancellation': echoCancel,
      'noiseSuppression': true,
      'autoGainControl': true,
    };
  }

  /// Opens camera and/or microphone with the chosen microphone.
  static Future<MediaStream> open(EngineClient node, {Object video = false}) async {
    final mic = await pickMic(node);
    return navigator.mediaDevices
        .getUserMedia({'audio': audioConstraint(mic, echoCancel: echoCancel(node)), 'video': video});
  }

  /// Sends call sound to the saved speaker, if one is saved.
  static Future<void> applySpeaker(EngineClient node) async {
    final id = saved(node, speakerKey);
    if (id == null) return;
    try {
      if ((await outputs()).any((d) => d.deviceId == id)) await Helper.selectAudioOutput(id);
    } catch (_) {}
  }
}

/// Sound level 0..1 from WebRTC stats. Uses 'audioLevel' where the
/// platform reports it, else the change in totalAudioEnergy over time.
class SoundLevel {
  num? _energy, _duration, _lastDuration;

  /// For a microphone: true while sound samples come from the device (even
  /// silence), false when the device delivers nothing. Null if unknown.
  bool? delivering;

  void reset() {
    _energy = _duration = _lastDuration = null;
    delivering = null;
  }

  double? read(Map<dynamic, dynamic> v) {
    final dur = v['totalSamplesDuration'];
    if (dur is num) {
      if (_lastDuration != null) delivering = dur > _lastDuration!;
      _lastDuration = dur;
    }
    final level = v['audioLevel'];
    if (level is num) return level.toDouble().clamp(0, 1);
    final e = v['totalAudioEnergy'], d = v['totalSamplesDuration'];
    if (e is! num || d is! num) return null;
    double? out;
    if (_energy != null && _duration != null && d > _duration!) {
      out = sqrt(max(0, (e - _energy!) / (d - _duration!))).clamp(0, 1).toDouble();
    }
    _energy = e;
    _duration = d;
    return out;
  }
}
