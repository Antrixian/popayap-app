import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:popayap/core/identity.dart';
import 'package:popayap/core/key_vault.dart';
import 'package:popayap/core/store.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  late Directory dir;
  setUp(() async => dir = await Directory.systemTemp.createTemp('popayap_enc'));
  tearDown(() async => dir.delete(recursive: true));

  const key = '00112233445566778899aabbccddeeff00112233445566778899aabbccddeeff';
  const other = 'ffeeddccbbaa99887766554433221100ffeeddccbbaa99887766554433221100';

  test('a plain 1.2 database is encrypted in place and keeps its data', () {
    final path = p.join(dir.path, 'popayap.db');
    Store.open(path)
      ..setSetting('name', 'Keep me')
      ..close();
    expect(Store.isPlain(path), isTrue);

    final s = Store.open(path, keyHex: key);
    expect(s.getSetting('name'), 'Keep me');
    s.close();
    expect(Store.isPlain(path), isFalse);
    expect(utf8.decode(File(path).readAsBytesSync(), allowMalformed: true), isNot(contains('Keep me')));

    // Opens again with the key, fails with a wrong key or none.
    final again = Store.open(path, keyHex: key);
    expect(again.getSetting('name'), 'Keep me');
    again.close();
    expect(() => Store.open(path, keyHex: other), throwsA(isA<SqliteException>()));
    expect(() => Store.open(path).getSetting('name'), throwsA(isA<SqliteException>()));
  });

  test('a new database is encrypted from the start', () {
    final path = p.join(dir.path, 'new.db');
    Store.open(path, keyHex: key)
      ..setSetting('a', 'b')
      ..close();
    expect(Store.isPlain(path), isFalse);
    expect(Store.open(path, keyHex: key).getSetting('a'), 'b');
  });

  test('the device key moves from device_key.pem to device_key.enc', () async {
    final plain = await DeviceIdentity.loadOrCreate(dir);
    expect(File(p.join(dir.path, 'device_key.pem')).existsSync(), isTrue);

    final moved = await DeviceIdentity.loadOrCreate(dir, keyHex: key);
    expect(moved.fingerprint, plain.fingerprint);
    expect(moved.privateKeyPem, plain.privateKeyPem);
    expect(File(p.join(dir.path, 'device_key.pem')).existsSync(), isFalse);
    expect(File(p.join(dir.path, 'device_key.enc')).existsSync(), isTrue);

    final loaded = await DeviceIdentity.loadOrCreate(dir, keyHex: key);
    expect(loaded.fingerprint, plain.fingerprint);
    expect(() => DeviceIdentity.loadOrCreate(dir, keyHex: other), throwsA(anything));
  });

  test('seal and open', () {
    final sealed = sealWithKey(key, utf8.encode('secret'));
    expect(utf8.decode(openWithKey(key, sealed)), 'secret');
    expect(() => openWithKey(other, sealed), throwsA(anything));
  });

  test('the key vault keeps one key per data folder', () async {
    final a = await KeyVault.loadOrCreate(dir.path);
    expect(a.existed, isFalse);
    expect(a.keyHex.length, 64);
    final b = await KeyVault.loadOrCreate(dir.path);
    expect(b.existed, isTrue);
    expect(b.keyHex, a.keyHex);
  });

  test('files from a lost key are set aside, plain files are kept', () async {
    final path = p.join(dir.path, 'popayap.db');
    Store.open(path, keyHex: key).close();
    await DeviceIdentity.loadOrCreate(dir, keyHex: key);
    final moved = await KeyVault.setAsideLocked(dir.path);
    expect(moved, containsAll(['popayap.db', 'device_key.enc', 'device_cert.pem']));
    expect(File(path).existsSync(), isFalse);

    Store.open(path).close(); // plain
    expect(await KeyVault.setAsideLocked(dir.path), isEmpty);
    expect(File(path).existsSync(), isTrue);
  });
}
