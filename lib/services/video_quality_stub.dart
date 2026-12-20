import 'package:flutter_webrtc/flutter_webrtc.dart';

import 'video_quality.dart';

/// Applies [profile]'s bitrate cap, frame rate cap and degradation
/// preference to [sender]. Off the web this is a no-op.
Future<void> tuneVideoSender(
    RTCRtpSender sender, VideoSendProfile profile) async {}
