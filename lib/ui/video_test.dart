import 'dart:async';
import 'dart:math';

import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:material_ui/material_ui.dart';

import '../core/engine.dart';
import 'audio_devices.dart';
import 'webrtc_loopback.dart';

/// Settings > "Test camera, microphone and call speed" (Phase 0 of v2).
/// The camera and microphone go through a WebRTC call inside this app
/// (out and straight back in, no server), and the dialog shows the video
/// that came back plus its size and frame rate. A second button measures
/// data speed over the same kind of link. Nothing leaves this computer.
Future<void> showVideoTestDialog(BuildContext context, EngineClient node) {
  return showDialog<void>(context: context, builder: (_) => _VideoTestDialog(node: node));
}

class _VideoTestDialog extends StatefulWidget {
  const _VideoTestDialog({required this.node});
  final EngineClient node;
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
  List<MediaDeviceInfo> _mics = [], _speakers = [];
  String? _mic, _speaker; // null = automatic
  String? _autoMic; // what automatic picks right now
  bool _hearSelf = false;
  double? _micLevel;
  final _meter = SoundLevel();
  MediaStreamTrack? _returnedAudio;

  @override
  void initState() {
    super.initState();
    _local.initialize();
    _remote.initialize();
    _loadDevices();
  }

  Future<void> _loadDevices() async {
    final node = widget.node;
    final mics = await AudioDevices.inputs(), speakers = await AudioDevices.outputs();
    final savedMic = AudioDevices.saved(node, AudioDevices.micKey);
    final savedSpk = AudioDevices.saved(node, AudioDevices.speakerKey);
    final auto = savedMic == null ? await AudioDevices.pickMic(node) : null;
    if (!mounted) return;
    setState(() {
      _mics = mics;
      _speakers = speakers;
      _mic = mics.any((d) => d.deviceId == savedMic) ? savedMic : null;
      _speaker = speakers.any((d) => d.deviceId == savedSpk) ? savedSpk : null;
      _autoMic = auto;
    });
  }

  Future<void> _choose(String key, String? id) async {
    await widget.node.setSetting(key, id ?? '');
    setState(() => key == AudioDevices.micKey ? _mic = id : _speaker = id);
    if (key == AudioDevices.speakerKey) await AudioDevices.applySpeaker(widget.node);
    // A running test keeps its old microphone; restart it with the new one.
    if (key == AudioDevices.micKey && _calling) {
      await _stopCall();
      await _startCall();
    }
  }

  Future<void> _startCall() async {
    setState(() {
      _calling = true;
      _callStatus = 'Opening camera and microphone...';
    });
    try {
      // Plain numbers: the macOS plugin ignores {'ideal': n} with a number.
      _stream = await AudioDevices.open(widget.node, video: {'width': 1280, 'height': 720, 'frameRate': 30});
      await AudioDevices.applySpeaker(widget.node);
      _local.srcObject = _stream;
      _a = await createPeerConnection({'iceServers': []});
      _b = await createPeerConnection({'iceServers': []});
      _b!.onTrack = (e) {
        // The returned sound stays off unless "Hear yourself" is on, or
        // the speakers feed the microphone.
        if (e.track.kind == 'audio') {
          _returnedAudio = e.track;
          e.track.enabled = _hearSelf;
        }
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
    final a = _a, b = _b;
    if (a == null || b == null) return;
    try {
      for (final r in await a.getStats()) {
        final kind = r.values['kind'] ?? r.values['mediaType'];
        if (r.type == 'media-source' && kind == 'audio') {
          final l = _meter.read(r.values);
          if (mounted) setState(() => _micLevel = l ?? _micLevel);
        }
      }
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
    _returnedAudio = null;
    _meter.reset();
    if (mounted) {
      setState(() {
        _calling = false;
        _stats = '';
        _micLevel = null;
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
      title: const Text('Microphone, speaker and camera'),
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
            if (_calling) ...[
              const SizedBox(height: 4),
              Row(
                children: [
                  const SizedBox(width: 120, child: Text('Microphone level')),
                  SizedBox(
                    width: 200,
                    child: LinearProgressIndicator(value: _micLevel == null ? 0 : _shown(_micLevel!)),
                  ),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(_meter.delivering == false
                        ? 'no sound from the device'
                        : _micLevel == null
                            ? ''
                            : (_micLevel! < 0.01 ? 'silent: speak, or pick another microphone' : 'hearing you')),
                  ),
                ],
              ),
            ],
            const SizedBox(height: 8),
            _devicePicker('Microphone', _mics, _mic, AudioDevices.micKey,
                autoLabel: _autoMic == null
                    ? 'Automatic (system default)'
                    : 'Automatic (${_labelOf(_mics, _autoMic!)})'),
            _devicePicker('Speaker', _speakers, _speaker, AudioDevices.speakerKey,
                autoLabel: 'Automatic (system default)'),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              title: const Text('Echo cancellation (turn off if the microphone level stays empty)'),
              value: AudioDevices.echoCancel(widget.node),
              onChanged: (v) async {
                await widget.node.setSetting(AudioDevices.echoKey, (v ?? true) ? 'on' : 'off');
                setState(() {});
                if (_calling) {
                  await _stopCall();
                  await _startCall();
                }
              },
            ),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              title: const Text('Hear yourself in the test (use headphones, or keep the volume low)'),
              value: _hearSelf,
              onChanged: (v) {
                setState(() => _hearSelf = v ?? false);
                _returnedAudio?.enabled = _hearSelf;
              },
            ),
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

  static double _shown(double l) => l <= 0 ? 0 : (l >= 1 ? 1 : sqrt(l));

  static String _labelOf(List<MediaDeviceInfo> list, String id) {
    for (final d in list) {
      if (d.deviceId == id) return d.label.isEmpty ? id : d.label;
    }
    return id;
  }

  Widget _devicePicker(String title, List<MediaDeviceInfo> list, String? value, String key,
      {required String autoLabel}) {
    return Row(
      children: [
        SizedBox(width: 120, child: Text(title)),
        Expanded(
          child: DropdownButton<String?>(
            isExpanded: true,
            value: value,
            items: [
              DropdownMenuItem<String?>(value: null, child: Text(autoLabel, overflow: TextOverflow.ellipsis)),
              for (final d in list)
                DropdownMenuItem<String?>(
                  value: d.deviceId,
                  child: Text(d.label.isEmpty ? d.deviceId : d.label, overflow: TextOverflow.ellipsis),
                ),
            ],
            onChanged: (v) => _choose(key, v),
          ),
        ),
      ],
    );
  }
}
