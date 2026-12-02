import 'dart:io';

import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:path/path.dart' as p;

import 'webrtc_loopback.dart';

/// `popayap --webrtc-selftest <folder> [megabytes]`: sends data over a local
/// WebRTC data channel, writes result.txt and quits. CI runs it on Windows
/// and macOS to prove the v2 transport loads and moves data on both.
///
/// result.txt lines: `ok 1|0`, `megabytes N`, `connect_ms N`,
/// `transfer_ms N`, `mb_per_s N`, `cameras N`, `microphones N`, `error ...`.
Future<void> runWebrtcSelfTest(String outDir, int megabytes) async {
  await Directory(outDir).create(recursive: true);
  final report = StringBuffer();
  var ok = false;
  try {
    final r = await runDataLoopback(megabytes: megabytes);
    report
      ..writeln('megabytes $megabytes')
      ..writeln('connect_ms ${r.connectMs}')
      ..writeln('transfer_ms ${r.transferMs}')
      ..writeln('mb_per_s ${r.megabytesPerSecond.toStringAsFixed(1)}');
    ok = true;
  } catch (e) {
    report.writeln('error ${'$e'.replaceAll('\n', ' ')}');
  }
  try {
    final devices = await navigator.mediaDevices.enumerateDevices();
    report
      ..writeln('cameras ${devices.where((d) => d.kind == 'videoinput').length}')
      ..writeln('microphones ${devices.where((d) => d.kind == 'audioinput').length}');
  } catch (e) {
    report.writeln('devices_error ${'$e'.replaceAll('\n', ' ')}');
  }
  await File(p.join(outDir, 'result.txt')).writeAsString('ok ${ok ? 1 : 0}\n$report');
  exit(0);
}
