import 'dart:async';

import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:material_ui/material_ui.dart';

import 'webrtc_loopback.dart';

/// Settings > "Test camera, microphone and call speed" (Phase 0 of v2).
/// The camera and microphone go through a WebRTC call inside this app
/// (out and straight back in, no server), and the dialog shows the video
/// that came back plus its size and frame rate. A second button measures
/// data speed over the same kind of link. Nothing leaves this computer.
Future<void> showVideoTestDialog(BuildContext context) {
  return showDialog<void>(context: context, builder: (_) => const _VideoTestDialog());
}

class _VideoTestDialog extends StatefulWidget {
  const _VideoTestDialog();
  @override
  State<_VideoTestDialog> createState() => _VideoTestDialogState();
}

class _VideoTestDialogState extends State<_VideoTestDialog> {
  final _local = RTCVideoRenderer();
  final _remote = RTCVideoRenderer();
  MediaStream? _stream;
  RTCPeerConnection? _a, _b;
  Timer? _statsTimer;
  String _callStatus = '';
  String _stats = '';
  String _speed = '';
  bool _calling = false, _speedRunning = false;
  num? _lastFrames;

  @override
  void initState() {
    super.initState();
    _local.initialize();
    _remote.initialize();
  }

  Future<void> _startCall() async {
    setState(() {
      _calling = true;
      _callStatus = 'Opening camera and microphone...';
    });
    try {
      _stream = await navigator.mediaDevices.getUserMedia({
        'audio': true,
        // Plain numbers: the macOS plugin ignores {'ideal': n} with a number.
        'video': {'width': 1280, 'height': 720, 'frameRate': 30},
      });
      _local.srcObject = _stream;
      _a = await createPeerConnection({'iceServers': []});
      _b = await createPeerConnection({'iceServers': []});
      _b!.onTrack = (e) {
        // Mute the returned sound, or the speakers feed the microphone.
        if (e.track.kind == 'audio') e.track.enabled = false;
        if (e.track.kind == 'video' && e.streams.isNotEmpty) {
          setState(() => _remote.srcObject = e.streams.first);
        }
      };
      for (final t in _stream!.getTracks()) {
        await _a!.addTrack(t, _stream!);
      }
      await connectLoopback(_a!, _b!);
      setState(() => _callStatus = 'Call connected. Right: the video after a full WebRTC call.');
      _statsTimer = Timer.periodic(const Duration(seconds: 1), (_) => _readStats());
    } catch (e) {
      setState(() => _callStatus = 'Camera or call failed: $e');
      await _stopCall(keepStatus: true);
    }
  }

  Future<void> _readStats() async {
    final b = _b;
    if (b == null) return;
    try {
      final reports = await b.getStats();
      for (final r in reports) {
        if (r.type == 'inbound-rtp' && r.values['kind'] == 'video') {
          final w = r.values['frameWidth'], h = r.values['frameHeight'];
          final frames = r.values['framesDecoded'] as num?;
          final fps = (frames != null && _lastFrames != null) ? frames - _lastFrames! : null;
          _lastFrames = frames;
          if (mounted) setState(() => _stats = 'Received video: ${w ?? '?'} x ${h ?? '?'}, ${fps ?? '?'} frames per second');
        }
      }
    } catch (_) {}
  }

  Future<void> _stopCall({bool keepStatus = false}) async {
    _statsTimer?.cancel();
    _statsTimer = null;
    for (final t in _stream?.getTracks() ?? <MediaStreamTrack>[]) {
      await t.stop();
    }
    await _stream?.dispose();
    _stream = null;
    await _a?.close();
    await _b?.close();
    _a = _b = null;
    _local.srcObject = null;
    _remote.srcObject = null;
    _lastFrames = null;
    if (mounted) {
      setState(() {
        _calling = false;
        _stats = '';
        if (!keepStatus) _callStatus = '';
      });
    }
  }

  Future<void> _speedTest() async {
    setState(() {
      _speedRunning = true;
      _speed = 'Sending 1 GB...';
    });
    try {
      final r = await runDataLoopback(
        megabytes: 1024,
        onProgress: (got, total) {
          if (mounted) setState(() => _speed = 'Sending 1 GB... ${(got * 100 / total).round()}%');
        },
      );
      _speed = '1 GB in ${(r.transferMs / 1000).toStringAsFixed(1)} s: '
          '${r.megabytesPerSecond.toStringAsFixed(0)} MB/s (link ready in ${r.connectMs} ms)';
    } catch (e) {
      _speed = 'Speed test failed: $e';
    }
    if (mounted) setState(() => _speedRunning = false);
  }

  @override
  void dispose() {
    _stopCall();
    _local.dispose();
    _remote.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final outline = Theme.of(context).colorScheme.outline;
    Widget pane(RTCVideoRenderer r, String label, {bool mirror = false}) => Expanded(
          child: Column(
            children: [
              AspectRatio(
                aspectRatio: 16 / 9,
                child: Container(color: const Color(0xFF000000), child: RTCVideoView(r, mirror: mirror)),
              ),
              const SizedBox(height: 4),
              Text(label, style: TextStyle(color: outline, fontSize: 12)),
            ],
          ),
        );
    return AlertDialog(
      title: const Text('Test camera, microphone and call speed'),
      content: SizedBox(
        width: 720,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Preview of PopaYap calls. Everything stays on this computer.',
              style: TextStyle(color: outline),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                pane(_local, 'Camera', mirror: true),
                const SizedBox(width: 12),
                pane(_remote, 'After the call link'),
              ],
            ),
            const SizedBox(height: 8),
            if (_callStatus.isNotEmpty) Text(_callStatus),
            if (_stats.isNotEmpty) Text(_stats),
            const SizedBox(height: 8),
            Row(
              children: [
                FilledButton(
                  onPressed: _calling ? _stopCall : _startCall,
                  child: Text(_calling ? 'Stop video test' : 'Start video test'),
                ),
                const SizedBox(width: 12),
                OutlinedButton(
                  onPressed: _speedRunning ? null : _speedTest,
                  child: const Text('Test speed (1 GB)'),
                ),
              ],
            ),
            if (_speed.isNotEmpty) ...[const SizedBox(height: 8), Text(_speed)],
          ],
        ),
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close'))],
    );
  }
}
