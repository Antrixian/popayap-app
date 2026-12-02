import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_webrtc/flutter_webrtc.dart';

/// Phase 0 test of the v2 transport: two WebRTC peer connections inside
/// this app, joined with no server. PopaYap v2 will carry chat, files,
/// whiteboard and calls over this kind of connection.

/// Joins [a] and [b] directly (offer, answer, ICE) with no signalling server.
/// ICE candidates wait until the other side has its remote description.
Future<void> connectLoopback(RTCPeerConnection a, RTCPeerConnection b) async {
  final pendingForA = <RTCIceCandidate>[], pendingForB = <RTCIceCandidate>[];
  var aReady = false, bReady = false;
  a.onIceCandidate = (c) => bReady ? b.addCandidate(c) : pendingForB.add(c);
  b.onIceCandidate = (c) => aReady ? a.addCandidate(c) : pendingForA.add(c);
  final offer = await a.createOffer();
  await a.setLocalDescription(offer);
  await b.setRemoteDescription(offer);
  bReady = true;
  for (final c in pendingForB) {
    await b.addCandidate(c);
  }
  final answer = await b.createAnswer();
  await b.setLocalDescription(answer);
  await a.setRemoteDescription(answer);
  aReady = true;
  for (final c in pendingForA) {
    await a.addCandidate(c);
  }
}

class DataLoopbackResult {
  DataLoopbackResult(this.bytes, this.connectMs, this.transferMs);
  final int bytes;
  final int connectMs;
  final int transferMs;
  double get megabytesPerSecond => bytes / (1024 * 1024) / (transferMs / 1000);
}

/// Sends [megabytes] MB over a data channel between two local peer
/// connections and measures the speed. Throws on timeout or a short count.
Future<DataLoopbackResult> runDataLoopback({
  int megabytes = 1024,
  void Function(int receivedBytes, int totalBytes)? onProgress,
}) async {
  final total = megabytes * 1024 * 1024;
  final a = await createPeerConnection({'iceServers': []});
  final b = await createPeerConnection({'iceServers': []});
  try {
    final watch = Stopwatch()..start();
    final channel = await a.createDataChannel('files', RTCDataChannelInit()..ordered = true);
    final opened = Completer<void>();
    channel.onDataChannelState = (s) {
      if (s == RTCDataChannelState.RTCDataChannelOpen && !opened.isCompleted) opened.complete();
    };
    var received = 0;
    var lastReport = 0;
    final done = Completer<void>();
    b.onDataChannel = (rc) {
      rc.onMessage = (m) {
        received += m.binary.length;
        if (onProgress != null && received - lastReport >= 16 * 1024 * 1024) {
          lastReport = received;
          onProgress(received, total);
        }
        if (received >= total && !done.isCompleted) done.complete();
      };
    };
    await connectLoopback(a, b);
    await opened.future.timeout(const Duration(seconds: 30));
    final connectMs = watch.elapsedMilliseconds;

    // 64 KB chunks: every WebRTC stack accepts this message size.
    final chunk = Uint8List(64 * 1024);
    for (var i = 0; i < chunk.length; i++) {
      chunk[i] = i & 0xff;
    }
    final transfer = Stopwatch()..start();
    var sent = 0;
    while (sent < total) {
      // Keep at most 8 MB queued, so memory stays flat for any file size.
      if (sent % (4 * 1024 * 1024) == 0) {
        while (await channel.getBufferedAmount() > 8 * 1024 * 1024) {
          await Future<void>.delayed(const Duration(milliseconds: 2));
        }
      }
      await channel.send(RTCDataChannelMessage.fromBinary(chunk));
      sent += chunk.length;
    }
    await done.future.timeout(const Duration(minutes: 5));
    transfer.stop();
    if (received != total) throw StateError('received $received of $total bytes');
    await channel.close();
    return DataLoopbackResult(total, connectMs, transfer.elapsedMilliseconds);
  } finally {
    await a.close();
    await b.close();
  }
}
