import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:path/path.dart' as p;

import 'identity.dart';
import 'models.dart';
import 'node.dart';
import 'store.dart';

/// Start settings for the engine isolate.
class EngineConfig {
  EngineConfig({
    required this.dataDir,
    required this.defaultDownloadDir,
    required this.osName,
    required this.httpPort,
    this.dataKey,
  });
  final String dataDir;

  /// Encrypts the database and the device key (KeyVault). Null in tests.
  final String? dataKey;
  final String defaultDownloadDir;
  final String osName;
  final int httpPort;
}

/// State that the engine sends to the UI after each change.
class EngineSnapshot {
  EngineSnapshot({
    required this.id,
    required this.name,
    required this.port,
    required this.downloadDir,
    required this.peers,
    required this.online,
    required this.nearby,
    required this.live,
  });

  final String id;
  final String name;
  final int port;
  final String downloadDir;
  final List<PairedPeer> peers;
  final Set<String> online;
  final List<PeerInfo> nearby;
  final Map<String, LiveProgress> live;

  static final empty = EngineSnapshot(
    id: '',
    name: '',
    port: 0,
    downloadDir: '',
    peers: const [],
    online: const {},
    nearby: const [],
    live: const {},
  );

  Map<String, Object?> toWire() => {
    'id': id,
    'name': name,
    'port': port,
    'downloadDir': downloadDir,
    'peers': [for (final x in peers) x.toJson()],
    'online': online.toList(),
    'nearby': [for (final x in nearby) x.toJson()],
    'live': {for (final e in live.entries) e.key: e.value.toWire()},
  };

  static EngineSnapshot fromWire(Map<String, Object?> w) => EngineSnapshot(
    id: w['id'] as String,
    name: w['name'] as String,
    port: w['port'] as int,
    downloadDir: w['downloadDir'] as String,
    peers: [for (final x in w['peers'] as List) PairedPeer.fromJson((x as Map).cast())],
    online: {...(w['online'] as List).cast<String>()},
    nearby: [for (final x in w['nearby'] as List) PeerInfo.fromJson((x as Map).cast())],
    live: {
      for (final e in (w['live'] as Map).entries) e.key as String: LiveProgress.fromWire((e.value as List).cast()),
    },
  );
}

/// The UI side of the engine. The network engine runs in a background
/// isolate, so file transfers do not slow the UI and the UI does not slow
/// file transfers.
class EngineClient {
  EngineClient._(this._toEngine, this._fromEngine, this.store, this.id);

  final SendPort _toEngine;
  final ReceivePort _fromEngine;

  /// A read connection to the same database, for chat history.
  final Store store;
  final String id;

  EngineSnapshot snapshot = EngineSnapshot.empty;
  final _changes = StreamController<void>.broadcast();
  Stream<void> get changes => _changes.stream;

  Future<bool> Function(IncomingPairRequest request)? onPairRequest;
  void Function(String peerId)? onIncomingMessage;
  void Function(String event, String peerId)? onEvent;
  void Function(String peerId, Map<String, Object?> signal)? onCallSignal;

  final Map<int, Completer<Object?>> _pending = {};
  var _nextCall = 0;

  static Future<EngineClient> start(EngineConfig config) async {
    final rp = ReceivePort();
    final ready = Completer<(SendPort, String)>();
    // An uncaught error must not stop the engine: the app would stop
    // listening and show every contact offline (seen in 1.4.4). Errors are
    // logged to engine-errors.log in the data folder instead.
    await Isolate.spawn(
      _engineMain,
      [rp.sendPort, config],
      debugName: 'popayap-engine',
      errorsAreFatal: false,
      onError: rp.sendPort,
      onExit: rp.sendPort,
    );
    EngineClient? client;
    final early = <Map>[];
    final log = File(p.join(config.dataDir, 'engine-errors.log'));
    rp.listen((msg) {
      if (msg is List) {
        _logEngineError(log, '${msg.first}\n${msg.length > 1 ? msg[1] : ''}');
        return;
      }
      if (msg == null) {
        // onExit: the engine isolate ended.
        _logEngineError(log, 'engine stopped');
        if (!ready.isCompleted) {
          ready.completeError(EngineStartError('The background engine stopped.'));
        }
        client?._onStopped();
        return;
      }
      if (!ready.isCompleted) {
        final m = msg as Map;
        if (m['type'] == 'error') {
          ready.completeError(EngineStartError(m['error'] as String));
        } else {
          ready.complete((m['port'] as SendPort, m['id'] as String));
        }
        return;
      }
      final c = client;
      if (c == null) {
        early.add(msg as Map);
      } else {
        c._onMessage(msg as Map);
      }
    });
    final (port, id) = await ready.future;
    final store = Store.open(p.join(config.dataDir, 'popayap.db'), keyHex: config.dataKey);
    final c = EngineClient._(port, rp, store, id);
    for (final m in early) {
      c._onMessage(m);
    }
    client = c;
    return c;
  }

  void _onMessage(Map m) {
    switch (m['type']) {
      case 'snapshot':
        snapshot = EngineSnapshot.fromWire((m['data'] as Map).cast());
        if (!_changes.isClosed) _changes.add(null);
      case 'result':
        final c = _pending.remove(m['call']);
        if (m['error'] != null) {
          c?.completeError(NodeException(m['error'] as String));
        } else {
          c?.complete(m['value']);
        }
      case 'incoming':
        onIncomingMessage?.call(m['peerId'] as String);
      case 'event':
        onEvent?.call(m['event'] as String, m['peerId'] as String);
      case 'callSignal':
        onCallSignal?.call(m['peerId'] as String, (m['signal'] as Map).cast<String, Object?>());
      case 'ask':
        _answer(m);
    }
  }

  Future<void> _answer(Map m) async {
    var answer = false;
    try {
      if (m['kind'] == 'pair') {
        final r = IncomingPairRequest(peer: PeerInfo.fromJson((m['peer'] as Map).cast()), code: m['code'] as String);
        answer = await onPairRequest?.call(r) ?? false;
      }
    } catch (_) {}
    _toEngine.send({'type': 'answer', 'ask': m['ask'], 'value': answer});
  }

  /// true when the engine isolate ended. The app must be restarted.
  bool stopped = false;

  void _onStopped() {
    if (stopped) return;
    stopped = true;
    for (final c in _pending.values) {
      c.completeError(NodeException(_stoppedText));
    }
    _pending.clear();
    snapshot = EngineSnapshot(
      id: snapshot.id,
      name: snapshot.name,
      port: 0,
      downloadDir: snapshot.downloadDir,
      peers: snapshot.peers,
      online: const {},
      nearby: const [],
      live: snapshot.live,
    );
    if (!_changes.isClosed) _changes.add(null);
  }

  static const _stoppedText = 'PopaYap stopped working in the background. Quit PopaYap and open it again.';

  Future<T> _call<T>(String cmd, [Map<String, Object?> args = const {}]) {
    if (stopped) return Future.error(NodeException(_stoppedText));
    final id = _nextCall++;
    final c = Completer<Object?>();
    _pending[id] = c;
    _toEngine.send({'type': 'call', 'call': id, 'cmd': cmd, 'args': args});
    return c.future.then((v) => v as T);
  }

  // Reads

  String get name => snapshot.name;
  List<PairedPeer> get pairedPeers => snapshot.peers;
  List<PeerInfo> get unpairedNearby => snapshot.nearby;
  bool isOnline(String peerId) => snapshot.online.contains(peerId);
  String get downloadDir => snapshot.downloadDir;
  PairedPeer? peer(String id) {
    for (final p in snapshot.peers) {
      if (p.id == id) return p;
    }
    return null;
  }

  /// Chat history from the database, with live progress on top.
  List<ChatMessage> messages(String peerId) {
    final list = store.messages(peerId);
    for (final m in list) {
      final l = snapshot.live[m.id];
      if (l != null) {
        m.status = l.status;
        m.progressBytes = l.bytes;
        m.speedBytesPerSecond = l.speed;
        m.detail = l.detail;
      }
    }
    return list;
  }

  // Commands

  Future<void> setName(String v) => _call('setName', {'v': v});
  Future<void> setDownloadDir(String v) => _call('setDownloadDir', {'v': v});
  Future<void> setSetting(String key, String v) => _call('setSetting', {'key': key, 'v': v});
  Future<String> preparePair(PeerInfo peer) => _call('preparePair', {'peer': peer.toJson()});
  Future<PairedPeer?> requestPair(PeerInfo peer) async {
    final j = await _call<Map?>('requestPair', {'peer': peer.toJson()});
    return j == null ? null : PairedPeer.fromJson(j.cast());
  }

  Future<void> confirmPair(PairedPeer peer, bool ok) => _call('confirmPair', {'peer': peer.toJson(), 'ok': ok});
  Future<void> unpair(String peerId) => _call('unpair', {'peerId': peerId});
  Future<void> sendText(String peerId, String text, {String? replyTo}) =>
      _call('sendText', {'peerId': peerId, 'text': text, 'replyTo': replyTo});
  Future<void> markRead(String peerId) => _call('markRead', {'peerId': peerId});
  Future<void> react(String messageId, String? emoji) => _call('react', {'id': messageId, 'emoji': emoji});
  Future<void> sendCallSignal(String peerId, Map<String, Object?> signal) =>
      _call('callSignal', {'peerId': peerId, 'signal': signal});
  Future<void> retryText(String messageId) => _call('retryText', {'id': messageId});
  Future<void> sendFiles(String peerId, List<String> paths, {List<String>? names}) =>
      _call('sendFiles', {'peerId': peerId, 'paths': paths, 'names': names});
  Future<void> cancelOffer(String offerId) => _call('cancelOffer', {'offerId': offerId});

  /// Returns null on success, or a message for the user.
  Future<String?> acceptOffer(String offerId) => _call<String?>('acceptOffer', {'offerId': offerId});
  Future<void> declineOffer(String offerId) => _call('declineOffer', {'offerId': offerId});
  Future<PeerInfo?> probe(String host, {int? port}) async {
    final j = await _call<Map?>('probe', {'host': host, 'port': port});
    return j == null ? null : PeerInfo.fromJson(j.cast(), host: host);
  }

  Future<void> scanSubnet() => _call('scan');

  /// Stops the network service and closes the database (before quitting).
  Future<void> shutdown() async {
    try {
      await _call<void>('shutdown');
    } catch (_) {}
    dispose();
  }

  void dispose() {
    _fromEngine.close();
    _changes.close();
    store.close();
  }
}

/// Appends an error to the engine log. Keeps the file under 1 MB.
void _logEngineError(File log, String text) {
  try {
    if (log.existsSync() && log.lengthSync() > 1024 * 1024) log.writeAsStringSync('');
    log.writeAsStringSync('${DateTime.now().toIso8601String()} $text\n', mode: FileMode.append, flush: true);
  } catch (_) {}
}

class EngineStartError implements Exception {
  EngineStartError(this.message);
  final String message;
  @override
  String toString() => message;
}

// -------------------------------------------------------------------------
// Engine isolate

Future<void> _engineMain(List<Object> args) async {
  final toUi = args[0] as SendPort;
  final config = args[1] as EngineConfig;
  final inbox = ReceivePort();
  Node node;
  try {
    final dataDir = Directory(config.dataDir);
    await dataDir.create(recursive: true);
    final identity = await DeviceIdentity.loadOrCreate(dataDir, keyHex: config.dataKey);
    final store = Store.open(p.join(config.dataDir, 'popayap.db'), keyHex: config.dataKey);
    node = Node(
      identity: identity,
      store: store,
      osName: config.osName,
      httpPort: config.httpPort,
      downloadDir: () => Directory(store.getSetting('downloadDir') ?? config.defaultDownloadDir),
    );
    await node.start();
  } catch (e) {
    toUi.send({'type': 'error', 'error': '$e'});
    return;
  }

  final asks = <int, Completer<bool>>{};
  var nextAsk = 0;
  Future<bool> ask(Map<String, Object?> m) {
    final id = nextAsk++;
    final c = Completer<bool>();
    asks[id] = c;
    toUi.send({...m, 'type': 'ask', 'ask': id});
    return c.future;
  }

  node.onPairRequest = (r) => ask({'kind': 'pair', 'peer': r.peer.toJson(), 'code': r.code});

  node.onIncomingMessage = (m) => toUi.send({'type': 'incoming', 'peerId': m.peerId});
  node.onEvent = (e, peerId) => toUi.send({'type': 'event', 'event': e, 'peerId': peerId});
  node.onCallSignal = (peerId, signal) => toUi.send({'type': 'callSignal', 'peerId': peerId, 'signal': signal});

  void sendSnapshot() {
    final peers = node.pairedPeers;
    toUi.send({
      'type': 'snapshot',
      'data': EngineSnapshot(
        id: node.id,
        name: node.name,
        port: node.port,
        downloadDir: node.downloadDir().path,
        peers: peers,
        online: {
          for (final pp in peers)
            if (node.isOnline(pp.id)) pp.id,
        },
        nearby: node.unpairedNearby,
        live: node.liveProgress(),
      ).toWire(),
    });
  }

  node.changes.listen((_) => sendSnapshot());
  // Online status depends on time, so refresh it now and then.
  Timer.periodic(const Duration(seconds: 10), (_) => sendSnapshot());

  inbox.listen((msg) async {
    final m = msg as Map;
    if (m['type'] == 'answer') {
      asks.remove(m['ask'])?.complete(m['value'] as bool);
      return;
    }
    if (m['type'] != 'call') return;
    final a = (m['args'] as Map).cast<String, Object?>();
    Object? value;
    String? error;
    try {
      switch (m['cmd'] as String) {
        case 'setName':
          node.name = a['v'] as String;
        case 'setDownloadDir':
          node.store.setSetting('downloadDir', a['v'] as String);
        case 'setSetting':
          node.store.setSetting(a['key'] as String, a['v'] as String);
        case 'preparePair':
          value = await node.preparePair(PeerInfo.fromJson((a['peer'] as Map).cast()));
        case 'requestPair':
          value = (await node.requestPair(PeerInfo.fromJson((a['peer'] as Map).cast())))?.toJson();
        case 'confirmPair':
          await node.confirmPair(PairedPeer.fromJson((a['peer'] as Map).cast()), a['ok'] as bool);
        case 'unpair':
          await node.unpair(a['peerId'] as String);
        case 'sendText':
          await node.sendText(a['peerId'] as String, a['text'] as String, replyTo: a['replyTo'] as String?);
        case 'callSignal':
          await node.sendCallSignal(a['peerId'] as String, (a['signal'] as Map).cast<String, Object?>());
        case 'markRead':
          await node.markRead(a['peerId'] as String);
        case 'react':
          await node.react(a['id'] as String, a['emoji'] as String?);
        case 'retryText':
          final id = a['id'] as String;
          for (final pp in node.pairedPeers) {
            for (final msg in node.messages(pp.id)) {
              if (msg.id == id) await node.retryText(msg);
            }
          }
        case 'sendFiles':
          await node.sendFiles(
            a['peerId'] as String,
            (a['paths'] as List).cast(),
            names: (a['names'] as List?)?.cast(),
          );
        case 'cancelOffer':
          await node.cancelOffer(a['offerId'] as String);
        case 'acceptOffer':
          value = await node.acceptOffer(a['offerId'] as String);
        case 'declineOffer':
          await node.declineOffer(a['offerId'] as String);
        case 'probe':
          value = (await node.probe(a['host'] as String, port: a['port'] as int?))?.toJson();
        case 'scan':
          await node.scanSubnet();
        case 'shutdown':
          await node.stop();
      }
    } catch (e) {
      error = '$e';
    }
    sendSnapshot();
    toUi.send({'type': 'result', 'call': m['call'], 'value': value, 'error': error});
  });

  toUi.send({'type': 'ready', 'port': inbox.sendPort, 'id': node.id});
  sendSnapshot();
}
