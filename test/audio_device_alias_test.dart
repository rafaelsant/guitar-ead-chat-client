import 'package:client/services/webrtc_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

MediaDeviceInfo _d(String id, String label, String group) => MediaDeviceInfo(
    deviceId: id, label: label, groupId: group, kind: 'audioinput');

void main() {
  final headset = _d('h1', 'Headset Microphone (USB Audio)', 'g-headset');
  final mf12 = _d('m12', 'Line 1/2 (MiniFuse 2)', 'g-minifuse');
  final mf34 = _d('m34', 'Loopback Mix 3/4 (MiniFuse 2)', 'g-minifuse');
  final real = [headset, mf12, mf34];

  test('recognises Chrome alias entries', () {
    expect(WebRTCService.isAliasDevice(_d('default', 'x', 'g')), isTrue);
    expect(WebRTCService.isAliasDevice(_d('communications', 'x', 'g')), isTrue);
    expect(WebRTCService.isAliasDevice(headset), isFalse);
  });

  test('maps "Default - X" to X by label even when X shares a group', () {
    final alias =
        _d('default', 'Default - Loopback Mix 3/4 (MiniFuse 2)', 'g-minifuse');
    expect(WebRTCService.realDeviceForAlias(alias, real), same(mf34));
  });

  test('falls back to the only device in the same group', () {
    final alias = _d('communications', 'Communications - Headset', 'g-headset');
    expect(WebRTCService.realDeviceForAlias(alias, real), same(headset));
  });

  test('gives up when the group is ambiguous and the label does not match', () {
    final alias = _d('default', 'Default - Something', 'g-minifuse');
    expect(WebRTCService.realDeviceForAlias(alias, real), isNull);
  });
}
