import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'models.dart';

const discoveryGroup = '224.0.0.167';
const discoveryPort = 47800;
const protocolVersion = 1;

/// Finds other PopaYap apps on the local network with UDP multicast.
///
/// Each app sends an announce at start and every 30 seconds, to the
/// multicast group, to the broadcast address and to paired peers. An app that
/// receives an announce replies directly to the sender, so both sides see
/// each other quickly.
class Discovery {
  Discovery({
    required this.self,
    this.port = discoveryPort,
    this.interval = const Duration(seconds: 30),
    this.directTargets,
    this.peerPort,
  });

  /// The port that direct announces go to. Default: [port]. For tests.
  final int? peerPort;

  /// Addresses that also get each announce by unicast (paired peers).
  /// Many Wi-Fi routers drop multicast, but pass unicast.
  final List<String> Function()? directTargets;

  /// This device. Its host field is not used.
  PeerInfo Function() self;
  final int port;
  final Duration interval;

  final _found = StreamController<PeerInfo>.broadcast();
  RawDatagramSocket? _socket;
  Timer? _timer;
  final _group = InternetAddress(discoveryGroup);
  final _broadcast = InternetAddress('255.255.255.255');

  /// Devices as they are seen. The same device appears many times.
  Stream<PeerInfo> get found => _found.stream;

  Future<void> start() async {
    final s = await RawDatagramSocket.bind(
      InternetAddress.anyIPv4,
      port,
      reuseAddress: true,
      reusePort: !Platform.isWindows,
    );
    s.multicastLoopback = false;
    s.broadcastEnabled = true;
    var joined = false;
    try {
      for (final ni in await NetworkInterface.list(type: InternetAddressType.IPv4, includeLoopback: false)) {
        try {
          s.joinMulticast(_group, ni);
          joined = true;
        } catch (_) {
          /* Some virtual adapters refuse. */
        }
      }
    } catch (_) {}
    if (!joined) {
      try {
        s.joinMulticast(_group);
      } catch (_) {}
    }
    s.listen((event) {
      if (event != RawSocketEvent.read) return;
      final d = s.receive();
      if (d == null) return;
      _handle(d);
    });
    _socket = s;
    announce();
    _timer = Timer.periodic(interval, (_) => announce());
  }

  List<int> _payload(bool announce) {
    final me = self();
    return utf8.encode(
      jsonEncode({
        'app': 'popayap',
        'v': protocolVersion,
        'id': me.id,
        'name': me.name,
        'os': me.os,
        'port': me.port,
        'announce': announce,
      }),
    );
  }

  void announce() {
    final s = _socket;
    if (s == null) return;
    final data = _payload(true);
    // Each send can fail on its own (network down, no broadcast route);
    // the next timer tick tries again.
    try {
      s.send(data, _group, port);
    } catch (_) {}
    try {
      s.send(data, _broadcast, port);
    } catch (_) {}
    for (final host in directTargets?.call() ?? const <String>[]) {
      final a = InternetAddress.tryParse(host);
      if (a == null || a.type != InternetAddressType.IPv4) continue;
      try {
        s.send(data, a, peerPort ?? port);
      } catch (_) {}
    }
  }

  void _handle(Datagram d) {
    try {
      final j = jsonDecode(utf8.decode(d.data)) as Map<String, Object?>;
      if (j['app'] != 'popayap') return;
      if (j['id'] == self().id) return;
      final peer = PeerInfo.fromJson(j, host: d.address.address);
      _found.add(peer);
      if (j['announce'] == true) {
        _socket?.send(_payload(false), d.address, port);
      }
    } catch (_) {
      /* Ignore bad packets. */
    }
  }

  Future<void> stop() async {
    _timer?.cancel();
    _socket?.close();
    _socket = null;
    await _found.close();
  }
}

/// Local IPv4 addresses of this computer, for the subnet scan and the
/// "Add by IP" screen.
Future<List<InternetAddress>> localIPv4() async {
  final out = <InternetAddress>[];
  for (final ni in await NetworkInterface.list(type: InternetAddressType.IPv4, includeLoopback: false)) {
    out.addAll(ni.addresses);
  }
  return out;
}
