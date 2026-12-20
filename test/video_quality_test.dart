import 'package:client/services/video_quality.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('main camera asks for 720p at 30 fps and keeps resolution', () {
    expect(kMainCameraProfile.constraints(facingMode: 'user'), {
      'facingMode': 'user',
      'width': {'ideal': 1280},
      'height': {'ideal': 720},
      'frameRate': {'ideal': 30},
    });
    expect(kMainCameraProfile.degradationPreference, 'maintain-resolution');
  });

  test('second camera pins the chosen device', () {
    final c = kSecondCameraProfile.constraints(deviceId: 'cam-2');
    expect(c['deviceId'], {'exact': 'cam-2'});
    expect(c.containsKey('facingMode'), isFalse);
    expect(c['width'], {'ideal': 1280});
  });

  test('two cameras stay under about 4.5 Mbps per person', () {
    expect(
        kMainCameraProfile.maxBitrate + kSecondCameraProfile.maxBitrate,
        lessThanOrEqualTo(4500000));
  });
}
