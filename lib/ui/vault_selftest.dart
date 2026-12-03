import 'dart:io';

import 'package:path/path.dart' as p;

import '../core/identity.dart';
import '../core/key_vault.dart';
import '../core/store.dart';

/// `popayap --vault-selftest <folder>`: makes a data key in the OS store
/// (Keychain or DPAPI), reads it back, encrypts a plain database and the
/// device key with it, writes result.txt and quits. CI runs it on Windows
/// and macOS, where the key store differs from the Linux tests.
Future<void> runVaultSelfTest(String outDir) async {
  final dir = Directory(p.join(outDir, 'data'));
  await dir.create(recursive: true);
  final report = StringBuffer();
  var ok = false;
  try {
    final a = await KeyVault.loadOrCreate(dir.path);
    final b = await KeyVault.loadOrCreate(dir.path);
    report.writeln('key_new ${!a.existed} key_same ${a.keyHex == b.keyHex}');
    final db = p.join(dir.path, 'popayap.db');
    Store.open(db)
      ..setSetting('name', 'vault test')
      ..close();
    final s = Store.open(db, keyHex: a.keyHex);
    final kept = s.getSetting('name') == 'vault test';
    s.close();
    report.writeln('db_encrypted ${!Store.isPlain(db)} db_kept $kept');
    final plain = await DeviceIdentity.loadOrCreate(dir);
    final enc = await DeviceIdentity.loadOrCreate(dir, keyHex: a.keyHex);
    final idOk = enc.fingerprint == plain.fingerprint && !File(p.join(dir.path, 'device_key.pem')).existsSync();
    report.writeln('identity_encrypted $idOk');
    ok = !a.existed && a.keyHex == b.keyHex && !Store.isPlain(db) && kept && idOk;
  } catch (e) {
    report.writeln('error ${'$e'.replaceAll('\n', ' ')}');
  }
  await File(p.join(outDir, 'result.txt')).writeAsString('ok ${ok ? 1 : 0}\n$report');
  exit(0);
}
