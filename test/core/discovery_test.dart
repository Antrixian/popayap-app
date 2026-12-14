import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:popayap/core/discovery.dart';
import 'package:popayap/core/models.dart';
import 'package:popayap/core/node.dart' show randomPort;

void main() {
  // Seen on 1.4.4: both apps went "Offline" and stopped listening after
  // some time. On Windows, a UDP send to a port with no listener makes the
  // next receive fail (WSAECONNRESET). That error must not stop the app.
  test('discovery survives announces to a closed port', () async {
    final port = randomPort();
    final closed = randomPort();
    final uncaught = <Object>[];
    final sw = Stopwatch()..start();
    // ignore: avoid_print
    void log(String m) => print('[${sw.elapsedMilliseconds} ms] $m');
    Discovery? d;
    await runZonedGuarded(
      () async {
        d = Discovery(
          self: () => PeerInfo(id: 'me', name: 'Me', os: 'test', host: '', port: 1),
          port: port,
          peerPort: closed,
          directTargets: () => ['127.0.0.1'],
        );
        await d!.start().timeout(const Duration(seconds: 5));
        log('started');
        for (var i = 0; i < 5; i++) {
          d!.announce();
          log('announce $i, binds ${d!.binds}');
          await Future<void>.delayed(const Duration(milliseconds: 200));
        }
      },
      (e, s) {
        log('uncaught: $e');
        uncaught.add(e);
      },
    );
    log('zone done');

    // The socket must still receive announces from other devices. It may
    // have reopened after an error (seen on macOS).
    await Future<void>.delayed(const Duration(seconds: 1));
    log('socket opened ${d!.binds} time(s)');
    final got = d!.found.first.timeout(const Duration(seconds: 5));
    final other = await RawDatagramSocket.bind(InternetAddress.loopbackIPv4, 0);
    other.send(
      utf8.encode(jsonEncode({'app': 'popayap', 'v': 1, 'id': 'other', 'name': 'Other', 'os': 'test', 'port': 2})),
      InternetAddress.loopbackIPv4,
      port,
    );
    final peer = await got;
    log('received');
    other.close();
    await d!.stop().timeout(const Duration(seconds: 5));
    log('stopped');
    expect(uncaught, isEmpty, reason: 'uncaught errors: $uncaught');
    expect(peer.id, 'other');
  });
}
