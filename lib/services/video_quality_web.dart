import 'dart:js_interop';

// flutter_webrtc's web senders are dart_webrtc's RTCRtpSenderWeb, which the
// package doesn't export; it is the only way to reach the browser sender.
// ignore: implementation_imports
import 'package:dart_webrtc/src/rtc_rtp_sender_impl.dart' show RTCRtpSenderWeb;
import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import 'video_quality.dart';

/// Applies [profile]'s bitrate cap, frame rate cap and degradation
/// preference to [sender]. Goes to the browser's RTCRtpSender directly
/// because flutter_webrtc's setParameters drops degradationPreference.
Future<void> tuneVideoSender(
    RTCRtpSender sender, VideoSendProfile profile) async {
  if (sender is! RTCRtpSenderWeb) return;
  final js = sender.jsRtpSender;

  Future<void> apply({required bool withPreference}) async {
    final params = js.getParameters();
    final encodings = params.encodings.toDart;
    // Firefox reports no encodings until the first negotiation is done.
    if (encodings.isEmpty) return;
    // The encodings are live JS objects inside params, so setting their
    // fields here is enough (no need to rebuild the array).
    for (final e in encodings) {
      e.maxBitrate = profile.maxBitrate;
      e.maxFramerate = profile.frameRate;
    }
    if (withPreference) {
      params.degradationPreference = profile.degradationPreference;
    }
    await js.setParameters(params).toDart;
  }

  try {
    await apply(withPreference: true);
  } catch (e) {
    // Browsers without degradationPreference support reject the whole call;
    // keep at least the bitrate and frame rate caps.
    try {
      await apply(withPreference: false);
    } catch (e2) {
      debugPrint('Could not tune video sender: $e / $e2');
    }
  }
}
