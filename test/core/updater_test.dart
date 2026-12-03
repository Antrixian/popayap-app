import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;
import 'package:popayap/core/updater.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('versions compare by number, pre-release is older', () {
    expect(compareVersions('1.0.1', '1.0.0'), greaterThan(0));
    expect(compareVersions('v1.2.0', '1.10.0'), lessThan(0));
    expect(compareVersions('1.0.0', '1.0.0-dev.7'), greaterThan(0));
    expect(compareVersions('1.0.0', 'v1.0.0'), 0);
    expect(compareVersions('2.0', '1.9.9'), greaterThan(0));
    expect(compareVersions('0.0.0-dev', '1.0.0'), lessThan(0));
  });

  test('checksum file is parsed', () {
    final h = 'a' * 64;
    final m = parseChecksums('$h  PopaYap-macos.zip\n${'B' * 64} *PopaYap-windows-x64.zip\njunk\n');
    expect(m['PopaYap-macos.zip'], h);
    expect(m['PopaYap-windows-x64.zip'], 'b' * 64);
    expect(m.length, 2);
  });

  group('download from a release', () {
    late HttpServer server;
    late String base;
    late Directory keys;
    late String publicPem;
    final zip = utf8.encode('pretend zip ' * 1000);
    var sums = '';
    List<int> sig = [];
    var signed = true;
    var tag = 'v9.9.9';

    // Signs like CI: openssl dgst -sha256 -sign.
    Future<List<int>> sign(String text, String keyFile) async {
      final f = File('${keys.path}/sums.txt')..writeAsStringSync(text);
      final out = '${keys.path}/sums.sig';
      final r = await Process.run('openssl', ['dgst', '-sha256', '-sign', keyFile, '-out', out, f.path]);
      expect(r.exitCode, 0, reason: '${r.stderr}');
      return File(out).readAsBytesSync();
    }

    setUpAll(() async {
      keys = await Directory.systemTemp.createTemp('popayap_keys');
      for (final k in ['release', 'other']) {
        await Process.run('openssl', ['ecparam', '-name', 'prime256v1', '-genkey', '-noout', '-out', '${keys.path}/$k.pem']);
      }
      publicPem = (await Process.run('openssl', ['ec', '-in', '${keys.path}/release.pem', '-pubout'])).stdout as String;
    });
    tearDownAll(() => keys.delete(recursive: true));

    setUp(() async {
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      base = 'http://127.0.0.1:${server.port}';
      sums = '${crypto.sha256.convert(zip)}  PopaYap-test.zip\n';
      sig = await sign(sums, '${keys.path}/release.pem');
      signed = true;
      server.listen((req) async {
        switch (req.uri.path) {
          case '/repos/$updateRepo/releases/latest':
            req.response.write(jsonEncode({
              'tag_name': tag,
              'body': 'Notes',
              'html_url': '$base/page',
              'assets': [
                {'name': 'PopaYap-test.zip', 'browser_download_url': '$base/zip', 'size': zip.length},
                {'name': 'SHA256SUMS.txt', 'browser_download_url': '$base/sums', 'size': 10},
                if (signed) {'name': 'SHA256SUMS.txt.sig', 'browser_download_url': '$base/sig', 'size': 72},
              ],
            }));
          case '/zip':
            req.response.add(zip);
          case '/sums':
            req.response.write(sums);
          case '/sig':
            req.response.add(sig);
          default:
            req.response.statusCode = 404;
        }
        await req.response.close();
      });
    });
    tearDown(() => server.close(force: true));

    test('newer release is found, downloaded and checked', () async {
      final u = Updater(apiBase: base, assetNameOverride: 'PopaYap-test.zip', signingKeyPem: publicPem);
      final r = await u.newer();
      expect(r, isNotNull);
      expect(r!.version, '9.9.9');
      var last = 0;
      final f = await u.download(r, onProgress: (g, _) => last = g);
      expect(await f.readAsBytes(), zip);
      expect(last, zip.length);
    });

    test('unsigned release is refused', () async {
      signed = false;
      final u = Updater(apiBase: base, assetNameOverride: 'PopaYap-test.zip', signingKeyPem: publicPem);
      final r = (await u.latest())!;
      expect(() => u.download(r), throwsA(isA<UpdateException>()));
    });

    test('release signed with another key is refused', () async {
      sig = await sign(sums, '${keys.path}/other.pem');
      final u = Updater(apiBase: base, assetNameOverride: 'PopaYap-test.zip', signingKeyPem: publicPem);
      final r = (await u.latest())!;
      expect(() => u.download(r), throwsA(isA<UpdateException>()));
    });

    test('changed checksum file is refused', () async {
      sums = '${'1' * 64}  PopaYap-test.zip\n';
      final u = Updater(apiBase: base, assetNameOverride: 'PopaYap-test.zip', signingKeyPem: publicPem);
      final r = (await u.latest())!;
      expect(() => u.download(r), throwsA(isA<UpdateException>()));
    });

    test('damaged download is refused', () async {
      sums = '${'0' * 64}  PopaYap-test.zip\n';
      sig = await sign(sums, '${keys.path}/release.pem');
      final u = Updater(apiBase: base, assetNameOverride: 'PopaYap-test.zip', signingKeyPem: publicPem);
      final r = (await u.latest())!;
      expect(() => u.download(r), throwsA(isA<UpdateException>()));
    });

    test('same or older release is not offered', () async {
      tag = 'v0.0.0-dev';
      final u = Updater(apiBase: base, assetNameOverride: 'PopaYap-test.zip', signingKeyPem: publicPem);
      expect(await u.newer(), isNull);
      tag = 'v9.9.9';
    });
  });
}
