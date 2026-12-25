import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';

import 'package:crypto/crypto.dart' as crypto;
import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

import 'discovery.dart' as disc;
import 'discovery.dart' show Discovery, localIPv4, protocolVersion;
import 'disk_space.dart';
import 'identity.dart';
import 'models.dart';
import 'store.dart';

const defaultHttpPort = 47801;
const _pairTimeout = Duration(minutes: 2);
const _maxClockSkew = Duration(minutes: 10);
const _stallTimeout = Duration(seconds: 30);

const _uuid = Uuid();

class NodeException implements Exception {
  NodeException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// A device seen on the network.
class NearbyDevice {
  NearbyDevice(this.info, this.lastSeen);
  PeerInfo info;
  DateTime lastSeen;
}

class _InFile {
  _InFile(this.file, this.message);
  final OfferFile file;
  final ChatMessage message;
  int generation = 0;
  bool complete = false;
}

class _InOffer {
  _InOffer(this.offerId, this.peer, this.dir, this.files);
  final String offerId;
  final PairedPeer peer;
  final Directory dir;
  final Map<String, _InFile> files; // in offer order
  bool cancelled = false;

  String partPath(String fileId) => p.join(dir.path, '.popayap-$offerId-$fileId.part');
}

/// Runs one job at a time. A run request during a job runs the job once
/// more after it ends.
class _Worker {
  bool _running = false;
  bool _again = false;
  Future<void>? _current;

  Future<void> run(Future<void> Function() job) {
    if (_running) {
      _again = true;
      return _current!;
    }
    _running = true;
    _current = () async {
      try {
        do {
          _again = false;
          try {
            await job();
          } catch (_) {
            /* The next kick tries again. */
          }
        } while (_again);
      } finally {
        _running = false;
      }
    }();
    return _current!;
  }
}

/// The PopaYap engine: HTTPS server, client, pairing, messages and file
/// transfer. It has no UI code. The UI listens to [changes] and answers
/// [onPairRequest] and [onOffer].
class Node {
  Node({
    required this.identity,
    required this.store,
    required this.downloadDir,
    required this.osName,
    this.httpPort = defaultHttpPort,
    this.discoveryPort = disc.discoveryPort,
    this.enableDiscovery = true,
    this.resumeDelay = const Duration(seconds: 3),
    this.resumeWindow = const Duration(seconds: 45),
    this.retryInterval = const Duration(seconds: 30),
    this.presenceInterval = const Duration(seconds: 15),
  });

  /// How often paired peers that were not seen lately get a direct
  /// check. Presence must not depend on multicast alone: many Wi-Fi
  /// routers drop multicast between devices.
  final Duration presenceInterval;

  /// How long a broken transfer retries before it waits for the peer to
  /// come online again.
  final Duration resumeWindow;

  /// How often queued work is tried again.
  final Duration retryInterval;

  /// Wait time before a transfer tries to resume.
  final Duration resumeDelay;

  /// Free-space source. Tests replace it.
  Future<DiskSpace> Function(String path) diskSpace = diskSpaceOf;

  /// Closes all running uploads, as if the network dropped. For tests.
  void debugDropConnections() {
    for (final c in _activeClients.values) {
      c.close(force: true);
    }
  }

  final DeviceIdentity identity;
  final Store store;
  final String osName;
  final int httpPort;
  final int discoveryPort;
  final bool enableDiscovery;

  /// The folder for received files. Each sender gets a subfolder.
  Directory Function() downloadDir;

  /// Asks the user to accept a pairing request. Return true to accept.
  Future<bool> Function(IncomingPairRequest request)? onPairRequest;

  /// Called when a new incoming file offer waits for the user's answer.
  /// The user answers with [acceptOffer] or [declineOffer].
  void Function(IncomingOffer offer)? onOfferPending;

  /// Called for each new incoming message (text or file offer accepted).
  void Function(ChatMessage message)? onIncomingMessage;

  /// Called for each call signal from a paired peer (offer, answer, ice,
  /// hangup, decline, busy). The channel is the pinned, signed TLS link,
  /// so the WebRTC keys inside the SDP come from the paired device only.
  void Function(String peerId, Map<String, Object?> signal)? onCallSignal;

  /// Called for events that can play a sound: 'message', 'received',
  /// 'sent', 'error'. (Pair and offer prompts are 'attention', played by
  /// the UI when it shows the prompt.)
  void Function(String event, String peerId)? onEvent;

  final _changes = StreamController<void>.broadcast();
  Stream<void> get changes => _changes.stream;
  Timer? _changeTimer;

  HttpServer? _server;
  Discovery? _discovery;
  StreamSubscription<PeerInfo>? _discoverySub;
  final Map<String, NearbyDevice> _nearby = {};
  final Map<String, DateTime> _nonces = {};
  final Map<String, _InOffer> _inOffers = {};
  final Map<String, ChatMessage> _live = {}; // messages with live progress

  String get id => identity.fingerprint;
  String get name => store.getSetting('name') ?? 'My computer';
  set name(String v) {
    store.setSetting('name', v);
    _discovery?.announce();
    _notify();
  }

  int get port => _server?.port ?? 0;

  PeerInfo get selfInfo => PeerInfo(id: id, name: name, os: osName, host: '', port: port);

  // ---------------------------------------------------------------------
  // Lifecycle

  Future<void> start() async {
    store.recoverAfterRestart();
    // The fixed port can be busy for a moment, for example while the old
    // copy quits after an update. Wait for it before taking another port.
    var server = await _bindServer(httpPort);
    for (var i = 0; server == null && i < 10; i++) {
      await Future<void>.delayed(const Duration(seconds: 1));
      server = await _bindServer(httpPort);
    }
    // Still busy: use any port. Discovery tells peers; presence moves back
    // to the fixed port when it is free.
    _useServer(server ?? (await _bindServer(0))!);
    if (enableDiscovery) {
      final d = Discovery(
        self: () => selfInfo,
        port: discoveryPort,
        // Known addresses of paired peers get the announce directly too.
        directTargets: () => [for (final pp in store.peers()) pp.info.host],
      );
      _discoverySub = d.found.listen(_seen);
      try {
        await d.start();
        _discovery = d;
      } catch (_) {
        await _discoverySub?.cancel();
      }
    }
    _retryTimer = Timer.periodic(retryInterval, (_) => _kickAll());
    _kickAll();
    _presenceTimer = Timer.periodic(presenceInterval, (_) => _checkPresence());
    _checkPresence();
  }

  Future<HttpServer?> _bindServer(int port) async {
    try {
      return await HttpServer.bindSecure(InternetAddress.anyIPv4, port, identity.securityContext());
    } on SocketException {
      if (port == 0) rethrow;
      return null;
    }
  }

  void _useServer(HttpServer server) {
    final old = _server;
    _server = server;
    server.listen(
      _handle,
      // An accept error (for example after sleep) must not stop the engine.
      // Unhandled, it did in 1.4.4: the app stopped listening.
      onError: (Object _) {},
      onDone: () {
        if (_server == server && !_stopped) {
          _server = null;
          _ensureServer();
        }
      },
    );
    if (old != null && old != server) old.close();
    _discovery?.announce();
    _notify();
  }

  bool _rebinding = false;

  /// Opens the server again if it closed, and moves it back to the fixed
  /// port when that port is free again.
  Future<void> _ensureServer() async {
    if (_stopped || _rebinding) return;
    final current = _server;
    if (current != null && (httpPort == 0 || current.port == httpPort)) return;
    _rebinding = true;
    try {
      final s = await _bindServer(httpPort) ?? (current == null ? await _bindServer(0) : null);
      if (s != null && !_stopped) _useServer(s);
    } catch (_) {
    } finally {
      _rebinding = false;
    }
  }

  Future<void> stop() async {
    _retryTimer?.cancel();
    _presenceTimer?.cancel();
    _stopped = true;
    for (final c in _activeClients.values) {
      c.close(force: true);
    }
    await _discoverySub?.cancel();
    await _discovery?.stop();
    await _server?.close(force: true);
    _changeTimer?.cancel();
    await _changes.close();
  }

  void _notify({bool now = false}) {
    if (_changes.isClosed) return;
    if (now) {
      _changeTimer?.cancel();
      _changeTimer = null;
      _changes.add(null);
      return;
    }
    _changeTimer ??= Timer(const Duration(milliseconds: 100), () {
      _changeTimer = null;
      if (!_changes.isClosed) _changes.add(null);
    });
  }

  // ---------------------------------------------------------------------
  // Devices

  void _seen(PeerInfo info) {
    final paired = store.peer(info.id);
    if (paired != null &&
        (paired.info.host != info.host || paired.info.port != info.port || paired.info.name != info.name)) {
      store.updatePeerAddress(info.id, info.name, info.host, info.port);
    }
    final existing = _nearby[info.id];
    if (existing == null) {
      _nearby[info.id] = NearbyDevice(info, DateTime.now());
    } else {
      existing
        ..info = info
        ..lastSeen = DateTime.now();
    }
    if (paired != null) {
      final last = _lastKick[info.id];
      if (last == null || DateTime.now().difference(last) > const Duration(seconds: 5)) {
        kick(info.id);
      }
    }
    _notify();
  }

  /// A request to the peer worked, so it is online. Discovery can miss a
  /// peer (multicast blocked, or added by IP).
  void _reachable(PairedPeer peer) {
    final wasOnline = isOnline(peer.id);
    final n = _nearby[peer.id];
    if (n == null) {
      _nearby[peer.id] = NearbyDevice(peer.info, DateTime.now());
    } else {
      n.lastSeen = DateTime.now();
    }
    if (!wasOnline) _notify();
  }

  // ---------------------------------------------------------------------
  // Presence

  Timer? _presenceTimer;
  final Set<String> _pinging = {};
  DateTime? _lastScan;
  bool _scanning = false;

  /// Checks paired peers that were not seen lately with a signed request
  /// to their last known address. The peer then also marks this device
  /// online. If a peer stays unreachable, a subnet scan looks for a new
  /// address now and then (the router may have given it another one).
  void _checkPresence() {
    if (_stopped) return;
    _ensureServer();
    final now = DateTime.now();
    var anyOffline = false;
    for (final peer in store.peers()) {
      final n = _nearby[peer.id];
      if (n != null && now.difference(n.lastSeen) < presenceInterval * 2) continue;
      if (!isOnline(peer.id)) anyOffline = true;
      _ping(peer);
    }
    final last = _lastScan;
    if (anyOffline &&
        enableDiscovery &&
        !_scanning &&
        (last == null || now.difference(last) > const Duration(minutes: 10))) {
      _lastScan = now;
      _scanning = true;
      // Give the direct check a moment first.
      Future<void>.delayed(const Duration(seconds: 6), () async {
        try {
          if (!_stopped && store.peers().any((pp) => !isOnline(pp.id))) await scanSubnet();
        } catch (_) {
        } finally {
          _scanning = false;
        }
      });
    }
  }

  Future<void> _ping(PairedPeer peer) async {
    if (peer.info.host.isEmpty || !_pinging.add(peer.id)) return;
    const path = '/v1/ping';
    const timeout = Duration(seconds: 5);
    final client = _client(onCert: (fp) => fp == peer.id)..connectionTimeout = timeout;
    try {
      final req = await client.postUrl(_uri(peer.info, path)).timeout(timeout);
      _sign(req, 'POST', path, peer.id);
      _writeJson(req, {});
      final res = await req.close().timeout(timeout);
      _checkPin(res, peer.id);
      // Any answer from the pinned device proves it is online. Older
      // versions answer 404 to this path, after they checked our signature.
      await res.drain<void>().timeout(timeout);
      if (_stopped) return;
      final wasOnline = isOnline(peer.id);
      _reachable(peer);
      if (!wasOnline) kick(peer.id);
    } catch (_) {
      // Not reachable at this address now.
    } finally {
      client.close(force: true);
      _pinging.remove(peer.id);
    }
  }

  /// Closes the HTTPS server as a network failure would. For tests.
  Future<void> debugCloseServer() async => _server?.close(force: true);

  /// Forgets when each device was last seen. For tests.
  void debugForgetPresence() {
    _nearby.clear();
    _notify();
  }

  List<PairedPeer> get pairedPeers => store.peers();

  /// Devices seen on the network that are not paired.
  List<PeerInfo> get unpairedNearby {
    final cutoff = DateTime.now().subtract(const Duration(seconds: 90));
    final paired = {for (final pp in store.peers()) pp.id};
    return _nearby.values
        .where((n) => n.lastSeen.isAfter(cutoff) && !paired.contains(n.info.id))
        .map((n) => n.info)
        .toList()
      ..sort((a, b) => a.name.compareTo(b.name));
  }

  bool isOnline(String peerId) {
    final n = _nearby[peerId];
    return n != null && n.lastSeen.isAfter(DateTime.now().subtract(const Duration(seconds: 90)));
  }

  /// Asks a computer at [host] for its identity, for "Add by IP" and the
  /// subnet scan.
  Future<PeerInfo?> probe(String host, {int? port, Duration timeout = const Duration(seconds: 3)}) async {
    String? seenFp;
    final client = _client(
      onCert: (fp) {
        seenFp = fp;
        return true;
      },
    )..connectionTimeout = timeout;
    try {
      final req = await client
          .getUrl(Uri(scheme: 'https', host: host, port: port ?? defaultHttpPort, path: '/v1/hello'))
          .timeout(timeout);
      final res = await req.close().timeout(timeout);
      final body = await _readJson(res).timeout(timeout);
      if (body['app'] != 'popayap' || body['id'] != seenFp || seenFp == id) {
        return null;
      }
      final info = PeerInfo.fromJson(body, host: host);
      _seen(info);
      return info;
    } catch (_) {
      return null;
    } finally {
      client.close(force: true);
    }
  }

  /// Probes every address in the local /24 subnets. Use it when multicast
  /// discovery does not work on the router.
  Future<void> scanSubnet() async {
    final hosts = <String>[];
    for (final a in await localIPv4()) {
      final parts = a.address.split('.');
      final prefix = parts.take(3).join('.');
      for (var i = 1; i < 255; i++) {
        final h = '$prefix.$i';
        if (h != a.address) hosts.add(h);
      }
    }
    for (var i = 0; i < hosts.length; i += 64) {
      await Future.wait(hosts.skip(i).take(64).map((h) => probe(h, timeout: const Duration(milliseconds: 1500))));
    }
  }

  // ---------------------------------------------------------------------
  // Pairing

  /// Step 1 of pairing on the requesting side. Checks the device and
  /// returns the 6-digit code to show to the user.
  Future<String> preparePair(PeerInfo peer) async {
    final info = await probe(peer.host, port: peer.port);
    if (info == null || info.id != peer.id) {
      throw NodeException('Cannot reach ${peer.name}.');
    }
    return pairingCode(id, peer.id);
  }

  /// Step 2: sends the request. The other user must accept. Returns the
  /// peer's details if accepted. The pairing is not saved until
  /// [confirmPair] is called.
  Future<PairedPeer?> requestPair(PeerInfo peer) async {
    final time = DateTime.now().millisecondsSinceEpoch;
    final body = {
      ...selfInfo.toJson(),
      'certPem': identity.certificatePem,
      'time': time,
      'sig': identity.sign(utf8.encode('popayap-pair-v1\n${peer.id}\n$time')),
    };
    final client = _client(onCert: (fp) => fp == peer.id);
    try {
      final req = await client.postUrl(_uri(peer, '/v1/pair'));
      _writeJson(req, body);
      final res = await req.close().timeout(_pairTimeout + const Duration(seconds: 30));
      _checkPin(res, peer.id);
      if (res.statusCode != 200) {
        await res.drain<void>();
        return null;
      }
      final j = await _readJson(res);
      final certPem = j['certPem'] as String;
      if (DeviceIdentity.fingerprintOfPem(certPem) != peer.id) {
        throw NodeException('Certificate mismatch.');
      }
      return PairedPeer(
        info: PeerInfo.fromJson(j, host: peer.host),
        certificatePem: certPem,
        pairedAt: DateTime.now(),
      );
    } finally {
      client.close(force: true);
    }
  }

  /// Step 3: the requesting user confirms that both screens show the same
  /// code. If [codesMatch] is false, the other device is told to forget us.
  Future<void> confirmPair(PairedPeer peer, bool codesMatch) async {
    if (codesMatch) {
      store.savePeer(peer);
      _notify(now: true);
      return;
    }
    // Save it for a moment so the signed unpair request can go out.
    store.savePeer(peer);
    try {
      await _post(peer, '/v1/unpair', {});
    } catch (_) {}
    store.deletePeer(peer.id);
    _notify(now: true);
  }

  Future<void> unpair(String peerId, {bool deleteHistory = false}) async {
    final peer = store.peer(peerId);
    if (peer != null) {
      try {
        await _post(peer, '/v1/unpair', {});
      } catch (_) {}
    }
    store.deletePeer(peerId, deleteHistory: deleteHistory);
    _notify(now: true);
  }

  // ---------------------------------------------------------------------
  // Messages

  /// Live progress of running transfers, by message ID.
  Map<String, LiveProgress> liveProgress() => {
    for (final m in _live.values) m.id: LiveProgress(m.status, m.progressBytes, m.speedBytesPerSecond, m.detail),
  };

  List<ChatMessage> messages(String peerId) {
    final list = store.messages(peerId);
    // Use the live objects for running transfers, so progress shows.
    return [for (final m in list) _live[m.id] ?? m];
  }

  /// Saves a text and sends it now, or later when the peer is online.
  Future<ChatMessage> sendText(String peerId, String text, {String? replyTo}) async {
    final m = ChatMessage(
      id: _uuid.v4(),
      peerId: peerId,
      outgoing: true,
      kind: MessageKind.text,
      createdAt: DateTime.now(),
      status: MessageStatus.waitingOnline,
      text: text,
      replyTo: replyTo,
    );
    store.saveMessage(m);
    _notify(now: true);
    await _worker(peerId, 'text').run(() => _drainTexts(peerId));
    return _live[m.id] ?? store.message(m.id) ?? m;
  }

  /// Puts an old failed text back in the queue.
  Future<void> retryText(ChatMessage m) async {
    m.status = MessageStatus.waitingOnline;
    m.detail = null;
    store.saveMessage(m);
    _notify(now: true);
    await _worker(m.peerId, 'text').run(() => _drainTexts(m.peerId));
  }

  Future<void> _drainTexts(String peerId) async {
    final peer = store.peer(peerId);
    if (peer == null) return;
    for (final m in store.outgoingTexts(peerId, MessageStatus.waitingOnline)) {
      try {
        await _post(peer, '/v1/message', {
          'id': m.id,
          'text': m.text,
          'sentAt': m.createdAt.millisecondsSinceEpoch,
          if (m.replyTo != null) 'replyTo': m.replyTo,
        });
      } catch (_) {
        return; // Offline. The next kick tries again.
      }
      m.status = MessageStatus.sent;
      m.detail = null;
      store.saveMessage(m);
      _notify(now: true);
    }
    await _drainReactions(peer);
    await _drainSeen(peer);
  }

  /// The user has the chat with [peerId] open: its messages are read.
  /// The peer learns it now, or when it is online.
  Future<void> markRead(String peerId) async {
    if (store.markIncomingRead(peerId) == 0) return;
    await _worker(peerId, 'text').run(() => _drainTexts(peerId));
  }

  Future<void> _drainSeen(PairedPeer peer) async {
    final ids = store.unreportedReads(peer.id);
    if (ids.isEmpty) return;
    try {
      await _post(peer, '/v1/seen', {'ids': ids});
    } catch (_) {
      return; // Offline, or an older PopaYap. Try again later.
    }
    store.readsReported(ids);
  }

  /// Sets or removes (null) my emoji reaction on a message. It goes to the
  /// peer now, or later when the peer is online.
  Future<void> react(String messageId, String? emoji) async {
    final m = store.message(messageId);
    if (m == null) return;
    store.setMyReaction(messageId, emoji == null || emoji.isEmpty ? null : emoji);
    _notify(now: true);
    await _worker(m.peerId, 'text').run(() => _drainTexts(m.peerId));
  }

  /// Sends one call signal now. Throws when the peer cannot be reached
  /// (calls are live; nothing is queued).
  Future<void> sendCallSignal(String peerId, Map<String, Object?> signal) async {
    final peer = store.peer(peerId);
    if (peer == null) throw NodeException('Not paired');
    await _post(peer, '/v1/call', signal);
  }

  Future<void> _drainReactions(PairedPeer peer) async {
    for (final (id, emoji) in store.pendingReactions(peer.id)) {
      try {
        await _post(peer, '/v1/react', {'id': id, 'emoji': emoji});
      } catch (_) {
        // Offline, or an older PopaYap without reactions. Try again later.
        return;
      }
      store.reactionDelivered(id, emoji);
      _notify(now: true);
    }
  }

  // ---------------------------------------------------------------------
  // Queue workers. Each peer has three: texts, offers, transfers. Kicks
  // come from sends, from discovery, from the receiver's answer and from
  // a timer.

  final Map<String, _Worker> _workers = {};
  Timer? _retryTimer;
  final Map<String, DateTime> _lastKick = {};

  _Worker _worker(String peerId, String kind) => _workers.putIfAbsent('$peerId/$kind', _Worker.new);

  /// Starts all queue work for [peerId].
  void kick(String peerId) {
    if (_stopped) return;
    _lastKick[peerId] = DateTime.now();
    _worker(peerId, 'text').run(() => _drainTexts(peerId));
    _worker(peerId, 'offer').run(() => _drainOffers(peerId));
    _worker(peerId, 'transfer').run(() => _drainTransfers(peerId));
  }

  void _kickAll() {
    for (final p in store.peersWithQueuedWork()) {
      kick(p);
    }
  }

  // ---------------------------------------------------------------------
  // File transfer: sender side

  /// Queues files in the given order. They are offered now, or when the
  /// peer comes online. Progress shows in the chat messages.
  ///
  /// [names] are the names the receiver sees. A name can hold a relative
  /// folder path with "/" (for example "Photos/2024/a.jpg"); the receiver
  /// then rebuilds those folders. Without [names], the file names are used.
  Future<List<ChatMessage>> sendFiles(String peerId, List<String> paths, {List<String>? names}) async {
    final offerId = _uuid.v4();
    final msgs = <ChatMessage>[];
    var t = DateTime.now();
    for (final (i, path) in paths.indexed) {
      final size = await File(path).length();
      final m = ChatMessage(
        id: _uuid.v4(),
        peerId: peerId,
        outgoing: true,
        kind: MessageKind.file,
        createdAt: t,
        status: MessageStatus.waitingOnline,
        fileName: names != null && i < names.length ? names[i] : p.basename(path),
        fileSize: size,
        filePath: path,
        offerId: offerId,
      );
      t = t.add(const Duration(milliseconds: 1));
      store.saveMessage(m);
      _live[m.id] = m;
      msgs.add(m);
    }
    _notify(now: true);
    _worker(peerId, 'offer').run(() => _drainOffers(peerId));
    return msgs;
  }

  /// Cancels a whole offer, from either side.
  Future<void> cancelOffer(String offerId) async {
    final msgs = store.messagesByOffer(offerId);
    if (msgs.isEmpty) return;
    final peer = store.peer(msgs.first.peerId);
    final outgoing = msgs.first.outgoing;
    _cancelled.add(offerId);
    _activeClients.remove(offerId)?.close(force: true);
    if (!outgoing) {
      final o = _inOffers.remove(offerId);
      if (o != null) {
        for (final f in o.files.values) {
          f.generation++;
        }
      }
    }
    for (final m in msgs) {
      final cur = _live[m.id] ?? m;
      if (!cur.status.isFinal) _setStatus(cur, MessageStatus.cancelled);
    }
    if (!outgoing) await _deleteParts(offerId, msgs);
    if (peer != null) {
      try {
        await _post(peer, '/v1/offer/cancel', {'offerId': offerId});
      } catch (_) {}
    }
  }

  final Set<String> _cancelled = {};
  bool _stopped = false;
  final Map<String, HttpClient> _activeClients = {};

  Future<void> _deleteParts(String offerId, List<ChatMessage> msgs) async {
    if (msgs.isEmpty) return;
    final peer = store.peer(msgs.first.peerId);
    if (peer == null) return;
    final dir = _folderFor(peer);
    for (final m in msgs) {
      final part = File(p.join(dir.path, '.popayap-$offerId-${m.id}.part'));
      try {
        if (await part.exists()) await part.delete();
      } catch (_) {}
    }
  }

  void _setStatus(ChatMessage m, MessageStatus s, {String? detail}) {
    m.status = s;
    m.detail = detail;
    store.saveMessage(m);
    if (s.isFinal) _live.remove(m.id);
    _notify(now: true);
  }

  /// Offers every waiting batch to the peer, and asks about batches that
  /// wait for the receiver's answer.
  Future<void> _drainOffers(String peerId) async {
    final peer = store.peer(peerId);
    if (peer == null) return;
    for (final batch in store.outgoingOffers(peerId, [MessageStatus.waitingOnline, MessageStatus.waitingAccept])) {
      final offerId = batch.first.offerId!;
      if (_cancelled.contains(offerId)) continue;
      final msgs = [for (final m in batch) _live[m.id] ?? m];
      Map<String, Object?> j;
      int code;
      try {
        (code, j) = await _postRaw(peer, '/v1/offer', {
          'offerId': offerId,
          'files': [for (final m in msgs) OfferFile(fileId: m.id, name: m.fileName!, size: m.fileSize!).toJson()],
        });
      } catch (_) {
        return; // Offline. The next kick tries again.
      }
      if (_cancelled.contains(offerId)) continue;
      void setAll(MessageStatus s, [String? detail]) {
        for (final m in msgs) {
          _setStatus(m, s, detail: detail);
        }
      }

      switch (code) {
        case 200:
          for (final m in msgs) {
            _live[m.id] = m;
          }
          setAll(MessageStatus.queued);
          _worker(peerId, 'transfer').run(() => _drainTransfers(peerId));
        case 202:
          if (msgs.first.status != MessageStatus.waitingAccept) {
            for (final m in msgs) {
              _live[m.id] = m;
            }
            setAll(MessageStatus.waitingAccept);
          }
        case 403:
          setAll(MessageStatus.declined, '${peer.info.name} declined.');
          onEvent?.call('error', peerId);
        case 507:
          final need = (j['required'] as num?)?.toInt() ?? 0;
          final free = (j['free'] as num?)?.toInt() ?? 0;
          setAll(
            MessageStatus.noSpace,
            'Not enough space on ${peer.info.name}. Needs ${formatBytes(need)}, has ${formatBytes(free)}.',
          );
          onEvent?.call('error', peerId);
        case 410:
          setAll(MessageStatus.cancelled, '${peer.info.name} cancelled.');
        default:
          return; // Unknown answer. Try again later.
      }
    }
  }

  /// Sends accepted batches, one file at a time, oldest batch first.
  Future<void> _drainTransfers(String peerId) async {
    while (true) {
      final peer = store.peer(peerId);
      if (peer == null) return;
      final batches = store.outgoingOffers(peerId, [MessageStatus.queued, MessageStatus.transferring]);
      if (batches.isEmpty) return;
      final batch = [for (final m in batches.first) _live[m.id] ?? m];
      final offerId = batch.first.offerId!;
      for (final m in batch) {
        _live[m.id] = m;
      }
      for (final m in batch) {
        if (m.status.isFinal) continue;
        if (_cancelled.contains(offerId)) break;
        final path = m.filePath;
        if (path == null || !await File(path).exists() || await File(path).length() != m.fileSize) {
          _setStatus(m, MessageStatus.failed, detail: 'File moved, changed or deleted before it was sent.');
          onEvent?.call('error', peerId);
          continue;
        }
        _setStatus(m, MessageStatus.transferring);
        _live[m.id] = m;
        final f = OfferFile(fileId: m.id, name: m.fileName!, size: m.fileSize!);
        try {
          final ok = await _sendFileWithResume(peer, offerId, f, path, m);
          if (!ok) {
            m.detail = 'Waiting for ${peer.info.name} to come online...';
            _notify(now: true);
            return; // Offline. Resume on the next kick.
          }
          _setStatus(m, MessageStatus.done);
        } catch (e) {
          if (_cancelled.contains(offerId) || _stopped) break;
          final noSpace = e is InsufficientSpace;
          _setStatus(
            m,
            noSpace ? MessageStatus.noSpace : MessageStatus.failed,
            detail: noSpace ? 'Not enough space on ${peer.info.name}. Has ${formatBytes(e.freeBytes)}.' : '$e',
          );
          onEvent?.call('error', peerId);
          for (final rest in batch.where((x) => !x.status.isFinal)) {
            _setStatus(rest, MessageStatus.cancelled, detail: 'Stopped after an error.');
          }
          try {
            await _post(peer, '/v1/offer/cancel', {'offerId': offerId});
          } catch (_) {}
          break;
        }
      }
      if (!_cancelled.contains(offerId) && batch.every((m) => m.status == MessageStatus.done)) {
        onEvent?.call('sent', peerId);
      }
      // Safety: never loop on a batch that did not change.
      if (batch.any((m) => !m.status.isFinal)) return;
    }
  }

  /// Returns true when the file is sent, false when the peer went offline.
  Future<bool> _sendFileWithResume(PairedPeer peer, String offerId, OfferFile f, String path, ChatMessage m) async {
    var lastProgress = DateTime.now();
    var best = -1;
    while (true) {
      if (_cancelled.contains(offerId)) throw NodeException('Cancelled');
      if (_stopped) return false;
      try {
        final current = store.peer(peer.id) ?? peer;
        final status = await _getJson(current, '/v1/upload?offer=$offerId&file=${f.fileId}');
        if (status['complete'] == true) return true;
        final received = (status['received'] as num).toInt();
        final sumFuture = _sha256OfFile(path);
        if (received < f.size) {
          await _upload(current, offerId, f, path, received, m);
        }
        m.detail = 'Checking file...';
        _notify();
        final sum = await sumFuture;
        final res = await _post(current, '/v1/upload/complete?offer=$offerId&file=${f.fileId}', {'sha256': sum});
        if (res['ok'] == true) {
          m.detail = null;
          return true;
        }
        throw _Fatal('File damaged in transfer (checksum).');
      } on InsufficientSpace {
        rethrow;
      } on _Fatal catch (e) {
        throw NodeException(e.message);
      } catch (e) {
        if (_cancelled.contains(offerId)) throw NodeException('Cancelled');
        if (_stopped) return false;
        if (m.progressBytes > best) {
          best = m.progressBytes;
          lastProgress = DateTime.now();
        }
        if (DateTime.now().difference(lastProgress) > resumeWindow) {
          return false; // Looks offline. Keep the batch accepted and wait.
        }
        m.detail = 'Connection lost. Waiting to resume...';
        _notify();
        await Future<void>.delayed(resumeDelay);
      }
    }
  }

  Future<void> _upload(PairedPeer peer, String offerId, OfferFile f, String path, int offset, ChatMessage m) async {
    final client = _client(onCert: (fp) => fp == peer.id);
    _activeClients[offerId] = client;
    final pathQ = '/v1/upload?offer=$offerId&file=${f.fileId}&offset=$offset';
    m.progressBytes = offset;
    m.detail = null;
    var lastTick = DateTime.now();
    var lastBytes = offset;
    Timer? watchdog;
    var lastActivity = DateTime.now();
    try {
      final req = await client.openUrl('PUT', _uri(peer.info, pathQ));
      _sign(req, 'PUT', pathQ, peer.id);
      req.contentLength = f.size - offset;
      req.headers.contentType = ContentType.binary;
      watchdog = Timer.periodic(const Duration(seconds: 5), (_) {
        if (DateTime.now().difference(lastActivity) > _stallTimeout) {
          client.close(force: true);
        }
      });
      final stream = File(path).openRead(offset).map((chunk) {
        lastActivity = DateTime.now();
        m.progressBytes += chunk.length;
        final now = DateTime.now();
        final dt = now.difference(lastTick).inMilliseconds;
        if (dt >= 500) {
          m.speedBytesPerSecond = (m.progressBytes - lastBytes) * 1000 / dt;
          lastTick = now;
          lastBytes = m.progressBytes;
          _notify();
        }
        return chunk;
      });
      await req.addStream(stream);
      final res = await req.close();
      _checkPin(res, peer.id);
      final j = await _readJson(res).catchError((_) => <String, Object?>{});
      if (res.statusCode == 507) {
        throw InsufficientSpace(0, (j['free'] as num?)?.toInt() ?? 0);
      }
      if (res.statusCode == 404 || res.statusCode == 410) {
        throw _Fatal('${peer.info.name} cancelled the transfer.');
      }
      if (res.statusCode != 200) {
        throw NodeException('Upload error ${res.statusCode}');
      }
    } finally {
      watchdog?.cancel();
      if (_activeClients[offerId] == client) _activeClients.remove(offerId);
      client.close(force: true);
    }
  }

  // ---------------------------------------------------------------------
  // File transfer: receiver side

  /// The user accepts an incoming batch. Checks free space again first.
  /// Returns null on success, or a message for the user.
  Future<String?> acceptOffer(String offerId) async {
    final msgs = store.messagesByOffer(offerId).where((m) => !m.outgoing).toList();
    if (msgs.isEmpty || msgs.first.status != MessageStatus.offerPending) return null;
    final peer = store.peer(msgs.first.peerId);
    if (peer == null) return 'This device is not paired any more.';
    final total = msgs.fold<int>(0, (a, m) => a + (m.fileSize ?? 0));
    final (need, free) = await _spaceCheck(_folderFor(peer), total);
    if (free < need) {
      final detail = 'Not enough space here. Needs ${formatBytes(need)}, has ${formatBytes(free)}.';
      for (final m in msgs) {
        m.detail = detail;
        store.saveMessage(m);
      }
      _notify(now: true);
      return detail;
    }
    for (final m in msgs) {
      _setStatus(m, MessageStatus.queued);
    }
    _answerHint(peer, offerId);
    return null;
  }

  Future<void> declineOffer(String offerId) async {
    final msgs = store.messagesByOffer(offerId).where((m) => !m.outgoing).toList();
    if (msgs.isEmpty || msgs.first.status != MessageStatus.offerPending) return;
    for (final m in msgs) {
      _setStatus(m, MessageStatus.declined, detail: 'You declined.');
    }
    final peer = store.peer(msgs.first.peerId);
    if (peer != null) _answerHint(peer, offerId);
  }

  /// Tells the sender that we answered, so it does not wait for its timer.
  void _answerHint(PairedPeer peer, String offerId) {
    _post(peer, '/v1/offer/answered', {'offerId': offerId}).catchError((_) => <String, Object?>{});
  }

  /// The running state of an accepted incoming batch. Rebuilt from the
  /// database after a restart, so a transfer can resume.
  _InOffer? _inOffer(String? offerId, PairedPeer peer) {
    if (offerId == null || _cancelled.contains(offerId)) return null;
    final existing = _inOffers[offerId];
    if (existing != null) return existing.peer.id == peer.id ? existing : null;
    final msgs = store.messagesByOffer(offerId).where((m) => !m.outgoing && m.peerId == peer.id).toList();
    if (msgs.isEmpty) return null;
    if (!msgs.any(
      (m) =>
          m.status == MessageStatus.queued || m.status == MessageStatus.transferring || m.status == MessageStatus.done,
    )) {
      return null;
    }
    final files = <String, _InFile>{};
    for (final m in msgs) {
      final live = _live[m.id] ?? m;
      if (!live.status.isFinal) _live[m.id] = live;
      files[m.id] = _InFile(OfferFile(fileId: m.id, name: m.fileName!, size: m.fileSize!), live)
        ..complete = live.status == MessageStatus.done;
    }
    final o = _InOffer(offerId, peer, _folderFor(peer), files);
    _inOffers[offerId] = o;
    return o;
  }

  /// Bytes up to which offers from this contact are accepted without
  /// asking. 0 means always ask (the default).
  int autoAcceptLimit(String peerId) => int.tryParse(store.getSetting('autoAccept:$peerId') ?? '') ?? 0;

  Directory _folderFor(PairedPeer peer) => Directory(p.join(downloadDir().path, sanitizeFileName(peer.info.name)));

  // ---------------------------------------------------------------------
  // HTTP server

  Future<void> _handle(HttpRequest req) async {
    try {
      final path = req.uri.path;
      if (req.method == 'GET' && path == '/v1/hello') {
        return _json(req.response, 200, {'app': 'popayap', 'v': protocolVersion, ...selfInfo.toJson()});
      }
      if (req.method == 'POST' && path == '/v1/pair') return await _hPair(req);

      final peer = _authenticate(req);
      if (peer == null) return _json(req.response, 401, {'error': 'unauthorized'});
      // A request from a peer proves it is online at this address. Its port
      // is not always the fixed one: two accounts on one computer can run
      // PopaYap at the same time. (Up to 1.4.5 the header is missing.)
      final from = int.tryParse(req.headers.value('x-py-port') ?? '');
      _seen(peer.info.copyWith(
        host: req.connectionInfo?.remoteAddress.address,
        port: from != null && from > 0 && from < 65536 ? from : null,
      ));

      switch ((req.method, path)) {
        case ('POST', '/v1/message'):
          return await _hMessage(req, peer);
        case ('POST', '/v1/seen'):
          final j = await _readJson(req);
          if (store.markSeenByPeer(peer.id, (j['ids'] as List).cast<String>()) > 0) _notify(now: true);
          return _json(req.response, 200, {'ok': true});
        case ('POST', '/v1/react'):
          return await _hReact(req, peer);
        case ('POST', '/v1/call'):
          final j = await _readJson(req);
          final cb = onCallSignal;
          if (cb == null) return _json(req.response, 501, {'error': 'calls not supported'});
          cb(peer.id, j);
          return _json(req.response, 200, {'ok': true});
        case ('POST', '/v1/unpair'):
          await req.drain<void>();
          store.deletePeer(peer.id);
          _notify(now: true);
          return _json(req.response, 200, {'ok': true});
        case ('POST', '/v1/offer'):
          return await _hOffer(req, peer);
        case ('POST', '/v1/ping'):
          await req.drain<void>();
          return _json(req.response, 200, {'ok': true});
        case ('POST', '/v1/offer/answered'):
          await req.drain<void>();
          _worker(peer.id, 'offer').run(() => _drainOffers(peer.id));
          return _json(req.response, 200, {'ok': true});
        case ('POST', '/v1/offer/cancel'):
          return await _hOfferCancel(req, peer);
        case ('GET', '/v1/upload'):
          return await _hUploadStatus(req, peer);
        case ('PUT', '/v1/upload'):
          return await _hUpload(req, peer);
        case ('POST', '/v1/upload/complete'):
          return await _hUploadComplete(req, peer);
      }
      return _json(req.response, 404, {'error': 'not found'});
    } catch (e) {
      try {
        _json(req.response, 500, {'error': '$e'});
      } catch (_) {}
    }
  }

  PairedPeer? _authenticate(HttpRequest req) {
    final from = req.headers.value('x-py-from');
    final time = int.tryParse(req.headers.value('x-py-time') ?? '');
    final nonce = req.headers.value('x-py-nonce');
    final sig = req.headers.value('x-py-sig');
    if (from == null || time == null || nonce == null || sig == null) return null;
    final peer = store.peer(from);
    if (peer == null) return null;
    final now = DateTime.now();
    if ((now.millisecondsSinceEpoch - time).abs() > _maxClockSkew.inMilliseconds) {
      return null;
    }
    _nonces.removeWhere((_, exp) => exp.isBefore(now));
    if (_nonces.containsKey(nonce)) return null;
    final data = _signedString(req.method, req.uri.toString(), id, time, nonce);
    if (!DeviceIdentity.verify(peer.certificatePem, utf8.encode(data), sig)) return null;
    _nonces[nonce] = now.add(_maxClockSkew * 2);
    return peer;
  }

  Future<void> _hPair(HttpRequest req) async {
    final j = await _readJson(req);
    final certPem = j['certPem'] as String;
    final peerId = j['id'] as String;
    final time = (j['time'] as num).toInt();
    if (DeviceIdentity.fingerprintOfPem(certPem) != peerId ||
        (DateTime.now().millisecondsSinceEpoch - time).abs() > _maxClockSkew.inMilliseconds ||
        !DeviceIdentity.verify(certPem, utf8.encode('popayap-pair-v1\n$id\n$time'), j['sig'] as String)) {
      return _json(req.response, 400, {'error': 'bad pairing request'});
    }
    final info = PeerInfo.fromJson(j, host: req.connectionInfo!.remoteAddress.address);
    final ask = onPairRequest;
    var accepted = false;
    if (ask != null) {
      onEvent?.call('attention', peerId);
      accepted = await ask(IncomingPairRequest(peer: info, code: pairingCode(id, peerId)))
          .timeout(_pairTimeout, onTimeout: () => false);
    }
    if (!accepted) return _json(req.response, 403, {'error': 'declined'});
    store.savePeer(PairedPeer(info: info, certificatePem: certPem, pairedAt: DateTime.now()));
    _seen(info);
    _notify(now: true);
    return _json(req.response, 200, {...selfInfo.toJson(), 'certPem': identity.certificatePem});
  }

  Future<void> _hMessage(HttpRequest req, PairedPeer peer) async {
    final j = await _readJson(req);
    final msgId = j['id'] as String;
    if (!store.hasMessage(msgId)) {
      final m = ChatMessage(
        id: msgId,
        peerId: peer.id,
        outgoing: false,
        kind: MessageKind.text,
        createdAt: DateTime.now(),
        status: MessageStatus.received,
        text: j['text'] as String,
        replyTo: j['replyTo'] as String?,
      );
      store.saveMessage(m);
      onIncomingMessage?.call(m);
      onEvent?.call('message', peer.id);
      _notify(now: true);
    }
    _json(req.response, 200, {'ok': true});
  }

  Future<void> _hReact(HttpRequest req, PairedPeer peer) async {
    final j = await _readJson(req);
    final emoji = j['emoji'] as String?;
    // Keep it to one short emoji; ignore anything else.
    final clean = emoji == null || emoji.isEmpty || emoji.length > 32 ? null : emoji;
    if (store.setTheirReaction(j['id'] as String, peer.id, clean)) {
      if (clean != null) onEvent?.call('reaction', peer.id);
      _notify(now: true);
    }
    _json(req.response, 200, {'ok': true});
  }

  Future<(int required, int free)> _spaceCheck(Directory dir, int bytes) async {
    await dir.create(recursive: true);
    final ds = await diskSpace(dir.path);
    return (bytes + safetyMargin(ds.totalBytes), ds.freeBytes);
  }

  /// A new offer, or the sender asking again about an offer. Answers:
  /// 202 waiting for the user, 200 accepted, 403 declined, 507 no space,
  /// 410 cancelled.
  Future<void> _hOffer(HttpRequest req, PairedPeer peer) async {
    final j = await _readJson(req);
    final offerId = j['offerId'] as String;
    final existing = store.messagesByOffer(offerId).where((m) => !m.outgoing && m.peerId == peer.id).toList();
    if (existing.isNotEmpty) {
      final s = existing.first.status;
      return switch (s) {
        MessageStatus.offerPending => _json(req.response, 202, {'pending': true}),
        MessageStatus.declined => _json(req.response, 403, {'error': 'declined'}),
        MessageStatus.cancelled => _json(req.response, 410, {'error': 'cancelled'}),
        _ => _json(req.response, 200, {'accepted': true}),
      };
    }
    final files = [for (final f in (j['files'] as List)) OfferFile.fromJson((f as Map).cast<String, Object?>())];
    final dir = _folderFor(peer);
    final total = files.fold<int>(0, (a, f) => a + f.size);
    final (need, free) = await _spaceCheck(dir, total);
    if (free < need) {
      return _json(req.response, 507, {'error': 'insufficient_space', 'required': need, 'free': free});
    }
    var t = DateTime.now();
    for (final f in files) {
      final m = ChatMessage(
        id: f.fileId,
        peerId: peer.id,
        outgoing: false,
        kind: MessageKind.file,
        createdAt: t,
        status: MessageStatus.offerPending,
        fileName: sanitizeRelativePath(f.name),
        fileSize: f.size,
        offerId: offerId,
      );
      t = t.add(const Duration(milliseconds: 1));
      store.saveMessage(m);
    }
    final first = store.message(files.first.fileId);
    if (first != null) onIncomingMessage?.call(first);
    // Trusted contact: accept without asking when the batch is small enough.
    final limit = autoAcceptLimit(peer.id);
    if (limit > 0 && total <= limit && await acceptOffer(offerId) == null) {
      _notify(now: true);
      return _json(req.response, 200, {'accepted': true});
    }
    onEvent?.call('attention', peer.id);
    onOfferPending?.call(IncomingOffer(offerId: offerId, from: peer, files: files, freeBytes: free));
    _notify(now: true);
    _json(req.response, 202, {'pending': true});
  }

  Future<void> _hOfferCancel(HttpRequest req, PairedPeer peer) async {
    final j = await _readJson(req);
    final offerId = j['offerId'] as String;
    final msgs = store.messagesByOffer(offerId).where((m) => m.peerId == peer.id).toList();
    if (msgs.isNotEmpty) {
      _cancelled.add(offerId);
      _activeClients.remove(offerId)?.close(force: true);
      final o = _inOffers.remove(offerId);
      if (o != null) {
        for (final f in o.files.values) {
          f.generation++;
        }
      }
      for (final m in msgs) {
        final cur = _live[m.id] ?? m;
        if (!cur.status.isFinal) {
          _setStatus(cur, MessageStatus.cancelled, detail: '${peer.info.name} cancelled.');
        }
      }
      if (!msgs.first.outgoing) await _deleteParts(offerId, msgs);
    }
    _json(req.response, 200, {'ok': true});
  }

  (_InOffer, _InFile)? _lookup(HttpRequest req, PairedPeer peer) {
    final o = _inOffer(req.uri.queryParameters['offer'], peer);
    if (o == null) return null;
    final f = o.files[req.uri.queryParameters['file']];
    if (f == null) return null;
    return (o, f);
  }

  Future<void> _hUploadStatus(HttpRequest req, PairedPeer peer) async {
    await req.drain<void>();
    final l = _lookup(req, peer);
    if (l == null) return _json(req.response, 410, {'error': 'gone'});
    final (o, f) = l;
    if (f.complete) return _json(req.response, 200, {'received': f.file.size, 'complete': true});
    final part = File(o.partPath(f.file.fileId));
    final len = await part.exists() ? await part.length() : 0;
    _json(req.response, 200, {'received': len});
  }

  Future<void> _hUpload(HttpRequest req, PairedPeer peer) async {
    final l = _lookup(req, peer);
    if (l == null) {
      await req.drain<void>().catchError((_) {});
      return _json(req.response, 410, {'error': 'gone'});
    }
    final (o, f) = l;
    final offset = int.tryParse(req.uri.queryParameters['offset'] ?? '') ?? -1;
    final part = File(o.partPath(f.file.fileId));
    await o.dir.create(recursive: true);
    final have = await part.exists() ? await part.length() : 0;
    if (offset < 0 || offset > have || offset > f.file.size) {
      await req.drain<void>().catchError((_) {});
      return _json(req.response, 409, {'received': have});
    }
    final gen = ++f.generation;
    final m = f.message;
    m.progressBytes = offset;
    m.detail = null;
    _live[m.id] = m;
    if (m.status != MessageStatus.transferring) {
      m.status = MessageStatus.transferring;
      store.saveMessage(m);
      _notify(now: true);
    }
    final raf = await part.open(mode: FileMode.append);
    var written = offset;
    var lastTick = DateTime.now();
    var lastBytes = offset;
    try {
      await raf.truncate(offset);
      await raf.setPosition(offset);
      await for (final chunk in req) {
        if (gen != f.generation || _cancelled.contains(o.offerId)) break;
        if (written + chunk.length > f.file.size) {
          return _json(req.response, 400, {'error': 'too much data'});
        }
        await raf.writeFrom(chunk);
        written += chunk.length;
        m.progressBytes = written;
        final now = DateTime.now();
        final dt = now.difference(lastTick).inMilliseconds;
        if (dt >= 500) {
          m.speedBytesPerSecond = (written - lastBytes) * 1000 / dt;
          lastTick = now;
          lastBytes = written;
          _notify();
        }
      }
    } on FileSystemException catch (e) {
      if (_isDiskFull(e)) {
        int free = 0;
        try {
          free = (await diskSpace(o.dir.path)).freeBytes;
        } catch (_) {}
        m.detail = 'Disk full. Free some space; the sender can resume.';
        _notify();
        return _json(req.response, 507, {'error': 'insufficient_space', 'free': free});
      }
      rethrow;
    } finally {
      await raf.close();
    }
    _json(req.response, 200, {'received': written});
  }

  Future<void> _hUploadComplete(HttpRequest req, PairedPeer peer) async {
    final j = await _readJson(req);
    final l = _lookup(req, peer);
    if (l == null) return _json(req.response, 410, {'error': 'gone'});
    final (o, f) = l;
    if (f.complete) return _json(req.response, 200, {'ok': true});
    final part = File(o.partPath(f.file.fileId));
    if (!await part.exists() || await part.length() != f.file.size) {
      return _json(req.response, 409, {'ok': false, 'error': 'incomplete'});
    }
    final sum = await _sha256OfFile(part.path);
    if (sum != j['sha256']) {
      await part.delete();
      _setStatus(f.message, MessageStatus.failed, detail: 'File damaged in transfer (checksum).');
      onEvent?.call('error', peer.id);
      return _json(req.response, 200, {'ok': false});
    }
    final rel = sanitizeRelativePath(f.file.name).split('/');
    final folder = p.joinAll([o.dir.path, ...rel.take(rel.length - 1)]);
    await Directory(folder).create(recursive: true);
    final target = await uniquePath(folder, rel.last);
    await part.rename(target);
    f.complete = true;
    f.message.filePath = target;
    f.message.progressBytes = f.file.size;
    _setStatus(f.message, MessageStatus.done);
    if (o.files.values.every((x) => x.complete)) {
      _inOffers.remove(o.offerId);
      onEvent?.call('received', peer.id);
    }
    _json(req.response, 200, {'ok': true});
  }

  // ---------------------------------------------------------------------
  // HTTP client helpers

  HttpClient _client({required bool Function(String fp) onCert}) {
    final c = HttpClient(context: identity.securityContext())
      ..connectionTimeout = const Duration(seconds: 5)
      ..idleTimeout = const Duration(seconds: 5)
      ..autoUncompress = false
      ..badCertificateCallback = (cert, host, port) => onCert(DeviceIdentity.fingerprintOfDer(cert.der));
    return c;
  }

  Uri _uri(PeerInfo peer, String pathAndQuery) => Uri.parse('https://${peer.host}:${peer.port}$pathAndQuery');

  void _checkPin(HttpClientResponse res, String expected) {
    final c = res.certificate;
    if (c == null || DeviceIdentity.fingerprintOfDer(c.der) != expected) {
      throw _Fatal('Device identity changed. Pair again.');
    }
  }

  String _signedString(String method, String pathAndQuery, String serverId, int time, String nonce) =>
      'popayap-req-v1\n$method\n$pathAndQuery\n$serverId\n$time\n$nonce';

  void _sign(HttpClientRequest req, String method, String pathAndQuery, String serverId) {
    final time = DateTime.now().millisecondsSinceEpoch;
    final nonce = _uuid.v4();
    req.headers
      ..set('x-py-from', id)
      ..set('x-py-port', '$port')
      ..set('x-py-time', '$time')
      ..set('x-py-nonce', nonce)
      ..set('x-py-sig', identity.sign(utf8.encode(_signedString(method, pathAndQuery, serverId, time, nonce))));
  }

  Future<Map<String, Object?>> _post(PairedPeer peer, String pathAndQuery, Map<String, Object?> body) async {
    final client = _client(onCert: (fp) => fp == peer.id);
    try {
      final req = await client.postUrl(_uri(peer.info, pathAndQuery));
      _sign(req, 'POST', pathAndQuery, peer.id);
      _writeJson(req, body);
      final res = await req.close().timeout(const Duration(seconds: 30));
      _checkPin(res, peer.id);
      _reachable(peer);
      final j = await _readJson(res);
      if (res.statusCode == 410) throw _Fatal('The transfer was cancelled.');
      if (res.statusCode != 200) throw NodeException('HTTP ${res.statusCode}');
      return j;
    } finally {
      client.close(force: true);
    }
  }

  /// POST that returns the status code and body without throwing on
  /// HTTP errors. Throws only when the peer cannot be reached.
  Future<(int, Map<String, Object?>)> _postRaw(PairedPeer peer, String pathAndQuery, Map<String, Object?> body) async {
    final client = _client(onCert: (fp) => fp == peer.id);
    try {
      final req = await client.postUrl(_uri(peer.info, pathAndQuery));
      _sign(req, 'POST', pathAndQuery, peer.id);
      _writeJson(req, body);
      final res = await req.close().timeout(const Duration(seconds: 30));
      _checkPin(res, peer.id);
      _reachable(peer);
      final j = await _readJson(res).catchError((_) => <String, Object?>{});
      return (res.statusCode, j);
    } finally {
      client.close(force: true);
    }
  }

  Future<Map<String, Object?>> _getJson(PairedPeer peer, String pathAndQuery) async {
    final client = _client(onCert: (fp) => fp == peer.id);
    try {
      final req = await client.getUrl(_uri(peer.info, pathAndQuery));
      _sign(req, 'GET', pathAndQuery, peer.id);
      final res = await req.close().timeout(const Duration(seconds: 15));
      _checkPin(res, peer.id);
      final j = await _readJson(res);
      if (res.statusCode == 410) throw _Fatal('${peer.info.name} cancelled the transfer.');
      if (res.statusCode != 200) throw NodeException('HTTP ${res.statusCode}');
      return j;
    } finally {
      client.close(force: true);
    }
  }

  static void _writeJson(HttpClientRequest req, Object body) {
    final bytes = utf8.encode(jsonEncode(body));
    req.headers.contentType = ContentType.json;
    req.contentLength = bytes.length;
    req.add(bytes);
  }

  static Future<Map<String, Object?>> _readJson(Stream<List<int>> s) async {
    final text = await utf8.decoder.bind(s).join();
    if (text.isEmpty) return {};
    return (jsonDecode(text) as Map).cast<String, Object?>();
  }

  static void _json(HttpResponse res, int status, Object body) {
    res
      ..statusCode = status
      ..headers.contentType = ContentType.json
      ..write(jsonEncode(body));
    res.close();
  }
}

class _Fatal implements Exception {
  _Fatal(this.message);
  final String message;
  @override
  String toString() => message;
}

bool _isDiskFull(FileSystemException e) {
  final code = e.osError?.errorCode;
  // ENOSPC is 28 on Linux and macOS. ERROR_DISK_FULL is 112 and
  // ERROR_HANDLE_DISK_FULL is 39 on Windows.
  return Platform.isWindows ? (code == 112 || code == 39) : code == 28;
}

/// SHA-256 of a file, computed in a background isolate so the UI does
/// not freeze on large files.
Future<String> _sha256OfFile(String path) => Isolate.run(() async {
  final digest = await crypto.sha256.bind(File(path).openRead()).first;
  return digest.toString();
});

/// Makes a name from another device safe for this file system.
String sanitizeFileName(String name) {
  var n = name.split(RegExp(r'[\\/]')).last;
  n = n.replaceAll(RegExp(r'[<>:"|?*\x00-\x1f]'), '_');
  n = n.replaceAll(RegExp(r'[. ]+$'), '');
  final stem = n.split('.').first.toUpperCase();
  const reserved = {
    'CON',
    'PRN',
    'AUX',
    'NUL',
    'COM1',
    'COM2',
    'COM3',
    'COM4',
    'COM5',
    'COM6',
    'COM7',
    'COM8',
    'COM9',
    'LPT1',
    'LPT2',
    'LPT3',
    'LPT4',
    'LPT5',
    'LPT6',
    'LPT7',
    'LPT8',
    'LPT9',
  };
  if (reserved.contains(stem)) n = '_$n';
  if (n.isEmpty || n.startsWith('.popayap-')) n = 'file$n';
  return n.length > 200 ? n.substring(n.length - 200) : n;
}

/// Makes a relative path from another device safe: each folder and file
/// name is cleaned, and "..", "." and empty parts are removed, so a file
/// can never land outside the download folder. Uses "/" between parts.
String sanitizeRelativePath(String path) {
  final parts = [
    for (final seg in path.split(RegExp(r'[\\/]')))
      if (seg.trim().isNotEmpty && seg != '.' && seg != '..') sanitizeFileName(seg),
  ];
  return parts.isEmpty ? 'file' : parts.join('/');
}

/// "a.txt", then "a (1).txt", "a (2).txt" and so on.
Future<String> uniquePath(String dir, String name) async {
  final ext = p.extension(name);
  final base = p.basenameWithoutExtension(name);
  var candidate = p.join(dir, name);
  var i = 1;
  while (await File(candidate).exists() || await Directory(candidate).exists()) {
    candidate = p.join(dir, '$base ($i)$ext');
    i++;
  }
  return candidate;
}

/// Random port in the dynamic range, for tests.
int randomPort() => 49152 + Random().nextInt(16000);
