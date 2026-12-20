import 'package:flutter_test/flutter_test.dart';
import 'package:client/services/webrtc_service.dart';

void main() {
  test('falls back to public STUN when the server sends no ICE servers', () {
    final cfg = IceConfig.fromJoinedPayload({
      'status': 'success',
      'userId': 'u1',
      'callType': 'sfu',
    });
    expect(cfg.iceServers, IceConfig.defaultIceServers);
    expect(cfg.iceTransportPolicy, 'all');
    expect(cfg.hasTurn, isFalse);
  });

  test('uses STUN and TURN servers from the joined payload', () {
    final cfg = IceConfig.fromJoinedPayload({
      'iceServers': [
        {
          'urls': ['stun:stun.l.google.com:19302']
        },
        {
          'urls': [
            'turn:turn.example.com:3478?transport=udp',
            'turns:turn.example.com:443?transport=tcp'
          ],
          'username': '1700003600:u1',
          'credential': 'c2VjcmV0',
        },
      ],
      'iceTransportPolicy': 'relay',
    });

    expect(cfg.iceServers, hasLength(2));
    expect(cfg.iceServers[1]['username'], '1700003600:u1');
    expect(cfg.iceServers[1]['credential'], 'c2VjcmV0');
    expect(cfg.hasTurn, isTrue);

    final rtc = cfg.toRtcConfiguration();
    expect(rtc['iceTransportPolicy'], 'relay');
    expect(rtc['iceServers'], cfg.iceServers);
  });

  test('ignores malformed entries and unknown policies', () {
    final cfg = IceConfig.fromJoinedPayload({
      'iceServers': [
        'not-a-map',
        {'username': 'no-urls'},
        {'urls': 'turn:turn.example.com:3478', 'username': 'a', 'credential': 'b'},
      ],
      'iceTransportPolicy': 'something-else',
    });
    expect(cfg.iceServers, [
      {'urls': 'turn:turn.example.com:3478', 'username': 'a', 'credential': 'b'}
    ]);
    expect(cfg.iceTransportPolicy, 'all');
  });
}
