import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;
import 'package:pointycastle/export.dart';

import 'store.dart';

/// The data key: 32 random bytes that encrypt the chat database and the
/// device's private key on disk (privacy rule P8). The operating system
/// keeps the data key, so a copy of the PopaYap folder alone is unreadable.
///
/// - macOS: the login Keychain (via /usr/bin/security, so an app update with
///   a new code signature does not ask for the Keychain password).
/// - Windows: DPAPI (CryptProtectData), tied to the Windows user account.
/// - Other systems (tests, Linux): a file readable only by the user.
class KeyVault {
  /// Returns the data key for [dataDir] in hex, or makes and saves a new
  /// one. [existed] is false when a new key was made.
  static Future<({String keyHex, bool existed})> loadOrCreate(String dataDir) async {
    final old = await _read(dataDir);
    if (old != null) return (keyHex: old, existed: true);
    final r = Random.secure();
    final key = Uint8List.fromList(List.generate(32, (_) => r.nextInt(256)));
    final hex = _hex(key);
    await _write(dataDir, hex);
    // Read it back, so a key that the OS did not keep is found now and not
    // after the database was encrypted with it.
    final back = await _read(dataDir);
    if (back != hex) throw StateError('The system did not keep the PopaYap data key');
    return (keyHex: hex, existed: false);
  }

  /// Called when [loadOrCreate] made a new key: files encrypted with an
  /// older key (now lost, for example a Keychain reset) can never open
  /// again. They are renamed to *.locked-<time>, so PopaYap starts fresh
  /// instead of failing. Plain files from 1.2 and older are left as they are.
  static Future<List<String>> setAsideLocked(String dataDir) async {
    final stamp = DateTime.now().millisecondsSinceEpoch;
    final moved = <String>[];
    Future<void> move(String name) async {
      final f = File(p.join(dataDir, name));
      if (await f.exists()) {
        await f.rename('${f.path}.locked-$stamp');
        moved.add(name);
      }
    }

    final db = p.join(dataDir, 'popayap.db');
    if (await File(db).exists() && !Store.isPlain(db)) {
      for (final n in ['popayap.db', 'popayap.db-wal', 'popayap.db-shm']) {
        await move(n);
      }
    }
    if (await File(p.join(dataDir, 'device_key.enc')).exists()) {
      await move('device_key.enc');
      await move('device_cert.pem');
    }
    return moved;
  }

  // macOS Keychain. One item per data folder, so test copies with
  // POPAYAP_DATA_DIR do not share a key.
  static const _service = 'PopaYap data key';
  static String _account(String dataDir) =>
      crypto.sha256.convert(utf8.encode(p.canonicalize(dataDir))).toString().substring(0, 16);

  static Future<String?> _read(String dataDir) async {
    if (Platform.isMacOS) {
      final r = await Process.run('/usr/bin/security',
          ['find-generic-password', '-s', _service, '-a', _account(dataDir), '-w']);
      if (r.exitCode != 0) return null;
      final v = (r.stdout as String).trim();
      return v.length == 64 ? v : null;
    }
    final f = File(p.join(dataDir, Platform.isWindows ? 'data_key.dpapi' : 'data_key'));
    if (!await f.exists()) return null;
    final bytes = await f.readAsBytes();
    if (Platform.isWindows) {
      final plain = _Dpapi.unprotect(bytes);
      return plain == null ? null : _hex(plain);
    }
    return utf8.decode(bytes).trim();
  }

  static Future<void> _write(String dataDir, String hex) async {
    if (Platform.isMacOS) {
      final r = await Process.run('/usr/bin/security', [
        'add-generic-password', '-U', '-s', _service, '-a', _account(dataDir), //
        '-l', 'PopaYap', '-j', 'Encrypts PopaYap chats on this Mac', '-w', hex,
      ]);
      if (r.exitCode != 0) throw StateError('Keychain: ${r.stderr}');
      return;
    }
    await Directory(dataDir).create(recursive: true);
    if (Platform.isWindows) {
      await File(p.join(dataDir, 'data_key.dpapi')).writeAsBytes(_Dpapi.protect(_unhex(hex)), flush: true);
      return;
    }
    final f = File(p.join(dataDir, 'data_key'));
    await f.writeAsString(hex, flush: true);
    await Process.run('chmod', ['600', f.path]);
  }
}

String _hex(List<int> b) => b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();
Uint8List _unhex(String h) =>
    Uint8List.fromList([for (var i = 0; i < h.length; i += 2) int.parse(h.substring(i, i + 2), radix: 16)]);

/// AES-256-GCM with the data key. Output: 12-byte nonce, then ciphertext
/// with its 16-byte tag.
Uint8List sealWithKey(String keyHex, List<int> plain) {
  final r = Random.secure();
  final nonce = Uint8List.fromList(List.generate(12, (_) => r.nextInt(256)));
  final c = GCMBlockCipher(AESEngine())..init(true, AEADParameters(KeyParameter(_unhex(keyHex)), 128, nonce, Uint8List(0)));
  return Uint8List.fromList([...nonce, ...c.process(Uint8List.fromList(plain))]);
}

/// Opens [sealed] from [sealWithKey]. Throws if the key is wrong or the
/// data was changed.
Uint8List openWithKey(String keyHex, List<int> sealed) {
  final s = Uint8List.fromList(sealed);
  final c = GCMBlockCipher(AESEngine())
    ..init(false, AEADParameters(KeyParameter(_unhex(keyHex)), 128, s.sublist(0, 12), Uint8List(0)));
  return c.process(s.sublist(12));
}

// Windows DPAPI through FFI (crypt32.dll).

final class _Blob extends Struct {
  @Uint32()
  external int cbData;
  external Pointer<Uint8> pbData;
}

typedef _CryptC = Int32 Function(
    Pointer<_Blob>, Pointer<Void>, Pointer<_Blob>, Pointer<Void>, Pointer<Void>, Uint32, Pointer<_Blob>);
typedef _CryptD = int Function(
    Pointer<_Blob>, Pointer<Void>, Pointer<_Blob>, Pointer<Void>, Pointer<Void>, int, Pointer<_Blob>);
typedef _LocalFreeC = Pointer<Void> Function(Pointer<Void>);
typedef _LocalFreeD = Pointer<Void> Function(Pointer<Void>);

class _Dpapi {
  static const _uiForbidden = 0x1;
  static final _crypt32 = DynamicLibrary.open('crypt32.dll');
  static final _kernel32 = DynamicLibrary.open('kernel32.dll');
  static final _protect = _crypt32.lookupFunction<_CryptC, _CryptD>('CryptProtectData');
  static final _unprotect = _crypt32.lookupFunction<_CryptC, _CryptD>('CryptUnprotectData');
  static final _localFree = _kernel32.lookupFunction<_LocalFreeC, _LocalFreeD>('LocalFree');

  static Uint8List protect(Uint8List data) {
    final out = _run(_protect, data);
    if (out == null) throw StateError('Windows could not protect the PopaYap data key');
    return out;
  }

  static Uint8List? unprotect(Uint8List data) => _run(_unprotect, data);

  static Uint8List? _run(_CryptD f, Uint8List data) {
    final inBlob = calloc<_Blob>(), outBlob = calloc<_Blob>();
    final buf = calloc<Uint8>(data.length);
    try {
      buf.asTypedList(data.length).setAll(0, data);
      inBlob.ref
        ..cbData = data.length
        ..pbData = buf;
      final ok = f(inBlob, nullptr, nullptr, nullptr, nullptr, _uiForbidden, outBlob);
      if (ok == 0) return null;
      final result = Uint8List.fromList(outBlob.ref.pbData.asTypedList(outBlob.ref.cbData));
      _localFree(outBlob.ref.pbData.cast());
      return result;
    } finally {
      calloc.free(buf);
      calloc.free(inBlob);
      calloc.free(outBlob);
    }
  }
}
