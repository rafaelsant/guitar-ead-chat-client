// Camera capture and send settings for lesson video.
//
// A guitar lesson needs to show small details (strings, fret wires, finger
// placement), so the camera is captured at 720p and the browser is asked to
// keep the resolution and drop frames instead when bandwidth or CPU runs
// short. The browser's own default ("balanced") shrinks the picture first,
// which is what made the fretboard look soft.
export 'video_quality_stub.dart'
    if (dart.library.js_interop) 'video_quality_web.dart';

/// How one outgoing video track is captured and encoded.
class VideoSendProfile {
  const VideoSendProfile({
    required this.width,
    required this.height,
    required this.frameRate,
    required this.maxBitrate,
    this.degradationPreference = 'maintain-resolution',
  });

  final int width;
  final int height;
  final int frameRate;

  /// Upper limit in bits per second. The browser's congestion control still
  /// sends less when the network can't carry it; this only caps it so two
  /// cameras per person don't swamp the phone server and the TURN relay.
  final int maxBitrate;

  /// 'maintain-resolution', 'maintain-framerate' or 'balanced'.
  final String degradationPreference;

  /// getUserMedia video constraints for this profile.
  Map<String, dynamic> constraints({String? deviceId, String? facingMode}) => {
        if (deviceId != null) 'deviceId': {'exact': deviceId},
        if (facingMode != null) 'facingMode': facingMode,
        'width': {'ideal': width},
        'height': {'ideal': height},
        'frameRate': {'ideal': frameRate},
      };
}

/// Main camera: the face and fretting hand. 720p keeps strings and frets
/// readable; 2.5 Mbps is about what Chrome itself allows for 720p.
const kMainCameraProfile = VideoSendProfile(
  width: 1280,
  height: 720,
  frameRate: 30,
  maxBitrate: 2500000,
);

/// Second camera: the picking/strumming hand. Same resolution, a bit less
/// bitrate since it is usually a smaller tile. (Guess; tune after real use.)
const kSecondCameraProfile = VideoSendProfile(
  width: 1280,
  height: 720,
  frameRate: 30,
  maxBitrate: 1800000,
);
