import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:popayap/core/disk_space.dart';
import 'package:popayap/core/identity.dart';
import 'package:popayap/core/models.dart';
import 'package:popayap/core/node.dart';
import 'package:popayap/core/store.dart';
import 'package:sqlite3/sqlite3.dart';

class TestDevice {
  TestDevice(this.name, this.root, this.identity, this.store, this.port);
  final String name;
  final Directory root;
  final DeviceIdentity identity;
  final Store store;
  final int port;
  late Node node;
  bool running = false;
  Directory get downloads => Directory(p.join(root.path, 'Downloads'));
  bool acceptPair = true;

  /// true: accept at once, false: decline at once, null: leave pending.
  bool? acceptOffer = true;
  final offers = <IncomingOffer>[];
  final events = <String>[];
  final pairCodes = <String>[];

  static Future<TestDevice> create(String name) async {
    final root = await Directory.systemTemp.createTemp('popayap_$name');
    final store = Store.open(':memory:')..setSetting('name', name);
    final d = TestDevice(name, root, DeviceIdentity.generate(), store, randomPort());
    await d.start();
    return d;
  }

  Future<void> start() async {
    final n = Node(
      identity: identity,
      store: store,
      downloadDir: () => Directory(p.join(root.path, 'Downloads')),
      osName: 'test',
      httpPort: port,
      enableDiscovery: false,
      resumeDelay: const Duration(milliseconds: 200),
      resumeWindow: const Duration(seconds: 2),
      retryInterval: const Duration(milliseconds: 300),
      presenceInterval: const Duration(milliseconds: 300),
    );
    n.onPairRequest = (r) async {
      pairCodes.add(r.code);
      return acceptPair;
    };
    n.onEvent = (e, _) => events.add(e);
    n.onOfferPending = (o) {
      offers.add(o);
      final a = acceptOffer;
      if (a == true) n.acceptOffer(o.offerId);
      if (a == false) n.declineOffer(o.offerId);
    };
    node = n;
    await n.start();
    running = true;
  }

  Future<void> stop() async {
    if (!running) return;
    running = false;
    await node.stop();
  }

  PeerInfo get info => node.selfInfo.copyWith(host: InternetAddress.loopbackIPv4.address);

  Future<void> dispose() async {
    await stop();
    await root.delete(recursive: true);
  }
}

Future<void> pair(TestDevice a, TestDevice b) async {
  final code = await a.node.preparePair(b.info);
  final peer = await a.node.requestPair(b.info);
  expect(peer, isNotNull);
  expect(b.pairCodes.last, code);
  await a.node.confirmPair(peer!, true);
}

Future<File> makeFile(Directory dir, String name, int size) async {
  final f = File(p.join(dir.path, name));
  final r = Random(size);
  final sink = f.openWrite();
  var left = size;
  while (left > 0) {
    final n = min(left, 1 << 20);
    sink.add(List<int>.generate(n, (_) => r.nextInt(256)));
    left -= n;
  }
  await sink.close();
  return f;
}

Future<void> waitFor(bool Function() cond, {Duration timeout = const Duration(seconds: 60)}) async {
  final end = DateTime.now().add(timeout);
  while (!cond()) {
    if (DateTime.now().isAfter(end)) throw TimeoutException('condition not met');
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
}

String sha(File f) => crypto.sha256.convert(f.readAsBytesSync()).toString();

void main() {
  late TestDevice mac, win;
  setUp(() async {
    mac = await TestDevice.create('Mac');
    win = await TestDevice.create('Win');
  });
  tearDown(() async {
    await mac.dispose();
    await win.dispose();
  });

  test('pairing shows the same code and stores both sides', () async {
    await pair(win, mac);
    expect(win.node.pairedPeers.single.id, mac.node.id);
    expect(mac.node.pairedPeers.single.id, win.node.id);
  });

  test('declined pairing stores nothing', () async {
    mac.acceptPair = false;
    await win.node.preparePair(mac.info);
    expect(await win.node.requestPair(mac.info), isNull);
    expect(mac.node.pairedPeers, isEmpty);
  });

  test('requester says codes do not match: other side forgets it', () async {
    await win.node.preparePair(mac.info);
    final peer = await win.node.requestPair(mac.info);
    await win.node.confirmPair(peer!, false);
    expect(win.node.pairedPeers, isEmpty);
    expect(mac.node.pairedPeers, isEmpty);
  });

  test('text to an offline device waits, then arrives when it starts', () async {
    await pair(win, mac);
    await mac.stop();
    final m = await win.node.sendText(mac.node.id, 'Are you there?');
    expect(m.status, MessageStatus.waitingOnline);
    await win.node.sendText(mac.node.id, 'Second');
    await mac.start();
    await waitFor(() => mac.node.messages(win.node.id).length == 2);
    expect(mac.node.messages(win.node.id).map((x) => x.text), ['Are you there?', 'Second']);
    await waitFor(() => win.node.messages(mac.node.id).every((x) => x.status == MessageStatus.sent));
  });

  test('files to an offline device wait, then go after the user accepts', () async {
    await pair(win, mac);
    await mac.stop();
    final src = await Directory.systemTemp.createTemp('src');
    final a = await makeFile(src, 'a.bin', 300000);
    final b = await makeFile(src, 'b.bin', 100000);
    final sent = await win.node.sendFiles(mac.node.id, [a.path, b.path]);
    expect(sent.every((m) => m.status == MessageStatus.waitingOnline), isTrue);
    mac.acceptOffer = null; // nobody at the computer
    await mac.start();
    await waitFor(() => mac.offers.length == 1);
    await waitFor(() => win.node.messages(mac.node.id).every((m) => m.status == MessageStatus.waitingAccept));
    expect(mac.node.messages(win.node.id).first.status, MessageStatus.offerPending);
    await Future<void>.delayed(const Duration(seconds: 1));
    expect(mac.downloads.existsSync() ? mac.downloads.listSync(recursive: true).whereType<File>() : <File>[], isEmpty);
    expect(await mac.node.acceptOffer(mac.offers.single.offerId), isNull);
    await waitFor(() => win.node.messages(mac.node.id).every((m) => m.status == MessageStatus.done));
    expect(sha(File(p.join(mac.downloads.path, 'Win', 'a.bin'))), sha(a));
    expect(sha(File(p.join(mac.downloads.path, 'Win', 'b.bin'))), sha(b));
    await src.delete(recursive: true);
  });

  test('transfer continues after the receiver restarts', () async {
    await pair(win, mac);
    final src = await Directory.systemTemp.createTemp('src');
    final f = await makeFile(src, 'large.bin', 64 * 1024 * 1024);
    final sent = await win.node.sendFiles(mac.node.id, [f.path]);
    final m = sent.single;
    await waitFor(() => m.status == MessageStatus.transferring && m.progressBytes > 8 * 1024 * 1024);
    await mac.stop();
    await Future<void>.delayed(const Duration(seconds: 3));
    expect(m.status, isNot(MessageStatus.failed));
    await mac.start();
    await waitFor(
      () => m.status == MessageStatus.done || m.status == MessageStatus.failed,
      timeout: const Duration(seconds: 120),
    );
    expect(m.status, MessageStatus.done, reason: m.detail);
    expect(sha(File(p.join(mac.downloads.path, 'Win', 'large.bin'))), sha(f));
    await src.delete(recursive: true);
  });

  test('a queued file that was deleted fails with a clear message', () async {
    await pair(win, mac);
    await mac.stop();
    final src = await Directory.systemTemp.createTemp('src');
    final f = await makeFile(src, 'gone.bin', 1000);
    final sent = await win.node.sendFiles(mac.node.id, [f.path]);
    await f.delete();
    await mac.start();
    await waitFor(() => sent.single.status == MessageStatus.failed);
    expect(sent.single.detail, contains('deleted'));
    await src.delete(recursive: true);
  });

  test('text message arrives', () async {
    await pair(win, mac);
    final m = await win.node.sendText(mac.node.id, 'Hello there https://example.com');
    expect(m.status, MessageStatus.sent);
    final got = mac.node.messages(win.node.id);
    expect(got.single.text, 'Hello there https://example.com');
    expect(got.single.outgoing, isFalse);
  });

  test('call signals reach the paired peer and need pairing', () async {
    await pair(win, mac);
    final got = <(String, Map<String, Object?>)>[];
    mac.node.onCallSignal = (from, sig) => got.add((from, sig));
    await win.node.sendCallSignal(mac.node.id, {'t': 'offer', 'id': 'c1', 'sdp': 'v=0'});
    expect(got.single.$1, win.node.id);
    expect(got.single.$2['sdp'], 'v=0');
    // No calls to a device that is not paired.
    expect(() => win.node.sendCallSignal('0' * 64, {'t': 'offer', 'id': 'c2'}), throwsA(isA<NodeException>()));
    // A peer without call support answers 501, which the sender sees as an error.
    mac.node.onCallSignal = null;
    expect(() => win.node.sendCallSignal(mac.node.id, {'t': 'offer', 'id': 'c3'}), throwsA(isA<NodeException>()));
  });

  test('an unpaired device cannot send', () async {
    final third = await TestDevice.create('Third');
    try {
      await pair(win, mac);
      // Third pretends to be paired by saving mac locally only.
      await third.node.preparePair(mac.info);
      mac.acceptPair = false;
      expect(await third.node.requestPair(mac.info), isNull);
      expect(mac.node.pairedPeers.length, 1);
    } finally {
      await third.dispose();
    }
  });

  test('five files arrive in the chosen order with correct content', () async {
    await pair(win, mac);
    final src = await Directory.systemTemp.createTemp('src');
    final files = <File>[];
    for (var i = 0; i < 5; i++) {
      files.add(await makeFile(src, 'file$i.bin', 200000 + i * 150000));
    }
    final order = <String>[];
    final sub = mac.node.changes.listen((_) {
      for (final m in mac.node.messages(win.node.id)) {
        if (m.status == MessageStatus.done && !order.contains(m.fileName)) {
          order.add(m.fileName!);
        }
      }
    });
    final sent = await win.node.sendFiles(mac.node.id, [for (final f in files.reversed) f.path]);
    await waitFor(() => sent.every((m) => m.status == MessageStatus.done));
    await waitFor(() => order.length == 5);
    await sub.cancel();
    expect(order, ['file4.bin', 'file3.bin', 'file2.bin', 'file1.bin', 'file0.bin']);
    for (final f in files) {
      final got = File(p.join(mac.downloads.path, 'Win', p.basename(f.path)));
      expect(sha(got), sha(f));
    }
    expect(mac.offers.single.files.map((f) => f.name).first, 'file4.bin');
    await src.delete(recursive: true);
  });

  test('offer larger than free space is rejected before any byte', () async {
    await pair(win, mac);
    mac.node.diskSpace = (_) async => DiskSpace(100 * 1024 * 1024, 1000 * 1024 * 1024 * 1024);
    final src = await Directory.systemTemp.createTemp('src');
    final f = await makeFile(src, 'big.bin', 1000);
    final sent = await win.node.sendFiles(mac.node.id, [f.path]);
    await waitFor(() => sent.single.status == MessageStatus.noSpace);
    expect(sent.single.detail, contains('Not enough space on Mac'));
    expect(mac.offers, isEmpty, reason: 'user is not asked');
    expect(mac.downloads.existsSync() ? mac.downloads.listSync(recursive: true).whereType<File>() : <File>[], isEmpty);
    await src.delete(recursive: true);
  });

  test('declined offer', () async {
    await pair(win, mac);
    mac.acceptOffer = false;
    final src = await Directory.systemTemp.createTemp('src');
    final f = await makeFile(src, 'a.bin', 1000);
    final sent = await win.node.sendFiles(mac.node.id, [f.path]);
    await waitFor(() => sent.single.status == MessageStatus.declined);
    await src.delete(recursive: true);
  });

  test('transfer resumes after the connection drops', () async {
    await pair(win, mac);
    final src = await Directory.systemTemp.createTemp('src');
    final f = await makeFile(src, 'large.bin', 64 * 1024 * 1024);
    final sent = await win.node.sendFiles(mac.node.id, [f.path]);
    final m = sent.single;
    await waitFor(() => m.status == MessageStatus.transferring && m.progressBytes > 8 * 1024 * 1024);
    win.node.debugDropConnections();
    await waitFor(
      () => m.status == MessageStatus.done || m.status == MessageStatus.failed,
      timeout: const Duration(seconds: 120),
    );
    expect(m.status, MessageStatus.done, reason: m.detail);
    final got = File(p.join(mac.downloads.path, 'Win', 'large.bin'));
    expect(sha(got), sha(f));
    await src.delete(recursive: true);
  });

  test('receiver cancels during transfer', () async {
    await pair(win, mac);
    final src = await Directory.systemTemp.createTemp('src');
    final f = await makeFile(src, 'large.bin', 64 * 1024 * 1024);
    final sent = await win.node.sendFiles(mac.node.id, [f.path]);
    final m = sent.single;
    await waitFor(() => m.status == MessageStatus.transferring && m.progressBytes > 1024 * 1024);
    final incoming = mac.node.messages(win.node.id).single;
    await mac.node.cancelOffer(incoming.offerId!);
    await waitFor(() => m.status == MessageStatus.cancelled || m.status == MessageStatus.failed);
    final leftovers = Directory(p.join(mac.downloads.path, 'Win')).listSync().whereType<File>();
    expect(leftovers, isEmpty);
    await src.delete(recursive: true);
  });

  test('sound events: message, received once per batch, sent once, error', () async {
    await pair(win, mac);
    expect(mac.events, ['attention'], reason: 'pairing request');
    mac.events.clear();
    await win.node.sendText(mac.node.id, 'hi');
    expect(mac.events, ['message']);
    final src = await Directory.systemTemp.createTemp('src');
    final a = await makeFile(src, 'a.bin', 1000);
    final b = await makeFile(src, 'b.bin', 2000);
    final sent = await win.node.sendFiles(mac.node.id, [a.path, b.path]);
    await waitFor(() => sent.every((m) => m.status == MessageStatus.done));
    await waitFor(() => win.events.contains('sent'));
    expect(mac.events, ['message', 'attention', 'received']);
    expect(win.events, ['sent']);
    mac.acceptOffer = false;
    final sent2 = await win.node.sendFiles(mac.node.id, [a.path]);
    await waitFor(() => sent2.single.status == MessageStatus.declined);
    expect(win.events, ['sent', 'error']);
    await src.delete(recursive: true);
  });

  test('database gets a schema version and keeps data on reopen', () async {
    final dir = await Directory.systemTemp.createTemp('db');
    final path = p.join(dir.path, 'popayap.db');
    final s1 = Store.open(path)..setSetting('name', 'Keep me');
    s1.close();
    final s2 = Store.open(path);
    expect(s2.getSetting('name'), 'Keep me');
    s2.close();
    await dir.delete(recursive: true);
  });

  test('file names from the other device are made safe', () {
    expect(sanitizeFileName('../../etc/passwd'), 'passwd');
    expect(sanitizeFileName(r'C:\x\a:b?.txt'), 'a_b_.txt');
    expect(sanitizeFileName('CON.txt'), '_CON.txt');
    expect(sanitizeFileName('name. '), 'name');
  });

  test('relative folder paths from the other device stay inside', () {
    expect(sanitizeRelativePath('Photos/2024/a.jpg'), 'Photos/2024/a.jpg');
    expect(sanitizeRelativePath('../../etc/passwd'), 'etc/passwd');
    expect(sanitizeRelativePath(r'..\x\..\y.txt'), 'x/y.txt');
    expect(sanitizeRelativePath('/abs/./CON/f?.txt'), 'abs/_CON/f_.txt');
    expect(sanitizeRelativePath('..'), 'file');
  });

  test('a folder arrives with its structure; ".." cannot escape', () async {
    await pair(win, mac);
    final src = await Directory.systemTemp.createTemp('src');
    final a = await makeFile(src, 'a.bin', 1000);
    final b = await makeFile(src, 'b.bin', 2000);
    final c = await makeFile(src, 'c.bin', 3000);
    await win.node.sendFiles(
      mac.node.id,
      [a.path, b.path, c.path],
      names: ['Trip/a.bin', 'Trip/day 2/b.bin', '../../escape.bin'],
    );
    await waitFor(() => win.node.messages(mac.node.id).every((m) => m.status == MessageStatus.done));
    final base = p.join(mac.downloads.path, 'Win');
    expect(sha(File(p.join(base, 'Trip', 'a.bin'))), sha(a));
    expect(sha(File(p.join(base, 'Trip', 'day 2', 'b.bin'))), sha(b));
    expect(sha(File(p.join(base, 'escape.bin'))), sha(c));
    expect(mac.node.messages(win.node.id).map((m) => m.fileName), ['Trip/a.bin', 'Trip/day 2/b.bin', 'escape.bin']);
    await src.delete(recursive: true);
  });

  test('auto-accept: small offers from a trusted contact go without asking', () async {
    await pair(win, mac);
    mac.acceptOffer = null; // nobody at the computer
    mac.store.setSetting('autoAccept:${win.node.id}', '5000');
    mac.events.clear(); // pairing itself asks for attention
    final src = await Directory.systemTemp.createTemp('src');
    final small = await makeFile(src, 'small.bin', 4000);
    final big = await makeFile(src, 'big.bin', 6000);
    final s1 = await win.node.sendFiles(mac.node.id, [small.path]);
    await waitFor(() => s1.single.status == MessageStatus.done);
    expect(mac.offers, isEmpty); // nobody was asked
    expect(mac.events, isNot(contains('attention')));
    final s2 = await win.node.sendFiles(mac.node.id, [big.path]);
    await waitFor(() => mac.offers.length == 1); // over the limit: asked
    expect(s2.single.status, isNot(MessageStatus.done));
    await src.delete(recursive: true);
  });

  test('reactions go both ways, can change, and wait while offline', () async {
    await pair(win, mac);
    final m = await win.node.sendText(mac.node.id, 'Dinner at 7?');
    await mac.node.react(m.id, '👍');
    await waitFor(() => win.node.messages(mac.node.id).single.theirReaction == '👍');
    expect(mac.node.messages(win.node.id).single.myReaction, '👍');
    expect(mac.node.messages(win.node.id).single.reactionPending, isFalse);
    await mac.node.react(m.id, '❤️');
    await waitFor(() => win.node.messages(mac.node.id).single.theirReaction == '❤️');
    await mac.node.react(m.id, null);
    await waitFor(() => win.node.messages(mac.node.id).single.theirReaction == null);
    // Offline: the reaction waits and goes when the peer is back.
    await win.stop();
    await mac.node.react(m.id, '😂');
    expect(mac.node.messages(win.node.id).single.reactionPending, isTrue);
    await win.start();
    mac.node.kick(win.node.id);
    await waitFor(() => win.node.messages(mac.node.id).single.theirReaction == '😂');
  });

  test('a reply carries the quoted message id', () async {
    await pair(win, mac);
    final first = await win.node.sendText(mac.node.id, 'Where are the keys?');
    await mac.node.sendText(win.node.id, 'On the shelf', replyTo: first.id);
    await waitFor(() => win.node.messages(mac.node.id).length == 2);
    final reply = win.node.messages(mac.node.id).last;
    expect(reply.text, 'On the shelf');
    expect(reply.replyTo, first.id);
  });

  test('"seen" reaches the sender after the receiver reads', () async {
    await pair(win, mac);
    final m = await win.node.sendText(mac.node.id, 'Seen?');
    expect(win.node.messages(mac.node.id).single.seenByPeer, isFalse);
    await mac.node.markRead(win.node.id);
    await waitFor(() => win.node.messages(mac.node.id).single.seenByPeer);
    expect(mac.node.messages(win.node.id).single.seen, 2);
    expect(m.id, win.node.messages(mac.node.id).single.id);
  });

  test('presence: paired devices see each other online without discovery', () async {
    await pair(mac, win);
    mac.node.debugForgetPresence();
    win.node.debugForgetPresence();
    expect(mac.node.isOnline(win.node.id), isFalse);
    // Only direct checks can find the peer: discovery is off in tests.
    await waitFor(
      () => mac.node.isOnline(win.node.id) && win.node.isOnline(mac.node.id),
      timeout: const Duration(seconds: 10),
    );
    // A device that stops is not found again.
    await win.stop();
    mac.node.debugForgetPresence();
    await Future<void>.delayed(const Duration(seconds: 2));
    expect(mac.node.isOnline(win.node.id), isFalse);
    await win.start();
    await waitFor(() => mac.node.isOnline(win.node.id), timeout: const Duration(seconds: 10));
  });

  test('presence: a peer that moved to another port is found', () async {
    await pair(mac, win);
    // Two Windows accounts can run PopaYap at the same time. The second
    // one gets another port, and its requests must tell the Mac which one.
    final p = win.node.selfInfo;
    mac.node.store.updatePeerAddress(p.id, p.name, InternetAddress.loopbackIPv4.address, 1);
    mac.node.debugForgetPresence();
    win.node.debugForgetPresence();
    await waitFor(() => mac.node.store.peer(p.id)!.info.port == win.node.port, timeout: const Duration(seconds: 10));
    final sent = await mac.node.sendText(p.id, 'to the new port');
    expect(sent.status, MessageStatus.sent);
  });

  test('presence: the server opens again after it fails', () async {
    await pair(mac, win);
    // Seen in 1.4.4: the Mac app stopped listening and both sides showed
    // each other offline until a restart.
    await win.node.debugCloseServer();
    win.node.debugForgetPresence();
    mac.node.debugForgetPresence();
    await waitFor(
      () => mac.node.isOnline(win.node.id) && win.node.isOnline(mac.node.id),
      timeout: const Duration(seconds: 10),
    );
    expect(win.node.port, win.port);
    final sent = await mac.node.sendText(win.node.id, 'after reopen');
    expect(sent.status, MessageStatus.sent);
  });

  test('schema 2 migration keeps old messages and marks them read', () async {
    final dir = await Directory.systemTemp.createTemp('db');
    final path = p.join(dir.path, 'popayap.db');
    // A version-1 database, as 1.1.x made it.
    final old = sqlite3.open(path);
    old.execute('''
      CREATE TABLE messages (
        id TEXT PRIMARY KEY, peer_id TEXT NOT NULL, outgoing INTEGER NOT NULL,
        kind TEXT NOT NULL, created_at INTEGER NOT NULL, status TEXT NOT NULL,
        text TEXT, file_name TEXT, file_size INTEGER, file_path TEXT,
        offer_id TEXT, detail TEXT);
      INSERT INTO messages VALUES('a', 'p', 0, 'text', 1, 'received', 'old', NULL, NULL, NULL, NULL, NULL);
      PRAGMA user_version = 1;
    ''');
    old.close();
    final s = Store.open(path);
    final m = s.message('a')!;
    expect(m.text, 'old');
    expect(m.seen, 2);
    expect(m.myReaction, isNull);
    expect(s.unreportedReads('p'), isEmpty);
    s.close();
    await dir.delete(recursive: true);
  });
}
