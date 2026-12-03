/// Puts [codec] (for example 'VP8') first in the m=video line of [sdp], so
/// both sides use it. Other codecs stay, in their old order, as fallbacks.
///
/// Why: a Mac encodes H.264 in hardware and offers it first. The Windows
/// build of the call library may accept H.264 but fail to decode it, so
/// the Windows side saw no video. VP8 works in software on both.
String preferVideoCodec(String sdp, String codec) {
  final nl = sdp.contains('\r\n') ? '\r\n' : '\n';
  final lines = sdp.split(nl);
  final rtpmap = RegExp(r'^a=rtpmap:(\d+) ([^/]+)/');
  final apt = RegExp(r'^a=fmtp:(\d+) apt=(\d+)');
  var inVideo = false;
  int? mIndex;
  final wanted = <String>[];
  final rtxFor = <String, String>{}; // rtx payload -> main payload
  for (var i = 0; i < lines.length; i++) {
    final l = lines[i];
    if (l.startsWith('m=')) {
      if (inVideo) break;
      inVideo = l.startsWith('m=video');
      if (inVideo) mIndex = i;
      continue;
    }
    if (!inVideo) continue;
    final r = rtpmap.firstMatch(l);
    if (r != null && r.group(2)!.toUpperCase() == codec.toUpperCase()) wanted.add(r.group(1)!);
    final a = apt.firstMatch(l);
    if (a != null) rtxFor[a.group(1)!] = a.group(2)!;
  }
  if (mIndex == null || wanted.isEmpty) return sdp;
  final parts = lines[mIndex].split(' ');
  if (parts.length < 4) return sdp;
  final payloads = parts.sublist(3);
  final first = [
    for (final p in payloads)
      if (wanted.contains(p) || wanted.contains(rtxFor[p])) p
  ];
  final rest = [for (final p in payloads) if (!first.contains(p)) p];
  lines[mIndex] = [...parts.sublist(0, 3), ...first, ...rest].join(' ');
  return lines.join(nl);
}
