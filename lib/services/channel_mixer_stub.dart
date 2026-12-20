import 'package:flutter_webrtc/flutter_webrtc.dart';

/// One mixer strip: a capture track and which of its channels to use
/// (0 or 1 for one input of a multi-input interface, -1 for the whole track).
class MixerInput {
  const MixerInput(this.track, {this.channel = -1});
  final MediaStreamTrack track;
  final int channel;
}

/// Mixes one or more capture inputs, each with its own noise suppression and
/// pan, into one stereo track.
/// This stub is used off the web, where the mixer is not available.
class ChannelMixer {
  ChannelMixer._();

  static bool get isSupported => false;

  static Future<ChannelMixer> create(List<MixerInput> inputs) =>
      Future.error(UnsupportedError('ChannelMixer is web-only'));

  List<MediaStreamTrack> get sources => const [];
  MediaStreamTrack get track => throw UnsupportedError('web-only');
  int get channelCount => 0;

  void setChannel(int index,
      {required bool noiseSuppression, required double pan}) {}

  Future<void> dispose() async {}
}
