@TestOn('windows')
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:popayap/core/updater.dart';

void main() {
  late Directory dir;
  setUp(() async => dir = await Directory.systemTemp.createTemp('popayap_setup_test'));
  tearDown(() async {
    try {
      await dir.delete(recursive: true);
    } catch (_) {}
  });

  // Select No when Windows asks: setup ends before it starts to install.
  // PopaYap must hear about it, so it does not quit.
  test('a setup that does not get permission throws', () async {
    final fake = await File(r'C:\Windows\System32\whoami.exe').copy(p.join(dir.path, Updater.windowsSetupAsset));
    await expectLater(Updater.startInstall(fake), throwsA(isA<UpdateException>()));
  });

  // CI sets this to the real setup. It must go on after this process ends.
  final real = Platform.environment['POPAYAP_TEST_SETUP'];
  test('the real setup says when the app may quit', () async {
    await Updater.startInstall(File(real!)).timeout(const Duration(seconds: 60));
  }, skip: real == null ? 'POPAYAP_TEST_SETUP is not set' : false);
}
