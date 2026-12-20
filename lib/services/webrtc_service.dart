import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:web_socket_channel/web_socket_channel.dart';
import 'channel_mixer.dart';
import 'chat_encryptor.dart';
import 'video_quality.dart';

/// Opus settings for instrument-quality lesson audio.
/// Stereo at 128 kbps with 10 ms packets keeps a guitar's full range and
/// stereo image while lowering latency versus the browser default
/// (mono, ~32 kbps, 20 ms). Must match the Go SFU's Opus fmtp line.
const int kOpusMaxAverageBitrate = 128000;
const int kOpusPacketTimeMs = 10;

/// Rewrites every Opus payload in [sdp] to request stereo, a high average
/// bitrate and a short packet time. Applied to both local and remote
/// descriptions so the browser's encoder and the far end agree, whether the
/// other side is a browser (1:1) or the Pion SFU.
RTCSessionDescription _tunedDescription(RTCSessionDescription d) =>
    RTCSessionDescription(d.sdp == null ? null : tuneOpusSdp(d.sdp!), d.type);

String tuneOpusSdp(String sdp) {
  final eol = sdp.contains('\r\n') ? '\r\n' : '\n';
  final hadTrailingEol = sdp.endsWith(eol);
  final lines = sdp.split(eol);
  if (hadTrailingEol) lines.removeLast();

  final rtpmap = RegExp(r'^a=rtpmap:(\d+) opus/48000', caseSensitive: false);
  final opusPts = <String>{
    for (final l in lines)
      if (rtpmap.firstMatch(l) case final m?) m.group(1)!,
  };
  if (opusPts.isEmpty) return sdp;

  const wanted = {
    'minptime': '10',
    'useinbandfec': '1',
    'stereo': '1',
    'sprop-stereo': '1',
    'maxaveragebitrate': '$kOpusMaxAverageBitrate',
  };

  String tuneFmtp(String pt, String params) {
    final map = <String, String>{};
    for (final p in params.split(';')) {
      final kv = p.trim();
      if (kv.isEmpty) continue;
      final i = kv.indexOf('=');
      if (i < 0) {
        map[kv] = '';
      } else {
        map[kv.substring(0, i)] = kv.substring(i + 1);
      }
    }
    map.addAll(wanted);
    final joined = map.entries
        .map((e) => e.value.isEmpty ? e.key : '${e.key}=${e.value}')
        .join(';');
    return 'a=fmtp:$pt $joined';
  }

  final out = <String>[];
  var inOpusAudio = false;
  var ptimeWritten = false;
  final seenFmtp = <String>{};

  void closeSection() {
    if (inOpusAudio && !ptimeWritten) {
      out.add('a=ptime:$kOpusPacketTimeMs');
    }
    inOpusAudio = false;
    ptimeWritten = false;
  }

  for (var i = 0; i < lines.length; i++) {
    final line = lines[i];
    if (line.startsWith('m=')) {
      closeSection();
      if (line.startsWith('m=audio')) {
        final pts = line.split(' ').skip(3);
        inOpusAudio = pts.any(opusPts.contains);
      }
      out.add(line);
      continue;
    }
    if (inOpusAudio && line.startsWith('a=ptime:')) {
      if (!ptimeWritten) out.add('a=ptime:$kOpusPacketTimeMs');
      ptimeWritten = true;
      continue;
    }
    final fmtp = RegExp(r'^a=fmtp:(\d+) (.*)$').firstMatch(line);
    if (fmtp != null && opusPts.contains(fmtp.group(1))) {
      seenFmtp.add(fmtp.group(1)!);
      out.add(tuneFmtp(fmtp.group(1)!, fmtp.group(2)!));
      continue;
    }
    out.add(line);
    final rm = rtpmap.firstMatch(line);
    if (rm != null) {
      // Add an fmtp line right after rtpmap when the SDP has none for Opus.
      final pt = rm.group(1)!;
      final hasFmtp = lines.any((l) => l.startsWith('a=fmtp:$pt '));
      if (!hasFmtp && seenFmtp.add(pt)) out.add(tuneFmtp(pt, ''));
    }
  }
  closeSection();

  return out.join(eol) + (hadTrailingEol ? eol : '');
}

class ChatMessage {
  final String id;
  final String senderId;
  final String senderName;
  final String text;
  final DateTime timestamp;
  final String? replyToId;
  final String? replyToSenderName;
  final String? replyToText;
  final bool isEdited;

  ChatMessage({
    required this.id,
    required this.senderId,
    required this.senderName,
    required this.text,
    required this.timestamp,
    this.replyToId,
    this.replyToSenderName,
    this.replyToText,
    this.isEdited = false,
  });
}

/// Shown when the call server can't be reached or drops the connection
/// before the join is accepted.
const callServerUnreachable =
    "Couldn't reach the call server. Check your connection and try again.";

/// Turns a signaling server join error into a message for the user.
String joinErrorText(String serverError) {
  final e = serverError.toLowerCase();
  if (e.contains('room is full')) return "This lesson is full.";
  if (e.contains('not approved') || e.contains('forbidden')) {
    return "You're not on the guest list for this room yet. Ask the host to let you in.";
  }
  if (e.contains('not found') || e.contains('invalid room')) {
    return "This room doesn't exist any more.";
  }
  if (e.contains('unauthorized')) {
    return "Your sign-in has expired. Sign out and back in, then try again.";
  }
  return "The call server couldn't start your call. Try again in a moment.";
}

class RemoteParticipant {
  final String userId;
  final String username;
  final String trackId;
  final MediaStream stream;
  final RTCVideoRenderer renderer;
  double volume;

  RemoteParticipant({
    required this.userId,
    required this.username,
    required this.trackId,
    required this.stream,
    required this.renderer,
    this.volume = 1.0,
  });

  Future<void> dispose() async {
    renderer.srcObject = null;
    await renderer.dispose();
  }

  void setVolume(double val) {
    volume = val;
    final audioTracks = stream.getAudioTracks();
    if (audioTracks.isNotEmpty) {
      Helper.setVolume(val, audioTracks.first);
    }
  }
}

/// STUN/TURN settings for a peer connection.
///
/// The Go server sends these in the `joined` message (`iceServers`,
/// `iceTransportPolicy`) so a TURN relay can be added or rotated without
/// rebuilding the app. Users on strict networks (school/company Wi-Fi, mobile
/// carriers with symmetric NAT, UDP blocked) can only connect through TURN.
class IceConfig {
  static const List<Map<String, dynamic>> defaultIceServers = [
    {'urls': 'stun:stun.l.google.com:19302'}
  ];

  final List<Map<String, dynamic>> iceServers;

  /// 'all' (default) or 'relay' (force TURN, used to test the relay).
  final String iceTransportPolicy;

  const IceConfig({
    this.iceServers = defaultIceServers,
    this.iceTransportPolicy = 'all',
  });

  /// Reads the ICE settings from a `joined` payload. Falls back to the
  /// public STUN server when the server is older and sends none.
  factory IceConfig.fromJoinedPayload(dynamic payload) {
    final servers = <Map<String, dynamic>>[];
    final raw = payload is Map ? payload['iceServers'] : null;
    if (raw is List) {
      for (final entry in raw) {
        if (entry is! Map || entry['urls'] == null) continue;
        final urls = entry['urls'];
        final server = <String, dynamic>{
          'urls': urls is List
              ? urls.map((u) => u.toString()).toList()
              : urls.toString(),
        };
        if (entry['username'] != null)
          server['username'] = entry['username'].toString();
        if (entry['credential'] != null)
          server['credential'] = entry['credential'].toString();
        servers.add(server);
      }
    }
    final policy = payload is Map ? payload['iceTransportPolicy'] : null;
    return IceConfig(
      iceServers: servers.isEmpty ? defaultIceServers : servers,
      iceTransportPolicy: policy == 'relay' ? 'relay' : 'all',
    );
  }

  bool get hasTurn => iceServers.any((s) {
        final urls = s['urls'];
        final list = urls is List ? urls : [urls];
        return list.any((u) => u.toString().startsWith('turn'));
      });

  Map<String, dynamic> toRtcConfiguration() => {
        'iceServers': iceServers,
        'iceTransportPolicy': iceTransportPolicy,
      };
}

class WebRTCService extends ChangeNotifier {
  WebSocketChannel? _channel;
  RTCPeerConnection? _peerConnection;
  MediaStream? _localStream;
  RTCVideoRenderer? _localRenderer;
  Future<void>? _localStreamFuture;

  bool _isConnected = false;
  bool _isJoined = false;
  bool _isMuted = false;
  bool _isCameraOn = true;
  bool _noiseSuppressionEnabled = false;

  // Per-input channel routing for multi-input audio interfaces
  // (e.g. input 1 = voice mic, input 2 = guitar).
  MediaStreamTrack? _rawAudioTrack; // unprocessed capture track
  ChannelMixer? _mixer;
  int _inputChannelCount = 1;
  final List<bool> _channelNoiseSuppression = [false, false];
  bool _centreInputs = true;
  // Optional second device for the instrument (e.g. an audio interface's
  // loopback pair) while the main input device carries the voice.
  String? _instrumentInputId;
  MediaStreamTrack? _instrumentRawTrack;
  String? _instrumentInputError;
  String? _roomId;
  String? _callType; // "p2p" or "sfu"
  String? _myUserId;
  IceConfig _iceConfig = const IceConfig();

  // P2P 1:1 partner tracking
  String? _p2pPartnerId;
  String? _p2pPartnerName;
  String? _p2pCameraStreamId;

  // Selected hardware config
  String? _selectedAudioInputId;
  List<MediaDeviceInfo> _audioDevices = [];

  // Local username cached for chat
  String? _myUsername;
  final List<ChatMessage> _mockMessages = [];

  // Track metadata mapping sent by the server: TrackID -> (UserID, Username)
  final Map<String, Map<String, String>> _trackMetadata = {};

  // Active remote participants
  final List<RemoteParticipant> _remoteParticipants = [];
  final List<RTCIceCandidate> _queuedCandidates = [];

  // Screen share state
  MediaStream? _screenStream;
  RTCVideoRenderer? _screenRenderer;

  // Second camera (e.g. pointed at the picking hand while the main camera
  // shows the fretting hand). Published as an extra video track labelled
  // with source "camera2" so other clients can tell it apart from the main
  // camera and from screen share.
  static const String secondCameraSource = 'camera2';
  // Label for screen share tracks, so receivers never confuse them with a
  // camera.
  static const String screenShareSource = 'screen';
  static const String secondCameraSuffix = '_cam2';
  MediaStream? _secondCamStream;
  RTCVideoRenderer? _secondCamRenderer;
  RTCRtpSender? _secondCamSender;
  RTCRtpSender? _screenSender;
  String? _secondCamDeviceId;
  List<MediaDeviceInfo> _videoDevices = [];

  // P2P only: track labels relayed from the partner (TrackID -> source)
  final Map<String, String> _p2pTrackSources = {};

  // Signaling messages are handled one at a time, in arrival order, so an
  // answer can never be applied while an earlier offer is still being handled.
  Future<void> _signalQueue = Future.value();

  // SFU: completes once the peer connection exists, so a server offer that
  // arrives while we are still opening the camera is not dropped.
  Completer<void>? _sfuPeerConnectionReady;

  bool get isConnected => _isConnected;
  bool get isJoined => _isJoined;
  bool get isMuted => _isMuted;
  bool get isCameraOn => _isCameraOn;
  bool get noiseSuppressionEnabled => _noiseSuppressionEnabled;

  /// Number of channels the selected input delivers (2 for a stereo or
  /// two-input audio interface).
  int get inputChannelCount => _inputChannelCount;

  /// Whether per-input controls can be offered: a two-input device to
  /// split, or a second device to add for the instrument.
  bool get perChannelControlsAvailable =>
      ChannelMixer.isSupported &&
      (_inputChannelCount >= 2 || _audioDevices.length >= 2);

  /// True when the voice device captures at phone quality (16 kHz or less),
  /// typically a Bluetooth headset mic: opening it also switches the
  /// headphones to hands-free mode, so everything heard there degrades too.
  bool get voiceInputIsPhoneQuality {
    final track = _rawAudioTrack;
    if (track == null) return false;
    try {
      final rate = track.getSettings()['sampleRate'];
      return rate is num && rate > 0 && rate <= 16000;
    } catch (_) {
      return false;
    }
  }

  /// Whether this browser can mix inputs (per-input noise suppression,
  /// separate instrument device).
  bool get channelMixerSupported => ChannelMixer.isSupported;

  /// Device used for the instrument, mixed with the main (voice) input.
  /// Null when one device carries everything.
  String? get instrumentInputId => _instrumentInputId;

  /// True while a separate instrument device is being captured and mixed.
  bool get usesSeparateInstrumentInput => _instrumentRawTrack != null;

  /// Why the instrument device could not be opened, if it failed.
  String? get instrumentInputError => _instrumentInputError;

  /// Whether the main input itself has two inputs to split (no second device).
  bool get splitsMainInput =>
      _instrumentRawTrack == null && _inputChannelCount >= 2;

  bool channelNoiseSuppression(int index) => _channelNoiseSuppression[index];

  /// True: both inputs are centred (mic + guitar heard in both ears).
  /// False: input 1 left, input 2 right (a true stereo source).
  bool get centreInputs => _centreInputs;

  /// Whether the per-input mixer is currently processing the sent audio.
  bool get channelMixerActive => _mixer != null;
  bool get isScreenSharing => _screenStream != null;
  bool get isSecondCameraOn => _secondCamStream != null;
  RTCVideoRenderer? get secondCameraRenderer => _secondCamRenderer;
  String? get secondCameraDeviceId => _secondCamDeviceId;
  List<MediaDeviceInfo> get videoDevices => _videoDevices;
  String? get roomId => _roomId;
  String? get callType => _callType;
  List<RemoteParticipant> get remoteParticipants => _remoteParticipants;
  MediaStream? get localStream => _localStream;
  RTCVideoRenderer? get localRenderer => _localRenderer;
  RTCVideoRenderer? get screenRenderer => _screenRenderer;
  List<MediaDeviceInfo> get audioDevices => _audioDevices;
  String? get selectedAudioInputId => _selectedAudioInputId;
  List<ChatMessage> get mockMessages => _mockMessages;

  /// Mock-mode chat typed while not in a call, per room. Kept on this
  /// device only, so mock chat works without a call server.
  final Map<String, List<ChatMessage>> _offlineMockMessages = {};

  /// Mock-mode messages to show for [roomId]: the live call's chat when we
  /// are in that room's call, otherwise the messages kept on this device.
  List<ChatMessage> mockMessagesFor(String? roomId) {
    if (_channel != null && roomId == _roomId) return _mockMessages;
    return _offlineMockMessages[roomId] ?? const [];
  }

  bool _isOfflineMock(String? roomId) =>
      _channel == null || _myUserId == null || _roomId == null ||
      (roomId != null && roomId != _roomId);
  String? get myUsername => _myUsername;
  String? get myUserId => _myUserId;

  bool _deviceChangeListening = false;

  // Fetch list of available audio input devices.
  // Before the mic is allowed, browsers list one input with an empty id and
  // label, so this is called again once capture has started and whenever a
  // device is plugged in or out.
  Future<void> loadAudioDevices() async {
    try {
      if (!_deviceChangeListening) {
        _deviceChangeListening = true;
        try {
          navigator.mediaDevices.ondevicechange = (_) => loadAudioDevices();
        } catch (e) {
          debugPrint("devicechange not available: $e");
        }
      }
      final devices = await navigator.mediaDevices.enumerateDevices();
      final inputs = devices
          .where((d) => d.kind == 'audioinput' && d.deviceId.isNotEmpty)
          .toList();
      // Chrome adds "Default - X" and "Communications - X" entries that are
      // the same hardware as X. Picking one of them plus X captured one
      // device twice, and mixing the two copies (with a drifting offset)
      // sounded like a tremolo. Hide them and point any choice at X.
      final real = inputs.where((d) => !isAliasDevice(d)).toList();
      String? resolve(String? id) {
        if (id == null) return null;
        final alias = inputs.where((d) => d.deviceId == id && isAliasDevice(d));
        if (alias.isEmpty) return id;
        return realDeviceForAlias(alias.first, real)?.deviceId ?? id;
      }

      _selectedAudioInputId = resolve(_selectedAudioInputId);
      _instrumentInputId = resolve(_instrumentInputId);
      _audioDevices = [
        ...real,
        // Keep an alias only if no real entry matches it.
        ...inputs.where(
            (d) => isAliasDevice(d) && realDeviceForAlias(d, real) == null),
      ];
      final known =
          _audioDevices.any((d) => d.deviceId == _selectedAudioInputId);
      if (!known) {
        // Show the device actually captured (the browser's choice), else the
        // first one listed.
        final capturing = resolve(_deviceIdOf(_rawAudioTrack));
        _selectedAudioInputId = (capturing != null &&
                _audioDevices.any((d) => d.deviceId == capturing))
            ? capturing
            : (_audioDevices.isNotEmpty ? _audioDevices.first.deviceId : null);
      }
      if (_instrumentInputId != null &&
          (_instrumentInputId == _selectedAudioInputId ||
              !_audioDevices.any((d) => d.deviceId == _instrumentInputId))) {
        _instrumentInputId = null;
      }
      notifyListeners();
    } catch (e) {
      debugPrint("Error loading audio devices: $e");
    }
  }

  @visibleForTesting
  static bool isAliasDevice(MediaDeviceInfo d) =>
      d.deviceId == 'default' || d.deviceId == 'communications';

  // The real device behind a "Default - X" / "Communications - X" entry.
  @visibleForTesting
  static MediaDeviceInfo? realDeviceForAlias(
      MediaDeviceInfo alias, List<MediaDeviceInfo> real) {
    final dash = alias.label.indexOf(' - ');
    final name = dash >= 0 ? alias.label.substring(dash + 3) : null;
    for (final d in real) {
      if (name != null && d.label == name) return d;
    }
    final sameGroup = real
        .where((d) => d.groupId != null && d.groupId == alias.groupId)
        .toList();
    return sameGroup.length == 1 ? sameGroup.first : null;
  }

  static String? _deviceIdOf(MediaStreamTrack? track) {
    if (track == null) return null;
    try {
      final id = track.getSettings()['deviceId']?.toString();
      return (id == null || id.isEmpty) ? null : id;
    } catch (_) {
      return null;
    }
  }

  // Audio constraint for the chosen input: exact, so the browser can't
  // substitute its own default device.
  Object? get _audioDeviceConstraint {
    final id = _selectedAudioInputId;
    if (id == null || id.isEmpty) return null;
    return {'exact': id};
  }

  // Set selected device and hot-swap local stream
  Future<void> setAudioInputDevice(String deviceId) async {
    _selectedAudioInputId = deviceId;
    if (deviceId == _instrumentInputId) {
      // One device can't be both voice and instrument.
      await setInstrumentInputDevice(null);
    }
    notifyListeners();
    if (_localStream != null) {
      // Re-capture local media with the new device ID
      await _reacquireLocalAudioTrack();
    }
  }

  // Connect to Go backend signaling socket
  /// Completes when the server answers our join: null on success, or a
  /// message for the user when the join failed.
  Completer<String?>? _joinResult;

  void _finishJoin(String? error) {
    final c = _joinResult;
    if (c != null && !c.isCompleted) c.complete(error);
  }

  /// Joins [roomId] on the signaling server at [wsUrl].
  ///
  /// Returns null once the server has accepted the join, or a message to
  /// show the user when it couldn't be reached or refused. Callers should
  /// only show the call as live (presence, countdown, "call started"
  /// message) after a null result.
  Future<String?> connect(
    String wsUrl,
    String roomId,
    String token,
    String username, {
    required String callType,
    int maxParticipants = 4,
    int timeLimitMinutes = 40,
  }) async {
    _roomId = roomId;
    _callType = callType;
    _myUsername = username;
    notifyListeners();

    final joinResult = Completer<String?>();
    _joinResult = joinResult;

    try {
      debugPrint("Connecting to WebSocket: $wsUrl");
      _channel = WebSocketChannel.connect(Uri.parse(wsUrl));
      await _channel!.ready.timeout(const Duration(seconds: 10));
      _isConnected = true;
      notifyListeners();

      // Start listening to WebSocket messages
      _channel!.stream.listen(
        (message) {
          _signalQueue = _signalQueue
              .then((_) => _handleSignalingMessage(message))
              .catchError((e) => debugPrint("Signaling handler error: $e"));
        },
        onError: (e) {
          debugPrint("WebSocket error: $e");
          _finishJoin(callServerUnreachable);
          _cleanup();
        },
        onDone: () {
          debugPrint("WebSocket connection closed.");
          _finishJoin(callServerUnreachable);
          _cleanup();
        },
      );

      // Send join event
      final joinPayload = {
        'type': 'join',
        'payload': {
          'roomId': roomId,
          'token': token,
          'username': username,
          'callType': callType,
          'maxParticipants': maxParticipants,
          'timeLimitMinutes': timeLimitMinutes,
        }
      };
      _channel!.sink.add(jsonEncode(joinPayload));
    } catch (e) {
      debugPrint("Connection failed: $e");
      _finishJoin(callServerUnreachable);
      _cleanup();
    }

    final error = await joinResult.future.timeout(
      const Duration(seconds: 15),
      onTimeout: () => callServerUnreachable,
    );
    if (error != null && _channel != null) _cleanup();
    if (identical(_joinResult, joinResult)) _joinResult = null;
    return error;
  }

  // Handle incoming signaling messages from server
  Future<void> _handleSignalingMessage(dynamic message) async {
    final Map<String, dynamic> msg = jsonDecode(message);
    final String type = msg['type'];
    final dynamic payload = msg['payload'];

    debugPrint("Received signaling event: $type");

    switch (type) {
      case 'joined':
        _isJoined = true;
        _finishJoin(null);
        _myUserId = payload['userId'];
        _callType = payload['callType'];
        _iceConfig = IceConfig.fromJoinedPayload(payload);
        debugPrint(
            "Joined successfully. UID: $_myUserId, CallType: $_callType, "
            "TURN: ${_iceConfig.hasTurn}, ICE policy: ${_iceConfig.iceTransportPolicy}");
        notifyListeners();

        // 1. Initialize local preview renderer
        _localRenderer = RTCVideoRenderer();
        await _localRenderer!.initialize();

        // 2. Setup Local Stream
        _localStreamFuture = _acquireLocalStream();
        await _localStreamFuture;

        // 3. Setup Connection
        if (_callType == 'sfu') {
          final ready = Completer<void>();
          _sfuPeerConnectionReady = ready;
          try {
            await _initializeSFUPeerConnection();
          } finally {
            if (!ready.isCompleted) ready.complete();
          }
        }
        break;

      case 'user_joined':
        final String userId = payload['userId'];
        final String username = payload['username'];
        debugPrint("User joined the room: $username ($userId)");

        if (_callType == 'p2p') {
          _p2pPartnerId = userId;
          _p2pPartnerName = username;
          if (_localStreamFuture != null) {
            await _localStreamFuture;
          }
          // The host (who is already in room) initiates P2P connection when guest joins
          await _initializeP2PPeerConnection(userId, isOfferer: true);
        }
        break;

      case 'track_info':
        final String trackId = payload['trackId'];
        final String userId = payload['userId'];
        final String username = payload['username'];
        final info = {
          'userId': userId,
          'username': username,
          'source': (payload['source'] ?? '') as String,
        };
        _trackMetadata[trackId] = info;
        // Browsers give received tracks new random ids, but keep the stream
        // id, so onTrack looks the sender up by stream id.
        final String? streamId = payload['streamId'];
        if (streamId != null && streamId.isNotEmpty) {
          _trackMetadata[streamId] = info;
        }
        break;

      case 'track_source':
        // P2P: the partner labels one of its tracks (by stream id, which
        // survives the trip) before offering it
        final String key = payload['streamId'] ?? payload['trackId'];
        _p2pTrackSources[key] = payload['source'] ?? '';
        break;

      case 'track_removed': // SFU: the server stopped forwarding a track
      case 'track_ended': // P2P: the partner stopped publishing a track
        final String endedTrackId = payload['trackId'];
        final String? endedStreamId = payload['streamId'];
        final String? ownerId = payload['userId'] ?? payload['senderUserId'];
        final String source =
            payload['source'] ?? _trackMetadata[endedTrackId]?['source'] ?? '';
        _trackMetadata.remove(endedTrackId);
        if (endedStreamId != null) {
          _trackMetadata.remove(endedStreamId);
          _p2pTrackSources.remove(endedStreamId);
        }
        if (source == secondCameraSource && ownerId != null) {
          _removeRemoteTile('$ownerId$secondCameraSuffix');
        } else if (source == screenShareSource && ownerId != null) {
          _removeRemoteTile('${ownerId}_screen');
        }
        break;

      case 'offer':
        final String sdp = payload['sdp'];
        final String? senderUserId = payload['senderUserId'];

        if (_localStreamFuture != null) {
          await _localStreamFuture;
        }
        if (_callType == 'sfu') {
          await _sfuPeerConnectionReady?.future;
        }

        if (_callType == 'p2p') {
          if (senderUserId != null) {
            _p2pPartnerId = senderUserId;
          }
          await _initializeP2PPeerConnection(_p2pPartnerId ?? 'partner',
              isOfferer: false);
        }

        if (_peerConnection == null) return;

        // SFU offer collision: the server drops our pending offer, so we
        // take its offer (the browser rolls ours back) and offer again after
        // answering, to publish whatever our offer carried.
        bool reofferAfterAnswer = false;
        if (_callType == 'sfu') {
          final state = await _peerConnection!.getSignalingState();
          reofferAfterAnswer =
              state == RTCSignalingState.RTCSignalingStateHaveLocalOffer;
        }

        await _peerConnection!.setRemoteDescription(
          RTCSessionDescription(tuneOpusSdp(sdp), 'offer'),
        );
        final answer =
            _tunedDescription(await _peerConnection!.createAnswer({}));
        await _peerConnection!.setLocalDescription(answer);

        // Send Answer back
        if (_callType == 'p2p') {
          _channel!.sink.add(jsonEncode({
            'type': 'answer',
            'payload': {
              'sdp': answer.sdp,
              'targetUserId': _p2pPartnerId,
            }
          }));
        } else {
          _channel!.sink.add(jsonEncode({
            'type': 'answer',
            'payload': {'sdp': answer.sdp}
          }));
        }
        if (reofferAfterAnswer) {
          await _sendOffer();
        }
        break;

      case 'answer':
        if (_peerConnection == null) return;
        final String sdp = payload['sdp'];
        await _peerConnection!.setRemoteDescription(
          RTCSessionDescription(tuneOpusSdp(sdp), 'answer'),
        );
        break;

      case 'candidate':
        final Map<String, dynamic> candidateMap = payload['candidate'];
        final candidate = RTCIceCandidate(
          candidateMap['candidate'],
          candidateMap['sdpMid'],
          candidateMap['sdpMLineIndex'],
        );
        if (_peerConnection != null) {
          await _peerConnection!.addCandidate(candidate);
        } else {
          _queuedCandidates.add(candidate);
          debugPrint(
              "Queued ICE candidate because PeerConnection is not ready.");
        }
        break;

      case 'leave':
        final String userId = payload['userId'];
        debugPrint("Participant left: $userId");
        _removeParticipantByUserId(userId);
        if (_callType == 'p2p' && userId == _p2pPartnerId) {
          _cleanupPeerConnectionOnly();
        }
        break;

      case 'call_ended':
        debugPrint("Call terminated by server: ${payload['reason']}");
        _cleanup();
        break;

      case 'error':
        debugPrint("Signaling error: ${payload['error']}");
        _finishJoin(joinErrorText('${payload['error'] ?? ''}'));
        _cleanup();
        break;

      case 'chat':
        final String messageId =
            payload['id'] ?? DateTime.now().microsecondsSinceEpoch.toString();
        final String senderId = payload['senderId'];
        final String senderName = payload['senderName'];
        final String? encryptedData = payload['encryptedData'];
        final timestampStr = payload['timestamp'];
        final timestamp = timestampStr != null
            ? DateTime.parse(timestampStr)
            : DateTime.now();

        String text = '';
        String? replyToId;
        String? replyToSenderName;
        String? replyToText;
        bool isEdited = false;

        if (encryptedData != null && _roomId != null) {
          final String roomKey = ChatEncryptor.deriveKeyFromRoomId(_roomId!);
          final decrypted = ChatEncryptor.decrypt(encryptedData, roomKey);
          text = decrypted['text'] ?? '';
          replyToId = decrypted['replyToId'];
          replyToSenderName = decrypted['replyToSenderName'];
          replyToText = decrypted['replyToText'];
          isEdited = decrypted['isEdited'] ?? false;
        } else {
          text = payload['text'] ?? '';
        }

        final existingIndex =
            _mockMessages.indexWhere((m) => m.id == messageId);
        final newMessage = ChatMessage(
          id: messageId,
          senderId: senderId,
          senderName: senderName,
          text: text,
          timestamp: timestamp,
          replyToId: replyToId,
          replyToSenderName: replyToSenderName,
          replyToText: replyToText,
          isEdited: isEdited,
        );

        if (existingIndex != -1) {
          _mockMessages[existingIndex] = newMessage;
        } else {
          _mockMessages.add(newMessage);
        }
        notifyListeners();
        break;

      case 'delete_chat':
        final String messageId = payload['messageId'];
        _mockMessages.removeWhere((m) => m.id == messageId);
        notifyListeners();
        break;
    }
  }

  // Send a chat message over signaling WebSocket (mock fallback)
  void sendMockChatMessage(String text,
      {String? roomId,
      String? senderId,
      String? senderName,
      String? replyToId,
      String? replyToSenderName,
      String? replyToText}) {
    if (_isOfflineMock(roomId)) {
      if (roomId == null) return;
      (_offlineMockMessages[roomId] ??= []).add(ChatMessage(
        id: 'local-${DateTime.now().microsecondsSinceEpoch}',
        senderId: senderId ?? 'local',
        senderName: senderName ?? 'You',
        text: text,
        timestamp: DateTime.now(),
        replyToId: replyToId,
        replyToSenderName: replyToSenderName,
        replyToText: replyToText,
      ));
      notifyListeners();
      return;
    }
    final String roomKey = ChatEncryptor.deriveKeyFromRoomId(_roomId!);
    final String messageId = DateTime.now().microsecondsSinceEpoch.toString();

    final Map<String, dynamic> msgPayload = {
      'text': text,
      if (replyToId != null) 'replyToId': replyToId,
      if (replyToSenderName != null) 'replyToSenderName': replyToSenderName,
      if (replyToText != null) 'replyToText': replyToText,
    };

    final encryptedData = ChatEncryptor.encrypt(msgPayload, roomKey);

    final payload = {
      'type': 'chat',
      'payload': {
        'id': messageId,
        'senderId': _myUserId,
        'senderName': _myUsername ?? 'User',
        'encryptedData': encryptedData,
        'timestamp': DateTime.now().toIso8601String(),
      }
    };
    _channel!.sink.add(jsonEncode(payload));

    // Add locally for immediately rendering
    _mockMessages.add(ChatMessage(
      id: messageId,
      senderId: _myUserId!,
      senderName: _myUsername ?? 'User',
      text: text,
      timestamp: DateTime.now(),
      replyToId: replyToId,
      replyToSenderName: replyToSenderName,
      replyToText: replyToText,
    ));
    notifyListeners();
  }

  // Edit a chat message (mock fallback)
  void editMockChatMessage(String messageId, String newText) {
    for (final list in _offlineMockMessages.values) {
      final i = list.indexWhere((m) => m.id == messageId);
      if (i != -1) {
        final m = list[i];
        list[i] = ChatMessage(
          id: m.id,
          senderId: m.senderId,
          senderName: m.senderName,
          text: newText,
          timestamp: m.timestamp,
          replyToId: m.replyToId,
          replyToSenderName: m.replyToSenderName,
          replyToText: m.replyToText,
          isEdited: true,
        );
        notifyListeners();
        return;
      }
    }
    if (_channel == null || _roomId == null) return;
    final String roomKey = ChatEncryptor.deriveKeyFromRoomId(_roomId!);

    final index = _mockMessages.indexWhere((m) => m.id == messageId);
    if (index == -1) return;
    final original = _mockMessages[index];

    final Map<String, dynamic> msgPayload = {
      'text': newText,
      if (original.replyToId != null) 'replyToId': original.replyToId,
      if (original.replyToSenderName != null)
        'replyToSenderName': original.replyToSenderName,
      if (original.replyToText != null) 'replyToText': original.replyToText,
      'isEdited': true,
    };

    final encryptedData = ChatEncryptor.encrypt(msgPayload, roomKey);

    final payload = {
      'type': 'chat',
      'payload': {
        'id': messageId,
        'senderId': original.senderId,
        'senderName': original.senderName,
        'encryptedData': encryptedData,
        'timestamp': original.timestamp.toIso8601String(),
      }
    };
    _channel!.sink.add(jsonEncode(payload));

    // Update locally
    _mockMessages[index] = ChatMessage(
      id: messageId,
      senderId: original.senderId,
      senderName: original.senderName,
      text: newText,
      timestamp: original.timestamp,
      replyToId: original.replyToId,
      replyToSenderName: original.replyToSenderName,
      replyToText: original.replyToText,
      isEdited: true,
    );
    notifyListeners();
  }

  // Delete a chat message (mock fallback)
  void deleteMockChatMessage(String messageId) {
    for (final list in _offlineMockMessages.values) {
      final before = list.length;
      list.removeWhere((m) => m.id == messageId);
      if (list.length != before) {
        notifyListeners();
        return;
      }
    }
    if (_channel == null) return;
    final payload = {
      'type': 'delete_chat',
      'payload': {
        'messageId': messageId,
      }
    };
    _channel!.sink.add(jsonEncode(payload));

    // Remove locally
    _mockMessages.removeWhere((m) => m.id == messageId);
    notifyListeners();
  }

  // Start capturing the screen and add it to the peer connection
  Future<void> startScreenShare() async {
    try {
      _screenStream = await navigator.mediaDevices
          .getDisplayMedia({'video': true, 'audio': false});
      _screenRenderer = RTCVideoRenderer();
      await _screenRenderer!.initialize();
      _screenRenderer!.srcObject = _screenStream;

      if (_peerConnection != null &&
          _screenStream!.getVideoTracks().isNotEmpty) {
        await _publishScreenShare();
        await _sendOffer();
      }

      // Auto-stop when user clicks browser's "Stop sharing" button
      _screenStream!.getVideoTracks().first.onEnded = stopScreenShare;

      notifyListeners();
    } catch (e) {
      debugPrint("Screen share failed: $e");
      _screenStream = null;
    }
  }

  // Stop screen sharing and clean up
  Future<void> stopScreenShare() async {
    final stream = _screenStream;
    if (stream == null) return;
    _screenStream = null;
    final tracks = stream.getVideoTracks();
    if (tracks.isNotEmpty) {
      _sendTrackSignal('track_ended', tracks.first.id!, stream.id,
          source: screenShareSource);
    }
    if (_peerConnection != null && _screenSender != null) {
      try {
        await _peerConnection!.removeTrack(_screenSender!);
        await _sendOffer();
      } catch (e) {
        debugPrint("Error removing screen share track: $e");
      }
    }
    _screenSender = null;
    stream.getTracks().forEach((t) => t.stop());
    if (_screenRenderer != null) {
      _screenRenderer!.srcObject = null;
      await _screenRenderer!.dispose();
      _screenRenderer = null;
    }
    notifyListeners();
  }

  // List cameras so the user can pick which one films the picking hand.
  Future<void> loadVideoDevices() async {
    try {
      final devices = await navigator.mediaDevices.enumerateDevices();
      _videoDevices = devices.where((d) => d.kind == 'videoinput').toList();
      notifyListeners();
    } catch (e) {
      debugPrint("Error loading video devices: $e");
    }
  }

  // Device ID of the main camera, so the picker can grey it out.
  String? get mainCameraDeviceId {
    final tracks = _localStream?.getVideoTracks() ?? [];
    if (tracks.isEmpty) return null;
    try {
      return tracks.first.getSettings()['deviceId']?.toString();
    } catch (_) {
      return null;
    }
  }

  // Start sending a second camera alongside the main one.
  Future<bool> startSecondCamera(String deviceId) async {
    if (_secondCamStream != null) await stopSecondCamera();
    try {
      final stream = await navigator.mediaDevices.getUserMedia({
        'audio': false,
        'video': kSecondCameraProfile.constraints(deviceId: deviceId),
      });
      if (stream.getVideoTracks().isEmpty) return false;

      _secondCamStream = stream;
      _secondCamDeviceId = deviceId;
      _secondCamRenderer = RTCVideoRenderer();
      await _secondCamRenderer!.initialize();
      _secondCamRenderer!.srcObject = stream;

      final track = stream.getVideoTracks().first;
      // Camera unplugged or permission revoked
      track.onEnded = () => stopSecondCamera();

      if (_peerConnection != null) {
        await _publishSecondCamera();
        await _sendOffer();
      }
      notifyListeners();
      return true;
    } catch (e) {
      debugPrint("Second camera failed: $e");
      await stopSecondCamera();
      return false;
    }
  }

  // Stop the second camera and tell the others to drop its tile.
  Future<void> stopSecondCamera() async {
    final stream = _secondCamStream;
    if (stream == null) return;
    _secondCamStream = null;
    _secondCamDeviceId = null;

    final tracks = stream.getVideoTracks();
    if (tracks.isNotEmpty) {
      _sendTrackSignal('track_ended', tracks.first.id!, stream.id,
          source: secondCameraSource);
    }
    if (_peerConnection != null && _secondCamSender != null) {
      try {
        await _peerConnection!.removeTrack(_secondCamSender!);
        await _sendOffer();
      } catch (e) {
        debugPrint("Error removing second camera track: $e");
      }
    }
    _secondCamSender = null;

    for (final t in stream.getTracks()) {
      t.stop();
    }
    if (_secondCamRenderer != null) {
      _secondCamRenderer!.srcObject = null;
      await _secondCamRenderer!.dispose();
      _secondCamRenderer = null;
    }
    notifyListeners();
  }

  // Label the second camera track, then add it to the peer connection.
  // The label goes first so the SFU (or P2P partner) knows it before the
  // offer carrying the track arrives.
  Future<void> _publishSecondCamera() async {
    final stream = _secondCamStream;
    if (_peerConnection == null || stream == null) return;
    _secondCamSender = await _publishExtraVideo(stream, secondCameraSource);
  }

  Future<void> _publishScreenShare() async {
    final stream = _screenStream;
    if (_peerConnection == null ||
        stream == null ||
        stream.getVideoTracks().isEmpty) {
      return;
    }
    _screenSender = await _publishExtraVideo(stream, screenShareSource);
  }

  // Label an extra video (second camera, screen share), then send it on its
  // own send-only m-line. The label goes first so the SFU (or P2P partner)
  // knows it before the offer carrying the track arrives. addTrack() could
  // reuse a transceiver the SFU opened to send us someone else's video: the
  // SFU then never receives this track, and we lose that person's video.
  Future<RTCRtpSender> _publishExtraVideo(
      MediaStream stream, String source) async {
    final track = stream.getVideoTracks().first;
    _sendTrackSignal('track_source', track.id!, stream.id, source: source);
    final transceiver = await _peerConnection!.addTransceiver(
      track: track,
      kind: RTCRtpMediaType.RTCRtpMediaTypeVideo,
      init: RTCRtpTransceiverInit(
        direction: TransceiverDirection.SendOnly,
        streams: [stream],
      ),
    );
    return transceiver.sender;
  }

  void _sendTrackSignal(String type, String trackId, String streamId,
      {String? source}) {
    _channel?.sink.add(jsonEncode({
      'type': type,
      'payload': {
        'trackId': trackId,
        'streamId': streamId,
        if (source != null) 'source': source,
        if (_callType == 'p2p' && _p2pPartnerId != null)
          'targetUserId': _p2pPartnerId,
      }
    }));
  }

  // Re-apply the camera send settings each time a negotiation finishes: a
  // sender only accepts them once it has encodings, and new cameras or a
  // screen share add new senders.
  void _watchVideoSenders() {
    _peerConnection!.onSignalingState = (state) {
      if (state == RTCSignalingState.RTCSignalingStateStable) {
        _tuneVideoSenders();
      }
    };
  }

  Future<void> _tuneVideoSenders() async {
    final pc = _peerConnection;
    if (pc == null) return;
    final mainIds = {
      for (final t in _localStream?.getVideoTracks() ?? const []) t.id
    };
    final secondIds = {
      for (final t in _secondCamStream?.getVideoTracks() ?? const []) t.id
    };
    for (final sender in await pc.getSenders()) {
      final id = sender.track?.id;
      if (id == null) continue;
      if (mainIds.contains(id)) {
        await tuneVideoSender(sender, kMainCameraProfile);
      } else if (secondIds.contains(id)) {
        await tuneVideoSender(sender, kSecondCameraProfile);
      }
      // Screen share keeps the browser defaults (it already favours detail).
    }
  }

  Future<void> _sendOffer() async {
    if (_peerConnection == null) return;
    final offer = _tunedDescription(await _peerConnection!.createOffer({}));
    await _peerConnection!.setLocalDescription(offer);
    _channel?.sink.add(jsonEncode({
      'type': 'offer',
      'payload': {
        'sdp': offer.sdp,
        if (_callType == 'p2p') 'targetUserId': _p2pPartnerId,
      }
    }));
  }

  // Show a remote second camera as its own tile ("<uid>_cam2").
  Future<void> _addRemoteSecondCamera(String ownerId, String username,
          MediaStreamTrack track, MediaStream stream) =>
      _addRemoteVideoTile(
          '$ownerId$secondCameraSuffix', username, track, stream);

  // Show an extra remote video (second camera, screen share) as its own tile.
  Future<void> _addRemoteVideoTile(String tileId, String username,
      MediaStreamTrack track, MediaStream stream) async {
    final idx = _remoteParticipants.indexWhere((p) => p.userId == tileId);
    if (idx != -1) {
      // Switched off and on again: replace the old tile
      _remoteParticipants.removeAt(idx).dispose();
    }
    final renderer = RTCVideoRenderer();
    await renderer.initialize();
    renderer.srcObject = stream;
    _remoteParticipants.add(RemoteParticipant(
      userId: tileId,
      username: username,
      trackId: track.id ?? tileId,
      stream: stream,
      renderer: renderer,
    ));
    notifyListeners();
  }

  void _removeRemoteTile(String tileId) {
    final idx = _remoteParticipants.indexWhere((p) => p.userId == tileId);
    if (idx != -1) {
      _remoteParticipants.removeAt(idx).dispose();
      notifyListeners();
    }
  }

  // Remove the screen-share participant for a given sharer UID
  void removeScreenParticipant(String sharerUid) {
    final screenId = '${sharerUid}_screen';
    final index = _remoteParticipants.indexWhere((p) => p.userId == screenId);
    if (index != -1) {
      final p = _remoteParticipants.removeAt(index);
      p.dispose();
      notifyListeners();
    }
  }

  // Set up local MediaStream containing raw audio and ideal video
  Future<void> _acquireLocalStream() async {
    final Map<String, dynamic> mediaConstraints = {
      'audio': {
        'noiseSuppression': _noiseSuppressionEnabled,
        'autoGainControl': false,
        'echoCancellation': false,
        'channelCount': 2,
        if (_selectedAudioInputId != null && _selectedAudioInputId!.isNotEmpty)
          'deviceId': _audioDeviceConstraint,
      },
      'video': kMainCameraProfile.constraints(facingMode: 'user'),
    };

    try {
      _localStream =
          await navigator.mediaDevices.getUserMedia(mediaConstraints);
      _localRenderer!.srcObject = _localStream;
      notifyListeners();
    } catch (e) {
      debugPrint(
          "Camera/Microphone capture failed with ideal constraints: $e. Retrying with fallback constraints...");
      try {
        final Map<String, dynamic> fallbackConstraints = {
          'audio': {
            'noiseSuppression': _noiseSuppressionEnabled,
            'autoGainControl': false,
            'echoCancellation': false,
            if (_selectedAudioInputId != null &&
                _selectedAudioInputId!.isNotEmpty)
              'deviceId': _audioDeviceConstraint,
          },
          'video': {
            'facingMode': 'user',
          },
        };
        _localStream =
            await navigator.mediaDevices.getUserMedia(fallbackConstraints);
        _localRenderer!.srcObject = _localStream;
        notifyListeners();
      } catch (e2) {
        debugPrint(
            "Fallback media capture also failed: $e2. Retrying with default audio and video constraints...");
        try {
          final Map<String, dynamic> defaultConstraints = {
            'audio': true,
            'video': true,
          };
          _localStream =
              await navigator.mediaDevices.getUserMedia(defaultConstraints);
          _localRenderer!.srcObject = _localStream;
          notifyListeners();
        } catch (e3) {
          debugPrint(
              "Default audio/video capture failed: $e3. Retrying with audio-only...");
          try {
            final Map<String, dynamic> audioOnlyConstraints = {
              'audio': true,
              'video': false,
            };
            _localStream =
                await navigator.mediaDevices.getUserMedia(audioOnlyConstraints);
            _localRenderer!.srcObject = _localStream;
            notifyListeners();
          } catch (e4) {
            debugPrint("All media capture attempts failed: $e4");
          }
        }
      }
    }

    final audioTracks = _localStream?.getAudioTracks() ?? const [];
    if (audioTracks.isNotEmpty) {
      _rawAudioTrack = audioTracks.first;
      // Mic is allowed now: refresh the list so ids and names are real.
      await loadAudioDevices();
      if (_instrumentInputId != null) await _captureInstrumentTrack();
      await _applyAudioRouting();
    }
  }

  /// Picks a second input device for the instrument (null = off). Its audio
  /// is mixed with the main input, each with its own noise suppression.
  Future<void> setInstrumentInputDevice(String? deviceId) async {
    if (deviceId != null && deviceId == _selectedAudioInputId) return;
    _instrumentInputId = deviceId;
    _instrumentInputError = null;
    notifyListeners();
    if (_localStream == null) return;

    final oldTrack = _instrumentRawTrack;
    _instrumentRawTrack = null;
    if (deviceId != null) await _captureInstrumentTrack();
    await _applyAudioRouting();
    await oldTrack?.stop();
  }

  // Opens the instrument device raw (no processing, stereo if it has it).
  Future<void> _captureInstrumentTrack() async {
    final id = _instrumentInputId;
    if (id == null) return;
    try {
      final stream = await navigator.mediaDevices.getUserMedia({
        'audio': {
          'deviceId': {'exact': id},
          'noiseSuppression': false,
          'autoGainControl': false,
          'echoCancellation': false,
          'channelCount': 2,
        },
        'video': false,
      });
      final tracks = stream.getAudioTracks();
      if (tracks.isEmpty) throw Exception("no audio track");
      _instrumentRawTrack = tracks.first;
      _instrumentInputError = null;
    } catch (e) {
      debugPrint("Could not open instrument input $id: $e");
      _instrumentRawTrack = null;
      _instrumentInputError = "Couldn't open that device. Is another app "
          "using it exclusively?";
    }
  }

  // Hot-swap audio tracks on device selection change or constraint toggles
  Future<void> _reacquireLocalAudioTrack() async {
    if (_localStream == null) return;

    final Map<String, dynamic> audioConstraints = {
      'audio': {
        'noiseSuppression': _noiseSuppressionEnabled,
        'autoGainControl': false,
        'echoCancellation': false,
        'channelCount': 2,
        if (_selectedAudioInputId != null && _selectedAudioInputId!.isNotEmpty)
          'deviceId': _audioDeviceConstraint,
      },
      'video': false,
    };

    try {
      final newStream =
          await navigator.mediaDevices.getUserMedia(audioConstraints);
      if (newStream.getAudioTracks().isEmpty) {
        debugPrint("No audio tracks found in new stream.");
        return;
      }
      final newAudioTrack = newStream.getAudioTracks().first;

      final oldRawTrack = _rawAudioTrack;
      _rawAudioTrack = newAudioTrack;
      // Builds the new send path (mixer or raw), swaps it into the sender
      // and the local stream, and releases the old mixer.
      await _applyAudioRouting();
      if (oldRawTrack != null && oldRawTrack.id != newAudioTrack.id) {
        await oldRawTrack.stop();
      }
      debugPrint("Successfully hot-swapped audio track locally.");
    } catch (e) {
      debugPrint("Error hot-swapping local audio track: $e");
    }
  }

  // Initialize standard SFU connection (media is managed by pion server)
  Future<void> _initializeSFUPeerConnection() async {
    _peerConnection =
        await createPeerConnection(_iceConfig.toRtcConfiguration(), {});
    _watchVideoSenders();
    await _processQueuedCandidates();

    if (_localStream != null) {
      _localStream!.getTracks().forEach((track) {
        _peerConnection!.addTrack(track, _localStream!);
      });
    }
    await _publishSecondCamera();
    await _publishScreenShare();

    _peerConnection!.onIceCandidate = (candidate) {
      _channel!.sink.add(jsonEncode({
        'type': 'candidate',
        'payload': {
          'candidate': {
            'candidate': candidate.candidate,
            'sdpMid': candidate.sdpMid,
            'sdpMLineIndex': candidate.sdpMLineIndex,
          }
        }
      }));
    };

    _peerConnection!.onTrack = (RTCTrackEvent event) async {
      if (event.streams.isEmpty) return;
      final MediaStream stream = event.streams.first;
      final String trackId = event.track.id!;

      final metadata = _trackMetadata[trackId] ?? _trackMetadata[stream.id];
      final String userId = metadata?['userId'] ?? 'unknown_user';
      final String username = metadata?['username'] ?? 'User ($userId)';

      if (metadata?['source'] == secondCameraSource &&
          event.track.kind == 'video') {
        await _addRemoteSecondCamera(userId, username, event.track, stream);
        return;
      }
      if (metadata?['source'] == screenShareSource &&
          event.track.kind == 'video') {
        await _addRemoteVideoTile(
            '${userId}_screen', username, event.track, stream);
        return;
      }

      // Check if participant already exists in room, and merge track (audio+video)
      final existingIndex =
          _remoteParticipants.indexWhere((p) => p.userId == userId);

      if (existingIndex != -1) {
        // A video track from another stream of this user is their screen
        // share (the main camera shares its stream with the mic).
        if (event.track.kind == 'video' &&
            _remoteParticipants[existingIndex].stream.id != stream.id) {
          final screenId = '${userId}_screen';
          final screenExists =
              _remoteParticipants.any((p) => p.userId == screenId);
          if (!screenExists) {
            final screenRenderer = RTCVideoRenderer();
            await screenRenderer.initialize();
            screenRenderer.srcObject = stream;
            _remoteParticipants.add(RemoteParticipant(
              userId: screenId,
              username: username,
              trackId: trackId,
              stream: stream,
              renderer: screenRenderer,
            ));
            notifyListeners();
            return;
          }
        }
        final existing = _remoteParticipants[existingIndex];
        existing.stream.addTrack(event.track);
        existing.renderer.srcObject = null;
        existing.renderer.srcObject = existing.stream;
        notifyListeners();
      } else {
        final renderer = RTCVideoRenderer();
        await renderer.initialize();
        renderer.srcObject = stream;

        final newParticipant = RemoteParticipant(
          userId: userId,
          username: username,
          trackId: trackId,
          stream: stream,
          renderer: renderer,
        );

        _remoteParticipants.add(newParticipant);
        notifyListeners();
      }
    };

    final offer = _tunedDescription(await _peerConnection!.createOffer({}));
    await _peerConnection!.setLocalDescription(offer);
    _channel!.sink.add(jsonEncode({
      'type': 'offer',
      'payload': {'sdp': offer.sdp}
    }));
  }

  // Initialize P2P connection (media goes directly to the peer)
  Future<void> _initializeP2PPeerConnection(String targetUserId,
      {required bool isOfferer}) async {
    if (_peerConnection != null) return; // Already initialized

    debugPrint(
        "Initializing P2P connection with: $targetUserId. Offerer: $isOfferer");

    _peerConnection =
        await createPeerConnection(_iceConfig.toRtcConfiguration(), {});
    _watchVideoSenders();
    await _processQueuedCandidates();

    if (_localStream != null) {
      _localStream!.getTracks().forEach((track) {
        _peerConnection!.addTrack(track, _localStream!);
      });
    }
    await _publishSecondCamera();
    await _publishScreenShare();

    _peerConnection!.onIceCandidate = (candidate) {
      _channel!.sink.add(jsonEncode({
        'type': 'candidate',
        'payload': {
          'targetUserId': targetUserId,
          'candidate': {
            'candidate': candidate.candidate,
            'sdpMid': candidate.sdpMid,
            'sdpMLineIndex': candidate.sdpMLineIndex,
          }
        }
      }));
    };

    _peerConnection!.onTrack = (RTCTrackEvent event) async {
      if (event.streams.isEmpty) return;
      final MediaStream stream = event.streams.first;

      if (_p2pTrackSources[stream.id] == screenShareSource &&
          event.track.kind == 'video') {
        await _addRemoteVideoTile('${targetUserId}_screen',
            _p2pPartnerName ?? 'Partner', event.track, stream);
        return;
      }
      if (_p2pTrackSources[stream.id] == secondCameraSource &&
          event.track.kind == 'video') {
        await _addRemoteSecondCamera(
            targetUserId, _p2pPartnerName ?? 'Partner', event.track, stream);
        return;
      }

      // Set the camera stream ID on the first track/stream we receive
      _p2pCameraStreamId ??= stream.id;

      final bool isScreenShare =
          stream.id != _p2pCameraStreamId && event.track.kind == 'video';

      if (isScreenShare) {
        final screenId = '${targetUserId}_screen';
        final screenExists =
            _remoteParticipants.any((p) => p.userId == screenId);
        if (!screenExists) {
          final screenRenderer = RTCVideoRenderer();
          await screenRenderer.initialize();
          screenRenderer.srcObject = stream;
          _remoteParticipants.add(RemoteParticipant(
            userId: screenId,
            username: _p2pPartnerName ?? 'Partner',
            trackId: event.track.id ?? '${targetUserId}_screen_track',
            stream: stream,
            renderer: screenRenderer,
          ));
          notifyListeners();
        } else {
          final screenIdx =
              _remoteParticipants.indexWhere((p) => p.userId == screenId);
          if (screenIdx != -1) {
            final existingScreen = _remoteParticipants[screenIdx];
            existingScreen.stream.addTrack(event.track);
            existingScreen.renderer.srcObject = null;
            existingScreen.renderer.srcObject = existingScreen.stream;
            notifyListeners();
          }
        }
      } else {
        final existingIndex =
            _remoteParticipants.indexWhere((p) => p.userId == targetUserId);

        if (existingIndex != -1) {
          final existing = _remoteParticipants[existingIndex];
          existing.stream.addTrack(event.track);
          existing.renderer.srcObject = null;
          existing.renderer.srcObject = existing.stream;
          notifyListeners();
        } else {
          final renderer = RTCVideoRenderer();
          await renderer.initialize();
          renderer.srcObject = stream;

          final newParticipant = RemoteParticipant(
            userId: targetUserId,
            username: _p2pPartnerName ?? 'Partner',
            trackId: event.track.id ?? 'p2p_track',
            stream: stream,
            renderer: renderer,
          );

          _remoteParticipants.add(newParticipant);
          notifyListeners();
        }
      }
    };

    if (isOfferer) {
      final offer = _tunedDescription(await _peerConnection!.createOffer({}));
      await _peerConnection!.setLocalDescription(offer);
      _channel!.sink.add(jsonEncode({
        'type': 'offer',
        'payload': {
          'sdp': offer.sdp,
          'targetUserId': targetUserId,
        }
      }));
    }
  }

  // Adjust volume for a specific remote participant
  void setParticipantVolume(String userId, double volume) {
    final idx = _remoteParticipants.indexWhere((p) => p.userId == userId);
    if (idx != -1) {
      _remoteParticipants[idx].setVolume(volume);
      notifyListeners();
    }
  }

  // Toggle local mute
  void toggleMute() {
    if (_localStream != null) {
      final audioTracks = _localStream!.getAudioTracks();
      if (audioTracks.isNotEmpty) {
        _isMuted = !_isMuted;
        audioTracks.first.enabled = !_isMuted;
        notifyListeners();
      }
    }
  }

  // Toggle local camera
  void toggleCamera() {
    if (_localStream != null) {
      final videoTracks = _localStream!.getVideoTracks();
      if (videoTracks.isNotEmpty) {
        _isCameraOn = !_isCameraOn;
        videoTracks.first.enabled = _isCameraOn;
        notifyListeners();
      }
    }
  }

  // Helper to remove participant (and their screen share if present)
  void _removeParticipantByUserId(String userId) {
    bool changed = false;
    final int index = _remoteParticipants.indexWhere((p) => p.userId == userId);
    if (index != -1) {
      _remoteParticipants.removeAt(index).dispose();
      changed = true;
    }
    final screenId = '${userId}_screen';
    final int screenIndex =
        _remoteParticipants.indexWhere((p) => p.userId == screenId);
    if (screenIndex != -1) {
      _remoteParticipants.removeAt(screenIndex).dispose();
      changed = true;
    }
    final cam2Index = _remoteParticipants
        .indexWhere((p) => p.userId == '$userId$secondCameraSuffix');
    if (cam2Index != -1) {
      _remoteParticipants.removeAt(cam2Index).dispose();
      changed = true;
    }
    if (changed) notifyListeners();
  }

  void _cleanupPeerConnectionOnly() {
    if (_peerConnection != null) {
      _peerConnection!.close();
      _peerConnection = null;
    }
  }

  Future<void> _processQueuedCandidates() async {
    if (_peerConnection == null) return;
    debugPrint("Processing ${_queuedCandidates.length} queued ICE candidates.");
    for (var candidate in _queuedCandidates) {
      try {
        await _peerConnection!.addCandidate(candidate);
      } catch (e) {
        debugPrint("Error adding queued candidate: $e");
      }
    }
    _queuedCandidates.clear();
  }

  // Leave room and clean up
  Future<void> leave() async {
    _cleanup();
  }

  // Toggle noise suppression dynamically
  Future<void> toggleNoiseSuppression() async {
    _noiseSuppressionEnabled = !_noiseSuppressionEnabled;
    if (_noiseSuppressionEnabled) {
      // Whole-input suppression replaces any per-input suppression.
      _channelNoiseSuppression.fillRange(
          0, _channelNoiseSuppression.length, false);
    }
    notifyListeners();
    if (_localStream != null) {
      await _reacquireLocalAudioTrack();
      debugPrint("Noise suppression toggled to: $_noiseSuppressionEnabled.");
    }
  }

  /// Turns noise suppression on or off for one input of a multi-input
  /// interface (0 = input 1, 1 = input 2), leaving the other input clean.
  Future<void> setChannelNoiseSuppression(int index, bool enabled) async {
    _channelNoiseSuppression[index] = enabled;
    if (enabled && _noiseSuppressionEnabled) {
      // Browser suppression works on the whole input, so it must be off for
      // per-input suppression; recapture raw audio.
      _noiseSuppressionEnabled = false;
      notifyListeners();
      if (_localStream != null) await _reacquireLocalAudioTrack();
      return;
    }
    notifyListeners();
    await _applyAudioRouting();
  }

  /// Centre both inputs (voice + guitar in both ears) or keep them hard
  /// left/right for a true stereo source.
  Future<void> setCentreInputs(bool centre) async {
    _centreInputs = centre;
    notifyListeners();
    await _applyAudioRouting();
  }

  bool get _wantsMixer =>
      ChannelMixer.isSupported &&
      (_instrumentRawTrack != null ||
          (_inputChannelCount >= 2 &&
              (_centreInputs || _channelNoiseSuppression.contains(true))));

  static int _channelCountOf(MediaStreamTrack track) {
    try {
      final count = track.getSettings()['channelCount'];
      if (count is num && count > 0) return count.toInt();
    } catch (_) {}
    return 1;
  }

  // Chooses what audio is sent: the raw capture track, or the per-input
  // mixer output, and swaps it into the peer connection and local stream.
  Future<void> _applyAudioRouting() async {
    final raw = _rawAudioTrack;
    final stream = _localStream;
    if (raw == null || stream == null) return;

    _inputChannelCount = _channelCountOf(raw);

    ChannelMixer? oldMixer;
    MediaStreamTrack sendTrack = raw;
    if (_wantsMixer) {
      final instrument = _instrumentRawTrack;
      final inputs = instrument != null
          // Two devices: whole voice device + whole instrument device.
          ? [MixerInput(raw), MixerInput(instrument)]
          // One two-input device: split it into input 1 and input 2.
          : [MixerInput(raw, channel: 0), MixerInput(raw, channel: 1)];
      final ids = inputs.map((i) => i.track.id).toList();
      final current = _mixer?.sources.map((t) => t.id).toList();
      if (current == null || !listEquals(current, ids)) {
        oldMixer = _mixer;
        _mixer = null;
        try {
          _mixer = await ChannelMixer.create(inputs);
        } catch (e) {
          debugPrint("Channel mixer unavailable, sending raw input: $e");
        }
      }
      final mixer = _mixer;
      if (mixer != null) {
        for (var i = 0; i < mixer.channelCount && i < 2; i++) {
          mixer.setChannel(
            i,
            noiseSuppression: _channelNoiseSuppression[i],
            // Two separate devices are always centred; a split two-input
            // device can also be kept hard left/right (a stereo source).
            pan: (_centreInputs || _instrumentRawTrack != null)
                ? 0.0
                : (i == 0 ? -1.0 : 1.0),
          );
        }
        sendTrack = mixer.track;
      }
    } else {
      oldMixer = _mixer;
      _mixer = null;
    }

    sendTrack.enabled = !_isMuted;

    if (_peerConnection != null) {
      try {
        final senders = await _peerConnection!.getSenders();
        for (final sender in senders) {
          if (sender.track?.kind == 'audio' &&
              sender.track?.id != sendTrack.id) {
            await sender.replaceTrack(sendTrack);
            debugPrint("Replaced audio track in RTCRtpSender.");
          }
        }
      } catch (e) {
        debugPrint("Error replacing audio sender track: $e");
      }
    }

    for (final t in stream.getAudioTracks()) {
      if (t.id != sendTrack.id) {
        await stream.removeTrack(t);
        // The raw track and a still-active mixer track are owned elsewhere;
        // anything else (an old raw track) is stopped by the caller.
      }
    }
    if (!stream.getAudioTracks().any((t) => t.id == sendTrack.id)) {
      await stream.addTrack(sendTrack);
    }

    await oldMixer?.dispose();
    notifyListeners();
  }

  void _cleanup() {
    _isConnected = false;
    _isJoined = false;
    _isMuted = false;
    _isCameraOn = true;
    _noiseSuppressionEnabled = false;
    _roomId = null;
    _callType = null;
    _myUserId = null;
    _myUsername = null;
    _mockMessages.clear();
    _p2pPartnerId = null;
    _p2pPartnerName = null;
    _p2pCameraStreamId = null;
    _queuedCandidates.clear();
    _localStreamFuture = null;
    _p2pTrackSources.clear();
    _signalQueue = Future.value();
    if (_sfuPeerConnectionReady?.isCompleted == false) {
      _sfuPeerConnectionReady!.complete();
    }
    _sfuPeerConnectionReady = null;

    for (var p in _remoteParticipants) {
      p.dispose();
    }
    _remoteParticipants.clear();
    _trackMetadata.clear();

    if (_localStream != null) {
      _localStream!.getTracks().forEach((track) => track.stop());
      _localStream = null;
    }
    _mixer?.dispose();
    _mixer = null;
    _rawAudioTrack?.stop();
    _rawAudioTrack = null;
    _instrumentRawTrack?.stop();
    _instrumentRawTrack = null;
    _inputChannelCount = 1;

    if (_localRenderer != null) {
      _localRenderer!.srcObject = null;
      _localRenderer!.dispose();
      _localRenderer = null;
    }

    if (_screenStream != null) {
      _screenStream!.getTracks().forEach((t) => t.stop());
      _screenStream = null;
    }
    if (_screenRenderer != null) {
      _screenRenderer!.srcObject = null;
      _screenRenderer!.dispose();
      _screenRenderer = null;
    }

    if (_secondCamStream != null) {
      _secondCamStream!.getTracks().forEach((t) => t.stop());
      _secondCamStream = null;
    }
    _secondCamDeviceId = null;
    _screenSender = null;
    _secondCamSender = null;
    if (_secondCamRenderer != null) {
      _secondCamRenderer!.srcObject = null;
      _secondCamRenderer!.dispose();
      _secondCamRenderer = null;
    }

    _cleanupPeerConnectionOnly();

    if (_channel != null) {
      _channel!.sink.close();
      _channel = null;
    }

    notifyListeners();
  }
}
