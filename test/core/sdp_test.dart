import 'package:flutter_test/flutter_test.dart';
import 'package:popayap/core/sdp.dart';

void main() {
  const sdp = 'v=0\r\n'
      'm=audio 9 UDP/TLS/RTP/SAVPF 111\r\n'
      'a=rtpmap:111 opus/48000/2\r\n'
      'm=video 9 UDP/TLS/RTP/SAVPF 96 97 98 99 100\r\n'
      'a=rtpmap:96 H264/90000\r\n'
      'a=rtpmap:97 rtx/90000\r\n'
      'a=fmtp:97 apt=96\r\n'
      'a=rtpmap:98 VP8/90000\r\n'
      'a=rtpmap:99 rtx/90000\r\n'
      'a=fmtp:99 apt=98\r\n'
      'a=rtpmap:100 VP9/90000\r\n';

  test('VP8 and its rtx move to the front of the video line', () {
    final out = preferVideoCodec(sdp, 'VP8');
    expect(out, contains('m=video 9 UDP/TLS/RTP/SAVPF 98 99 96 97 100\r\n'));
    expect(out, contains('m=audio 9 UDP/TLS/RTP/SAVPF 111\r\n'));
    expect(out.length, sdp.length);
  });

  test('an SDP without the codec is unchanged', () {
    expect(preferVideoCodec(sdp, 'AV1'), sdp);
    expect(preferVideoCodec('v=0\r\nm=audio 9 X 111\r\n', 'VP8'), 'v=0\r\nm=audio 9 X 111\r\n');
  });
}
