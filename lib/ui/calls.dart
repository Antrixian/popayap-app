import 'dart:async';
import 'dart:math';

import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:material_ui/material_ui.dart';

import '../core/engine.dart';
import '../core/sdp.dart';
import 'audio_devices.dart';
import 'notifier.dart';
import 'sounds.dart';

/// Audio and video calls between paired devices (v2 Phase 2).
///
/// Signalling (offer, answer, ICE candidates, hang-up) goes over the
/// paired, pinned and signed TLS link (`/v1/call`), so the DTLS keys in
/// the SDP can only come from the paired device. Media flows directly
/// between the two computers on the same network; no server is used.
enum CallPhase { calling, ringing, connecting, active, ended }

class CallController extends ChangeNotifier {
  CallController({
    required this.node,
    required this.navigatorKey,
    required this.sounds,
    required this.notifier,
    required this.windowActive,
    required this.bringToFront,
  }) {
    node.onCallSignal = _onSignal;
  }

  final EngineClient node;
  final GlobalKey<NavigatorState> navigatorKey;
  final SoundPlayer sounds;
  final Notifier notifier;
  final Future<bool> Function() windowActive;
  final Future<void> Function() bringToFront;

  static const _ringFor = Duration(seconds: 45);

  // Current call. Null when there is none.
  String? peerId;
  String? callId;
  CallPhase? phase;
  bool video = false;
  bool micOn = true;
  bool camOn = true;
  bool hasRemoteVideo = false;
  DateTime? startedAt;
  String status = '';
  String stats = '';

  /// Sound levels 0..1 for the meters on the call screen. Null until
  /// stats arrive. [soundArriving] is false when no sound packets come in.
  double? micLevel, inLevel;
  bool soundArriving = false;
  bool? get micDelivering => _micMeter.delivering;
  final _micMeter = SoundLevel(), _inMeter = SoundLevel();
  num? _lastAudioBytes;

  RTCVideoRenderer? localView;
  RTCVideoRenderer? remoteView;

  RTCPeerConnection? _pc;
  MediaStream? _local;
  Map<String, Object?>? _offer; // incoming offer, until answered
  final List<Map<String, Object?>> _pendingIce = [];
  bool _remoteSet = false;
  Timer? _ringTimer, _ringSound, _statsTimer, _clock;
  Future<void> _sendChain = Future.value();
  Route<void>? _route;
  num? _lastFrames, _lastVideoBytes;

  bool get busy => phase != null && phase != CallPhase.ended;
  String get peerName => (peerId == null ? null : node.peer(peerId!)?.info.name) ?? 'Contact';

  // ---- Actions from the UI ----

  /// Calls [toPeer] (audio only, or audio and video).
  Future<void> start(String toPeer, {required bool withVideo}) async {
    if (busy) return;
    _reset(toPeer, _newId(), withVideo, CallPhase.calling, 'Calling...');
    _openScreen();
    try {
      await _openPeerConnection();
      await _addLocalMedia(video: withVideo);
      final made = await _pc!.createOffer();
      final offer = RTCSessionDescription(preferVideoCodec(made.sdp ?? '', 'VP8'), made.type);
      await _pc!.setLocalDescription(offer);
      await _send({'t': 'offer', 'video': withVideo, 'sdp': offer.sdp});
      _ringTimer = Timer(_ringFor, () => _end('No answer', notifyPeer: true));
    } catch (e) {
      await _end(_reason(e));
    }
  }

  /// Answers the ringing call. [withVideo] false sends no camera.
  Future<void> accept({required bool withVideo}) async {
    final offer = _offer;
    if (phase != CallPhase.ringing || offer == null) return;
    _stopRinging();
    phase = CallPhase.connecting;
    status = 'Connecting...';
    notifyListeners();
    try {
      await _openPeerConnection();
      await _pc!.setRemoteDescription(RTCSessionDescription(offer['sdp'] as String, 'offer'));
      _remoteSet = true;
      await _addLocalMedia(video: withVideo && video);
      final made = await _pc!.createAnswer();
      final answer = RTCSessionDescription(preferVideoCodec(made.sdp ?? '', 'VP8'), made.type);
      await _pc!.setLocalDescription(answer);
      await _send({'t': 'answer', 'sdp': answer.sdp});
      await _flushIce();
    } catch (e) {
      await _end(_reason(e), notifyPeer: true);
    }
  }

  Future<void> decline() async {
    if (phase != CallPhase.ringing) return;
    await _send({'t': 'decline'}).catchError((_) {});
    await _end('Declined');
  }

  Future<void> hangUp() => _end(phase == CallPhase.calling ? 'Cancelled' : 'Call ended', notifyPeer: true);

  void toggleMic() {
    micOn = !micOn;
    for (final t in _local?.getAudioTracks() ?? <MediaStreamTrack>[]) {
      t.enabled = micOn;
    }
    notifyListeners();
  }

  void toggleCamera() {
    camOn = !camOn;
    for (final t in _local?.getVideoTracks() ?? <MediaStreamTrack>[]) {
      t.enabled = camOn;
    }
    notifyListeners();
  }

  // ---- Signals from the peer ----

  Future<void> _onSignal(String from, Map<String, Object?> s) async {
    final id = s['id'] as String?;
    final t = s['t'] as String?;
    if (id == null || t == null) return;
    if (t == 'offer') return _onOffer(from, id, s);
    if (from != peerId || id != callId || !busy) return; // an old or other call
    switch (t) {
      case 'answer':
        _ringTimer?.cancel();
        phase = CallPhase.connecting;
        status = 'Connecting...';
        notifyListeners();
        await _pc?.setRemoteDescription(RTCSessionDescription(s['sdp'] as String, 'answer'));
        _remoteSet = true;
        await _flushIce();
      case 'ice':
        _pendingIce.add(s);
        if (_remoteSet) await _flushIce();
      case 'decline':
        await _end('$peerName declined');
      case 'busy':
        await _end('$peerName is in another call');
      case 'hangup':
        if (phase == CallPhase.ringing) {
          _missed();
          await _end('Missed call');
        } else {
          await _end('$peerName ended the call');
        }
    }
  }

  Future<void> _onOffer(String from, String id, Map<String, Object?> s) async {
    if (busy) {
      // Both called each other at the same time: the lower call id wins.
      if (phase == CallPhase.calling && from == peerId && id.compareTo(callId!) < 0) {
        await _closeMedia();
      } else {
        unawaited(node.sendCallSignal(from, {'t': 'busy', 'id': id}).catchError((_) {}));
        return;
      }
    }
    final withVideo = s['video'] == true;
    _reset(from, id, withVideo, CallPhase.ringing, withVideo ? 'Incoming video call' : 'Incoming call');
    _offer = s;
    _openScreen();
    unawaited(bringToFront());
    if (!await windowActive()) {
      unawaited(notifier.show(title: peerName, body: video ? 'Video call' : 'Call', peerId: from));
    }
    sounds.play(SoundEvent.attention);
    _ringSound = Timer.periodic(const Duration(seconds: 3), (_) => sounds.play(SoundEvent.attention));
    _ringTimer = Timer(_ringFor, () {
      _missed();
      _end('Missed call');
    });
  }

  // ---- WebRTC ----

  Future<void> _openPeerConnection() async {
    localView = RTCVideoRenderer();
    remoteView = RTCVideoRenderer();
    await localView!.initialize();
    await remoteView!.initialize();
    // Same network only for now: host addresses, no STUN or relay server.
    final pc = _pc = await createPeerConnection({'iceServers': [], 'sdpSemantics': 'unified-plan'});
    pc.onIceCandidate = (c) {
      if (c.candidate == null) return;
      _send({'t': 'ice', 'c': c.candidate, 'mid': c.sdpMid, 'idx': c.sdpMLineIndex}).catchError((_) {});
    };
    pc.onTrack = (e) {
      if (e.streams.isEmpty) return;
      remoteView?.srcObject = e.streams.first;
      if (e.track.kind == 'video') hasRemoteVideo = true;
      notifyListeners();
    };
    pc.onConnectionState = (st) {
      if (st == RTCPeerConnectionState.RTCPeerConnectionStateConnected && phase != CallPhase.active) {
        phase = CallPhase.active;
        startedAt = DateTime.now();
        _clock = Timer.periodic(const Duration(seconds: 1), (_) => _tick());
        _statsTimer = Timer.periodic(const Duration(seconds: 2), (_) => _readStats());
        _tick();
      } else if (st == RTCPeerConnectionState.RTCPeerConnectionStateFailed) {
        _end('Connection lost', notifyPeer: true);
      }
    };
  }

  Future<void> _addLocalMedia({required bool video}) async {
    // Plain numbers: the macOS plugin ignores {'ideal': n} with a number,
    // which gave 640 x 480 in the Phase 0 test.
    _local = await AudioDevices.open(node, video: video ? {'width': 1280, 'height': 720, 'frameRate': 30} : false);
    await AudioDevices.applySpeaker(node);
    if (!video) this.video = false;
    localView?.srcObject = video ? _local : null;
    for (final t in _local!.getTracks()) {
      await _pc!.addTrack(t, _local!);
    }
    notifyListeners();
  }

  Future<void> _flushIce() async {
    final pc = _pc;
    if (pc == null) return;
    final list = List.of(_pendingIce);
    _pendingIce.clear();
    for (final s in list) {
      try {
        await pc.addCandidate(RTCIceCandidate(s['c'] as String?, s['mid'] as String?, (s['idx'] as num?)?.toInt()));
      } catch (_) {}
    }
  }

  /// Keeps signals in order (a candidate must not overtake the offer).
  Future<void> _send(Map<String, Object?> body) {
    final p = peerId!, id = callId!;
    final next = _sendChain.then((_) => node.sendCallSignal(p, {...body, 'id': id}));
    _sendChain = next.catchError((_) {});
    return next;
  }

  Future<void> _readStats() async {
    final pc = _pc;
    if (pc == null) return;
    try {
      final reports = await pc.getStats();
      final codecs = <String, String>{
        for (final r in reports)
          if (r.type == 'codec') r.id: '${r.values['mimeType'] ?? ''}'.replaceFirst('video/', ''),
      };
      for (final r in reports) {
        final kind = r.values['kind'] ?? r.values['mediaType'];
        if (r.type == 'media-source' && kind == 'audio') {
          micLevel = _micMeter.read(r.values) ?? micLevel;
        } else if (r.type == 'inbound-rtp' && kind == 'audio') {
          inLevel = _inMeter.read(r.values) ?? inLevel;
          final bytes = r.values['bytesReceived'] as num?;
          soundArriving = bytes != null && _lastAudioBytes != null && bytes > _lastAudioBytes!;
          _lastAudioBytes = bytes;
          notifyListeners();
        } else if (video && r.type == 'inbound-rtp' && kind == 'video') {
          final frames = r.values['framesDecoded'] as num?;
          final fps = (frames != null && _lastFrames != null) ? ((frames - _lastFrames!) / 2).round() : null;
          _lastFrames = frames;
          final bytes = r.values['bytesReceived'] as num?;
          final arriving = bytes != null && _lastVideoBytes != null && bytes > _lastVideoBytes!;
          _lastVideoBytes = bytes;
          final codec = codecs[r.values['codecId']] ?? '';
          final received = r.values['framesReceived'] as num?;
          stats = !arriving && _lastFrames != null && fps == 0
              ? 'nothing arriving'
              : (received != null && received > 0 && (frames ?? 0) == 0)
                  ? 'arriving ($codec) but not decoding'
                  : '${r.values['frameWidth'] ?? '?'} x ${r.values['frameHeight'] ?? '?'}, ${fps ?? '?'} fps $codec';
          notifyListeners();
        }
      }
    } catch (_) {}
  }

  // ---- Life cycle ----

  void _reset(String peer, String id, bool withVideo, CallPhase p, String s) {
    peerId = peer;
    callId = id;
    video = withVideo;
    phase = p;
    status = s;
    micOn = camOn = true;
    hasRemoteVideo = false;
    startedAt = null;
    stats = '';
    micLevel = inLevel = null;
    _micMeter.reset();
    _inMeter.reset();
    soundArriving = false;
    _lastAudioBytes = null;
    _offer = null;
    _pendingIce.clear();
    _remoteSet = false;
    _lastFrames = null;
    _lastVideoBytes = null;
    notifyListeners();
  }

  void _tick() {
    final d = DateTime.now().difference(startedAt!);
    final m = d.inMinutes.toString().padLeft(2, '0'), sec = (d.inSeconds % 60).toString().padLeft(2, '0');
    status = '${d.inHours > 0 ? '${d.inHours}:' : ''}$m:$sec';
    notifyListeners();
  }

  void _missed() => unawaited(notifier.show(
      title: peerName, body: video ? 'Missed video call' : 'Missed call', peerId: peerId ?? ''));

  void _stopRinging() {
    _ringTimer?.cancel();
    _ringSound?.cancel();
  }

  Future<void> _end(String reason, {bool notifyPeer = false}) async {
    if (!busy) return;
    if (notifyPeer) await _send({'t': 'hangup'}).catchError((_) {});
    phase = CallPhase.ended;
    status = reason;
    notifyListeners();
    await _closeMedia();
    final endedId = callId;
    // Show why the call ended for a moment, then close the call screen.
    Timer(const Duration(seconds: 2), () {
      if (callId != endedId || phase != CallPhase.ended) return;
      _closeScreen();
      phase = null;
      peerId = null;
      callId = null;
      notifyListeners();
    });
  }

  Future<void> _closeMedia() async {
    _stopRinging();
    _statsTimer?.cancel();
    _clock?.cancel();
    for (final t in _local?.getTracks() ?? <MediaStreamTrack>[]) {
      await t.stop();
    }
    await _local?.dispose();
    _local = null;
    await _pc?.close();
    _pc = null;
    final l = localView, r = remoteView;
    localView = remoteView = null;
    l?.srcObject = null;
    r?.srcObject = null;
    await l?.dispose();
    await r?.dispose();
  }

  void _openScreen() {
    final nav = navigatorKey.currentState;
    if (nav == null || _route != null) return;
    final route = _route = PageRouteBuilder<void>(
      opaque: true,
      pageBuilder: (_, _, _) => CallScreen(controller: this),
    );
    nav.push(route).whenComplete(() {
      if (_route == route) _route = null;
    });
  }

  void _closeScreen() {
    final r = _route;
    _route = null;
    if (r != null && r.isActive) r.navigator?.removeRoute(r);
  }

  static String _newId() {
    final r = Random.secure();
    return List.generate(16, (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
  }

  String _reason(Object e) {
    final t = '$e';
    if (t.contains('Permission') || t.contains('NotAllowed')) return 'No access to the camera or microphone';
    if (t.contains('Not paired')) return 'Not paired';
    return 'Could not reach $peerName';
  }
}

/// The full-window call screen.
class CallScreen extends StatelessWidget {
  const CallScreen({super.key, required this.controller});
  final CallController controller;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) {
        final c = controller;
        final ringing = c.phase == CallPhase.ringing;
        final ended = c.phase == CallPhase.ended;
        const white = Color(0xFFFFFFFF);
        return Material(
          color: const Color(0xFF101418),
          child: Stack(
            children: [
              if (c.hasRemoteVideo && c.remoteView != null && !ended)
                Positioned.fill(
                  child: RTCVideoView(c.remoteView!, objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitContain),
                )
              else
                Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      CircleAvatar(
                        radius: 48,
                        child: Text(c.peerName.isEmpty ? '?' : c.peerName[0].toUpperCase(),
                            style: const TextStyle(fontSize: 40)),
                      ),
                    ],
                  ),
                ),
              Positioned(
                top: 24,
                left: 24,
                right: 24,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(c.peerName, style: const TextStyle(color: white, fontSize: 24, fontWeight: FontWeight.w600)),
                    Text(c.status, style: const TextStyle(color: white, fontSize: 16)),
                    if (c.stats.isNotEmpty)
                      Text('Video in: ${c.stats}', style: const TextStyle(color: Color(0xAAFFFFFF), fontSize: 12)),
                    if (c.phase == CallPhase.active) ...[
                      const SizedBox(height: 8),
                      _Meter(
                        label: 'Your mic',
                        level: c.micOn ? c.micLevel : 0,
                        note: !c.micOn
                            ? 'muted'
                            : (c.micDelivering == false ? 'no sound from the device (see Settings)' : null),
                      ),
                      _Meter(
                        label: 'Their sound',
                        level: c.inLevel,
                        note: c.soundArriving ? null : 'nothing arriving',
                      ),
                    ],
                  ],
                ),
              ),
              if (c.video && c.camOn && c.localView != null && !ended)
                Positioned(
                  right: 24,
                  bottom: 110,
                  width: 240,
                  height: 135,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: Container(color: const Color(0xFF000000), child: RTCVideoView(c.localView!, mirror: true)),
                  ),
                ),
              Positioned(
                left: 0,
                right: 0,
                bottom: 28,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: ended
                      ? const []
                      : ringing
                          ? [
                              if (c.video)
                                _button(Icons.videocam, 'Answer with video', const Color(0xFF2E7D32),
                                    () => c.accept(withVideo: true)),
                              _button(Icons.call, c.video ? 'Answer without video' : 'Answer',
                                  const Color(0xFF2E7D32), () => c.accept(withVideo: false)),
                              _button(Icons.call_end, 'Decline', const Color(0xFFC62828), c.decline),
                            ]
                          : [
                              _button(c.micOn ? Icons.mic : Icons.mic_off, c.micOn ? 'Mute' : 'Unmute',
                                  const Color(0xFF455A64), c.toggleMic),
                              if (c.video)
                                _button(c.camOn ? Icons.videocam : Icons.videocam_off,
                                    c.camOn ? 'Camera off' : 'Camera on', const Color(0xFF455A64), c.toggleCamera),
                              _button(Icons.call_end, 'Hang up', const Color(0xFFC62828), c.hangUp),
                            ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _button(IconData icon, String label, Color color, VoidCallback onTap) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Tooltip(
              message: label,
              child: RawMaterialButton(
                onPressed: onTap,
                shape: const CircleBorder(),
                fillColor: color,
                constraints: const BoxConstraints.tightFor(width: 64, height: 64),
                child: Icon(icon, color: const Color(0xFFFFFFFF), size: 28),
              ),
            ),
            const SizedBox(height: 6),
            Text(label, style: const TextStyle(color: Color(0xFFFFFFFF), fontSize: 12)),
          ],
        ),
      );
}

/// A small sound level bar for the call screen.
class _Meter extends StatelessWidget {
  const _Meter({required this.label, required this.level, this.note});
  final String label;
  final double? level;
  final String? note;

  @override
  Widget build(BuildContext context) {
    const dim = Color(0xAAFFFFFF);
    // Speech levels are small numbers; a square root makes them visible.
    final shown = level == null ? 0.0 : (level! <= 0 ? 0.0 : (level! > 1 ? 1.0 : sqrt(level!)));
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(width: 90, child: Text(label, style: const TextStyle(color: dim, fontSize: 12))),
          Container(
            width: 120,
            height: 6,
            alignment: Alignment.centerLeft,
            decoration: BoxDecoration(color: const Color(0x33FFFFFF), borderRadius: BorderRadius.circular(3)),
            child: FractionallySizedBox(
              widthFactor: shown,
              child: Container(
                decoration: BoxDecoration(color: const Color(0xFF4CAF50), borderRadius: BorderRadius.circular(3)),
              ),
            ),
          ),
          if (note != null) ...[
            const SizedBox(width: 8),
            Text(note!, style: const TextStyle(color: dim, fontSize: 12)),
          ],
        ],
      ),
    );
  }
}
