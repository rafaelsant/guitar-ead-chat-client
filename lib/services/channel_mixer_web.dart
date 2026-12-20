import 'dart:js_interop';

import 'package:dart_webrtc/dart_webrtc.dart' show MediaStreamTrackWeb;
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:web/web.dart' as web;

@JS('guitarEadAudio')
external _GuitarEadAudio? get _guitarEadAudio;

extension type _GuitarEadAudio._(JSObject _) implements JSObject {
  external bool isSupported();
  external JSPromise<_JsMixer> createMixer(web.MediaStreamTrack rawTrack);
}

extension type _JsMixer._(JSObject _) implements JSObject {
  external web.MediaStreamTrack get track;
  external int get channelCount;
  external void setChannel(int index, bool noiseSuppression, double pan);
  external void close();
}

/// Splits a multi-input capture track into its channels, applies per-channel
/// RNNoise noise suppression and pan, and outputs one stereo track.
/// Backed by web/audio/channel_mixer.js.
class ChannelMixer {
  ChannelMixer._(this.source, this._js)
      : track = MediaStreamTrackWeb(_js.track);

  /// The raw capture track this mixer reads from.
  final MediaStreamTrack source;

  /// The mixed track to send on the call.
  final MediaStreamTrack track;

  final _JsMixer _js;

  static bool get isSupported {
    final audio = _guitarEadAudio;
    return audio != null && audio.isSupported();
  }

  static Future<ChannelMixer> create(MediaStreamTrack rawTrack) async {
    final audio = _guitarEadAudio;
    if (audio == null || rawTrack is! MediaStreamTrackWeb) {
      throw UnsupportedError('Channel mixer script not loaded');
    }
    final js = await audio.createMixer(rawTrack.jsTrack).toDart;
    return ChannelMixer._(rawTrack, js);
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
