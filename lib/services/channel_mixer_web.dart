import 'dart:js_interop';

import 'package:dart_webrtc/dart_webrtc.dart' show MediaStreamTrackWeb;
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:web/web.dart' as web;

@JS('guitarEadAudio')
external _GuitarEadAudio? get _guitarEadAudio;

extension type _GuitarEadAudio._(JSObject _) implements JSObject {
  external bool isSupported();
  external JSPromise<_JsMixer> createMixer(
      JSArray<web.MediaStreamTrack> tracks, JSArray<JSNumber> channels);
}

extension type _JsMixer._(JSObject _) implements JSObject {
  external web.MediaStreamTrack get track;
  external int get channelCount;
  external void setChannel(int index, bool noiseSuppression, double pan);
  external void close();
}

/// One mixer strip: a capture track and which of its channels to use
/// (0 or 1 for one input of a multi-input interface, -1 for the whole track).
class MixerInput {
  const MixerInput(this.track, {this.channel = -1});
  final MediaStreamTrack track;
  final int channel;
}

/// Mixes one or more capture inputs (the two inputs of one interface, or two
/// different devices), each with its own RNNoise noise suppression and pan,
/// into one stereo track. Backed by web/audio/channel_mixer.js.
class ChannelMixer {
  ChannelMixer._(this.sources, this._js)
      : track = MediaStreamTrackWeb(_js.track);

  /// The raw capture tracks this mixer reads from.
  final List<MediaStreamTrack> sources;

  /// The mixed track to send on the call.
  final MediaStreamTrack track;

  final _JsMixer _js;

  static bool get isSupported {
    final audio = _guitarEadAudio;
    return audio != null && audio.isSupported();
  }

  static Future<ChannelMixer> create(List<MixerInput> inputs) async {
    final audio = _guitarEadAudio;
    if (audio == null) {
      throw UnsupportedError('Channel mixer script not loaded');
    }
    final jsTracks = <web.MediaStreamTrack>[];
    for (final input in inputs) {
      final t = input.track;
      if (t is! MediaStreamTrackWeb) {
        throw UnsupportedError('Not a web media track');
      }
      jsTracks.add(t.jsTrack);
    }
    final js = await audio
        .createMixer(jsTracks.toJS,
            inputs.map((i) => i.channel.toJS).toList().toJS)
        .toDart;
    return ChannelMixer._([for (final i in inputs) i.track], js);
  }

  int get channelCount => _js.channelCount;

  void setChannel(int index,
      {required bool noiseSuppression, required double pan}) {
    _js.setChannel(index, noiseSuppression, pan);
  }

  Future<void> dispose() async {
    _js.close();
  }
}
