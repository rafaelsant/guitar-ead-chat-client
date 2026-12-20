import 'package:flutter_test/flutter_test.dart';
import 'package:client/services/webrtc_service.dart';

const _chromeOffer = 'v=0\r\n'
    'o=- 1 2 IN IP4 127.0.0.1\r\n'
    's=-\r\n'
    't=0 0\r\n'
    'm=audio 9 UDP/TLS/RTP/SAVPF 111 63 9 0\r\n'
    'c=IN IP4 0.0.0.0\r\n'
    'a=mid:0\r\n'
    'a=rtpmap:111 opus/48000/2\r\n'
    'a=rtcp-fb:111 transport-cc\r\n'
    'a=fmtp:111 minptime=10;useinbandfec=1\r\n'
    'a=rtpmap:63 red/48000/2\r\n'
    'a=fmtp:63 111/111\r\n'
    'a=rtpmap:9 G722/8000\r\n'
    'a=rtpmap:0 PCMU/8000\r\n'
    'm=video 9 UDP/TLS/RTP/SAVPF 96\r\n'
    'a=mid:1\r\n'
    'a=rtpmap:96 VP8/90000\r\n';

void main() {
  test('adds stereo, 128 kbps and 10 ms ptime to Opus', () {
    final out = tuneOpusSdp(_chromeOffer);
    expect(
        out,
        contains('a=fmtp:111 minptime=10;useinbandfec=1;stereo=1;'
            'sprop-stereo=1;maxaveragebitrate=128000\r\n'));
    expect(out, contains('a=ptime:10\r\n'));
    // ptime lands in the audio section, before the video m-line.
    expect(out.indexOf('a=ptime:10'), lessThan(out.indexOf('m=video')));
    // Other codecs are untouched.
    expect(out, contains('a=fmtp:63 111/111\r\n'));
    expect(out.endsWith('\r\n'), isTrue);
  });

  test('is idempotent', () {
    final once = tuneOpusSdp(_chromeOffer);
    expect(tuneOpusSdp(once), once);
    expect('a=ptime:'.allMatches(once).length, 1);
  });

  test('replaces an existing ptime and overrides a low bitrate', () {
    final sdp = _chromeOffer
        .replaceFirst('a=fmtp:111 minptime=10;useinbandfec=1',
            'a=fmtp:111 minptime=10;useinbandfec=1;maxaveragebitrate=32000')
        .replaceFirst('a=rtpmap:9 G722/8000\r\n',
            'a=rtpmap:9 G722/8000\r\na=ptime:20\r\n');
    final out = tuneOpusSdp(sdp);
    expect(out, contains('maxaveragebitrate=128000'));
    expect(out, isNot(contains('32000')));
    expect(out, isNot(contains('a=ptime:20')));
    expect('a=ptime:'.allMatches(out).length, 1);
  });

  test('adds an fmtp line when Opus has none (Pion-style SDP)', () {
    final sdp = _chromeOffer
        .replaceFirst('a=fmtp:111 minptime=10;useinbandfec=1\r\n', '');
    final out = tuneOpusSdp(sdp);
    expect(
        out,
        contains('a=rtpmap:111 opus/48000/2\r\na=fmtp:111 minptime=10;'
            'useinbandfec=1;stereo=1;sprop-stereo=1;'
            'maxaveragebitrate=128000\r\n'));
  });

  test('leaves SDP without Opus unchanged', () {
    const sdp = 'v=0\r\nm=video 9 UDP/TLS/RTP/SAVPF 96\r\n'
        'a=rtpmap:96 VP8/90000\r\n';
    expect(tuneOpusSdp(sdp), sdp);
  });
}
