import 'package:flutter_webrtc/flutter_webrtc.dart';

/// Splits a multi-input capture track into its channels, applies per-channel
/// noise suppression and pan, and outputs one stereo track.
/// This stub is used off the web, where the mixer is not available.
class ChannelMixer {
  ChannelMixer._();

  static bool get isSupported => false;

  static Future<ChannelMixer> create(MediaStreamTrack rawTrack) =>
      Future.error(UnsupportedError('ChannelMixer is web-only'));

  MediaStreamTrack get source => throw UnsupportedError('web-only');
  MediaStreamTrack get track => throw UnsupportedError('web-only');
  int get channelCount => 1;

  void setChannel(int index,
      {required bool noiseSuppression, required double pan}) {}

  Future<void> dispose() async {}
}
