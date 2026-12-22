import 'dart:async';
import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:provider/provider.dart';
import '../backend/ports.dart';
import '../services/auth_service.dart';
import '../services/webrtc_service.dart';
import '../services/chat_encryptor.dart';
import '../widgets/email_chip_input.dart';
import 'package:url_launcher/url_launcher.dart';
import '../theme/app_theme.dart';
import '../widgets/chordchat_logo.dart';

/// Label above a form control that isn't a text field.
const _fieldLabelStyle = TextStyle(
    color: AppColors.textSecondary, fontSize: 13, fontWeight: FontWeight.w600);

class RoomScreen extends StatefulWidget {
  const RoomScreen({super.key});

  @override
  State<RoomScreen> createState() => _RoomScreenState();
}

class _RoomScreenState extends State<RoomScreen> with TickerProviderStateMixin {
  final _roomController = TextEditingController(text: 'musicians-lounge');
  final _usernameController = TextEditingController();
  // Server URL: a build can pin it with --dart-define=SERVER_WS_URL=wss://.../ws.
  // Otherwise the app follows Firestore config/server.wsUrl, which the server
  // writes on start (its Cloudflare tunnel URL changes when it restarts).
  static const _buildWsUrl = String.fromEnvironment('SERVER_WS_URL');
  final _wsUrlController = TextEditingController(
      text: _buildWsUrl.isNotEmpty ? _buildWsUrl : 'ws://localhost:8080/ws');
  StreamSubscription<String>? _serverConfigSub;
  String _lastAutoWsUrl = '';
  final _inviteEmails = EmailChipController(); // Guests invited on room creation

  late AnimationController _pulseController;
  StreamSubscription<Map<String, dynamic>>? _roomSubscription;
  // Guest waiting in the lobby: watches for the host's approval. Kept apart
  // from _roomSubscription, which _listenToRoomState replaces right after.
  StreamSubscription<Map<String, dynamic>>? _lobbySubscription;

  // Pre-join Call Configuration
  String _selectedCallType = 'sfu'; // 'p2p' or 'sfu'
  int _maxParticipants = 4;
  int _timeLimitMinutes = 40;

  // Lobby States
  bool _isWaitingForApproval = false;
  bool _isRejected = false;
  bool _isConnecting = false;

  // Firestore room data cached locally
  Map<String, dynamic>? _firestoreRoomData;

  // Remaining Session Duration
  Timer? _sessionCountdownTimer;
  int _secondsRemaining = 0;

  // Focus layout: active pinned participant ID
  String? _pinnedParticipantId;

  // Chat States
  bool _isChatOpen = false;
  // When a pinned camera has a second (picking-hand) camera, show both side
  // by side. Users can switch this off to see one camera alone.
  bool _showHandCamerasTogether = true;
  int _rightPanelTabIndex = 0;
  DateTime _joinTime = DateTime.now();
  StreamSubscription<List<Map<String, dynamic>>>? _chatSubscription;
  List<Map<String, dynamic>> _liveMessages = [];
  final TextEditingController _chatInputController = TextEditingController();
  final ScrollController _chatScrollController = ScrollController();
  String? _roomSecretKey;
  Map<String, dynamic>? _replyingTo;
  Map<String, dynamic>? _editingMessage;
  bool _inviteOnly = true;
  List<Map<String, dynamic>> _scheduledMeetings = [];
  StreamSubscription<List<Map<String, dynamic>>>? _meetingsSubscription;
  bool _showCalendarView = true;
  DateTime _calendarFocusedMonth = DateTime.now();
  DateTime _selectedCalendarDay = DateTime.now();

  // Navigation & Multi-Room Layout States
  String _currentView = 'dashboard'; // 'dashboard' or 'room'
  String? _viewingRoomId;
  Stream<List<Map<String, dynamic>>>? _roomsStream;
  // Channels the signed-in user hid from their list, keyed by uid.
  Stream<Set<String>>? _hiddenRoomsStream;
  String? _hiddenRoomsUid;
  Set<String> _hiddenRooms = {};
  List<Map<String, dynamic>> _mockRooms = [];
  final ValueNotifier<int> _dialogRebuildNotifier = ValueNotifier<int>(0);

  // Direct Message States
  bool _isViewingDM = false;
  String? _dmPartnerName;
  List<Map<String, dynamic>> _mockDMs = [];

  // Notification States
  final Map<String, DateTime> _lastReadAtCache = {};

  // Screen share Firestore signal: UID of whoever is currently sharing
  String? _firestoreScreenSharerUid;

  static const List<Map<String, String>> _allMockUsers = [
    {'uid': 'userSlash', 'displayName': 'Slash', 'email': 'slash@guitar.ead'},
    {'uid': 'userPage', 'displayName': 'Page', 'email': 'page@guitar.ead'},
    {'uid': 'userJimi', 'displayName': 'Jimi', 'email': 'jimi@guitar.ead'},
  ];

  // Rooms, chat, scheduling, user search and server discovery all go through
  // these ports; main.dart picks the provider (Firebase today).
  Backend get _backend => Provider.of<Backend>(context, listen: false);

  @override
  void initState() {
    super.initState();
    _pulseController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1500),
    )..repeat(reverse: true);

    _mockRooms = [
      {
        'roomId': 'musicians-lounge',
        'name': 'Musicians Lounge',
        'hostId': 'host123',
        'createdAt': DateTime.now()
      },
      {
        'roomId': 'guitar-lessons-101',
        'name': 'Guitar Lessons 101',
        'hostId': 'host456',
        'createdAt': DateTime.now().subtract(const Duration(hours: 1))
      },
      {
        'roomId': 'acoustic-jam',
        'name': 'Acoustic Jam Session',
        'hostId': 'host789',
        'createdAt': DateTime.now().subtract(const Duration(hours: 2))
      },
    ];

    // _roomsStream is now initialized lazily in didChangeDependencies after auth is available to avoid permission-denied errors

    // Deep Linking parser: check for room query parameter
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final urlRoom = Uri.base.queryParameters['room'];
      if (urlRoom != null && urlRoom.isNotEmpty) {
        setState(() {
          _roomController.text = urlRoom;
          _viewingRoomId = urlRoom;
          _currentView = 'room';
        });
      }
      // Load audio hardware list
      Provider.of<WebRTCService>(context, listen: false).loadAudioDevices();
    });
  }

  @override
  void setState(VoidCallback fn) {
    if (mounted) {
      super.setState(fn);
      _dialogRebuildNotifier.value++;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // listen: true so this runs again once auth finishes restoring a session.
    final auth = Provider.of<AuthService>(context);
    if (auth.isAuthenticated) {
      if (!auth.isMockMode && _roomsStream == null) {
        _roomsStream = _backend.rooms.watchRooms();
      }
      if (_meetingsSubscription == null) {
        _listenToScheduledMeetings(auth);
      }
      if (!auth.isMockMode && _buildWsUrl.isEmpty && _serverConfigSub == null) {
        _followServerUrl();
      }
    }
  }

  // Keeps the server URL field in sync with the published server URL
  // (Firestore config/server.wsUrl), unless the user has typed their own URL.
  void _followServerUrl() {
    _lastAutoWsUrl = _wsUrlController.text;
    _serverConfigSub =
        _backend.serverDirectory.watchServerUrl().listen((url) {
      if (_wsUrlController.text == _lastAutoWsUrl) {
        _wsUrlController.text = url;
        _lastAutoWsUrl = url;
      }
    }, onError: (e) => debugPrint('Error reading config/server: $e'));
  }

  @override
  void dispose() {
    _dialogRebuildNotifier.dispose();
    _pulseController.dispose();
    _roomController.dispose();
    _usernameController.dispose();
    _wsUrlController.dispose();
    _inviteEmails.dispose();
    _roomSubscription?.cancel();
    _lobbySubscription?.cancel();
    _serverConfigSub?.cancel();
    _sessionCountdownTimer?.cancel();
    _chatSubscription?.cancel();
    _meetingsSubscription?.cancel();
    _chatInputController.dispose();
    _chatScrollController.dispose();

    // Clean up call presence on dispose
    try {
      final webrtc = Provider.of<WebRTCService>(context, listen: false);
      final auth = Provider.of<AuthService>(context, listen: false);
      if (webrtc.isJoined) {
        final roomId = webrtc.roomId;
        webrtc.leave();
        if (roomId != null && !auth.isMockMode) {
          _backend.rooms
              .removeActiveCallParticipant(roomId, auth.currentUser!.uid)
              .catchError((e) => debugPrint("Error removing activeCallParticipant in dispose: $e"));
        }
      }
    } catch (e) {
      debugPrint("Error cleaning up WebRTC on dispose: $e");
    }

    super.dispose();
  }

  void _listenToScheduledMeetings(AuthService auth) {
    if (auth.isMockMode) {
      setState(() {
        _scheduledMeetings = [
          {
            'id': 'meet1',
            'roomId': 'guitar-lessons-101',
            'hostId': 'host123',
            'hostName': 'Hendrix',
            'scheduledTime': DateTime.now().add(const Duration(hours: 2)),
            'invitees': [auth.currentUser?.email ?? ''],
            'color': '#E9A23B',
          },
          {
            'id': 'meet2',
            'roomId': 'acoustic-jam',
            'hostId': 'host456',
            'hostName': 'Slash',
            'scheduledTime': DateTime.now().add(const Duration(days: 1)),
            'invitees': [auth.currentUser?.email ?? ''],
            'color': '#10B981',
          }
        ];
      });
      return;
    }

    final email = auth.currentUser?.email.toLowerCase() ?? '';
    _meetingsSubscription?.cancel();
    _meetingsSubscription = _backend.meetings
        .watchMeetingsFor(uid: auth.currentUser?.uid ?? '', email: email)
        .listen((meetings) {
      if (mounted) {
        final list = meetings.where((data) {
          final ts = data['scheduledTime'];
          DateTime mDate;
          if (ts is DateTime) {
            mDate = ts;
          } else {
            return false;
          }
          // Only show upcoming meetings (including meetings starting in the last 10 minutes)
          return mDate
              .isAfter(DateTime.now().subtract(const Duration(minutes: 10)));
        }).toList();

        setState(() {
          _scheduledMeetings = list;
        });
      }
    }, onError: (e) {
      debugPrint("Error listening to scheduled meetings: $e");
    });
  }

  Future<void> _showScheduleMeetingDialog(AuthService auth) async {
    final roomIdController = TextEditingController(
        text: 'room-${Random().nextInt(900000) + 100000}');
    final inviteesController = EmailChipController();
    DateTime selectedDateTime = DateTime.now().add(const Duration(minutes: 30));
    String selectedColor = '#E9A23B';

    await showDialog(
      context: context,
      builder: (context) {
        return StatefulBuilder(
          builder: (context, setDialogState) {
            return AlertDialog(
              backgroundColor: AppColors.surface,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16)),
              title: const Text("Schedule a lesson",
                  style: TextStyle(
                      color: AppColors.textPrimary, fontWeight: FontWeight.bold)),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text("ROOM ID",
                        style: TextStyle(
                            color: AppColors.textMuted,
                            fontSize: 12,
                            fontWeight: FontWeight.bold)),
                    const SizedBox(height: 6),
                    TextField(
                      controller: roomIdController,
                      style: const TextStyle(color: AppColors.textPrimary),
                      decoration: _inputDecoration(Icons.meeting_room),
                    ),
                    const SizedBox(height: 16),
                    const Text("INVITE BY EMAIL",
                        style: TextStyle(
                            color: AppColors.textMuted,
                            fontSize: 12,
                            fontWeight: FontWeight.bold)),
                    const SizedBox(height: 6),
                    EmailChipInput(controller: inviteesController),
                    const SizedBox(height: 16),
                    const Text("DATE & TIME",
                        style: TextStyle(
                            color: AppColors.textMuted,
                            fontSize: 12,
                            fontWeight: FontWeight.bold)),
                    const SizedBox(height: 8),
                    InkWell(
                      onTap: () async {
                        final date = await showDatePicker(
                          context: context,
                          initialDate: selectedDateTime,
                          firstDate: DateTime.now(),
                          lastDate:
                              DateTime.now().add(const Duration(days: 365)),
                        );
                        if (date != null) {
                          final time = await showTimePicker(
                            context: context,
                            initialTime:
                                TimeOfDay.fromDateTime(selectedDateTime),
                          );
                          if (time != null) {
                            setDialogState(() {
                              selectedDateTime = DateTime(date.year, date.month,
                                  date.day, time.hour, time.minute);
                            });
                          }
                        }
                      },
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 16, vertical: 12),
                        decoration: BoxDecoration(
                          color: AppColors.surfaceRaised,
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text(
                              "${selectedDateTime.day.toString().padLeft(2, '0')}/${selectedDateTime.month.toString().padLeft(2, '0')}/${selectedDateTime.year} at ${selectedDateTime.hour.toString().padLeft(2, '0')}:${selectedDateTime.minute.toString().padLeft(2, '0')}",
                              style: const TextStyle(
                                  color: AppColors.textPrimary, fontSize: 13),
                            ),
                            const Icon(Icons.calendar_today,
                                color: AppColors.primaryText, size: 18),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 16),
                    const Text("SELECT COLOR CATEGORY",
                        style: TextStyle(
                            color: AppColors.textMuted,
                            fontSize: 12,
                            fontWeight: FontWeight.bold)),
                    const SizedBox(height: 8),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceAround,
                      children: [
                        '#8B5CF6', // Violet
                        '#10B981', // Emerald
                        '#E9A23B', // Amber
                        '#EF4444', // Crimson
                        '#6366F1', // Indigo
                      ].map((hexStr) {
                        final color =
                            Color(int.parse(hexStr.replaceAll('#', '0xFF')));
                        final isSelected = selectedColor == hexStr;
                        return InkWell(
                          onTap: () {
                            setDialogState(() {
                              selectedColor = hexStr;
                            });
                          },
                          child: Container(
                            width: 32,
                            height: 32,
                            decoration: BoxDecoration(
                              color: color,
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: isSelected
                                    ? AppColors.textPrimary
                                    : Colors.transparent,
                                width: 2.5,
                              ),
                              boxShadow: isSelected
                                  ? [
                                      BoxShadow(
                                        color: color.withOpacity(0.5),
                                        blurRadius: 8,
                                        spreadRadius: 2,
                                      )
                                    ]
                                  : null,
                            ),
                          ),
                        );
                      }).toList(),
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text("CANCEL",
                      style: TextStyle(color: AppColors.textMuted)),
                ),
                ElevatedButton(
                  style: ElevatedButton.styleFrom(
                      backgroundColor: AppColors.primary),
                  onPressed: () async {
                    final targetRoomId = roomIdController.text.trim();
                    if (targetRoomId.isEmpty) return;

                    if (!inviteesController.commitPending()) return;
                    final inviteesList = inviteesController.emails;

                    if (auth.isMockMode) {
                      setState(() {
                        _scheduledMeetings.add({
                          'id':
                              DateTime.now().millisecondsSinceEpoch.toString(),
                          'roomId': targetRoomId,
                          'hostId': auth.currentUser!.uid,
                          'hostName': auth.currentUser!.displayName,
                          'scheduledTime': selectedDateTime,
                          'invitees': inviteesList,
                          'color': selectedColor,
                        });
                      });
                    } else {
                      await _backend.meetings.scheduleMeeting({
                        'roomId': targetRoomId,
                        'hostId': auth.currentUser!.uid,
                        'hostName': auth.currentUser!.displayName,
                        'scheduledTime': selectedDateTime,
                        'invitees': inviteesList,
                        'color': selectedColor,
                      });
                    }
                    Navigator.pop(context);
                  },
                  child: const Text("SCHEDULE",
                      style: TextStyle(color: AppColors.onPrimary)),
                ),
              ],
            );
          },
        );
      },
    );
  }

  void _generateRandomRoomId() {
    final randomVal = Random().nextInt(900000) + 100000;
    setState(() {
      _roomController.text = 'room-$randomVal';
    });
  }

  void _copyInviteLink(String roomId) {
    final origin = Uri.base.origin;
    final link = "$origin/?room=$roomId";
    Clipboard.setData(ClipboardData(text: link));
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text("Invite link copied to clipboard: $link")),
    );
  }

  /// Whether the signed-in user hosts [roomId], judged from the room data
  /// this screen is watching (null data means unknown, so not host).
  bool _isHostOfRoom(String? roomId, AuthService auth) {
    final data = _firestoreRoomData;
    if (auth.isMockMode || data == null || roomId == null) return false;
    final dataRoomId = data['roomId'] ?? data['id'];
    return dataRoomId == roomId && data['hostId'] == auth.currentUser?.uid;
  }

  /// Host only: invite people by email into an existing room (also mid-call).
  /// Invited people skip the lobby, even when the room is invite-only.
  Future<void> _showInviteDialog(String roomId, AuthService auth) async {
    final rooms = _backend.rooms;
    final chips = EmailChipController();
    final myEmail = normalizeEmail(auth.currentUser?.email ?? '');
    bool saving = false;

    await showDialog(
      context: context,
      builder: (dialogContext) {
        return StreamBuilder<Map<String, dynamic>>(
          stream: rooms.watchRoom(roomId),
          builder: (context, snap) {
            final invited =
                List<String>.from(snap.data?['invitedEmails'] ?? const []);
            final inviteOnly = snap.data?['inviteOnly'] ?? false;
            chips.blocked = {
              for (final email in invited) email: "$email is already invited.",
              if (myEmail.isNotEmpty)
                myEmail: "That's your own address; you host this room.",
            };
            return StatefulBuilder(
              builder: (context, setDialogState) {
                Future<void> send() async {
                  if (!chips.commitPending()) return;
                  final fresh =
                      chips.emails.where((e) => !invited.contains(e)).toList();
                  if (fresh.isEmpty) {
                    chips.clear();
                    return;
                  }
                  setDialogState(() => saving = true);
                  try {
                    await rooms.inviteEmails(roomId, fresh);
                    chips.clear();
                    if (mounted) {
                      ScaffoldMessenger.of(this.context).showSnackBar(SnackBar(
                          content: Text(fresh.length == 1
                              ? "Invited ${fresh.first} to #$roomId."
                              : "Invited ${fresh.length} people to #$roomId.")));
                    }
                  } catch (e) {
                    debugPrint("Error inviting to $roomId: $e");
                    if (mounted) {
                      ScaffoldMessenger.of(this.context).showSnackBar(
                          const SnackBar(
                              content: Text(
                                  "Couldn't save the invites. Check your connection and try again.")));
                    }
                  } finally {
                    if (context.mounted) setDialogState(() => saving = false);
                  }
                }

                return AlertDialog(
                  backgroundColor: AppColors.surface,
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16)),
                  title: Text("Invite people to #$roomId",
                      style: const TextStyle(
                          color: AppColors.textPrimary, fontWeight: FontWeight.bold)),
                  content: SizedBox(
                    width: 440,
                    child: SingleChildScrollView(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            inviteOnly
                                ? "This room is invite-only. People you invite here can join right away; everyone else waits in the lobby for you."
                                : "People you invite here join right away, without waiting in the lobby.",
                            style: const TextStyle(
                                color: AppColors.textMuted, fontSize: 12),
                          ),
                          const SizedBox(height: 16),
                          EmailChipInput(controller: chips, autofocus: true),
                          const SizedBox(height: 20),
                          Text("INVITED (${invited.length})",
                              style: const TextStyle(
                                  color: AppColors.textMuted,
                                  fontSize: 12,
                                  fontWeight: FontWeight.bold)),
                          const SizedBox(height: 8),
                          if (invited.isEmpty)
                            const Text("Nobody invited yet.",
                                style: TextStyle(
                                    color: AppColors.textMuted, fontSize: 12))
                          else
                            Wrap(
                              spacing: 6,
                              runSpacing: 6,
                              children: [
                                for (final email in invited)
                                  InputChip(
                                    label: Text(email,
                                        style: const TextStyle(
                                            color: AppColors.textSecondary,
                                            fontSize: 12)),
                                    backgroundColor: AppColors.outline,
                                    deleteIconColor: AppColors.textMuted,
                                    deleteButtonTooltipMessage:
                                        "Cancel invite for $email",
                                    visualDensity: VisualDensity.compact,
                                    onDeleted: () => rooms
                                        .uninviteEmail(roomId, email)
                                        .catchError((e) => debugPrint(
                                            "Error removing invite: $e")),
                                  ),
                              ],
                            ),
                          const SizedBox(height: 12),
                          const Text(
                            "No email is sent. Share the room link so they can find it; cancelling an invite doesn't remove someone who already joined.",
                            style:
                                TextStyle(color: AppColors.textMuted, fontSize: 12),
                          ),
                        ],
                      ),
                    ),
                  ),
                  actions: [
                    TextButton.icon(
                      icon: const Icon(Icons.link,
                          size: 16, color: AppColors.textMuted),
                      label: const Text("Copy link",
                          style: TextStyle(color: AppColors.textMuted)),
                      onPressed: () => _copyInviteLink(roomId),
                    ),
                    TextButton(
                      onPressed: () => Navigator.pop(dialogContext),
                      child: const Text("Done",
                          style: TextStyle(color: AppColors.textMuted)),
                    ),
                    ElevatedButton(
                      style: ElevatedButton.styleFrom(
                          backgroundColor: AppColors.primary),
                      onPressed: saving ? null : send,
                      child: saving
                          ? const SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(
                                  strokeWidth: 2, color: AppColors.onPrimary))
                          : const Text("Invite",
                              style: TextStyle(color: AppColors.onPrimary)),
                    ),
                  ],
                );
              },
            );
          },
        );
      },
    );
    chips.dispose();
  }

  /// Host only: deletes a channel with its chat history, after confirming.
  Future<void> _confirmDeleteRoom(
      String roomId, AuthService auth, WebRTCService webrtc) async {
    final rooms = _backend.rooms;
    final myUid = auth.currentUser?.uid;
    final data = await rooms.getRoom(roomId);
    if (!mounted || data == null) return;
    if (data['hostId'] != myUid) return;

    final inCall = List<String>.from(data['activeCallParticipants'] ?? [])
      ..remove(myUid);
    if (inCall.isNotEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(
              "People are still in the call in #$roomId. End the call before deleting the channel.")));
      return;
    }

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: AppColors.surface,
        shape:
            RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Text("Delete #$roomId?",
            style: const TextStyle(
                color: AppColors.textPrimary, fontWeight: FontWeight.bold)),
        content: const Text(
          "This removes the channel and its chat history for everyone. It can't be undone.",
          style: TextStyle(color: AppColors.textSecondary),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child:
                const Text("Cancel", style: TextStyle(color: AppColors.textMuted)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
                backgroundColor: AppColors.danger),
            onPressed: () => Navigator.pop(context, true),
            child: const Text("Delete channel",
                style: TextStyle(color: AppColors.textPrimary)),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    try {
      if (webrtc.isJoined && webrtc.roomId == roomId) {
        await _leaveCall(webrtc, auth);
      }
      _roomSubscription?.cancel();
      _chatSubscription?.cancel();
      await rooms.deleteRoom(roomId);
      if (!mounted) return;
      setState(() {
        if (_viewingRoomId == roomId) {
          _viewingRoomId = null;
          _currentView = 'dashboard';
          _firestoreRoomData = null;
        }
        if (_roomController.text.trim() == roomId) _roomController.clear();
      });
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(content: Text("Deleted #$roomId.")));
    } catch (e) {
      debugPrint("Error deleting room $roomId: $e");
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text(
                "Couldn't delete the channel. Check your connection and try again.")));
      }
    }
  }

  /// Anyone: hides a channel from their own list (until they open it again).
  Future<void> _hideRoom(String roomId, AuthService auth) async {
    final uid = auth.currentUser?.uid;
    if (uid == null || auth.isMockMode) return;
    try {
      await _backend.users.setRoomHidden(uid, roomId, true);
    } catch (e) {
      debugPrint("Error hiding room $roomId: $e");
      return;
    }
    if (!mounted) return;
    setState(() {
      if (_viewingRoomId == roomId) {
        _viewingRoomId = null;
        _currentView = 'dashboard';
      }
    });
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
      content: Text("Hid #$roomId from your list."),
      action: SnackBarAction(
        label: "Undo",
        onPressed: () => _backend.users.setRoomHidden(uid, roomId, false),
      ),
    ));
  }

  /// Opening or joining a hidden channel brings it back to the list.
  void _unhideRoom(String roomId, AuthService auth) {
    final uid = auth.currentUser?.uid;
    if (uid == null || !_hiddenRooms.contains(roomId)) return;
    _backend.users
        .setRoomHidden(uid, roomId, false)
        .catchError((e) => debugPrint("Error showing room $roomId: $e"));
  }

  /// Channels [uid] hid, as a stream kept across rebuilds.
  Stream<Set<String>> _hiddenRoomsFor(String uid) {
    if (_hiddenRoomsStream == null || _hiddenRoomsUid != uid) {
      _hiddenRoomsUid = uid;
      _hiddenRoomsStream = _backend.users.watchHiddenRooms(uid);
    }
    return _hiddenRoomsStream!;
  }

  /// Host: invite / delete. Everyone else: hide. Not for DMs or mock mode.
  Widget _buildChannelMenu(AuthService auth, WebRTCService webrtc) {
    final roomId = _viewingRoomId;
    if (roomId == null || _isViewingDM || auth.isMockMode) {
      return const SizedBox.shrink();
    }
    final isHost = _isHostOfRoom(roomId, auth);
    return PopupMenuButton<String>(
      tooltip: "Channel options",
      icon: const Icon(Icons.more_vert, color: AppColors.textMuted),
      color: AppColors.surfaceRaised,
      onSelected: (value) {
        switch (value) {
          case 'invite':
            _showInviteDialog(roomId, auth);
          case 'delete':
            _confirmDeleteRoom(roomId, auth, webrtc);
          case 'hide':
            _hideRoom(roomId, auth);
        }
      },
      itemBuilder: (context) => [
        if (isHost)
          const PopupMenuItem(
            value: 'invite',
            child: ListTile(
              leading: Icon(Icons.person_add_alt_1, color: AppColors.textSecondary),
              title: Text("Invite people",
                  style: TextStyle(color: AppColors.textPrimary)),
            ),
          ),
        const PopupMenuItem(
          value: 'hide',
          child: ListTile(
            leading: Icon(Icons.visibility_off, color: AppColors.textSecondary),
            title: Text("Hide from my list",
                style: TextStyle(color: AppColors.textPrimary)),
          ),
        ),
        if (isHost)
          const PopupMenuItem(
            value: 'delete',
            child: ListTile(
              leading: Icon(Icons.delete_outline, color: AppColors.danger),
              title: Text("Delete channel",
                  style: TextStyle(color: AppColors.dangerText)),
            ),
          ),
      ],
    );
  }

  void _exportToGoogleCalendar(Map<String, dynamic> meeting) async {
    final roomId = meeting['roomId'] ?? '';
    final title = Uri.encodeComponent("Guitar Class - Room: $roomId");

    final ts = meeting['scheduledTime'];
    DateTime startDateTime;
    if (ts is DateTime) {
      startDateTime = ts;
    } else {
      startDateTime = DateTime.now();
    }

    final endDateTime = startDateTime.add(const Duration(minutes: 40));

    String formatUtc(DateTime dt) {
      final utc = dt.toUtc();
      return "${utc.year}${utc.month.toString().padLeft(2, '0')}${utc.day.toString().padLeft(2, '0')}T${utc.hour.toString().padLeft(2, '0')}${utc.minute.toString().padLeft(2, '0')}${utc.second.toString().padLeft(2, '0')}Z";
    }

    final datesStr = "${formatUtc(startDateTime)}/${formatUtc(endDateTime)}";

    final origin = Uri.base.origin;
    final joinLink = "$origin/?room=$roomId";
    final description = Uri.encodeComponent(
        "Please join the online guitar class using the following link:\n$joinLink\n\nEnjoy the class!");

    final location = Uri.encodeComponent(joinLink);
    final invitees = List<String>.from(meeting['invitees'] ?? []);
    final guestsStr = invitees.isNotEmpty
        ? "&add=${Uri.encodeComponent(invitees.join(','))}"
        : "";

    final urlStr =
        "https://calendar.google.com/calendar/render?action=TEMPLATE&text=$title&dates=$datesStr&details=$description&location=$location$guestsStr";

    final uri = Uri.parse(urlStr);
    try {
      if (await canLaunchUrl(uri)) {
        await launchUrl(uri, mode: LaunchMode.externalApplication);
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text("Could not launch Google Calendar")),
        );
      }
    } catch (e) {
      debugPrint("Error exporting to Google Calendar: $e");
    }
  }

  // Lobby & Connection Logic
  Future<void> _handleJoinCall(AuthService auth, WebRTCService webrtc) async {
    final roomId = _roomController.text.trim();
    final username = _usernameController.text.trim();
    final wsUrl = _wsUrlController.text.trim();
    final token = await auth.getIdToken();

    if (roomId.isEmpty || username.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text("Please fill in Room and Display Name.")),
      );
      return;
    }

    if (!_inviteEmails.commitPending()) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(_inviteEmails.error ?? 'Check the invite emails.')),
      );
      return;
    }

    setState(() {
      _isConnecting = true;
      _isRejected = false;
    });

    if (auth.isMockMode) {
      // Mock bypass: connect directly to WebSocket
      final joinError = await webrtc.connect(
        wsUrl,
        roomId,
        token,
        username,
        callType: _selectedCallType,
        maxParticipants: _maxParticipants,
        timeLimitMinutes: _timeLimitMinutes,
      );
      if (joinError != null) {
        if (mounted) setState(() => _isConnecting = false);
        _showJoinError(joinError, () => _handleJoinCall(auth, webrtc));
        return;
      }
      _startSessionCountdown(_timeLimitMinutes * 60);
      _onJoinedRoom(roomId, true);

      // Update mock activeCallParticipants
      final idx = _mockRooms.indexWhere((r) => r['roomId'] == roomId);
      if (idx != -1) {
        final activeList = List<String>.from(_mockRooms[idx]['activeCallParticipants'] ?? []);
        if (!activeList.contains(auth.currentUser?.uid ?? 'mockUser')) {
          activeList.add(auth.currentUser?.uid ?? 'mockUser');
          setState(() {
            _mockRooms[idx]['activeCallParticipants'] = activeList;
          });
        }
      }

      setState(() {
        _isConnecting = false;
      });
      return;
    }

    _unhideRoom(roomId, auth);

    // Live Firebase Lobby / Access controls
    try {
      final rooms = _backend.rooms;
      final roomData = await rooms.getRoom(roomId);

      final myUid = auth.currentUser!.uid;
      final myEmail = auth.currentUser!.email;

      if (roomData == null) {
        // 1. Current user is Host. Create the room document.
        final List<String> invitedList = _inviteEmails.emails;

        final String generatedKey = ChatEncryptor.generateRandomKey();
        _roomSecretKey = generatedKey;

        await rooms.createRoom(roomId, {
          'roomId': roomId,
          'name': roomId,
          'hostId': myUid,
          'callType': _selectedCallType,
          'invitedEmails': invitedList,
          'allowedUserIds': [myUid],
          'pendingRequests': [],
          'maxParticipants': _selectedCallType == 'p2p' ? 2 : _maxParticipants,
          'timeLimitMinutes':
              _selectedCallType == 'p2p' ? 120 : _timeLimitMinutes,
          'inviteOnly': _inviteOnly,
        });

        await rooms.saveRoomKey(roomId, generatedKey);

        // Host connects immediately
        await _connectWebSocketSignaling(
            webrtc, wsUrl, roomId, token, username, _selectedCallType);
      } else {
        // 2. Current user is a Guest.
        final data = roomData;
        _selectedCallType = data['callType'] ?? 'sfu';
        final hostId = data['hostId'];
        final invitedEmails = List<String>.from(data['invitedEmails'] ?? []);
        final allowedUserIds = List<String>.from(data['allowedUserIds'] ?? []);
        final bool inviteOnly = data['inviteOnly'] ?? false;

        // If the room is invite-only, block guests who are not on the invited list
        if (inviteOnly &&
            myUid != hostId &&
            !allowedUserIds.contains(myUid) &&
            !invitedEmails.contains(myEmail.toLowerCase())) {
          setState(() {
            _isConnecting = false;
          });
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
                content: Text(
                    "This room is invite-only, and you are not on the guest list.")),
          );
          return;
        }

        if (myUid == hostId ||
            allowedUserIds.contains(myUid) ||
            invitedEmails.contains(myEmail.toLowerCase())) {
          // Self-healing: If current user is host but keys are missing, generate and write keys
          if (myUid == hostId) {
            if (await rooms.getRoomKey(roomId) == null) {
              final String generatedKey = ChatEncryptor.generateRandomKey();
              _roomSecretKey = generatedKey;
              await rooms.saveRoomKey(roomId, generatedKey);
            }
          }

          // Invited or already allowed -> Add to allowed if not there, and connect
          if (!allowedUserIds.contains(myUid)) {
            await rooms.addAllowedUser(roomId, myUid);
          }
          await _connectWebSocketSignaling(
              webrtc, wsUrl, roomId, token, username, _selectedCallType);
        } else {
          // Not invited -> Enter Lobby
          setState(() {
            _isWaitingForApproval = true;
          });

          // Write join request to pendingRequests
          await rooms.addJoinRequest(roomId, {
            'uid': myUid,
            'displayName': username,
            'email': myEmail,
          });

          // Listen to room updates
          _lobbySubscription =
              rooms.watchRoom(roomId).listen((updatedData) async {
            final updatedAllowed =
                List<String>.from(updatedData['allowedUserIds'] ?? []);
            final updatedPending =
                List<dynamic>.from(updatedData['pendingRequests'] ?? []);

            // Check if allowed
            if (updatedAllowed.contains(myUid)) {
              _lobbySubscription?.cancel();
              setState(() {
                _isWaitingForApproval = false;
                _isConnecting = false;
              });
              await _connectWebSocketSignaling(
                  webrtc, wsUrl, roomId, token, username, _selectedCallType);
            } else {
              // Check if rejected (removed from pending but not in allowed)
              final stillPending =
                  updatedPending.any((req) => req['uid'] == myUid);
              if (!stillPending && !updatedAllowed.contains(myUid)) {
                _lobbySubscription?.cancel();
                setState(() {
                  _isWaitingForApproval = false;
                  _isRejected = true;
                  _isConnecting = false;
                });
              }
            }
          });
        }
      }

      // Keep snapshot listener for the Host/Guests to handle pending lists
      _listenToRoomState(roomId);
    } catch (e) {
      debugPrint("Lobby configuration failed: $e");
      setState(() {
        _isConnecting = false;
        _isWaitingForApproval = false;
      });
    }
  }

  /// Tells the user a join failed, with a way to try again.
  void _showJoinError(String message, VoidCallback retry) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(message),
      duration: const Duration(seconds: 8),
      action: SnackBarAction(label: "Retry", onPressed: retry),
    ));
  }

  // Connects WebSocket once Lobby check clears
  Future<void> _connectWebSocketSignaling(
    WebRTCService webrtc,
    String wsUrl,
    String roomId,
    String token,
    String username,
    String callType,
  ) async {
    final auth = Provider.of<AuthService>(context, listen: false);
    if (!auth.isMockMode && _roomSecretKey == null) {
      try {
        final key = await _backend.rooms.getRoomKey(roomId);
        if (key != null) {
          _roomSecretKey = key;
        }
      } catch (e) {
        debugPrint("Error fetching room secret key: $e");
      }
    } else if (auth.isMockMode) {
      _roomSecretKey = ChatEncryptor.deriveKeyFromRoomId(roomId);
    }

    final joinError = await webrtc.connect(
      wsUrl,
      roomId,
      token,
      username,
      callType: callType,
      maxParticipants: _maxParticipants,
      timeLimitMinutes: _timeLimitMinutes,
    );
    // Only show the call as live (to us and to the room) once the server
    // has accepted the join.
    if (joinError != null) {
      if (mounted) setState(() => _isConnecting = false);
      _showJoinError(
          joinError,
          () => _connectWebSocketSignaling(
              webrtc, wsUrl, roomId, token, username, callType));
      return;
    }
    _startSessionCountdown(_timeLimitMinutes * 60);
    _onJoinedRoom(roomId, false);

    // Update activeCallParticipants in Firestore and leave start message
    try {
      await _backend.rooms
          .addActiveCallParticipant(roomId, auth.currentUser!.uid);
      await _sendSystemCallMessage(roomId, auth);
    } catch (e) {
      debugPrint("Error updating call presence on join: $e");
    }

    setState(() {
      _isConnecting = false;
    });
  }

  // Listen to Room snapshot for Lobby dashboard (Host list requests)
  void _listenToRoomState(String roomId) {
    _roomSubscription?.cancel();
    _roomSubscription = _backend.rooms.watchRoom(roomId).listen((roomData) {
      if (mounted) {
        final prevShowHistory =
            _firestoreRoomData?['showHistoryToGuests'] ?? true;
        setState(() {
          _firestoreRoomData = roomData;
        });

        // Re-setup guest messages subscription if showHistoryToGuests updates
        final auth =
            Provider.of<AuthService>(context, listen: false);
        final isHost = _firestoreRoomData?['hostId'] == auth.currentUser?.uid;
        if (!isHost) {
          final newShowHistory =
              _firestoreRoomData?['showHistoryToGuests'] ?? true;
          if (newShowHistory != prevShowHistory) {
            _setupChatSubscription(roomId, newShowHistory);
          }
        }

        // Handle remote screen share signal
        final screenShareData =
            _firestoreRoomData?['screenShare'] as Map<String, dynamic>?;
        final newSharerUid =
            (screenShareData?['active'] == true)
                ? screenShareData!['sharerUid'] as String?
                : null;
        if (newSharerUid != _firestoreScreenSharerUid) {
          final webrtc =
              Provider.of<WebRTCService>(context, listen: false);
          // Someone stopped sharing — remove their screen tile
          if (_firestoreScreenSharerUid != null &&
              _firestoreScreenSharerUid != auth.currentUser?.uid) {
            webrtc.removeScreenParticipant(_firestoreScreenSharerUid!);
          }
          setState(() {
            _firestoreScreenSharerUid = newSharerUid;
          });
        }
      }
    });
  }

  // Host Action: Accept Entry request
  Future<void> _acceptParticipant(
      String uid, String displayName, String email) async {
    if (_firestoreRoomData == null) return;
    final roomId = _firestoreRoomData!['roomId'];

    await _backend.rooms.acceptJoinRequest(roomId, uid, {
      'uid': uid,
      'displayName': displayName,
      'email': email,
    });
  }

  // Host Action: Deny Entry request
  Future<void> _denyParticipant(
      String uid, String displayName, String email) async {
    if (_firestoreRoomData == null) return;
    final roomId = _firestoreRoomData!['roomId'];

    await _backend.rooms.removeJoinRequest(roomId, {
      'uid': uid,
      'displayName': displayName,
      'email': email,
    });
  }

  // Start Call Countdown Timer
  void _startSessionCountdown(int seconds) {
    _sessionCountdownTimer?.cancel();
    _secondsRemaining = seconds;
    _sessionCountdownTimer =
        Timer.periodic(const Duration(seconds: 1), (timer) {
      if (_secondsRemaining <= 0) {
        _sessionCountdownTimer?.cancel();
      } else {
        if (mounted) {
          setState(() {
            _secondsRemaining--;
          });
          if (_secondsRemaining == 300) {
            ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
                content: Text("5 minutes left in this lesson.")));
          }
        }
      }
    });
  }

  /// Time left in the lesson: neutral until the last 5 minutes, then amber,
  /// then red for the final minute.
  Widget _buildCountdownChip() {
    final int s = _secondsRemaining;
    final Color fg = s <= 60
        ? AppColors.dangerText
        : s <= 300
            ? AppColors.warningText
            : AppColors.textSecondary;
    final Color tint = s <= 60
        ? AppColors.danger
        : s <= 300
            ? AppColors.warning
            : AppColors.outline;
    return Semantics(
      label: "${_formatDuration(s)} left in this lesson",
      excludeSemantics: true,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: s <= 300 ? tint.withOpacity(0.14) : AppColors.surfaceRaised,
          borderRadius: BorderRadius.circular(AppRadius.sm),
          border: Border.all(color: s <= 300 ? tint.withOpacity(0.45) : tint),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.timer_outlined, size: 16, color: fg),
            const SizedBox(width: 6),
            Text(
              "${_formatDuration(s)} left",
              style: TextStyle(
                color: fg,
                fontSize: 13,
                fontWeight: FontWeight.w600,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ],
        ),
      ),
    );
  }

  String _formatDuration(int totalSeconds) {
    final int minutes = totalSeconds ~/ 60;
    final int seconds = totalSeconds % 60;
    return '${minutes.toString().padLeft(2, '0')}:${seconds.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final authService = Provider.of<AuthService>(context);
    final webrtcService = Provider.of<WebRTCService>(context);

    if (_usernameController.text.isEmpty && authService.currentUser != null) {
      _usernameController.text = authService.currentUser!.displayName;
    }

    final double screenWidth = MediaQuery.of(context).size.width;
    final bool isWide = screenWidth >= Breakpoints.wide;

    if (isWide) {
      return Scaffold(
        backgroundColor: AppColors.background,
        body: Row(
          children: [
            SizedBox(
              width: 250,
              child: _buildSidebar(context, authService, webrtcService,
                  isDrawer: false),
            ),
            const VerticalDivider(width: 1, color: AppColors.outline),
            Expanded(
              child: Scaffold(
                backgroundColor: Colors.transparent,
                // No top bar on wide screens: each view has its own header,
                // and notifications + account sit in the sidebar footer.
                body: _buildMainContent(authService, webrtcService),
              ),
            ),
          ],
        ),
      );
    } else {
      return Scaffold(
        backgroundColor: AppColors.background,
        drawer: Drawer(
          child: _buildSidebar(context, authService, webrtcService,
              isDrawer: true),
        ),
        appBar: _buildAppBar(authService, webrtcService, showHeaderBrand: true),
        body: _buildMainContent(authService, webrtcService),
      );
    }
  }

  // App Bar
  AppBar _buildAppBar(AuthService auth, WebRTCService webrtc,
      {required bool showHeaderBrand}) {
    return AppBar(
      backgroundColor: AppColors.surface,
      elevation: 0,
      title: Row(
        children: [
          if (showHeaderBrand) ...[
            const ChordChatWordmark(markSize: 30, fontSize: 17),
          ] else if (_currentView == 'dashboard')
            // A channel shows its own name in its header, so the top bar
            // only names Home.
            const Text(
              "Home",
              style: const TextStyle(
                fontWeight: FontWeight.bold,
                color: AppColors.textPrimary,
                fontSize: 16,
              ),
            ),
        ],
      ),
      actions: [
        if (auth.isAuthenticated)
          IconButton(
            icon: const Icon(Icons.notifications_outlined, color: AppColors.textSecondary),
            tooltip: "Notifications",
            onPressed: () => _openNotificationsPanel(context, auth),
          ),
        if (auth.isAuthenticated)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: PopupMenuButton<String>(
              offset: const Offset(0, 50),
              color: AppColors.surfaceRaised,
              onSelected: (value) => _onAccountMenu(value, auth, webrtc),
              child: Chip(
                backgroundColor: AppColors.surfaceRaised,
                avatar: CircleAvatar(
                  backgroundColor: AppColors.primary,
                  child: Text(
                    auth.currentUser!.displayName.isNotEmpty
                        ? auth.currentUser!.displayName
                            .substring(0, 1)
                            .toUpperCase()
                        : "?",
                    style: const TextStyle(color: AppColors.onPrimary, fontSize: 12),
                  ),
                ),
                label: Text(
                  auth.currentUser!.displayName,
                  style: const TextStyle(color: AppColors.textPrimary),
                ),
              ),
              itemBuilder: (context) => _accountMenuItems(),
            ),
          ),
      ],
    );
  }

  Future<void> _onAccountMenu(
      String value, AuthService auth, WebRTCService webrtc) async {
    if (value == 'logout') {
      _roomSubscription?.cancel();
      _lobbySubscription?.cancel();
      await _leaveCall(webrtc, auth);
      await auth.signOut();
    } else if (value == 'delete_account') {
      final confirm = await _showDeleteAccountConfirmation();
      if (confirm == true) {
        _roomSubscription?.cancel();
        _lobbySubscription?.cancel();
        await webrtc.leave();
        final deleted = await auth.deleteAccount();
        if (deleted && mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
                content:
                    Text("Your account and its data were deleted.")),
          );
        }
      }
    }
  }

  List<PopupMenuEntry<String>> _accountMenuItems() => [
      const PopupMenuItem<String>(
        value: 'logout',
        child: Row(
          children: [
            Icon(Icons.logout, color: AppColors.textSecondary, size: 18),
            SizedBox(width: 8),
            Text("Sign out", style: TextStyle(color: AppColors.textPrimary)),
          ],
        ),
      ),
      const PopupMenuItem<String>(
        value: 'delete_account',
        child: Row(
          children: [
            Icon(Icons.delete_forever,
                color: AppColors.danger, size: 18),
            SizedBox(width: 8),
            Text("Delete account",
                style: TextStyle(color: AppColors.dangerText)),
          ],
        ),
      ),
      ];

  Future<bool?> _showDeleteAccountConfirmation() {
    return showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: AppColors.surfaceRaised,
        title: const Text("Delete Account (LGPD)",
            style: TextStyle(color: AppColors.textPrimary)),
        content: const Text(
          "Under LGPD Article 18, this action will permanently erase your auth profile and Firestore files. This is irreversible. Do you want to proceed?",
          style: TextStyle(color: AppColors.textSecondary),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text("Cancel", style: TextStyle(color: Colors.grey)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: AppColors.danger),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text("Permanently Erase"),
          ),
        ],
      ),
    );
  }

  Future<void> _showCreateChannelDialog(AuthService auth) async {
    final controller = TextEditingController();
    await showDialog(
      context: context,
      builder: (context) {
        return AlertDialog(
          backgroundColor: AppColors.surface,
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          title: const Text("Create a Channel",
              style:
                  TextStyle(color: AppColors.textPrimary, fontWeight: FontWeight.bold)),
          content: TextField(
            controller: controller,
            style: const TextStyle(color: AppColors.textPrimary),
            decoration: InputDecoration(
              labelText: "Channel ID",
              labelStyle: const TextStyle(color: AppColors.textMuted),
              prefixIcon: const Icon(Icons.tag, color: AppColors.primaryText),
              filled: true,
              fillColor: AppColors.surfaceRaised,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide.none,
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child:
                  const Text("CANCEL", style: TextStyle(color: AppColors.textMuted)),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.primary),
              onPressed: () {
                final channelId = controller.text.trim();
                if (channelId.isNotEmpty) {
                  _selectRoom(channelId, auth);
                  Navigator.pop(context);
                }
              },
              child:
                  const Text("CREATE", style: TextStyle(color: AppColors.onPrimary)),
            ),
          ],
        );
      },
    );
  }

  String _dmRoomId(String uid1, String uid2) {
    final sorted = [uid1, uid2]..sort();
    return 'dm_${sorted[0]}_${sorted[1]}';
  }

  Future<void> _selectRoom(String roomId, AuthService auth) async {
    setState(() {
      _viewingRoomId = roomId;
      _roomController.text = roomId;
      _currentView = 'room';
      _firestoreRoomData = null; // Clear old room data
      _roomSecretKey = null; // Clear old key
    });

    if (auth.isMockMode) {
      _roomSecretKey = ChatEncryptor.deriveKeyFromRoomId(roomId);
      _setupChatSubscription(roomId, true);
      return;
    }
    _unhideRoom(roomId, auth);

    try {
      final rooms = _backend.rooms;
      final data = await rooms.getRoom(roomId);
      if (data != null) {
        final myUid = auth.currentUser!.uid;
        final myEmail = auth.currentUser!.email;
        final hostId = data['hostId'];
        final invitedEmails = List<String>.from(data['invitedEmails'] ?? []);
        final allowedUserIds = List<String>.from(data['allowedUserIds'] ?? []);
        final bool inviteOnly = data['inviteOnly'] ?? false;

        if (myUid == hostId ||
            allowedUserIds.contains(myUid) ||
            !inviteOnly ||
            invitedEmails.contains(myEmail.toLowerCase())) {
          // Authorized: add to allowed list if not present
          if (!allowedUserIds.contains(myUid)) {
            await rooms.addAllowedUser(roomId, myUid);
          }
          // Fetch secret key
          final key = await rooms.getRoomKey(roomId);
          if (key != null) {
            _roomSecretKey = key;
          }
          _listenToRoomState(roomId);
          _setupChatSubscription(roomId, true);
          _markRoomRead(roomId, auth);
        } else {
          // Not authorized yet: listen to room state to see if they get allowed later
          _listenToRoomState(roomId);
        }
      } else {
        // Room doesn't exist yet: we will subscribe to it (empty chat)
        _setupChatSubscription(roomId, true);
        _markRoomRead(roomId, auth);
      }
    } catch (e) {
      debugPrint("Error selecting room: $e");
    }
  }

  Future<void> _showNewDMDialog(AuthService auth) async {
    final searchController = TextEditingController();
    List<Map<String, dynamic>> searchResults = [];
    bool isSearching = false;

    await showDialog(
      context: context,
      builder: (context) {
        return StatefulBuilder(
          builder: (context, setDialogState) {
            Future<void> search(String query) async {
              if (query.length < 2) {
                setDialogState(() => searchResults = []);
                return;
              }
              setDialogState(() => isSearching = true);
              final myUid = auth.currentUser!.uid;

              if (auth.isMockMode) {
                final q = query.toLowerCase();
                setDialogState(() {
                  searchResults = _allMockUsers
                      .where((u) =>
                          u['uid'] != myUid &&
                          ((u['displayName'] ?? '').toLowerCase().contains(q) ||
                              (u['email'] ?? '').toLowerCase().contains(q)))
                      .map((u) => Map<String, dynamic>.from(u))
                      .toList();
                  isSearching = false;
                });
                return;
              }

              try {
                final found = await _backend.users.searchUsers(query);

                final seen = <String>{};
                final combined = found
                    .where((u) =>
                        u['uid'] != myUid &&
                        seen.add(u['uid'] as String? ?? ''))
                    .toList();

                setDialogState(() {
                  searchResults = combined;
                  isSearching = false;
                });
              } catch (e) {
                debugPrint("DM user search error: $e");
                setDialogState(() => isSearching = false);
              }
            }

            return AlertDialog(
              backgroundColor: AppColors.surface,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16)),
              title: const Text(
                "New Direct Message",
                style: TextStyle(
                    color: AppColors.textPrimary,
                    fontWeight: FontWeight.bold,
                    fontSize: 16),
              ),
              content: SizedBox(
                width: 360,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    TextField(
                      controller: searchController,
                      autofocus: true,
                      style: const TextStyle(color: AppColors.textPrimary),
                      decoration: InputDecoration(
                        hintText: "Search by name or email...",
                        hintStyle: const TextStyle(color: AppColors.textMuted),
                        prefixIcon:
                            const Icon(Icons.search, color: AppColors.primaryText),
                        suffixIcon: isSearching
                            ? const Padding(
                                padding: EdgeInsets.all(12),
                                child: SizedBox(
                                  width: 16,
                                  height: 16,
                                  child: CircularProgressIndicator(
                                      strokeWidth: 2, color: AppColors.primary),
                                ),
                              )
                            : null,
                        filled: true,
                        fillColor: AppColors.surfaceRaised,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: BorderSide.none,
                        ),
                        focusedBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: const BorderSide(
                              color: AppColors.primary, width: 1.5),
                        ),
                      ),
                      onChanged: (v) => search(v.trim()),
                    ),
                    if (searchResults.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      ...searchResults.map((user) {
                        final name = (user['displayName'] ?? '') as String;
                        final email = (user['email'] ?? '') as String;
                        return ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: CircleAvatar(
                            backgroundColor: AppColors.primary,
                            radius: 18,
                            child: Text(
                              name.isNotEmpty ? name[0].toUpperCase() : '?',
                              style: const TextStyle(
                                  color: AppColors.onPrimary,
                                  fontWeight: FontWeight.bold),
                            ),
                          ),
                          title: Text(name,
                              style: const TextStyle(
                                  color: AppColors.textPrimary,
                                  fontWeight: FontWeight.w600)),
                          subtitle: Text(email,
                              style: const TextStyle(
                                  color: AppColors.textMuted, fontSize: 12)),
                          onTap: () async {
                            Navigator.pop(context);
                            await _findOrCreateDM(user, auth);
                          },
                        );
                      }),
                    ] else if (searchController.text.length >= 2 &&
                        !isSearching) ...[
                      const SizedBox(height: 20),
                      const Text(
                        "No users found",
                        style: TextStyle(color: AppColors.textMuted, fontSize: 13),
                      ),
                    ],
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text("Cancel",
                      style: TextStyle(color: AppColors.textMuted)),
                ),
              ],
            );
          },
        );
      },
    );
  }

  Future<void> _findOrCreateDM(
      Map<String, dynamic> targetUser, AuthService auth) async {
    final myUid = auth.currentUser!.uid;
    final theirUid = targetUser['uid'] as String? ?? '';
    final theirName = targetUser['displayName'] as String? ?? 'Unknown';
    final roomId = _dmRoomId(myUid, theirUid);

    setState(() {
      _isViewingDM = true;
      _dmPartnerName = theirName;
    });

    if (auth.isMockMode) {
      if (!_mockDMs.any((dm) => dm['roomId'] == roomId)) {
        setState(() {
          _mockDMs.add({
            'roomId': roomId,
            'type': 'dm',
            'participantIds': [myUid, theirUid],
            'participantNames': {
              myUid: auth.currentUser!.displayName,
              theirUid: theirName,
            },
            'allowedUserIds': [myUid, theirUid],
          });
        });
      }
      _selectRoom(roomId, auth);
      return;
    }

    try {
      final rooms = _backend.rooms;

      if (await rooms.getRoom(roomId) == null) {
        final key = ChatEncryptor.generateRandomKey();
        await rooms.createRoom(roomId, {
          'roomId': roomId,
          'type': 'dm',
          'hostId': myUid,
          'participantIds': [myUid, theirUid],
          'participantNames': {
            myUid: auth.currentUser!.displayName,
            theirUid: theirName,
          },
          'allowedUserIds': [myUid, theirUid],
          'pendingRequests': [],
          'invitedEmails': [],
          'maxParticipants': 2,
          'callType': 'p2p',
          'timeLimitMinutes': 120,
          'inviteOnly': true,
        });
        await rooms.saveRoomKey(roomId, key);
      }
    } catch (e) {
      debugPrint("Error creating DM room: $e");
    }

    _selectRoom(roomId, auth);
  }

  Future<void> _markRoomRead(String roomId, AuthService auth) async {
    if (auth.isMockMode) return;
    final uid = auth.currentUser?.uid;
    if (uid == null) return;
    _lastReadAtCache[roomId] = DateTime.now();
    await _backend.users.markRoomRead(uid, roomId);
  }

  Stream<int> _roomUnreadStream(String roomId, String uid) {
    return _backend.users.watchLastReadAt(uid, roomId).asyncExpand(
        (lastReadAt) => _backend.chat
            .watchCountSince(roomId, lastReadAt ?? DateTime(2000)));
  }

  Future<void> _startScreenShare(
      WebRTCService webrtc, AuthService auth) async {
    if (auth.isMockMode) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
            content:
                Text('Screen share not available in local dev mode')),
      );
      return;
    }
    await webrtc.startScreenShare();
    if (webrtc.isScreenSharing && _viewingRoomId != null) {
      await _backend.rooms
          .setScreenSharer(_viewingRoomId!, auth.currentUser!.uid);
    }
  }

  Future<void> _stopScreenShare(
      WebRTCService webrtc, AuthService auth) async {
    await webrtc.stopScreenShare();
    if (_viewingRoomId != null && !auth.isMockMode) {
      await _backend.rooms.clearScreenSharer(_viewingRoomId!);
    }
    setState(() {
      _firestoreScreenSharerUid = null;
    });
  }

  Widget _unreadBadge(int count) => Container(
        padding: const EdgeInsets.all(4),
        constraints: const BoxConstraints(minWidth: 18, minHeight: 18),
        decoration: const BoxDecoration(
          color: AppColors.primary,
          shape: BoxShape.circle,
        ),
        child: Text(
          '$count',
          textAlign: TextAlign.center,
          style: const TextStyle(
            color: AppColors.onPrimary,
            fontSize: 12,
            fontWeight: FontWeight.bold,
          ),
        ),
      );

  List<String> _parseMentionNames(String text) {
    return RegExp(r'@(\w+)')
        .allMatches(text)
        .map((m) => m.group(1)!.toLowerCase())
        .toList();
  }

  /// Empty state: what this space is for and, where there is one, the next
  /// thing to do.
  Widget _emptyState({
    required IconData icon,
    required String title,
    required String message,
    Widget? action,
  }) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 36, color: AppColors.primaryText),
            const SizedBox(height: 12),
            Text(title,
                textAlign: TextAlign.center,
                style: const TextStyle(
                    color: AppColors.textPrimary,
                    fontSize: 16,
                    fontWeight: FontWeight.w600)),
            const SizedBox(height: 6),
            Text(message,
                textAlign: TextAlign.center,
                style: const TextStyle(
                    color: AppColors.textSecondary, fontSize: 14)),
            if (action != null) ...[
              const SizedBox(height: 16),
              action,
            ],
          ],
        ),
      ),
    );
  }

  void _openNotificationsPanel(BuildContext context, AuthService auth) {
    showDialog(
      context: context,
      builder: (context) => Dialog(
        backgroundColor: AppColors.surface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        child: SizedBox(
          width: 380,
          height: 480,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 16, 8, 16),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Text(
                      "Notifications",
                      style: TextStyle(
                          color: AppColors.textPrimary,
                          fontWeight: FontWeight.bold,
                          fontSize: 16),
                    ),
                    IconButton(
                      icon: const Icon(Icons.close,
                          color: AppColors.textMuted, size: 20),
                      onPressed: () => Navigator.pop(context),
                    ),
                  ],
                ),
              ),
              const Divider(color: AppColors.outline, height: 1),
              Expanded(
                child: auth.isMockMode
                    ? _emptyState(
                        icon: Icons.notifications_none,
                        title: "You're all caught up",
                        message: "Channels with unread messages show up here.",
                      )
                    : _buildLiveNotificationsList(context, auth),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildLiveNotificationsList(BuildContext context, AuthService auth) {
    final uid = auth.currentUser?.uid ?? '';
    return StreamBuilder<List<Map<String, dynamic>>>(
      stream: _roomsStream,
      builder: (context, snap) {
        if (!snap.hasData) {
          return const Center(
            child: CircularProgressIndicator(color: AppColors.primary),
          );
        }

        final rooms = snap.data!.where((r) {
          final isHost = r['hostId'] == uid;
          final isAllowed =
              (r['allowedUserIds'] as List?)?.contains(uid) ?? false;
          return isHost || isAllowed;
        }).toList();

        if (rooms.isEmpty) {
          return const Center(
            child: Text(
              "No rooms available",
              style: TextStyle(color: AppColors.textMuted, fontSize: 13),
            ),
          );
        }

        return ListView.builder(
          padding: const EdgeInsets.symmetric(vertical: 8),
          itemCount: rooms.length,
          itemBuilder: (context, index) {
            final room = rooms[index];
            final roomId = room['roomId'] as String? ?? '';
            final isDm = room['type'] == 'dm';

            return StreamBuilder<int>(
              stream: _roomUnreadStream(roomId, uid),
              builder: (context, countSnap) {
                final count = countSnap.data ?? 0;
                if (count == 0) return const SizedBox.shrink();

                String title;
                if (isDm) {
                  final names =
                      Map<String, dynamic>.from(room['participantNames'] ?? {})
                        ..remove(uid);
                  title = names.values.isNotEmpty
                      ? names.values.first.toString()
                      : roomId;
                } else {
                  title = '#$roomId';
                }

                return ListTile(
                  leading: isDm
                      ? CircleAvatar(
                          backgroundColor: AppColors.primary,
                          radius: 16,
                          child: Text(
                            title.isNotEmpty ? title[0].toUpperCase() : '?',
                            style: const TextStyle(
                                color: AppColors.onPrimary, fontSize: 12),
                          ),
                        )
                      : const Icon(Icons.tag, color: AppColors.primaryText),
                  title: Text(
                    title,
                    style: const TextStyle(
                        color: AppColors.textPrimary,
                        fontWeight: FontWeight.w600,
                        fontSize: 14),
                  ),
                  trailing: _unreadBadge(count),
                  onTap: () {
                    Navigator.pop(context);
                    if (isDm) {
                      final names = Map<String, dynamic>.from(
                          room['participantNames'] ?? {})
                        ..remove(uid);
                      setState(() {
                        _isViewingDM = true;
                        _dmPartnerName = names.values.isNotEmpty
                            ? names.values.first.toString()
                            : null;
                      });
                    } else {
                      setState(() {
                        _isViewingDM = false;
                        _dmPartnerName = null;
                      });
                    }
                    _selectRoom(roomId, auth);
                  },
                );
              },
            );
          },
        );
      },
    );
  }

  Widget _buildSidebar(
      BuildContext context, AuthService auth, WebRTCService webrtc,
      {required bool isDrawer}) {
    return Container(
      color: AppColors.sidebar,
      child: Column(
        children: [
          // Sidebar Header
          Container(
            padding: const EdgeInsets.fromLTRB(20, 14, 16, 14),
            decoration: const BoxDecoration(
              border: Border(
                  bottom: BorderSide(color: AppColors.outline, width: 1)),
            ),
            child: const Align(
              alignment: Alignment.centerLeft,
              child: ChordChatWordmark(),
            ),
          ),

          // Menu & Navigation
          Expanded(
            child: ListView(
              padding: const EdgeInsets.symmetric(vertical: 16),
              children: [
                _buildSidebarItem(
                  icon: Icons.home_outlined,
                  title: "Home",
                  isSelected: _currentView == 'dashboard',
                  onTap: () {
                    setState(() {
                      _currentView = 'dashboard';
                    });
                    if (isDrawer) Navigator.pop(context);
                  },
                ),
                const SizedBox(height: 16),

                // Channels Section Header
                Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text(
                        "CHANNELS",
                        style: TextStyle(
                            color: AppColors.textMuted,
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                            letterSpacing: 1.5),
                      ),
                      IconButton(
                        icon: const Icon(Icons.add_circle_outline,
                            color: AppColors.textMuted, size: 18),
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(),
                        tooltip: "Create Channel",
                        onPressed: () {
                          if (isDrawer) Navigator.pop(context);
                          _showCreateChannelDialog(auth);
                        },
                      ),
                    ],
                  ),
                ),

                // Channels List
                auth.isMockMode
                    ? _buildMockRoomsList(context, webrtc, isDrawer)
                    : _buildLiveRoomsList(context, webrtc, isDrawer),
                const SizedBox(height: 16),

                // Direct Messages Section Header
                Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text(
                        "DIRECT MESSAGES",
                        style: TextStyle(
                            color: AppColors.textMuted,
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                            letterSpacing: 1.5),
                      ),
                      IconButton(
                        icon: const Icon(Icons.add_circle_outline,
                            color: AppColors.textMuted, size: 18),
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(),
                        tooltip: "New Direct Message",
                        onPressed: () {
                          if (isDrawer) Navigator.pop(context);
                          _showNewDMDialog(auth);
                        },
                      ),
                    ],
                  ),
                ),

                // DMs List
                auth.isMockMode
                    ? _buildMockDMsList(auth, webrtc, isDrawer)
                    : _buildLiveDMsList(auth, webrtc, isDrawer),
              ],
            ),
          ),

          // User Profile Card at Bottom
          if (auth.currentUser != null)
            Container(
              padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
              decoration: const BoxDecoration(
                border: Border(top: BorderSide(color: AppColors.outline)),
              ),
              child: Row(
                children: [
                  CircleAvatar(
                    backgroundColor: AppColors.primary,
                    radius: 18,
                    child: Text(
                      auth.currentUser!.displayName.isNotEmpty
                          ? auth.currentUser!.displayName
                              .substring(0, 1)
                              .toUpperCase()
                          : "?",
                      style: const TextStyle(
                          color: AppColors.onPrimary,
                          fontSize: 12,
                          fontWeight: FontWeight.bold),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          auth.currentUser!.displayName,
                          style: const TextStyle(
                              color: AppColors.textPrimary,
                              fontWeight: FontWeight.bold,
                              fontSize: 13),
                          overflow: TextOverflow.ellipsis,
                        ),
                        const SizedBox(height: 2),
                        const Text(
                          "Online",
                          style: TextStyle(
                              color: AppColors.success,
                              fontSize: 12,
                              fontWeight: FontWeight.w600),
                        ),
                      ],
                    ),
                  ),
                  if (!isDrawer)
                    IconButton(
                      icon: const Icon(Icons.notifications_outlined,
                          color: AppColors.textSecondary, size: 20),
                      tooltip: "Notifications",
                      onPressed: () => _openNotificationsPanel(context, auth),
                    ),
                  PopupMenuButton<String>(
                    tooltip: "Account",
                    icon: const Icon(Icons.more_horiz,
                        color: AppColors.textSecondary, size: 20),
                    color: AppColors.surfaceRaised,
                    onSelected: (value) {
                      if (isDrawer) Navigator.pop(context);
                      _onAccountMenu(value, auth, webrtc);
                    },
                    itemBuilder: (context) => _accountMenuItems(),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildSidebarItem({
    required IconData icon,
    required String title,
    required bool isSelected,
    required VoidCallback onTap,
    Widget? trailing,
  }) {
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
      decoration: BoxDecoration(
        color: isSelected
            ? AppColors.primary.withOpacity(0.12)
            : Colors.transparent,
        borderRadius: BorderRadius.circular(10),
      ),
      child: ListTile(
        visualDensity: const VisualDensity(horizontal: 0, vertical: -3),
        dense: true,
        leading: Icon(
          icon,
          color: isSelected ? AppColors.primary : AppColors.textMuted,
          size: 18,
        ),
        title: Text(
          title,
          style: TextStyle(
            color: isSelected ? AppColors.textPrimary : AppColors.textSecondary,
            fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
            fontSize: 13,
          ),
        ),
        trailing: trailing,
        onTap: onTap,
      ),
    );
  }

  Widget _buildMockRoomsList(
      BuildContext context, WebRTCService webrtc, bool isDrawer) {
    if (_mockRooms.isEmpty) {
      return const Padding(
        padding: EdgeInsets.symmetric(horizontal: 24, vertical: 8),
        child: Text("No channels",
            style: TextStyle(color: AppColors.textMuted, fontSize: 12)),
      );
    }
    return Column(
      children: _mockRooms
          .map((room) => _buildRoomTile(room, webrtc, isDrawer))
          .toList(),
    );
  }

  Widget _buildLiveRoomsList(
      BuildContext context, WebRTCService webrtc, bool isDrawer) {
    final uid =
        Provider.of<AuthService>(context, listen: false).currentUser?.uid;
    if (uid == null) return const SizedBox.shrink();
    return StreamBuilder<Set<String>>(
      stream: _hiddenRoomsFor(uid),
      builder: (context, hiddenSnap) {
        _hiddenRooms = hiddenSnap.data ?? const {};
        return _buildVisibleRoomsList(context, webrtc, isDrawer);
      },
    );
  }

  Widget _buildVisibleRoomsList(
      BuildContext context, WebRTCService webrtc, bool isDrawer) {
    return StreamBuilder<List<Map<String, dynamic>>>(
      stream: _roomsStream,
      builder: (context, snap) {
        if (!snap.hasData) {
          return const Center(
            child: Padding(
              padding: EdgeInsets.all(16.0),
              child: SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(
                    strokeWidth: 2, color: AppColors.primary),
              ),
            ),
          );
        }

        final docs = snap.data!;
        if (docs.isEmpty) {
          return const Padding(
            padding: EdgeInsets.symmetric(horizontal: 24, vertical: 8),
            child: Text("No channels",
                style: TextStyle(color: AppColors.textMuted, fontSize: 12)),
          );
        }

        final rooms = docs
            .where((r) => (r['type'] ?? '') != 'dm')
            .where((r) => !_hiddenRooms.contains(r['roomId'] ?? r['id']))
            .toList();

        rooms.sort((a, b) {
          final aTime = a['createdAt'] as DateTime?;
          final bTime = b['createdAt'] as DateTime?;
          if (aTime == null && bTime == null) return 0;
          if (aTime == null) return 1;
          if (bTime == null) return -1;
          return bTime.compareTo(aTime);
        });

        return Column(
          children: rooms
              .map((room) =>
                  _buildRoomTile(room, webrtc, isDrawer))
              .toList(),
        );
      },
    );
  }

  Widget _buildRoomTile(Map<String, dynamic> room, WebRTCService webrtc, bool isDrawer) {
    final auth = Provider.of<AuthService>(context, listen: false);
    final String roomId = room['roomId'] ?? '';
    final bool isViewing = _currentView == 'room' && _viewingRoomId == roomId;
    final bool isConnected = webrtc.isJoined && webrtc.roomId == roomId;
    final String? uid = auth.currentUser?.uid;

    final activeParticipants = List<String>.from(room['activeCallParticipants'] ?? []);
    final bool hasActiveCall = activeParticipants.isNotEmpty && !isConnected;

    Widget? trailingWidget;
    if (isConnected || hasActiveCall) {
      trailingWidget = AnimatedBuilder(
        animation: _pulseController,
        builder: (context, child) {
          return Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: isConnected 
                  ? AppColors.success.withOpacity(_pulseController.value * 0.5 + 0.5)
                  : AppColors.primary.withOpacity(_pulseController.value * 0.5 + 0.5),
            ),
          );
        },
      );
    } else if (!auth.isMockMode && uid != null) {
      trailingWidget = StreamBuilder<int>(
        stream: _roomUnreadStream(roomId, uid),
        builder: (context, snap) {
          final count = snap.data ?? 0;
          if (count == 0) return const SizedBox.shrink();
          return _unreadBadge(count);
        },
      );
    }

    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
      decoration: BoxDecoration(
        color: isViewing
            ? AppColors.primary.withOpacity(0.12)
            : Colors.transparent,
        borderRadius: BorderRadius.circular(10),
      ),
      child: ListTile(
        visualDensity: const VisualDensity(horizontal: 0, vertical: -3),
        dense: true,
        leading: Text(
          "#",
          style: TextStyle(
            color: isViewing ? AppColors.primary : AppColors.textMuted,
            fontWeight: FontWeight.bold,
            fontSize: 16,
          ),
        ),
        title: Text(
          roomId,
          style: TextStyle(
            color: isViewing ? AppColors.textPrimary : AppColors.textSecondary,
            fontWeight:
                isViewing || isConnected ? FontWeight.bold : FontWeight.normal,
            fontSize: 13,
          ),
          overflow: TextOverflow.ellipsis,
        ),
        trailing: trailingWidget,
        onTap: () {
          setState(() {
            _isViewingDM = false;
            _dmPartnerName = null;
          });
          _selectRoom(roomId, auth);
          if (isDrawer) Navigator.pop(context);
        },
      ),
    );
  }

  Widget _buildMockDMsList(
      AuthService auth, WebRTCService webrtc, bool isDrawer) {
    if (_mockDMs.isEmpty) {
      return const Padding(
        padding: EdgeInsets.symmetric(horizontal: 24, vertical: 8),
        child: Text("No direct messages",
            style: TextStyle(color: AppColors.textMuted, fontSize: 12)),
      );
    }
    final myUid = auth.currentUser!.uid;
    return Column(
      children: _mockDMs.map((dm) {
        final names = Map<String, dynamic>.from(dm['participantNames'] ?? {})
          ..remove(myUid);
        final partnerName =
            names.values.isNotEmpty ? names.values.first.toString() : 'Unknown';
        return _buildDMTile(
            dm, partnerName, webrtc, isDrawer, auth);
      }).toList(),
    );
  }

  Widget _buildLiveDMsList(
      AuthService auth, WebRTCService webrtc, bool isDrawer) {
    return StreamBuilder<List<Map<String, dynamic>>>(
      stream: _roomsStream,
      builder: (context, snap) {
        if (!snap.hasData) {
          return const Center(
            child: Padding(
              padding: EdgeInsets.all(8),
              child: SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(
                      strokeWidth: 2, color: AppColors.primary)),
            ),
          );
        }
        final myUid = auth.currentUser!.uid;
        final dms = snap.data!
            .where((r) =>
                r['type'] == 'dm' &&
                ((r['allowedUserIds'] as List?)?.contains(myUid) ?? false))
            .toList();

        if (dms.isEmpty) {
          return const Padding(
            padding: EdgeInsets.symmetric(horizontal: 24, vertical: 8),
            child: Text("No direct messages",
                style: TextStyle(color: AppColors.textMuted, fontSize: 12)),
          );
        }
        return Column(
          children: dms.map((dm) {
            final names =
                Map<String, dynamic>.from(dm['participantNames'] ?? {})
                  ..remove(myUid);
            final partnerName = names.values.isNotEmpty
                ? names.values.first.toString()
                : 'Unknown';
            return _buildDMTile(
                dm, partnerName, webrtc, isDrawer, auth);
          }).toList(),
        );
      },
    );
  }

  Widget _buildDMTile(Map<String, dynamic> room, String partnerName, WebRTCService webrtc,
      bool isDrawer, AuthService auth) {
    final String roomId = room['roomId'] ?? '';
    final bool isViewing = _currentView == 'room' && _viewingRoomId == roomId;
    final bool isConnected = webrtc.isJoined && webrtc.roomId == roomId;
    final String? uid = auth.currentUser?.uid;

    final activeParticipants = List<String>.from(room['activeCallParticipants'] ?? []);
    final bool hasActiveCall = activeParticipants.isNotEmpty && !isConnected;

    Widget? trailingWidget;
    if (isConnected || hasActiveCall) {
      trailingWidget = AnimatedBuilder(
        animation: _pulseController,
        builder: (context, _) => Container(
          width: 8,
          height: 8,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: isConnected 
                ? AppColors.success.withOpacity(_pulseController.value * 0.5 + 0.5)
                : AppColors.primary.withOpacity(_pulseController.value * 0.5 + 0.5),
          ),
        ),
      );
    } else if (!auth.isMockMode && uid != null) {
      trailingWidget = StreamBuilder<int>(
        stream: _roomUnreadStream(roomId, uid),
        builder: (context, snap) {
          final count = snap.data ?? 0;
          if (count == 0) return const SizedBox.shrink();
          return _unreadBadge(count);
        },
      );
    }

    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
      decoration: BoxDecoration(
        color: isViewing
            ? AppColors.primary.withOpacity(0.12)
            : Colors.transparent,
        borderRadius: BorderRadius.circular(10),
      ),
      child: ListTile(
        visualDensity: const VisualDensity(horizontal: 0, vertical: -3),
        dense: true,
        leading: CircleAvatar(
          backgroundColor:
              isViewing ? AppColors.primary : AppColors.outline,
          radius: 13,
          child: Text(
            partnerName.isNotEmpty ? partnerName[0].toUpperCase() : '?',
            style: const TextStyle(
                color: AppColors.textPrimary, fontSize: 12, fontWeight: FontWeight.bold),
          ),
        ),
        title: Text(
          partnerName,
          style: TextStyle(
            color: isViewing ? AppColors.textPrimary : AppColors.textSecondary,
            fontWeight:
                isViewing || isConnected ? FontWeight.bold : FontWeight.normal,
            fontSize: 13,
          ),
          overflow: TextOverflow.ellipsis,
        ),
        trailing: trailingWidget,
        onTap: () {
          setState(() {
            _isViewingDM = true;
            _dmPartnerName = partnerName;
          });
          _selectRoom(roomId, auth);
          if (isDrawer) Navigator.pop(context);
        },
      ),
    );
  }

  Widget _buildActiveCallBanner(WebRTCService webrtc) {
    return Container(
      width: double.infinity,
      color: AppColors.success.withOpacity(0.15),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        border: Border(
            bottom:
                BorderSide(color: AppColors.success.withOpacity(0.3))),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Row(
            children: [
              AnimatedBuilder(
                animation: _pulseController,
                builder: (context, child) {
                  return Container(
                    width: 8,
                    height: 8,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: AppColors.success
                          .withOpacity(_pulseController.value * 0.5 + 0.5),
                    ),
                  );
                },
              ),
              const SizedBox(width: 12),
              Text(
                "Lesson in progress in #${webrtc.roomId}",
                style: const TextStyle(
                    color: AppColors.successText,
                    fontWeight: FontWeight.bold,
                    fontSize: 13),
              ),
            ],
          ),
          ElevatedButton.icon(
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.success,
              foregroundColor: AppColors.textPrimary,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8)),
            ),
            icon: const Icon(Icons.arrow_forward, size: 14),
            label: const Text("Back to lesson",
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
            onPressed: () {
              setState(() {
                _viewingRoomId = webrtc.roomId;
                _currentView = 'room';
              });
            },
          ),
        ],
      ),
    );
  }

  Widget _buildMainContent(AuthService auth, WebRTCService webrtc) {
    final double screenWidth = MediaQuery.of(context).size.width;
    final bool isWide = screenWidth >= Breakpoints.wide;

    if (_currentView == 'dashboard') {
      return Column(
        children: [
          if (webrtc.isJoined && webrtc.roomId != null)
            _buildActiveCallBanner(webrtc),
          Expanded(
            child: _buildJoinRoomView(context, webrtc, auth),
          ),
        ],
      );
    }

    // Viewing a specific room
    if (_viewingRoomId == null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const ChordChatLogo(size: 64),
            const SizedBox(height: 16),
            const Text("Pick a channel to start",
                style: TextStyle(
                    color: AppColors.textPrimary,
                    fontFamily: AppFonts.display,
                    fontSize: 18,
                    fontWeight: FontWeight.w600)),
            const SizedBox(height: 6),
            const Text("Or go Home to set up a new lesson room.",
                style: TextStyle(color: AppColors.textSecondary, fontSize: 14)),
            const SizedBox(height: 20),
            ElevatedButton.icon(
              onPressed: () => setState(() => _currentView = 'dashboard'),
              icon: const Icon(Icons.add, size: 18),
              label: const Text("New lesson room"),
            ),
          ],
        ),
      );
    }

    // If we are currently connected to the room we are viewing
    if (webrtc.isJoined && webrtc.roomId == _viewingRoomId) {
      return _buildActiveRoomView(context, webrtc, auth);
    }

    if (_isWaitingForApproval) {
      return _buildLobbyWaitingView();
    }

    // Otherwise, show the channel's group chat view!
    return _buildChannelChatView(context, auth, webrtc, isMobile: !isWide);
  }

  Widget _buildChannelChatView(
      BuildContext context, AuthService auth, WebRTCService webrtc,
      {required bool isMobile}) {
    return Column(
      children: [
        // Channel Header Bar
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          decoration: const BoxDecoration(
            color: AppColors.surface,
            border: Border(
                bottom: BorderSide(color: AppColors.outline, width: 1.5)),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              if (_isViewingDM)
                CircleAvatar(
                  backgroundColor: AppColors.primary.withOpacity(0.25),
                  radius: 18,
                  child: Text(
                    (_dmPartnerName ?? '?')[0].toUpperCase(),
                    style: const TextStyle(
                        color: AppColors.textPrimary,
                        fontSize: 14,
                        fontWeight: FontWeight.bold),
                  ),
                ),
              if (_isViewingDM) const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _isViewingDM
                          ? (_dmPartnerName ?? 'Direct Message')
                          : "#$_viewingRoomId",
                      style: const TextStyle(
                          color: AppColors.textPrimary,
                          fontWeight: FontWeight.bold,
                          fontSize: 16),
                    ),
                    const SizedBox(height: 2),
                    _buildSubHeader(auth),
                  ],
                ),
              ),
              if (_isHostOfRoom(_viewingRoomId, auth) && !_isViewingDM) ...[
                IconButton(
                  icon: const Icon(Icons.person_add_alt_1,
                      color: AppColors.textSecondary),
                  tooltip: "Invite people",
                  onPressed: () => _showInviteDialog(_viewingRoomId!, auth),
                ),
                const SizedBox(width: 4),
              ],
              _buildChannelMenu(auth, webrtc),
              const SizedBox(width: 4),
              ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.primary,
                  foregroundColor: AppColors.onPrimary,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10)),
                ),
                icon: const Icon(Icons.video_call, size: 18),
                label: const Text("Join lesson",
                    style:
                        TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
                onPressed: () {
                  if (_usernameController.text.isEmpty && auth.currentUser != null) {
                    _usernameController.text = auth.currentUser!.displayName;
                  }
                  _roomController.text = _viewingRoomId ?? '';
                  _handleJoinCall(auth, webrtc);
                },
              ),
            ],
          ),
        ),

        // Chat Panel filling the rest of the screen
        Expanded(
          child: Container(
            color: AppColors.background,
            child: _buildChatPanel(webrtc, auth,
                isMobile:
                    true), // Force isMobile: true for full-width bubble sizes
          ),
        ),
      ],
    );
  }

  // Lobby Waiting Screen
  Widget _buildLobbyWaitingView() {
    return Center(
      child: Container(
        constraints: const BoxConstraints(maxWidth: 400),
        padding: const EdgeInsets.all(32),
        decoration: BoxDecoration(
          color: AppColors.surface,
          borderRadius: BorderRadius.circular(24),
          border: Border.all(color: AppColors.outline),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const CircularProgressIndicator(color: AppColors.primary),
            const SizedBox(height: 24),
            const Text(
              "Waiting for Host...",
              style: TextStyle(
                  color: AppColors.textPrimary,
                  fontFamily: AppFonts.display,
                  fontSize: 20,
                  fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 12),
            const Text(
              "You are in the waiting list. The host has been notified to approve your entry request.",
              textAlign: TextAlign.center,
              style: TextStyle(color: AppColors.textMuted, fontSize: 13),
            ),
            const SizedBox(height: 24),
            TextButton(
              onPressed: () {
                _roomSubscription?.cancel();
                _lobbySubscription?.cancel();
                setState(() {
                  _isWaitingForApproval = false;
                  _isConnecting = false;
                });
              },
              child: const Text("Cancel Join Request",
                  style: TextStyle(color: AppColors.dangerText)),
            ),
          ],
        ),
      ),
    );
  }

  // Active call interface
  Widget _buildActiveRoomView(
      BuildContext context, WebRTCService service, AuthService auth) {
    final bool isHost = _firestoreRoomData != null &&
        _firestoreRoomData!['hostId'] == auth.currentUser?.uid;
    final pendingRequests =
        List<dynamic>.from(_firestoreRoomData?['pendingRequests'] ?? []);
    final bool isMobile = MediaQuery.of(context).size.width < Breakpoints.mobile;

    Widget mainCallContent = Column(
      children: [
        // Mobile Banner for pending requests
        if (isMobile && isHost && pendingRequests.isNotEmpty)
          Container(
            width: double.infinity,
            color: AppColors.primary.withOpacity(0.95),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                  child: Text(
                    "${pendingRequests.length} user(s) waiting in lobby",
                    style: const TextStyle(
                        color: AppColors.textPrimary,
                        fontWeight: FontWeight.bold,
                        fontSize: 13),
                  ),
                ),
                TextButton(
                  onPressed: () =>
                      _showMobileLobbyBottomSheet(context, pendingRequests),
                  style: TextButton.styleFrom(
                    backgroundColor: Colors.white24,
                    padding:
                        const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                  ),
                  child: const Text("Review",
                      style: TextStyle(color: AppColors.textPrimary, fontSize: 12)),
                ),
              ],
            ),
          ),

        // Top session details
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          decoration: const BoxDecoration(
            color: AppColors.surface,
            border:
                Border(bottom: BorderSide(color: AppColors.outline, width: 1)),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Row(
                children: [
                  AnimatedBuilder(
                    animation: _pulseController,
                    builder: (context, child) {
                      return Container(
                        width: 10,
                        height: 10,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: AppColors.success
                              .withOpacity(_pulseController.value * 0.5 + 0.5),
                        ),
                      );
                    },
                  ),
                  const SizedBox(width: 8),
                  // The call view has no top bar, so its header names the room.
                  Text(
                    "#${service.roomId ?? ''}",
                    style: const TextStyle(
                        color: AppColors.textPrimary,
                        fontSize: 15,
                        fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(width: 10),
                  const Text(
                    "Live",
                    style: TextStyle(
                        color: AppColors.successText,
                        fontSize: 14,
                        fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    service.callType == 'p2p' ? "· Private lesson" : "· Group class",
                    style: const TextStyle(
                        color: AppColors.textSecondary, fontSize: 13),
                  ),
                  const SizedBox(width: 8),
                  IconButton(
                    icon: const Icon(Icons.link,
                        size: 18, color: AppColors.textSecondary),
                    tooltip: "Copy invite link",
                    onPressed: () => _copyInviteLink(service.roomId ?? ''),
                  ),
                  if (isHost && service.roomId != null) ...[
                    const SizedBox(width: 10),
                    IconButton(
                      icon: const Icon(Icons.person_add_alt_1_outlined,
                          size: 18, color: AppColors.textSecondary),
                      tooltip: "Invite people",
                      onPressed: () =>
                          _showInviteDialog(service.roomId!, auth),
                    ),
                  ],
                ],
              ),
              if (service.callType == 'sfu' && _secondsRemaining > 0)
                _buildCountdownChip(),
            ],
          ),
        ),

        // Render Grid of Participant Videos or Pinned View
        Expanded(
          child: Padding(
            padding: const EdgeInsets.all(16.0),
            child: () {
              final remoteParticipants = service.remoteParticipants;
              final bool localSharing = service.isScreenSharing;

              // Auto-pin screen share when it appears (takes priority over camera focus)
              final hasRemoteScreen =
                  remoteParticipants.any((p) => p.userId.endsWith('_screen'));
              if (localSharing &&
                  _pinnedParticipantId?.endsWith('_screen') != true &&
                  _pinnedParticipantId != 'local_screen') {
                _pinnedParticipantId = 'local_screen';
              } else if (hasRemoteScreen &&
                  _pinnedParticipantId?.endsWith('_screen') != true) {
                _pinnedParticipantId = remoteParticipants
                    .firstWhere((p) => p.userId.endsWith('_screen'))
                    .userId;
              } else if (!localSharing &&
                  !hasRemoteScreen &&
                  (_pinnedParticipantId == 'local_screen' ||
                      _pinnedParticipantId?.endsWith('_screen') == true)) {
                // Screen share ended — clear the pin
                _pinnedParticipantId = null;
              }

              // Default: auto-focus first guest if no pin set
              if (_pinnedParticipantId == null &&
                  remoteParticipants.isNotEmpty) {
                _pinnedParticipantId = remoteParticipants.first.userId;
              }

              final bool showWaitingPlaceholder = remoteParticipants.isEmpty;

              final bool isPinnedLayout = _pinnedParticipantId != null &&
                  _pinnedParticipantId != 'grid' &&
                  (remoteParticipants.isNotEmpty || localSharing);

              if (!isPinnedLayout) {
                return LayoutBuilder(
                  builder: (context, constraints) {
                    final bool isCompact = constraints.maxWidth < Breakpoints.compactPanel;
                    final double maxCrossAxisExtent = isCompact ? 180.0 : 320.0;
                    final double childAspectRatio = isCompact ? 0.95 : 1.2;

                    final List<Widget> tiles = [];
                    tiles.add(_buildLocalParticipantVideo(service, isSmall: isCompact));
                    if (service.isSecondCameraOn) {
                      tiles.add(_buildLocalSecondCameraTile(service,
                          isSmall: isCompact));
                    }
                    if (localSharing) {
                      tiles.add(_buildLocalScreenTile(service, isSmall: isCompact));
                    }
                    if (showWaitingPlaceholder) {
                      tiles.add(_buildWaitingPlaceholderTile(service));
                    }
                    for (final p in remoteParticipants) {
                      tiles.add(_buildRemoteParticipantVideo(service, p, isSmall: isCompact));
                    }

                    return GridView.builder(
                      itemCount: tiles.length,
                      gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
                        maxCrossAxisExtent: maxCrossAxisExtent,
                        crossAxisSpacing: isCompact ? 10 : 16,
                        mainAxisSpacing: isCompact ? 10 : 16,
                        childAspectRatio: childAspectRatio,
                      ),
                      itemBuilder: (context, index) => tiles[index],
                    );
                  },
                );
              } else {
                return Column(
                  children: [
                    // Pinned large video
                    Expanded(
                      flex: 5,
                      child: Container(
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(
                              color: AppColors.outline, width: 1.5),
                        ),
                        child: _buildPinnedVideo(service),
                      ),
                    ),
                    const SizedBox(height: 16),
                    // Horizontal non-pinned row
                    SizedBox(
                      height: 120,
                      child: ListView(
                        scrollDirection: Axis.horizontal,
                        children: _buildNonPinnedVideos(service),
                      ),
                    ),
                  ],
                );
              }
            }(),
          ),
        ),

        // Control Panel
        _buildCallControls(service, auth),
      ],
    );

    final bool showLobby = isHost && pendingRequests.isNotEmpty;
    final bool showRightDrawer = !isMobile && (_isChatOpen || showLobby);

    return Row(
      children: [
        // Left Side: Main Call Views
        Expanded(
          flex: 3,
          child: mainCallContent,
        ),

        // Right Side: Unified Drawer (Chat and/or Lobby)
        if (showRightDrawer)
          Container(
            width: 320,
            decoration: const BoxDecoration(
              color: AppColors.surface,
              border:
                  Border(left: BorderSide(color: AppColors.outline, width: 1)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (_isChatOpen && showLobby)
                  // Render Tab Headers
                  Container(
                    color: AppColors.surfaceRaised,
                    child: Row(
                      children: [
                        Expanded(
                          child: InkWell(
                            onTap: () {
                              setState(() {
                                _rightPanelTabIndex = 0;
                              });
                            },
                            child: Container(
                              padding: const EdgeInsets.symmetric(vertical: 16),
                              decoration: BoxDecoration(
                                border: Border(
                                  bottom: BorderSide(
                                    color: _rightPanelTabIndex == 0
                                        ? AppColors.primary
                                        : Colors.transparent,
                                    width: 3,
                                  ),
                                ),
                              ),
                              child: const Center(
                                child: Text(
                                  "Chat",
                                  style: TextStyle(
                                    color: AppColors.textPrimary,
                                    fontWeight: FontWeight.bold,
                                    fontSize: 14,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                        Expanded(
                          child: InkWell(
                            onTap: () {
                              setState(() {
                                _rightPanelTabIndex = 1;
                              });
                            },
                            child: Container(
                              padding: const EdgeInsets.symmetric(vertical: 16),
                              decoration: BoxDecoration(
                                border: Border(
                                  bottom: BorderSide(
                                    color: _rightPanelTabIndex == 1
                                        ? AppColors.primary
                                        : Colors.transparent,
                                    width: 3,
                                  ),
                                ),
                              ),
                              child: Center(
                                child: Row(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    const Text(
                                      "Lobby",
                                      style: TextStyle(
                                        color: AppColors.textPrimary,
                                        fontWeight: FontWeight.bold,
                                        fontSize: 14,
                                      ),
                                    ),
                                    const SizedBox(width: 6),
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 6, vertical: 2),
                                      decoration: BoxDecoration(
                                        color: AppColors.danger,
                                        borderRadius: BorderRadius.circular(10),
                                      ),
                                      child: Text(
                                        "${pendingRequests.length}",
                                        style: const TextStyle(
                                          color: AppColors.textPrimary,
                                          fontSize: 12,
                                          fontWeight: FontWeight.bold,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  )
                else
                  // Single header
                  Padding(
                    padding: const EdgeInsets.all(16.0),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          _isChatOpen ? "Chat" : "Waiting room",
                          style: const TextStyle(
                            color: AppColors.textPrimary,
                            fontWeight: FontWeight.bold,
                            fontSize: 16,
                          ),
                        ),
                        if (_isChatOpen)
                          IconButton(
                            icon: const Icon(Icons.close,
                                color: AppColors.textMuted, size: 20),
                            onPressed: () {
                              setState(() {
                                _isChatOpen = false;
                              });
                            },
                          ),
                      ],
                    ),
                  ),
                const Divider(color: AppColors.outline, height: 1),

                // Content
                Expanded(
                  child: () {
                    if (_isChatOpen && showLobby) {
                      return _rightPanelTabIndex == 0
                          ? _buildChatPanel(service, auth, isMobile: false)
                          : _buildLobbyDrawerContent(pendingRequests);
                    } else if (_isChatOpen) {
                      return _buildChatPanel(service, auth, isMobile: false);
                    } else {
                      return _buildLobbyDrawerContent(pendingRequests);
                    }
                  }(),
                ),
              ],
            ),
          ),
      ],
    );
  }

  // Mobile Lobby Bottom Sheet
  void _showMobileLobbyBottomSheet(
      BuildContext context, List<dynamic> pendingRequests) {
    showModalBottomSheet(
      context: context,
      backgroundColor: AppColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.only(
          topLeft: Radius.circular(20),
          topRight: Radius.circular(20),
        ),
      ),
      builder: (context) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            const Padding(
              padding: EdgeInsets.all(16.0),
              child: Text(
                "Waiting room",
                style: TextStyle(
                    color: AppColors.textPrimary,
                    fontWeight: FontWeight.bold,
                    fontSize: 16),
              ),
            ),
            const Divider(color: AppColors.outline),
            Flexible(
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: pendingRequests.length,
                itemBuilder: (context, index) {
                  final req = pendingRequests[index];
                  final uid = req['uid'];
                  final name = req['displayName'];
                  final email = req['email'];

                  return ListTile(
                    title: Text(name,
                        style: const TextStyle(
                            color: AppColors.textPrimary, fontWeight: FontWeight.w600)),
                    subtitle: Text(email,
                        style: const TextStyle(
                            color: AppColors.textMuted, fontSize: 12)),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          icon: const Icon(Icons.check_circle,
                              color: AppColors.success),
                          onPressed: () {
                            _acceptParticipant(uid, name, email);
                            Navigator.of(context).pop();
                          },
                        ),
                        IconButton(
                          icon: const Icon(Icons.cancel,
                              color: AppColors.danger),
                          onPressed: () {
                            _denyParticipant(uid, name, email);
                            Navigator.of(context).pop();
                          },
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
            const SizedBox(height: 20),
          ],
        );
      },
    );
  }

  // Local Video Card
  /// Shown instead of video when a camera is off: the person's initial,
  /// so the tile still says who it is.
  Widget _cameraOffPlaceholder(String name, {bool isSmall = false}) {
    final initial = name.trim().isEmpty ? '?' : name.trim()[0].toUpperCase();
    final double d = isSmall ? 44 : 84;
    return Container(
      color: AppColors.surfaceRaised,
      alignment: Alignment.center,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: d,
            height: d,
            alignment: Alignment.center,
            decoration: const BoxDecoration(
              shape: BoxShape.circle,
              gradient: AppColors.brandGradient,
            ),
            child: Text(initial,
                style: TextStyle(
                    color: AppColors.onPrimary,
                    fontSize: d * 0.42,
                    fontWeight: FontWeight.w600)),
          ),
          if (!isSmall) ...[
            const SizedBox(height: 10),
            const Text("Camera off",
                style: TextStyle(color: AppColors.textSecondary, fontSize: 13)),
          ],
        ],
      ),
    );
  }

  Widget _buildLocalParticipantVideo(WebRTCService service,
      {bool isSmall = false}) {
    return Container(
      decoration: BoxDecoration(
        color: AppColors.surfaceRaised,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.outline),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(15),
        child: Stack(
          children: [
            service.isCameraOn && service.localRenderer != null
                ? RTCVideoView(service.localRenderer!,
                    objectFit:
                        RTCVideoViewObjectFit.RTCVideoViewObjectFitContain)
                : _cameraOffPlaceholder(
                    Provider.of<AuthService>(context, listen: false)
                            .currentUser
                            ?.displayName ??
                        'You',
                    isSmall: isSmall),
            // Info tag overlay
            Positioned(
              bottom: isSmall ? 6 : 12,
              left: isSmall ? 6 : 12,
              child: Container(
                padding: EdgeInsets.symmetric(
                    horizontal: isSmall ? 6 : 8, vertical: isSmall ? 2 : 4),
                decoration: BoxDecoration(
                  color: Colors.black.withOpacity(0.6),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (service.isMuted) ...[
                      Icon(Icons.mic_off,
                          size: isSmall ? 13 : 15, color: AppColors.dangerText),
                      const SizedBox(width: 4),
                    ],
                    Text(
                      "You",
                      semanticsLabel: service.isMuted ? "You, muted" : "You",
                      style: TextStyle(
                          color: AppColors.textPrimary,
                          fontSize: isSmall ? 12 : 13,
                          fontWeight: FontWeight.w600),
                    ),
                  ],
                ),
              ),
            ),
            // Focus options menu
            Positioned(
              top: isSmall ? 4 : 8,
              right: isSmall ? 4 : 8,
              child: ClipOval(
                child: Material(
                  color: Colors.black.withOpacity(0.6),
                  child: PopupMenuButton<String>(
                    icon: Icon(Icons.more_vert,
                        color: AppColors.textPrimary, size: isSmall ? 16 : 20),
                    padding: isSmall
                        ? const EdgeInsets.all(4)
                        : const EdgeInsets.all(8),
                    constraints: isSmall
                        ? const BoxConstraints(minWidth: 32, minHeight: 32)
                        : null,
                    tooltip: "Options",
                    color: AppColors.surfaceRaised,
                    onSelected: (val) {
                      setState(() {
                        if (val == 'pin') {
                          _pinnedParticipantId = 'local';
                        } else if (val == 'unpin') {
                          _pinnedParticipantId = 'grid';
                        } else if (val == 'hands_alone') {
                          _pinnedParticipantId = 'local';
                          _showHandCamerasTogether = false;
                        } else if (val == 'hands_together') {
                          _pinnedParticipantId = 'local';
                          _showHandCamerasTogether = true;
                        }
                      });
                    },
                    itemBuilder: (context) => [
                      ..._handCameraMenuItems(service, 'local'),
                      if (_pinnedParticipantId == 'local')
                        const PopupMenuItem(
                          value: 'unpin',
                          child: Text("Unpin my video",
                              style:
                                  TextStyle(color: AppColors.textPrimary, fontSize: 13)),
                        )
                      else
                        const PopupMenuItem(
                          value: 'pin',
                          child: Text("Pin my video",
                              style:
                                  TextStyle(color: AppColors.textPrimary, fontSize: 13)),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  // Local screen share tile
  Widget _buildLocalScreenTile(WebRTCService service, {bool isSmall = false}) {
    return Container(
      decoration: BoxDecoration(
        color: AppColors.surfaceRaised,
        borderRadius: BorderRadius.circular(16),
        border:
            Border.all(color: AppColors.primary.withOpacity(0.8), width: 2),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(14),
        child: Stack(
          children: [
            service.screenRenderer != null
                ? RTCVideoView(service.screenRenderer!,
                    objectFit:
                        RTCVideoViewObjectFit.RTCVideoViewObjectFitContain)
                : Container(color: AppColors.surfaceRaised),
            Positioned(
              bottom: isSmall ? 6 : 12,
              left: isSmall ? 6 : 12,
              child: Container(
                padding: EdgeInsets.symmetric(
                    horizontal: isSmall ? 6 : 8, vertical: isSmall ? 2 : 4),
                decoration: BoxDecoration(
                  color: Colors.black.withOpacity(0.6),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.screen_share,
                        color: AppColors.primary,
                        size: isSmall ? 9 : 11),
                    const SizedBox(width: 4),
                    Text(
                      'Your Screen',
                      style: TextStyle(
                          color: AppColors.textPrimary,
                          fontSize: isSmall ? 12 : 13,
                          fontWeight: FontWeight.bold),
                    ),
                  ],
                ),
              ),
            ),
            Positioned(
              top: isSmall ? 4 : 8,
              right: isSmall ? 4 : 8,
              child: ClipOval(
                child: Material(
                  color: Colors.black.withOpacity(0.6),
                  child: PopupMenuButton<String>(
                    icon: Icon(Icons.more_vert,
                        color: AppColors.textPrimary, size: isSmall ? 16 : 20),
                    padding: isSmall
                        ? const EdgeInsets.all(4)
                        : const EdgeInsets.all(8),
                    constraints: isSmall
                        ? const BoxConstraints(minWidth: 32, minHeight: 32)
                        : null,
                    tooltip: "Options",
                    color: AppColors.surfaceRaised,
                    onSelected: (val) {
                      setState(() {
                        if (val == 'pin') {
                          _pinnedParticipantId = 'local_screen';
                        } else if (val == 'unpin') {
                          _pinnedParticipantId = 'grid';
                        }
                      });
                    },
                    itemBuilder: (context) => [
                      if (_pinnedParticipantId == 'local_screen')
                        const PopupMenuItem(
                          value: 'unpin',
                          child: Text("Unpin screen",
                              style: TextStyle(
                                  color: AppColors.textPrimary, fontSize: 13)),
                        )
                      else
                        const PopupMenuItem(
                          value: 'pin',
                          child: Text("Pin screen",
                              style: TextStyle(
                                  color: AppColors.textPrimary, fontSize: 13)),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  // Menu entries to switch between both hand cameras and one camera alone.
  // Only shown for a person who has a second camera on.
  List<PopupMenuEntry<String>> _handCameraMenuItems(
      WebRTCService service, String tileId) {
    const suffix = WebRTCService.secondCameraSuffix;
    final bool hasPair;
    if (tileId == 'local' || tileId == 'local_cam2') {
      hasPair = service.isSecondCameraOn;
    } else {
      final base = tileId.endsWith(suffix)
          ? tileId.substring(0, tileId.length - suffix.length)
          : tileId;
      final ids = service.remoteParticipants.map((p) => p.userId).toSet();
      hasPair = ids.contains(base) && ids.contains('$base$suffix');
    }
    if (!hasPair) return [];
    return [
      PopupMenuItem(
        value: _showHandCamerasTogether ? 'hands_alone' : 'hands_together',
        child: Text(
            _showHandCamerasTogether
                ? "Focus this camera alone"
                : "Focus both hand cameras",
            style: const TextStyle(color: AppColors.textPrimary, fontSize: 13)),
      ),
    ];
  }

  // Local second (picking-hand) camera tile
  Widget _buildLocalSecondCameraTile(WebRTCService service,
      {bool isSmall = false}) {
    return Container(
      decoration: BoxDecoration(
        color: AppColors.surfaceRaised,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
            color: AppColors.primary.withOpacity(0.5), width: 2),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(14),
        child: Stack(
          children: [
            service.secondCameraRenderer != null
                ? RTCVideoView(service.secondCameraRenderer!,
                    objectFit:
                        RTCVideoViewObjectFit.RTCVideoViewObjectFitContain)
                : Container(color: AppColors.surfaceRaised),
            Positioned(
              bottom: isSmall ? 6 : 12,
              left: isSmall ? 6 : 12,
              child: Container(
                padding: EdgeInsets.symmetric(
                    horizontal: isSmall ? 6 : 8, vertical: isSmall ? 2 : 4),
                decoration: BoxDecoration(
                  color: Colors.black.withOpacity(0.6),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.back_hand,
                        color: AppColors.primary,
                        size: isSmall ? 9 : 11),
                    const SizedBox(width: 4),
                    Text(
                      'You (Picking hand)',
                      style: TextStyle(
                          color: AppColors.textPrimary,
                          fontSize: isSmall ? 12 : 13,
                          fontWeight: FontWeight.bold),
                    ),
                  ],
                ),
              ),
            ),
            Positioned(
              top: isSmall ? 4 : 8,
              right: isSmall ? 4 : 8,
              child: ClipOval(
                child: Material(
                  color: Colors.black.withOpacity(0.6),
                  child: PopupMenuButton<String>(
                    icon: Icon(Icons.more_vert,
                        color: AppColors.textPrimary, size: isSmall ? 16 : 20),
                    padding: isSmall
                        ? const EdgeInsets.all(4)
                        : const EdgeInsets.all(8),
                    constraints: isSmall
                        ? const BoxConstraints(minWidth: 32, minHeight: 32)
                        : null,
                    tooltip: "Options",
                    color: AppColors.surfaceRaised,
                    onSelected: (val) {
                      if (val == 'stop') {
                        service.stopSecondCamera();
                        return;
                      }
                      setState(() {
                        if (val == 'pin') {
                          _pinnedParticipantId = 'local_cam2';
                        } else if (val == 'unpin') {
                          _pinnedParticipantId = 'grid';
                        } else if (val == 'hands_alone') {
                          _pinnedParticipantId = 'local_cam2';
                          _showHandCamerasTogether = false;
                        } else if (val == 'hands_together') {
                          _pinnedParticipantId = 'local_cam2';
                          _showHandCamerasTogether = true;
                        }
                      });
                    },
                    itemBuilder: (context) => [
                      ..._handCameraMenuItems(service, 'local_cam2'),
                      if (_pinnedParticipantId == 'local_cam2')
                        const PopupMenuItem(
                          value: 'unpin',
                          child: Text("Unpin",
                              style: TextStyle(
                                  color: AppColors.textPrimary, fontSize: 13)),
                        )
                      else
                        const PopupMenuItem(
                          value: 'pin',
                          child: Text("Pin",
                              style: TextStyle(
                                  color: AppColors.textPrimary, fontSize: 13)),
                        ),
                      const PopupMenuItem(
                        value: 'stop',
                        child: Text("Turn off second camera",
                            style: TextStyle(
                                color: AppColors.danger, fontSize: 13)),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  // Turn the second camera on (asking which camera when there is a choice)
  // or off.
  Future<void> _toggleSecondCamera(WebRTCService service) async {
    if (service.isSecondCameraOn) {
      await service.stopSecondCamera();
      return;
    }
    await service.loadVideoDevices();
    if (!mounted) return;
    final mainId = service.mainCameraDeviceId;
    final candidates = service.videoDevices
        .where((d) => d.deviceId.isNotEmpty && d.deviceId != mainId)
        .toList();
    if (service.videoDevices.length < 2 || candidates.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
            content: Text(
                'Only one camera found. Plug in a second webcam (or use your phone as a webcam) to show your picking hand.')),
      );
      return;
    }

    String? deviceId;
    if (candidates.length == 1) {
      deviceId = candidates.first.deviceId;
    } else {
      deviceId = await showDialog<String>(
        context: context,
        builder: (context) => SimpleDialog(
          backgroundColor: AppColors.surfaceRaised,
          title: const Text('Which camera shows your picking hand?',
              style: TextStyle(color: AppColors.textPrimary, fontSize: 16)),
          children: [
            for (final (i, d) in candidates.indexed)
              SimpleDialogOption(
                onPressed: () => Navigator.pop(context, d.deviceId),
                child: Text(
                  d.label.isNotEmpty ? d.label : 'Camera ${i + 1}',
                  style: const TextStyle(color: AppColors.textSecondary),
                ),
              ),
          ],
        ),
      );
    }
    if (deviceId == null) return;

    final ok = await service.startSecondCamera(deviceId);
    if (!ok && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
            content: Text(
                'Could not open that camera. Is another app using it?')),
      );
    }
  }

  // Remote Video Card (with individual volume controls)
  Widget _buildRemoteParticipantVideo(
      WebRTCService service, RemoteParticipant p,
      {bool isSmall = false}) {
    final bool isScreenTile = p.userId.endsWith('_screen');
    final bool isSecondCamTile =
        p.userId.endsWith(WebRTCService.secondCameraSuffix);
    // Video-only tiles: no volume controls
    final bool isVideoOnlyTile = isScreenTile || isSecondCamTile;
    return Container(
      decoration: BoxDecoration(
        color: AppColors.surfaceRaised,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.outline),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(15),
        child: Stack(
          children: [
            RTCVideoView(p.renderer,
                objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitContain),

            // Name tag (and volume) as a compact pill in the corner, so it
            // doesn't cover the bottom of the picture, where the hands often are.
            Positioned(
              left: isSmall ? 6 : 10,
              bottom: isSmall ? 6 : 10,
              right: isSmall ? 6 : null,
              child: Container(
                padding: EdgeInsets.symmetric(
                    horizontal: isSmall ? 6 : 10, vertical: isSmall ? 3 : 4),
                decoration: BoxDecoration(
                  color: Colors.black.withOpacity(0.6),
                  borderRadius: BorderRadius.circular(AppRadius.sm),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (isScreenTile || isSecondCamTile) ...[
                      Icon(
                          isScreenTile
                              ? Icons.screen_share_outlined
                              : Icons.back_hand_outlined,
                          color: AppColors.primarySoft,
                          size: isSmall ? 13 : 15),
                      const SizedBox(width: 5),
                    ],
                    Flexible(
                      child: Text(
                        isScreenTile
                            ? "${p.username}'s screen"
                            : isSecondCamTile
                                ? '${p.username} · picking hand'
                                : p.username,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            color: AppColors.textPrimary,
                            fontSize: isSmall ? 12 : 13,
                            fontWeight: FontWeight.w600),
                      ),
                    ),
                    if (!isVideoOnlyTile && p.volume == 0) ...[
                      const SizedBox(width: 6),
                      Icon(Icons.volume_off,
                          color: AppColors.dangerText, size: isSmall ? 13 : 15),
                    ],
                    if (!isSmall && !isVideoOnlyTile) ...[
                      const SizedBox(width: 8),
                      Icon(
                        p.volume == 0
                            ? Icons.volume_off
                            : (p.volume < 0.4
                                ? Icons.volume_mute
                                : (p.volume < 0.9
                                    ? Icons.volume_down
                                    : Icons.volume_up)),
                        color: AppColors.primarySoft,
                        size: 16,
                      ),
                      SizedBox(
                        width: 110,
                        height: 24,
                        child: SliderTheme(
                          data: SliderTheme.of(context).copyWith(
                            trackHeight: 2,
                            thumbShape: const RoundSliderThumbShape(
                                enabledThumbRadius: 6),
                            overlayShape: const RoundSliderOverlayShape(
                                overlayRadius: 12),
                            activeTrackColor: AppColors.primaryText,
                            inactiveTrackColor: Colors.white24,
                            thumbColor: AppColors.textPrimary,
                          ),
                          child: Slider(
                            value: p.volume,
                            min: 0.0,
                            max: 1.5,
                            semanticFormatterCallback: (v) =>
                                "${(v * 100).round()}% volume",
                            onChanged: (val) {
                              service.setParticipantVolume(p.userId, val);
                            },
                          ),
                        ),
                      ),
                      Text(
                        "${(p.volume * 100).toInt()}%",
                        style: const TextStyle(
                            color: AppColors.textSecondary,
                            fontSize: 12,
                            fontFeatures: [FontFeature.tabularFigures()]),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            // Focus options menu
            Positioned(
              top: isSmall ? 4 : 8,
              right: isSmall ? 4 : 8,
              child: ClipOval(
                child: Material(
                  color: Colors.black.withOpacity(0.6),
                  child: PopupMenuButton<String>(
                    icon: Icon(Icons.more_vert,
                        color: AppColors.textPrimary, size: isSmall ? 16 : 20),
                    padding: isSmall
                        ? const EdgeInsets.all(4)
                        : const EdgeInsets.all(8),
                    constraints: isSmall
                        ? const BoxConstraints(minWidth: 32, minHeight: 32)
                        : null,
                    tooltip: "Options",
                    color: AppColors.surfaceRaised,
                    onSelected: (val) {
                      setState(() {
                        if (val == 'pin') {
                          _pinnedParticipantId = p.userId;
                        } else if (val == 'unpin') {
                          _pinnedParticipantId = 'grid';
                        } else if (val == 'hands_alone') {
                          _pinnedParticipantId = p.userId;
                          _showHandCamerasTogether = false;
                        } else if (val == 'hands_together') {
                          _pinnedParticipantId = p.userId;
                          _showHandCamerasTogether = true;
                        }
                      });
                    },
                    itemBuilder: (context) => [
                      ..._handCameraMenuItems(service, p.userId),
                      if (_pinnedParticipantId == p.userId)
                        const PopupMenuItem(
                          value: 'unpin',
                          child: Text("Unpin",
                              style:
                                  TextStyle(color: AppColors.textPrimary, fontSize: 13)),
                        )
                      else
                        const PopupMenuItem(
                          value: 'pin',
                          child: Text("Pin",
                              style:
                                  TextStyle(color: AppColors.textPrimary, fontSize: 13)),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  // Main camera + second (picking-hand) camera ids of the pinned person, when
  // both are live and the side-by-side view is on. Null otherwise.
  List<String>? _pinnedHandCameraPair(WebRTCService service) {
    if (!_showHandCamerasTogether) return null;
    final id = _pinnedParticipantId;
    if (id == null || id == 'grid' || id == 'local_screen') return null;
    if (id == 'local' || id == 'local_cam2') {
      return service.isSecondCameraOn ? ['local', 'local_cam2'] : null;
    }
    const suffix = WebRTCService.secondCameraSuffix;
    final ids = service.remoteParticipants.map((p) => p.userId).toSet();
    if (id.endsWith(suffix)) {
      final base = id.substring(0, id.length - suffix.length);
      return ids.contains(base) ? [base, id] : null;
    }
    if (id.endsWith('_screen')) return null;
    return ids.contains('$id$suffix') ? [id, '$id$suffix'] : null;
  }

  Widget _buildPinnedVideo(WebRTCService service) {
    final pair = _pinnedHandCameraPair(service);
    if (pair == null) {
      return _buildPinnedVideoFor(service, _pinnedParticipantId);
    }
    // Fretting hand and picking hand side by side (stacked on narrow screens)
    return LayoutBuilder(builder: (context, constraints) {
      final bool stack = constraints.maxWidth < Breakpoints.compactPanel;
      final children = [
        Expanded(child: _buildPinnedVideoFor(service, pair[0])),
        SizedBox(width: stack ? 0 : 8, height: stack ? 8 : 0),
        Expanded(child: _buildPinnedVideoFor(service, pair[1])),
      ];
      return stack
          ? Column(children: children)
          : Row(children: children);
    });
  }

  Widget _buildPinnedVideoFor(WebRTCService service, String? pinnedId) {
    if (pinnedId == 'local') {
      return _buildLocalParticipantVideo(service, isSmall: false);
    }
    if (pinnedId == 'local_screen') {
      return _buildLocalScreenTile(service, isSmall: false);
    }
    if (pinnedId == 'local_cam2' && service.isSecondCameraOn) {
      return _buildLocalSecondCameraTile(service, isSmall: false);
    }

    final pIndex = service.remoteParticipants
        .indexWhere((p) => p.userId == pinnedId);
    if (pIndex != -1) {
      return _buildRemoteParticipantVideo(
          service, service.remoteParticipants[pIndex],
          isSmall: false);
    }

    // Fallback if pinned participant disconnected
    WidgetsBinding.instance.addPostFrameCallback((_) {
      setState(() {
        _pinnedParticipantId = null;
      });
    });
    return _buildLocalParticipantVideo(service, isSmall: false);
  }

  List<Widget> _buildNonPinnedVideos(WebRTCService service) {
    final List<Widget> list = [];
    final shownLarge = {
      if (_pinnedParticipantId != null) _pinnedParticipantId!,
      ...?_pinnedHandCameraPair(service),
    };

    // Local camera (unless pinned)
    if (!shownLarge.contains('local')) {
      list.add(
        Padding(
          padding: const EdgeInsets.only(right: 12),
          child: AspectRatio(
            aspectRatio: 1.2,
            child: _buildLocalParticipantVideo(service, isSmall: true),
          ),
        ),
      );
    }

    // Local second camera (unless pinned)
    if (service.isSecondCameraOn && !shownLarge.contains('local_cam2')) {
      list.add(
        Padding(
          padding: const EdgeInsets.only(right: 12),
          child: AspectRatio(
            aspectRatio: 1.2,
            child: _buildLocalSecondCameraTile(service, isSmall: true),
          ),
        ),
      );
    }

    // Local screen share (unless pinned)
    if (service.isScreenSharing && _pinnedParticipantId != 'local_screen') {
      list.add(
        Padding(
          padding: const EdgeInsets.only(right: 12),
          child: AspectRatio(
            aspectRatio: 1.2,
            child: _buildLocalScreenTile(service, isSmall: true),
          ),
        ),
      );
    }

    // Remote participants
    for (var p in service.remoteParticipants) {
      if (!shownLarge.contains(p.userId)) {
        list.add(
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: AspectRatio(
              aspectRatio: 1.2,
              child: _buildRemoteParticipantVideo(service, p, isSmall: true),
            ),
          ),
        );
      }
    }

    return list;
  }

  // Per-input noise suppression and panning: either the two inputs of one
  // audio interface, or a voice device plus a separate instrument device.
  Future<void> _showInputChannelsDialog(WebRTCService service) async {
    String deviceLabel(String? id) {
      for (final d in service.audioDevices) {
        if (d.deviceId == id) {
          return d.label.isNotEmpty ? d.label : "Audio input";
        }
      }
      return "Audio input";
    }

    Widget channelSwitch(int index, String title, String hint) {
      return SwitchListTile(
        contentPadding: EdgeInsets.zero,
        activeColor: AppColors.primary,
        title: Text(title,
            style: const TextStyle(color: AppColors.textPrimary, fontSize: 14)),
        subtitle: Text(hint,
            style: const TextStyle(color: AppColors.textMuted, fontSize: 12)),
        value: service.channelNoiseSuppression(index),
        onChanged: (v) => service.setChannelNoiseSuppression(index, v),
      );
    }

    await showDialog(
      context: context,
      builder: (context) {
        return AlertDialog(
          backgroundColor: AppColors.surface,
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          title: const Text("Audio inputs",
              style:
                  TextStyle(color: AppColors.textPrimary, fontWeight: FontWeight.bold)),
          content: ListenableBuilder(
            listenable: service,
            builder: (context, _) {
              final separate = service.usesSeparateInstrumentInput;
              final split = service.splitsMainInput;
              final instrumentChoices = service.audioDevices
                  .where((d) => d.deviceId != service.selectedAudioInputId)
                  .toList();
              return SizedBox(
                width: 380,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      "Pick where your voice and your instrument come from. "
                      "Clean up your voice and leave your guitar untouched.",
                      style: TextStyle(color: AppColors.textSecondary, fontSize: 13),
                    ),
                    const SizedBox(height: 12),
                    DropdownButtonFormField<String>(
                      key: ValueKey('voice-${service.selectedAudioInputId}'),
                      isExpanded: true,
                      initialValue: service.audioDevices.any((d) =>
                              d.deviceId == service.selectedAudioInputId)
                          ? service.selectedAudioInputId
                          : null,
                      dropdownColor: AppColors.surfaceRaised,
                      decoration: const InputDecoration(
                        labelText: "Voice input",
                        isDense: true,
                      ),
                      style: const TextStyle(color: AppColors.textPrimary, fontSize: 13),
                      items: [
                        for (final d in service.audioDevices)
                          DropdownMenuItem<String>(
                            value: d.deviceId,
                            child: Text(
                                d.label.isNotEmpty ? d.label : "Audio input",
                                overflow: TextOverflow.ellipsis),
                          ),
                      ],
                      onChanged: (id) {
                        if (id != null) service.setAudioInputDevice(id);
                      },
                    ),
                    if (service.voiceInputIsPhoneQuality)
                      const Padding(
                        padding: EdgeInsets.only(top: 6),
                        child: Text(
                          "This mic records at phone quality (Bluetooth "
                          "headset?). Using it also switches the headphones "
                          "to phone quality. Pick another mic for your voice "
                          "and keep the headset for listening.",
                          style: TextStyle(
                              color: AppColors.warningText, fontSize: 12),
                        ),
                      ),
                    if (service.channelMixerSupported) ...[
                    const SizedBox(height: 12),
                    DropdownButtonFormField<String?>(
                      key: ValueKey(service.instrumentInputId),
                      isExpanded: true,
                      initialValue: service.instrumentInputId,
                      dropdownColor: AppColors.surfaceRaised,
                      decoration: const InputDecoration(
                        labelText: "Instrument input",
                        isDense: true,
                      ),
                      style: const TextStyle(color: AppColors.textPrimary, fontSize: 13),
                      items: [
                        DropdownMenuItem<String?>(
                          value: null,
                          child: Text(
                              service.inputChannelCount >= 2
                                  ? "Same device (input 1 + input 2)"
                                  : "None",
                              overflow: TextOverflow.ellipsis),
                        ),
                        for (final d in instrumentChoices)
                          DropdownMenuItem<String?>(
                            value: d.deviceId,
                            child: Text(
                                d.label.isNotEmpty ? d.label : "Audio input",
                                overflow: TextOverflow.ellipsis),
                          ),
                      ],
                      onChanged: (id) => service.setInstrumentInputDevice(id),
                    ),
                    if (service.instrumentInputError != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Text(service.instrumentInputError!,
                            style: const TextStyle(
                                color: AppColors.warningText, fontSize: 12)),
                      ),
                    const SizedBox(height: 8),
                    if (separate) ...[
                      channelSwitch(0, "Voice: noise suppression",
                          deviceLabel(service.selectedAudioInputId)),
                      channelSwitch(1, "Instrument: noise suppression",
                          deviceLabel(service.instrumentInputId)),
                    ] else if (split) ...[
                      channelSwitch(
                          0, "Input 1: noise suppression", "e.g. voice mic"),
                      channelSwitch(
                          1, "Input 2: noise suppression", "e.g. guitar"),
                      const Divider(color: Colors.white12),
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        activeColor: AppColors.primary,
                        title: const Text("Centre both inputs",
                            style:
                                TextStyle(color: AppColors.textPrimary, fontSize: 14)),
                        subtitle: const Text(
                            "On: voice and guitar in both ears. Off: input 1 "
                            "left, input 2 right, for a stereo source.",
                            style: TextStyle(
                                color: AppColors.textMuted, fontSize: 12)),
                        value: service.centreInputs,
                        onChanged: (v) => service.setCentreInputs(v),
                      ),
                    ] else
                      const Text(
                        "Your voice device has one input. Pick an instrument "
                        "device above to mix both.",
                        style: TextStyle(color: AppColors.textMuted, fontSize: 12),
                      ),
                    ],
                    if (service.noiseSuppressionEnabled && (separate || split))
                      const Padding(
                        padding: EdgeInsets.only(top: 8),
                        child: Text(
                          "Whole-input noise suppression is on (Music mode "
                          "off). Turning on a channel here switches it off.",
                          style: TextStyle(
                              color: AppColors.warningText, fontSize: 12),
                        ),
                      ),
                  ],
                ),
              );
            },
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child:
                  const Text("DONE", style: TextStyle(color: AppColors.textMuted)),
            ),
          ],
        );
      },
    );
  }

  /// One round button in the call control bar.
  ///
  /// [active] marks a feature that is on (amber); [warning] marks something
  /// the others can't hear or see, like a muted mic (red outline);
  /// [danger] is the leave button.
  Widget _callControlButton({
    required bool isMobile,
    required IconData icon,
    required String tooltip,
    required VoidCallback? onPressed,
    bool active = false,
    bool warning = false,
    bool danger = false,
    bool wide = false,
    String? label,
  }) {
    final double size = isMobile ? 44 : 48;
    // "On" toggles are an amber tint, not solid amber, so the solid colours
    // stay reserved for the one thing that must stand out: Leave.
    final Color bg = danger
        ? AppColors.danger
        : active
            ? AppColors.primary.withOpacity(0.22)
            : warning
                ? AppColors.danger.withOpacity(0.18)
                : AppColors.surfaceRaised;
    final Color fg = onPressed == null
        ? AppColors.textMuted
        : warning
            ? AppColors.dangerText
            : active
                ? AppColors.primarySoft
                : AppColors.textPrimary;
    final Widget button = Tooltip(
      message: tooltip,
      child: Semantics(
        button: true,
        label: tooltip,
        excludeSemantics: true,
        child: Material(
          color: bg,
          shape: wide
              ? const StadiumBorder()
              : CircleBorder(
                  side: BorderSide(
                      color: warning
                          ? AppColors.danger.withOpacity(0.6)
                          : active
                              ? AppColors.primary.withOpacity(0.7)
                              : danger
                                  ? Colors.transparent
                                  : AppColors.outline)),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onPressed,
            child: SizedBox(
              width: wide ? size * 1.5 : size,
              height: size,
              child: Icon(icon, color: fg, size: isMobile ? 20 : 22),
            ),
          ),
        ),
      ),
    );
    // Text labels on desktop: icon-only controls make people hover to learn
    // what each one does.
    if (label == null || isMobile) return button;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        button,
        const SizedBox(height: 6),
        ExcludeSemantics(
          child: Text(label,
              style: TextStyle(
                  color: warning
                      ? AppColors.dangerText
                      : active
                          ? AppColors.primarySoft
                          : AppColors.textSecondary,
                  fontSize: 12,
                  fontWeight: FontWeight.w500)),
        ),
      ],
    );
  }

  /// Thin divider between groups of call controls (sound | camera | share).
  Widget _controlGroupDivider(bool isMobile) => Container(
        width: 1,
        height: isMobile ? 28 : 32,
        margin: EdgeInsets.symmetric(horizontal: isMobile ? 8 : 12),
        color: AppColors.outline,
      );

  /// Asks before leaving, since the leave button sits next to the camera
  /// toggle and ending a lesson by accident is costly.
  Future<void> _confirmLeaveCall(WebRTCService service, AuthService auth) async {
    final leave = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text("Leave the lesson?"),
        content: const Text(
            "You can join again from the channel."),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text("Stay"),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: AppColors.danger),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text("Leave"),
          ),
        ],
      ),
    );
    if (leave == true && mounted) _leaveCall(service, auth);
  }

  // Call dashboard controls
  Widget _buildCallControls(WebRTCService service, AuthService auth) {
    final bool isMobile = MediaQuery.of(context).size.width < Breakpoints.mobile;


    final double gap = isMobile ? 8 : 12;
    final bool screenShareBlocked =
        _firestoreScreenSharerUid != null && !service.isScreenSharing;

    Widget buttons = Row(
      mainAxisAlignment: MainAxisAlignment.center,
      mainAxisSize: MainAxisSize.min,
      children: [
        // Music mode = the guitar is sent unprocessed (noise suppression off).
        _callControlButton(
          label: "Music mode",
          isMobile: isMobile,
          icon: Icons.graphic_eq,
          active: !service.noiseSuppressionEnabled,
          tooltip: service.noiseSuppressionEnabled
              ? "Turn on Music mode (original sound)"
              : "Music mode is on: turn on noise suppression",
          onPressed: () => service.toggleNoiseSuppression(),
        ),
        SizedBox(width: gap),

        // Per-input controls (two-input audio interfaces)
        if (service.audioDevices.isNotEmpty) ...[
          _callControlButton(
            label: "Inputs",
            isMobile: isMobile,
            icon: Icons.tune,
            active: service.channelMixerActive,
            tooltip: "Audio inputs",
            onPressed: () => _showInputChannelsDialog(service),
          ),
          SizedBox(width: gap),
        ],

        _callControlButton(
          label: service.isMuted ? "Unmute" : "Mute",
          isMobile: isMobile,
          icon: service.isMuted ? Icons.mic_off : Icons.mic,
          warning: service.isMuted,
          tooltip: service.isMuted ? "Unmute" : "Mute",
          onPressed: () => service.toggleMute(),
        ),
        _controlGroupDivider(isMobile),

        _callControlButton(
          label: service.isCameraOn ? "Camera" : "Camera off",
          isMobile: isMobile,
          icon: service.isCameraOn ? Icons.videocam : Icons.videocam_off,
          warning: !service.isCameraOn,
          tooltip: service.isCameraOn ? "Turn camera off" : "Turn camera on",
          onPressed: () => service.toggleCamera(),
        ),
        SizedBox(width: gap),

        // Second Camera (picking hand)
        _callControlButton(
          label: "Hand cam",
          isMobile: isMobile,
          icon: Icons.back_hand_outlined,
          active: service.isSecondCameraOn,
          tooltip: service.isSecondCameraOn
              ? 'Turn off second camera'
              : 'Add a second camera (picking hand)',
          onPressed: () => _toggleSecondCamera(service),
        ),
        _controlGroupDivider(isMobile),

        _callControlButton(
          label: service.isScreenSharing ? "Stop share" : "Share",
          isMobile: isMobile,
          icon: service.isScreenSharing
              ? Icons.stop_screen_share_outlined
              : Icons.screen_share_outlined,
          active: service.isScreenSharing,
          tooltip: service.isScreenSharing
              ? 'Stop sharing'
              : (screenShareBlocked
                  ? 'Someone else is sharing their screen'
                  : 'Share screen'),
          onPressed: screenShareBlocked
              ? null
              : () {
                  if (service.isScreenSharing) {
                    _stopScreenShare(service, auth);
                  } else {
                    _startScreenShare(service, auth);
                  }
                },
        ),
        SizedBox(width: gap),

        _callControlButton(
          label: "Chat",
          isMobile: isMobile,
          icon: Icons.chat_bubble_outline,
          active: _isChatOpen,
          tooltip: _isChatOpen ? "Hide chat" : "Show chat",
          onPressed: () {
            if (isMobile) {
              _isChatOpen = true;
              _showMobileChatBottomSheet(context, service, auth);
            } else {
              setState(() {
                _isChatOpen = !_isChatOpen;
              });
              if (_isChatOpen) {
                _scrollToBottom();
              }
            }
          },
        ),
        SizedBox(width: isMobile ? 16 : 24),

        // Leave: asks first, so a stray click doesn't end the lesson.
        _callControlButton(
          label: "Leave",
          isMobile: isMobile,
          icon: Icons.call_end,
          danger: true,
          wide: true,
          tooltip: "Leave lesson",
          onPressed: () => _confirmLeaveCall(service, auth),
        ),
      ],
    );

    return Container(
      padding:
          EdgeInsets.symmetric(horizontal: 24, vertical: isMobile ? 12 : 14),
      decoration: const BoxDecoration(
        color: AppColors.surface,
        border: Border(top: BorderSide(color: AppColors.outline)),
      ),
      child: isMobile
          ? Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                FittedBox(fit: BoxFit.scaleDown, child: buttons),
              ],
            )
          : Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                buttons,
              ],
            ),
    );
  }

  // Pre-join form screen
  Widget _buildJoinRoomView(BuildContext context, WebRTCService webrtcService,
      AuthService authService) {
    final double screenWidth = MediaQuery.of(context).size.width;
    final bool isWide = screenWidth >= Breakpoints.wide;
    final bool isMobile = screenWidth < 600;

    // Starting a lesson is the main job of this page, so it comes first
    // (left on wide screens, top on phones); the schedule supports it.
    if (isWide) {
      return SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(40, 36, 40, 40),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1040),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _buildHomeGreeting(authService),
                const SizedBox(height: 28),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      flex: 6,
                      child: _buildJoinRoomForm(
                          context, webrtcService, authService,
                          isMobile: false),
                    ),
                    const SizedBox(width: 24),
                    Expanded(
                      flex: 5,
                      child: _buildMeetingsDashboard(context, authService),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      );
    } else {
      return SingleChildScrollView(
        padding: EdgeInsets.all(isMobile ? 16.0 : 24.0),
        child: Center(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _buildHomeGreeting(authService),
              const SizedBox(height: 20),
              _buildJoinRoomForm(context, webrtcService, authService,
                  isMobile: true),
              const SizedBox(height: 20),
              _buildMeetingsDashboard(context, authService),
            ],
          ),
        ),
      );
    }
  }

  /// Page heading for Home: who is signed in and what's next today.
  Widget _buildHomeGreeting(AuthService auth) {
    final hour = DateTime.now().hour;
    final greeting = hour < 12
        ? "Good morning"
        : hour < 18
            ? "Good afternoon"
            : "Good evening";
    final name = auth.currentUser?.displayName.trim() ?? '';
    final today = _scheduledMeetings.where((m) {
      final ts = m['scheduledTime'];
      return ts is DateTime && DateUtils.isSameDay(ts, DateTime.now());
    }).length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          name.isEmpty ? greeting : "$greeting, $name",
          style: const TextStyle(
              color: AppColors.textPrimary,
              fontFamily: AppFonts.display,
              fontSize: 28,
              fontWeight: FontWeight.w700,
              letterSpacing: -0.5),
        ),
        const SizedBox(height: 6),
        Text(
          today == 0
              ? "No lessons on your calendar today."
              : today == 1
                  ? "You have 1 lesson today."
                  : "You have $today lessons today.",
          style: const TextStyle(color: AppColors.textSecondary, fontSize: 15),
        ),
      ],
    );
  }

  Widget _buildMeetingsDashboard(BuildContext context, AuthService auth) {
    return Container(
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: Border.all(color: AppColors.outline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Text(
                "Upcoming lessons",
                style: TextStyle(
                    color: AppColors.textPrimary,
                    fontWeight: FontWeight.w800,
                    fontFamily: AppFonts.display,
                    fontSize: 20),
              ),
              IconButton(
                icon: const Icon(Icons.add_circle,
                    color: AppColors.primary, size: 28),
                tooltip: "Schedule a lesson",
                onPressed: () => _showScheduleMeetingDialog(auth),
              ),
            ],
          ),
          const SizedBox(height: 6),
          const Text(
            "Schedule a lesson and its room is set up for you when it starts.",
            style: TextStyle(color: AppColors.textMuted, fontSize: 12),
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              TextButton.icon(
                icon: Icon(Icons.list,
                    color: !_showCalendarView
                        ? AppColors.primary
                        : AppColors.textMuted,
                    size: 16),
                label: Text("List",
                    style: TextStyle(
                        color:
                            !_showCalendarView ? AppColors.textPrimary : AppColors.textMuted,
                        fontWeight: FontWeight.bold,
                        fontSize: 13)),
                onPressed: () {
                  setState(() {
                    _showCalendarView = false;
                  });
                },
              ),
              const SizedBox(width: 8),
              TextButton.icon(
                icon: Icon(Icons.calendar_month,
                    color: _showCalendarView
                        ? AppColors.primary
                        : AppColors.textMuted,
                    size: 16),
                label: Text("Calendar",
                    style: TextStyle(
                        color:
                            _showCalendarView ? AppColors.textPrimary : AppColors.textMuted,
                        fontWeight: FontWeight.bold,
                        fontSize: 13)),
                onPressed: () {
                  setState(() {
                    _showCalendarView = true;
                  });
                },
              ),
            ],
          ),
          const SizedBox(height: 12),
          if (_showCalendarView)
            _buildCalendarGridView(context, auth)
          else ...[
            if (_scheduledMeetings.isEmpty)
              Container(
                padding: const EdgeInsets.all(32),
                decoration: BoxDecoration(
                  color: AppColors.surfaceRaised,
                  borderRadius: BorderRadius.circular(16),
                ),
                child: const Center(
                  child: Text(
                    "No lessons scheduled yet. Use + to schedule one.",
                    textAlign: TextAlign.center,
                    style: TextStyle(color: AppColors.textMuted, fontSize: 13),
                  ),
                ),
              )
            else
              ListView.builder(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                itemCount: _scheduledMeetings.length,
                itemBuilder: (context, index) {
                  final meeting = _scheduledMeetings[index];
                  final roomId = meeting['roomId'] ?? '';
                  final hostName = meeting['hostName'] ?? 'Unknown Host';
                  final invitees = List<String>.from(meeting['invitees'] ?? []);
                  final colorHex = meeting['color'] ?? '#8B5CF6';
                  final categoryColor =
                      Color(int.parse(colorHex.replaceAll('#', '0xFF')));

                  final ts = meeting['scheduledTime'];
                  DateTime dateTime;
                  if (ts is DateTime) {
                    dateTime = ts;
                  } else {
                    dateTime = DateTime.now();
                  }

                  final formattedDate =
                      "${dateTime.day.toString().padLeft(2, '0')}/${dateTime.month.toString().padLeft(2, '0')}/${dateTime.year} at ${dateTime.hour.toString().padLeft(2, '0')}:${dateTime.minute.toString().padLeft(2, '0')}";

                  return Container(
                    margin: const EdgeInsets.only(bottom: 12),
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: AppColors.surfaceRaised,
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(
                          color: categoryColor.withOpacity(0.4), width: 1.5),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Expanded(
                              child: Text(
                                "Room: $roomId",
                                style: const TextStyle(
                                    color: AppColors.textPrimary,
                                    fontWeight: FontWeight.bold,
                                    fontSize: 14),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            Row(
                              children: [
                                IconButton(
                                  icon: const Icon(Icons.share,
                                      color: AppColors.textMuted, size: 18),
                                  tooltip: "Export to Google Calendar",
                                  padding: EdgeInsets.zero,
                                  constraints: const BoxConstraints(),
                                  onPressed: () =>
                                      _exportToGoogleCalendar(meeting),
                                ),
                                const SizedBox(width: 12),
                                InkWell(
                                  onTap: () {
                                    setState(() {
                                      _roomController.text = roomId;
                                      if (invitees.isNotEmpty) {
                                        _inviteEmails.setEmails(invitees);
                                      }
                                    });
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      SnackBar(
                                          content: Text(
                                              "Selected meeting room: $roomId")),
                                    );
                                  },
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 12, vertical: 6),
                                    decoration: BoxDecoration(
                                      color: categoryColor,
                                      borderRadius: BorderRadius.circular(8),
                                    ),
                                    child: const Text(
                                      "USE CONFIG",
                                      style: TextStyle(
                                          color: AppColors.textPrimary,
                                          fontWeight: FontWeight.bold,
                                          fontSize: 12),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Row(
                          children: [
                            const Icon(Icons.calendar_today,
                                color: AppColors.textMuted, size: 12),
                            const SizedBox(width: 6),
                            Text(
                              formattedDate,
                              style: const TextStyle(
                                  color: AppColors.textSecondary, fontSize: 12),
                            ),
                          ],
                        ),
                        const SizedBox(height: 4),
                        Row(
                          children: [
                            const Icon(Icons.person,
                                color: AppColors.textMuted, size: 12),
                            const SizedBox(width: 6),
                            Text(
                              "Host: $hostName",
                              style: const TextStyle(
                                  color: AppColors.textMuted, fontSize: 12),
                            ),
                          ],
                        ),
                        if (invitees.isNotEmpty) ...[
                          const SizedBox(height: 4),
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Icon(Icons.group,
                                  color: AppColors.textMuted, size: 12),
                              const SizedBox(width: 6),
                              Expanded(
                                child: Text(
                                  "Invitees: ${invitees.join(', ')}",
                                  style: const TextStyle(
                                      color: AppColors.textMuted, fontSize: 12),
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ],
                          ),
                        ],
                      ],
                    ),
                  );
                },
              ),
          ]
        ],
      ),
    );
  }

  Widget _buildCalendarGridView(BuildContext context, AuthService auth) {
    final year = _calendarFocusedMonth.year;
    final month = _calendarFocusedMonth.month;
    final firstDayOfMonth = DateTime(year, month, 1);
    final lastDayOfMonth = DateTime(year, month + 1, 0);
    final daysInMonth = lastDayOfMonth.day;

    int startWeekdayOffset = firstDayOfMonth.weekday;
    if (startWeekdayOffset == 7) {
      startWeekdayOffset = 0; // Sunday is 0
    }

    final totalCells = ((startWeekdayOffset + daysInMonth) / 7.0).ceil() * 7;

    final List<String> monthNames = [
      "January",
      "February",
      "March",
      "April",
      "May",
      "June",
      "July",
      "August",
      "September",
      "October",
      "November",
      "December"
    ];

    final String monthName = monthNames[month - 1];

    return Column(
      children: [
        // Navigation Month Header
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            IconButton(
              icon: const Icon(Icons.chevron_left, color: AppColors.textSecondary),
              onPressed: () {
                setState(() {
                  _calendarFocusedMonth = DateTime(year, month - 1, 1);
                });
              },
            ),
            Text(
              "$monthName $year",
              style: const TextStyle(
                  color: AppColors.textPrimary,
                  fontWeight: FontWeight.bold,
                  fontSize: 16),
            ),
            IconButton(
              icon: const Icon(Icons.chevron_right, color: AppColors.textSecondary),
              onPressed: () {
                setState(() {
                  _calendarFocusedMonth = DateTime(year, month + 1, 1);
                });
              },
            ),
          ],
        ),
        const SizedBox(height: 8),

        // Weekdays Header Row
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceAround,
          children: ["Su", "Mo", "Tu", "We", "Th", "Fr", "Sa"].map((day) {
            return Expanded(
              child: Center(
                child: Text(
                  day,
                  style: const TextStyle(
                      color: AppColors.textMuted,
                      fontSize: 12,
                      fontWeight: FontWeight.bold),
                ),
              ),
            );
          }).toList(),
        ),
        const SizedBox(height: 6),

        // Grid view for days
        GridView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          itemCount: totalCells,
          gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: 7,
            mainAxisSpacing: 4,
            crossAxisSpacing: 4,
            // Fixed row height keeps the month compact, so the selected
            // day's lessons stay in view below it.
            mainAxisExtent: 42,
          ),
          itemBuilder: (context, index) {
            DateTime cellDate;
            bool isCurrentMonth = true;

            if (index < startWeekdayOffset) {
              final prevMonthLastDay = DateTime(year, month, 0).day;
              final dayNum = prevMonthLastDay - startWeekdayOffset + index + 1;
              cellDate = DateTime(year, month - 1, dayNum);
              isCurrentMonth = false;
            } else if (index >= startWeekdayOffset &&
                index < startWeekdayOffset + daysInMonth) {
              final dayNum = index - startWeekdayOffset + 1;
              cellDate = DateTime(year, month, dayNum);
            } else {
              final dayNum = index - startWeekdayOffset - daysInMonth + 1;
              cellDate = DateTime(year, month + 1, dayNum);
              isCurrentMonth = false;
            }

            final bool isSelected =
                _selectedCalendarDay.year == cellDate.year &&
                    _selectedCalendarDay.month == cellDate.month &&
                    _selectedCalendarDay.day == cellDate.day;

            final bool isToday = DateTime.now().year == cellDate.year &&
                DateTime.now().month == cellDate.month &&
                DateTime.now().day == cellDate.day;

            // Find meetings on this day
            final dayMeetings = _scheduledMeetings.where((m) {
              final ts = m['scheduledTime'];
              DateTime mDate;
              if (ts is DateTime) {
                mDate = ts;
              } else {
                return false;
              }
              return mDate.year == cellDate.year &&
                  mDate.month == cellDate.month &&
                  mDate.day == cellDate.day;
            }).toList();

            return InkWell(
              onTap: () {
                setState(() {
                  _selectedCalendarDay = cellDate;
                });
              },
              child: Container(
                decoration: BoxDecoration(
                  color: isSelected
                      ? AppColors.primary.withOpacity(0.25)
                      : isToday
                          ? AppColors.surfaceRaised
                          : Colors.transparent,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: isSelected
                        ? AppColors.primary
                        : isToday
                            ? AppColors.primary.withOpacity(0.4)
                            : Colors.transparent,
                    width: 1.5,
                  ),
                ),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(
                      "${cellDate.day}",
                      style: TextStyle(
                        color: isCurrentMonth ? AppColors.textPrimary : AppColors.textMuted,
                        fontWeight: isToday || isSelected
                            ? FontWeight.bold
                            : FontWeight.normal,
                        fontSize: 13,
                      ),
                    ),
                    if (dayMeetings.isNotEmpty) ...[
                      const SizedBox(height: 3),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: dayMeetings.take(3).map((m) {
                          final colorHex = m['color'] ?? '#8B5CF6';
                          final dotColor = Color(
                              int.parse(colorHex.replaceAll('#', '0xFF')));
                          return Container(
                            margin: const EdgeInsets.symmetric(horizontal: 1.5),
                            width: 6,
                            height: 6,
                            decoration: BoxDecoration(
                              color: dotColor,
                              shape: BoxShape.circle,
                            ),
                          );
                        }).toList(),
                      ),
                    ],
                  ],
                ),
              ),
            );
          },
        ),

        const SizedBox(height: 16),
        const Divider(color: AppColors.outline, height: 1),
        const SizedBox(height: 16),

        // Selected Day Details Header
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              DateUtils.isSameDay(_selectedCalendarDay, DateTime.now())
                  ? "Today's lessons"
                  : "Lessons on ${_selectedCalendarDay.day.toString().padLeft(2, '0')}/${_selectedCalendarDay.month.toString().padLeft(2, '0')}/${_selectedCalendarDay.year}",
              style: const TextStyle(
                  color: AppColors.textPrimary,
                  fontWeight: FontWeight.bold,
                  fontSize: 14),
            ),
            InkWell(
              onTap: () async {
                // Open scheduling dialog with this date pre-selected
                final roomIdController = TextEditingController(
                    text: 'room-${Random().nextInt(900000) + 100000}');
                final inviteesController = EmailChipController();
                DateTime selectedDateTime = DateTime(
                  _selectedCalendarDay.year,
                  _selectedCalendarDay.month,
                  _selectedCalendarDay.day,
                  DateTime.now().hour,
                  (DateTime.now().minute / 10).ceil() * 10,
                );
                String selectedColor = '#E9A23B';

                await showDialog(
                  context: context,
                  builder: (context) {
                    return StatefulBuilder(
                      builder: (context, setDialogState) {
                        return AlertDialog(
                          backgroundColor: AppColors.surface,
                          shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(16)),
                          title: const Text("Schedule a lesson",
                              style: TextStyle(
                                  color: AppColors.textPrimary,
                                  fontWeight: FontWeight.bold)),
                          content: SingleChildScrollView(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const Text("ROOM ID",
                                    style: TextStyle(
                                        color: AppColors.textMuted,
                                        fontSize: 12,
                                        fontWeight: FontWeight.bold)),
                                const SizedBox(height: 6),
                                TextField(
                                  controller: roomIdController,
                                  style: const TextStyle(color: AppColors.textPrimary),
                                  decoration:
                                      _inputDecoration(Icons.meeting_room),
                                ),
                                const SizedBox(height: 16),
                                const Text("INVITE BY EMAIL",
                                    style: TextStyle(
                                        color: AppColors.textMuted,
                                        fontSize: 12,
                                        fontWeight: FontWeight.bold)),
                                const SizedBox(height: 6),
                                EmailChipInput(controller: inviteesController),
                                const SizedBox(height: 16),
                                const Text("DATE & TIME",
                                    style: TextStyle(
                                        color: AppColors.textMuted,
                                        fontSize: 12,
                                        fontWeight: FontWeight.bold)),
                                const SizedBox(height: 8),
                                InkWell(
                                  onTap: () async {
                                    final date = await showDatePicker(
                                      context: context,
                                      initialDate: selectedDateTime,
                                      firstDate: DateTime.now(),
                                      lastDate: DateTime.now()
                                          .add(const Duration(days: 365)),
                                    );
                                    if (date != null) {
                                      final time = await showTimePicker(
                                        context: context,
                                        initialTime: TimeOfDay.fromDateTime(
                                            selectedDateTime),
                                      );
                                      if (time != null) {
                                        setDialogState(() {
                                          selectedDateTime = DateTime(
                                              date.year,
                                              date.month,
                                              date.day,
                                              time.hour,
                                              time.minute);
                                        });
                                      }
                                    }
                                  },
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 16, vertical: 12),
                                    decoration: BoxDecoration(
                                      color: AppColors.surfaceRaised,
                                      borderRadius: BorderRadius.circular(12),
                                    ),
                                    child: Row(
                                      mainAxisAlignment:
                                          MainAxisAlignment.spaceBetween,
                                      children: [
                                        Text(
                                          "${selectedDateTime.day.toString().padLeft(2, '0')}/${selectedDateTime.month.toString().padLeft(2, '0')}/${selectedDateTime.year} at ${selectedDateTime.hour.toString().padLeft(2, '0')}:${selectedDateTime.minute.toString().padLeft(2, '0')}",
                                          style: const TextStyle(
                                              color: AppColors.textPrimary,
                                              fontSize: 13),
                                        ),
                                        const Icon(Icons.calendar_today,
                                            color: AppColors.primary, size: 18),
                                      ],
                                    ),
                                  ),
                                ),
                                const SizedBox(height: 16),
                                const Text("SELECT COLOR CATEGORY",
                                    style: TextStyle(
                                        color: AppColors.textMuted,
                                        fontSize: 12,
                                        fontWeight: FontWeight.bold)),
                                const SizedBox(height: 8),
                                Row(
                                  mainAxisAlignment:
                                      MainAxisAlignment.spaceAround,
                                  children: [
                                    '#8B5CF6', // Violet
                                    '#10B981', // Emerald
                                    '#E9A23B', // Amber
                                    '#EF4444', // Crimson
                                    '#6366F1', // Indigo
                                  ].map((hexStr) {
                                    final color = Color(int.parse(
                                        hexStr.replaceAll('#', '0xFF')));
                                    final isSelected = selectedColor == hexStr;
                                    return InkWell(
                                      onTap: () {
                                        setDialogState(() {
                                          selectedColor = hexStr;
                                        });
                                      },
                                      child: Container(
                                        width: 32,
                                        height: 32,
                                        decoration: BoxDecoration(
                                          color: color,
                                          shape: BoxShape.circle,
                                          border: Border.all(
                                            color: isSelected
                                                ? AppColors.textPrimary
                                                : Colors.transparent,
                                            width: 2.5,
                                          ),
                                          boxShadow: isSelected
                                              ? [
                                                  BoxShadow(
                                                    color:
                                                        color.withOpacity(0.5),
                                                    blurRadius: 8,
                                                    spreadRadius: 2,
                                                  )
                                                ]
                                              : null,
                                        ),
                                      ),
                                    );
                                  }).toList(),
                                ),
                              ],
                            ),
                          ),
                          actions: [
                            TextButton(
                              onPressed: () => Navigator.pop(context),
                              child: const Text("CANCEL",
                                  style: TextStyle(color: AppColors.textMuted)),
                            ),
                            ElevatedButton(
                              style: ElevatedButton.styleFrom(
                                  backgroundColor: AppColors.primary),
                              onPressed: () async {
                                final targetRoomId =
                                    roomIdController.text.trim();
                                if (targetRoomId.isEmpty) return;

                                if (!inviteesController.commitPending()) return;
                                final inviteesList = inviteesController.emails;

                                if (auth.isMockMode) {
                                  setState(() {
                                    _scheduledMeetings.add({
                                      'id': DateTime.now()
                                          .millisecondsSinceEpoch
                                          .toString(),
                                      'roomId': targetRoomId,
                                      'hostId': auth.currentUser!.uid,
                                      'hostName': auth.currentUser!.displayName,
                                      'scheduledTime': selectedDateTime,
                                      'invitees': inviteesList,
                                      'color': selectedColor,
                                    });
                                  });
                                } else {
                                  await _backend.meetings.scheduleMeeting({
                                    'roomId': targetRoomId,
                                    'hostId': auth.currentUser!.uid,
                                    'hostName': auth.currentUser!.displayName,
                                    'scheduledTime': selectedDateTime,
                                    'invitees': inviteesList,
                                    'color': selectedColor,
                                  });
                                }
                                Navigator.pop(context);
                              },
                              child: const Text("SCHEDULE",
                                  style: TextStyle(color: AppColors.onPrimary)),
                            ),
                          ],
                        );
                      },
                    );
                  },
                );
              },
              child: Row(
                children: [
                  const Icon(Icons.add, color: AppColors.primary, size: 14),
                  const SizedBox(width: 4),
                  const Text(
                    "Add lesson",
                    style: TextStyle(
                        color: AppColors.primaryText,
                        fontSize: 12,
                        fontWeight: FontWeight.bold),
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),

        _buildSelectedDayMeetingsList(auth),
      ],
    );
  }

  Widget _buildSelectedDayMeetingsList(AuthService auth) {
    final dayMeetings = _scheduledMeetings.where((m) {
      final ts = m['scheduledTime'];
      DateTime mDate;
      if (ts is DateTime) {
        mDate = ts;
      } else {
        return false;
      }
      return mDate.year == _selectedCalendarDay.year &&
          mDate.month == _selectedCalendarDay.month &&
          mDate.day == _selectedCalendarDay.day;
    }).toList();

    if (dayMeetings.isEmpty) {
      return Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(vertical: 24, horizontal: 16),
        decoration: BoxDecoration(
          color: AppColors.surfaceRaised,
          borderRadius: BorderRadius.circular(16),
        ),
        child: const Center(
          child: Text(
            "Nothing scheduled for this day yet.",
            style: TextStyle(color: AppColors.textMuted, fontSize: 12),
          ),
        ),
      );
    }

    return Column(
      children: dayMeetings.map((meeting) {
        final roomId = meeting['roomId'] ?? '';
        final hostName = meeting['hostName'] ?? 'Unknown Host';
        final invitees = List<String>.from(meeting['invitees'] ?? []);
        final colorHex = meeting['color'] ?? '#8B5CF6';
        final categoryColor =
            Color(int.parse(colorHex.replaceAll('#', '0xFF')));

        final ts = meeting['scheduledTime'];
        DateTime dateTime;
        if (ts is DateTime) {
          dateTime = ts;
        } else {
          dateTime = DateTime.now();
        }

        final formattedTime =
            "${dateTime.hour.toString().padLeft(2, '0')}:${dateTime.minute.toString().padLeft(2, '0')}";

        return Container(
          margin: const EdgeInsets.only(bottom: 12),
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: AppColors.surfaceRaised,
            borderRadius: BorderRadius.circular(16),
            border:
                Border.all(color: categoryColor.withOpacity(0.4), width: 1.5),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Expanded(
                    child: Text(
                      "Room: $roomId",
                      style: const TextStyle(
                          color: AppColors.textPrimary,
                          fontWeight: FontWeight.bold,
                          fontSize: 14),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  Row(
                    children: [
                      IconButton(
                        icon: const Icon(Icons.share,
                            color: AppColors.textMuted, size: 18),
                        tooltip: "Export to Google Calendar",
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(),
                        onPressed: () => _exportToGoogleCalendar(meeting),
                      ),
                      const SizedBox(width: 12),
                      InkWell(
                        onTap: () {
                          setState(() {
                            _roomController.text = roomId;
                            if (invitees.isNotEmpty) {
                              _inviteEmails.setEmails(invitees);
                            }
                          });
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                                content:
                                    Text("Selected meeting room: $roomId")),
                          );
                        },
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 10, vertical: 5),
                          decoration: BoxDecoration(
                            color: categoryColor,
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: const Text(
                            "USE CONFIG",
                            style: TextStyle(
                                color: AppColors.textPrimary,
                                fontWeight: FontWeight.bold,
                                fontSize: 12),
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  const Icon(Icons.access_time,
                      color: AppColors.textMuted, size: 12),
                  const SizedBox(width: 6),
                  Text(
                    "Time: $formattedTime",
                    style: const TextStyle(color: AppColors.textSecondary, fontSize: 12),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Row(
                children: [
                  const Icon(Icons.person, color: AppColors.textMuted, size: 12),
                  const SizedBox(width: 6),
                  Text(
                    "Host: $hostName",
                    style: const TextStyle(color: AppColors.textMuted, fontSize: 12),
                  ),
                ],
              ),
              if (invitees.isNotEmpty) ...[
                const SizedBox(height: 4),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Icon(Icons.group, color: AppColors.textMuted, size: 12),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        "Invitees: ${invitees.join(', ')}",
                        style: const TextStyle(
                            color: AppColors.textMuted, fontSize: 12),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
              ],
            ],
          ),
        );
      }).toList(),
    );
  }

  Widget _buildJoinRoomForm(
    BuildContext context,
    WebRTCService webrtcService,
    AuthService authService, {
    required bool isMobile,
    bool isDialog = false,
  }) {
    return Container(
      padding: isDialog
          ? const EdgeInsets.all(8.0)
          : EdgeInsets.all(isMobile ? 20.0 : 28.0),
      decoration: isDialog
          ? null
          : BoxDecoration(
              color: AppColors.surface,
              borderRadius: BorderRadius.circular(AppRadius.lg),
              border: Border.all(color: AppColors.outline),
            ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          // Error state indicator
          if (_isRejected)
            Container(
              margin: const EdgeInsets.only(bottom: 20),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: AppColors.danger.withOpacity(0.15),
                borderRadius: BorderRadius.circular(8),
                border:
                    Border.all(color: AppColors.danger.withOpacity(0.4)),
              ),
              child: const Text(
                "Your request to join this session was denied by the host.",
                style: TextStyle(color: AppColors.dangerText, fontSize: 13),
              ),
            ),

          const Text(
            "Start or join a lesson",
            style: TextStyle(
                color: AppColors.textPrimary, fontWeight: FontWeight.w700, fontFamily: AppFonts.display, fontSize: 22),
          ),
          const SizedBox(height: 6),
          const Text(
            "Pick a room, choose who can join, then connect.",
            style: TextStyle(color: AppColors.textSecondary, fontSize: 14),
          ),
          const SizedBox(height: 24),

          // Room Input
          TextField(
            controller: _roomController,
            enabled: !isDialog,
            style: const TextStyle(color: AppColors.textPrimary),
            decoration: _inputDecoration(
              Icons.meeting_room_outlined,
              label: "Room name",
              suffixIcon: isDialog
                  ? null
                  : Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          icon: const Icon(Icons.casino_outlined,
                              color: AppColors.textSecondary),
                          tooltip: "Random room name",
                          onPressed: _generateRandomRoomId,
                        ),
                        IconButton(
                          icon:
                              const Icon(Icons.link, color: AppColors.textSecondary),
                          tooltip: "Copy invite link",
                          onPressed: () {
                            final roomId = _roomController.text.trim();
                            if (roomId.isNotEmpty) {
                              _copyInviteLink(roomId);
                            } else {
                              ScaffoldMessenger.of(context).showSnackBar(
                                const SnackBar(
                                    content:
                                        Text("Enter a room name first")),
                              );
                            }
                          },
                        ),
                      ],
                    ),
            ),
          ),
          const SizedBox(height: 16),

          // Username Input
          TextField(
            controller: _usernameController,
            style: const TextStyle(color: AppColors.textPrimary),
            decoration: _inputDecoration(Icons.person_outline, label: "Your name"),
          ),
          const SizedBox(height: 20),

          // Call Type Selector
          const Text("Lesson type", style: _fieldLabelStyle),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: _buildTypeRadioButton(
                  title: "Private lesson",
                  subtitle: "1 teacher, 1 student",
                  value: "p2p",
                  groupValue: _selectedCallType,
                  onChanged: (val) {
                    setState(() {
                      _selectedCallType = val!;
                    });
                  },
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: _buildTypeRadioButton(
                  title: "Group class",
                  subtitle: "Up to $_maxParticipants people",
                  value: "sfu",
                  groupValue: _selectedCallType,
                  onChanged: (val) {
                    setState(() {
                      _selectedCallType = val!;
                    });
                  },
                ),
              ),
            ],
          ),
          const SizedBox(height: 20),

          // Config bounds visible if group SFU is active
          if (_selectedCallType == 'sfu') ...[
            // Participant Cap & Duration limit indicator
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text("Class size", style: _fieldLabelStyle),
                      const SizedBox(height: 8),
                      Container(
                        height: 48,
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        decoration: BoxDecoration(
                          color: AppColors.surfaceRaised,
                          borderRadius: BorderRadius.circular(AppRadius.md),
                        ),
                        child: DropdownButtonHideUnderline(
                          child: DropdownButton<int>(
                            isExpanded: true,
                            dropdownColor: AppColors.surfaceRaised,
                            value: _maxParticipants,
                            items: [2, 3, 4, 5].map((val) {
                              return DropdownMenuItem<int>(
                                value: val,
                                child: Text("Up to $val people",
                                    style: const TextStyle(
                                        color: AppColors.textPrimary, fontSize: 14)),
                              );
                            }).toList(),
                            onChanged: (newVal) {
                              if (newVal != null) {
                                setState(() {
                                  _maxParticipants = newVal;
                                });
                              }
                            },
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text("Time limit", style: _fieldLabelStyle),
                      const SizedBox(height: 8),
                      Container(
                        height: 48,
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        alignment: Alignment.centerLeft,
                        decoration: BoxDecoration(
                          color: AppColors.surfaceRaised,
                          borderRadius: BorderRadius.circular(AppRadius.md),
                        ),
                        child: const Row(
                          children: [
                            Icon(Icons.timer_outlined,
                                size: 18, color: AppColors.textSecondary),
                            SizedBox(width: 8),
                            Text(
                              "40 minutes",
                              style: TextStyle(
                                  color: AppColors.textPrimary, fontSize: 14),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                )
              ],
            ),
            const SizedBox(height: 20),
          ],

          // Invite-Only Room Option
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text("Invite only", style: _fieldLabelStyle),
                  SizedBox(height: 2),
                  Text(
                    "Only people you invite can join",
                    style: TextStyle(color: AppColors.textSecondary, fontSize: 13),
                  ),
                ],
              ),
              Switch(
                value: _inviteOnly,
                                onChanged: (val) {
                  setState(() {
                    _inviteOnly = val;
                  });
                },
              ),
            ],
          ),
          const SizedBox(height: 16),

          // Invited Emails (for lobby approvals bypass)
          if (!authService.isMockMode) ...[
            const Text("Invite by email (optional)", style: _fieldLabelStyle),
            const SizedBox(height: 8),
            EmailChipInput(controller: _inviteEmails),
            const SizedBox(height: 20),
          ],

          // Server address: a developer setting, only in debug builds.
          if (kDebugMode)
          Material(
            color: Colors.transparent,
            child: ExpansionTile(
              title: const Text("Server address (debug)",
                  style: TextStyle(color: AppColors.textSecondary, fontSize: 13)),
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 8, bottom: 16),
                  child: TextField(
                    controller: _wsUrlController,
                    style: const TextStyle(color: AppColors.textPrimary),
                    decoration: _inputDecoration(Icons.settings_ethernet),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 24),

          // Join Button
          SizedBox(
            width: double.infinity,
            height: 52,
            child: ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: AppColors.primary,
                foregroundColor: AppColors.onPrimary,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
                elevation: 0,
              ),
              onPressed: _isConnecting
                  ? null
                  : () async {
                      await _handleJoinCall(authService, webrtcService);
                      if (isDialog && webrtcService.isJoined && mounted) {
                        Navigator.pop(context);
                      }
                    },
              child: _isConnecting
                  ? const SizedBox(
                      width: 24,
                      height: 24,
                      child: CircularProgressIndicator(
                          color: AppColors.textPrimary, strokeWidth: 2.5),
                    )
                  : const Text("Join lesson"),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTypeRadioButton({
    required String title,
    String? subtitle,
    required String value,
    required String groupValue,
    required ValueChanged<String?> onChanged,
  }) {
    final bool isSelected = value == groupValue;
    return Semantics(
      button: true,
      selected: isSelected,
      child: GestureDetector(
      onTap: () => onChanged(value),
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 16),
        decoration: BoxDecoration(
          color: isSelected
              ? AppColors.primary.withOpacity(0.15)
              : AppColors.surfaceRaised,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: isSelected ? AppColors.primary : Colors.transparent,
            width: 1.5,
          ),
        ),
        child: Column(
          children: [
            Text(
              title,
              style: TextStyle(
                color: isSelected ? AppColors.textPrimary : AppColors.textSecondary,
                fontWeight: FontWeight.w600,
                fontSize: 14,
              ),
            ),
            if (subtitle != null) ...[
              const SizedBox(height: 2),
              Text(
                subtitle,
                style: TextStyle(
                  color: isSelected ? AppColors.primarySoft : AppColors.textMuted,
                  fontSize: 12,
                ),
              ),
            ],
          ],
        ),
      ),
    ),
    );
  }

  /// Field decoration from the app theme. Pass [label] so the field's name
  /// is part of the input (screen readers, autofill) rather than a loose Text.
  InputDecoration _inputDecoration(IconData icon,
      {Widget? suffixIcon, String? label}) {
    return InputDecoration(
      labelText: label,
      prefixIcon: Icon(icon, color: AppColors.textSecondary),
      suffixIcon: suffixIcon,
    );
  }

  void _onJoinedRoom(String roomId, bool isMockMode) {
    _joinTime = DateTime.now();
    _liveMessages.clear();
    _rightPanelTabIndex = 0;
    if (!isMockMode) {
      final showHistory = _firestoreRoomData?['showHistoryToGuests'] ?? true;
      final isHost = _firestoreRoomData?['hostId'] ==
          Provider.of<AuthService>(context, listen: false).currentUser?.uid;
      _setupChatSubscription(roomId, isHost || showHistory);
    } else {
      final exists = _mockRooms.any((r) => r['roomId'] == roomId);
      if (!exists) {
        setState(() {
          _mockRooms.insert(0, {
            'roomId': roomId,
            'name': roomId,
            'hostId': Provider.of<AuthService>(context, listen: false)
                    .currentUser
                    ?.uid ??
                'mockHost',
            'createdAt': DateTime.now(),
          });
        });
      }
    }
  }

  void _setupChatSubscription(String roomId, bool showHistory) {
    _chatSubscription?.cancel();

    _chatSubscription = _backend.chat
        .watchMessages(roomId, since: showHistory ? null : _joinTime)
        .listen((messages) {
      if (mounted) {
        setState(() {
          _liveMessages = messages;
        });
        _scrollToBottom();
      }
    });
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_chatScrollController.hasClients) {
        _chatScrollController.animateTo(
          _chatScrollController.position.maxScrollExtent,
          duration: const Duration(milliseconds: 300),
          curve: Curves.easeOut,
        );
      }
    });
  }

  Future<void> _sendChatMessage(WebRTCService webrtc, AuthService auth) async {
    final text = _chatInputController.text.trim();
    if (text.isEmpty) return;

    _chatInputController.clear();

    if (_editingMessage != null) {
      final msgId = _editingMessage!['id'];
      final replyToId = _editingMessage!['replyToId'];
      final replyToSenderName = _editingMessage!['replyToSenderName'];
      final replyToText = _editingMessage!['replyToText'];

      setState(() {
        _editingMessage = null;
      });

      if (auth.isMockMode) {
        webrtc.editMockChatMessage(msgId, text);
      } else {
        final roomId = _viewingRoomId;
        if (roomId == null) return;

        final Map<String, dynamic> msgPayload = {
          'text': text,
          if (replyToId != null) 'replyToId': replyToId,
          if (replyToSenderName != null) 'replyToSenderName': replyToSenderName,
          if (replyToText != null) 'replyToText': replyToText,
          'isEdited': true,
        };

        final String encryptedData =
            ChatEncryptor.encrypt(msgPayload, _roomSecretKey ?? '');

        try {
          await _backend.chat.updateMessage(roomId, msgId, {
            'encryptedData': encryptedData,
          });
        } catch (e) {
          debugPrint("Error updating message: $e");
        }
      }
      return;
    }

    String? replyToId;
    String? replyToSenderName;
    String? replyToText;

    if (_replyingTo != null) {
      replyToId = _replyingTo!['id'];
      replyToSenderName = _replyingTo!['senderName'];
      replyToText = _replyingTo!['text'];
      setState(() {
        _replyingTo = null;
      });
    }

    if (auth.isMockMode) {
      webrtc.sendMockChatMessage(
        text,
        roomId: _viewingRoomId,
        senderId: auth.currentUser?.uid,
        senderName: auth.currentUser?.displayName,
        replyToId: replyToId,
        replyToSenderName: replyToSenderName,
        replyToText: replyToText,
      );
      _scrollToBottom();
    } else {
      final roomId = _viewingRoomId;
      if (roomId == null) return;

      final Map<String, dynamic> msgPayload = {
        'text': text,
        if (replyToId != null) 'replyToId': replyToId,
        if (replyToSenderName != null) 'replyToSenderName': replyToSenderName,
        if (replyToText != null) 'replyToText': replyToText,
      };

      final String encryptedData =
          ChatEncryptor.encrypt(msgPayload, _roomSecretKey ?? '');

      final List<String> mentionedNames = _parseMentionNames(text);

      await _backend.chat.sendMessage(roomId, {
        'senderId': auth.currentUser!.uid,
        'senderName': auth.currentUser!.displayName,
        'encryptedData': encryptedData,
        if (mentionedNames.isNotEmpty) 'mentionedNames': mentionedNames,
      });
    }
  }

  Widget _buildLobbyDrawerContent(List<dynamic> pendingRequests) {
    return ListView.builder(
      itemCount: pendingRequests.length,
      itemBuilder: (context, index) {
        final req = pendingRequests[index];
        final uid = req['uid'];
        final name = req['displayName'];
        final email = req['email'];

        return Material(
          color: Colors.transparent,
          child: ListTile(
            title: Text(name,
                style: const TextStyle(
                    color: AppColors.textPrimary, fontWeight: FontWeight.w600)),
            subtitle: Text(email,
                style: const TextStyle(color: AppColors.textMuted, fontSize: 12)),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  icon:
                      const Icon(Icons.check_circle, color: AppColors.success),
                  onPressed: () => _acceptParticipant(uid, name, email),
                ),
                IconButton(
                  icon: const Icon(Icons.cancel, color: AppColors.danger),
                  onPressed: () => _denyParticipant(uid, name, email),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildChatPanel(WebRTCService webrtc, AuthService auth,
      {bool isMobile = false}) {
    final bool isHost = _firestoreRoomData != null &&
        _firestoreRoomData!['hostId'] == auth.currentUser?.uid;
    final List<Map<String, dynamic>> messages = auth.isMockMode
        ? webrtc
            .mockMessagesFor(_viewingRoomId ?? webrtc.roomId)
            .map((m) => {
                  'id': m.id,
                  'senderId': m.senderId,
                  'senderName': m.senderName,
                  'text': m.text,
                  'timestamp': m.timestamp,
                  'replyToId': m.replyToId,
                  'replyToSenderName': m.replyToSenderName,
                  'replyToText': m.replyToText,
                  'isEdited': m.isEdited,
                })
            .toList()
        : _liveMessages;

    return Column(
      children: [
        // Host history visibility control
        if (isHost && !auth.isMockMode)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            color: AppColors.surfaceRaised,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        "Show earlier messages to guests",
                        style: TextStyle(
                            color: AppColors.textPrimary,
                            fontSize: 13,
                            fontWeight: FontWeight.w600),
                      ),
                      Text(
                        "New guests can read the chat history",
                        style: TextStyle(
                            color: AppColors.textSecondary, fontSize: 12),
                      ),
                    ],
                  ),
                ),
                Switch(
                  value: _firestoreRoomData?['showHistoryToGuests'] ?? true,
                                    onChanged: (val) async {
                    final roomId = webrtc.roomId;
                    if (roomId != null) {
                      await _backend.rooms
                          .setShowHistoryToGuests(roomId, val);
                    }
                  },
                ),
              ],
            ),
          ),

        // Message list
        Expanded(
          child: messages.isEmpty
              ? _emptyState(
                  icon: Icons.chat_bubble_outline,
                  title: "No messages yet",
                  message: webrtc.isJoined
                      ? "Say hi to the class."
                      : "Say hi to the class, or start a lesson.",
                  action: webrtc.isJoined || _viewingRoomId == null
                      ? null
                      : ElevatedButton.icon(
                          icon: const Icon(Icons.video_call, size: 18),
                          label: const Text("Join lesson"),
                          onPressed: () {
                            if (_usernameController.text.isEmpty &&
                                auth.currentUser != null) {
                              _usernameController.text =
                                  auth.currentUser!.displayName;
                            }
                            _roomController.text = _viewingRoomId ?? '';
                            _handleJoinCall(auth, webrtc);
                          },
                        ),
                )
              : ListView.builder(
                  controller: _chatScrollController,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  itemCount: messages.length,
                  itemBuilder: (context, index) {
                    final msg = messages[index];
                    final String messageId = msg['id'] ?? '';
                    final String senderId = msg['senderId'] ?? '';
                    final String senderName = msg['senderName'] ?? 'User';
                    final String? encryptedData = msg['encryptedData'];
                    final dynamic ts = msg['timestamp'];

                    DateTime timestamp;
                    if (ts is DateTime) {
                      timestamp = ts;
                    } else {
                      timestamp = DateTime.now();
                    }

                    final String myId = auth.isMockMode
                        ? (webrtc.myUserId ?? auth.currentUser?.uid ?? '')
                        : (auth.currentUser?.uid ?? '');
                    final bool isSelf = senderId == myId;
                    final List<String>? mentionedNames =
                        (msg['mentionedNames'] as List?)?.cast<String>();
                    final String myFirstName = auth.isMockMode
                        ? ''
                        : (auth.currentUser?.displayName
                                .toLowerCase()
                                .split(' ')
                                .first ??
                            '');
                    final bool isMentioned = !isSelf &&
                        myFirstName.isNotEmpty &&
                        (mentionedNames?.contains(myFirstName) ?? false);

                    String text = '';
                    String? replyToId;
                    String? replyToSenderName;
                    String? replyToText;

                    bool isEdited = false;
                    if (auth.isMockMode) {
                      text = msg['text'] ?? '';
                      replyToId = msg['replyToId'];
                      replyToSenderName = msg['replyToSenderName'];
                      replyToText = msg['replyToText'];
                      isEdited = msg['isEdited'] ?? false;
                    } else {
                      if (encryptedData != null) {
                        final decrypted = ChatEncryptor.decrypt(
                            encryptedData, _roomSecretKey ?? '');
                        text = decrypted['text'] ?? '';
                        replyToId = decrypted['replyToId'];
                        replyToSenderName = decrypted['replyToSenderName'];
                        replyToText = decrypted['replyToText'];
                        isEdited = decrypted['isEdited'] ?? false;
                      } else {
                        text = msg['text'] ?? '';
                        isEdited = msg['isEdited'] ?? false;
                      }
                    }

                    final String type = msg['type'] ?? 'text';
                    if (senderId == 'system' || type == 'system') {
                      return Center(
                        child: Container(
                          margin: const EdgeInsets.symmetric(vertical: 8),
                          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                          decoration: BoxDecoration(
                            color: AppColors.surfaceRaised.withOpacity(0.5),
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: AppColors.outline),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(Icons.video_call, color: AppColors.success, size: 16),
                              const SizedBox(width: 8),
                              Text(
                                text,
                                style: const TextStyle(color: AppColors.textSecondary, fontSize: 12),
                              ),
                              const SizedBox(width: 8),
                              if (!webrtc.isJoined)
                                TextButton(
                                  style: TextButton.styleFrom(
                                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                                    minimumSize: Size.zero,
                                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                  ),
                                  onPressed: () {
                                    if (_usernameController.text.isEmpty && auth.currentUser != null) {
                                      _usernameController.text = auth.currentUser!.displayName;
                                    }
                                    _roomController.text = _viewingRoomId ?? '';
                                    _handleJoinCall(auth, webrtc);
                                  },
                                  child: const Text(
                                    "Join",
                                    style: TextStyle(
                                      color: AppColors.primaryText,
                                      fontWeight: FontWeight.bold,
                                      fontSize: 12,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      );
                    }

                    final Widget bubble = Container(
                      margin: const EdgeInsets.symmetric(vertical: 4),
                      constraints: BoxConstraints(
                        maxWidth: min(
                            MediaQuery.of(context).size.width * 0.75, 560),
                      ),
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 8),
                      decoration: BoxDecoration(
                        color: isSelf
                            ? AppColors.selfBubble
                            : AppColors.surfaceRaised,
                        borderRadius: BorderRadius.only(
                          topLeft: const Radius.circular(12),
                          topRight: const Radius.circular(12),
                          bottomLeft: Radius.circular(isSelf ? 12 : 0),
                          bottomRight: Radius.circular(isSelf ? 0 : 12),
                        ),
                      ),
                      // Shrink-wrap to the text; the timestamp row would otherwise
                      // stretch every bubble to its maximum width.
                      child: IntrinsicWidth(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (!isSelf)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 2),
                              child: Text(
                                senderName,
                                style: const TextStyle(
                                  color: AppColors.primaryText,
                                  fontSize: 12,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ),
                          if (replyToText != null)
                            Container(
                              margin: const EdgeInsets.only(bottom: 6),
                              padding: const EdgeInsets.all(8),
                              decoration: BoxDecoration(
                                color: Colors.white.withOpacity(0.08),
                                borderRadius: BorderRadius.circular(6),
                                border: Border(
                                  left: BorderSide(
                                    color: isSelf
                                        ? AppColors.textSecondary
                                        : AppColors.primary,
                                    width: 3,
                                  ),
                                ),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    replyToSenderName ?? 'User',
                                    style: TextStyle(
                                      color: isSelf
                                          ? AppColors.textPrimary
                                          : AppColors.primaryText,
                                      fontSize: 12,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    replyToText,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      color: AppColors.textSecondary,
                                      fontSize: 12,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          Text(
                            text,
                            style: const TextStyle(
                                color: AppColors.textPrimary, fontSize: 15, height: 1.35),
                          ),
                          const SizedBox(height: 2),
                          Align(
                            alignment: Alignment.bottomRight,
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (isEdited)
                                  const Padding(
                                    padding: EdgeInsets.only(right: 4),
                                    child: Text(
                                      "edited",
                                      style: TextStyle(
                                          color: AppColors.textMuted,
                                          fontSize: 12,
                                          fontStyle: FontStyle.italic),
                                    ),
                                  ),
                                Text(
                                  "${timestamp.hour.toString().padLeft(2, '0')}:${timestamp.minute.toString().padLeft(2, '0')}",
                                  style: const TextStyle(
                                      color: AppColors.textMuted, fontSize: 12),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                      ),
                    );

                    final Widget finalBubble = isMentioned
                        ? Container(
                            decoration: const BoxDecoration(
                              border: Border(
                                left: BorderSide(
                                    color: AppColors.primary, width: 3),
                              ),
                            ),
                            padding: const EdgeInsets.only(left: 8),
                            child: bubble,
                          )
                        : bubble;

                    final Widget actionMenu = IconButton(
                      icon: const Icon(Icons.more_vert,
                          size: 18, color: AppColors.textMuted),
                      tooltip: "Message options",
                      padding: EdgeInsets.zero,
                      constraints:
                          const BoxConstraints(minWidth: 32, minHeight: 32),
                      onPressed: () {
                        _showChatOptions(
                            context,
                            {
                              'id': messageId,
                              'senderId': senderId,
                              'senderName': senderName,
                              'text': text,
                              'replyToId': replyToId,
                              'replyToSenderName': replyToSenderName,
                              'replyToText': replyToText,
                              'isEdited': isEdited,
                            },
                            isSelf,
                            webrtc,
                            auth);
                      },
                    );

                    return Align(
                      alignment:
                          isSelf ? Alignment.centerRight : Alignment.centerLeft,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: isSelf
                            ? [actionMenu, const SizedBox(width: 4), Flexible(child: finalBubble)]
                            : [Flexible(child: finalBubble), const SizedBox(width: 4), actionMenu],
                      ),
                    );
                  },
                ),
        ),

        const Divider(color: AppColors.outline, height: 1),


        // Reply Preview Bar
        if (_replyingTo != null)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            color: AppColors.surfaceRaised,
            child: Row(
              children: [
                const Icon(Icons.reply, color: AppColors.primary, size: 18),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        "Replying to ${_replyingTo!['senderName']}",
                        style: const TextStyle(
                          color: AppColors.primaryText,
                          fontSize: 12,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        _replyingTo!['text'],
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            color: AppColors.textSecondary, fontSize: 12),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  icon:
                      const Icon(Icons.close, color: AppColors.textMuted, size: 18),
                  onPressed: () {
                    setState(() {
                      _replyingTo = null;
                    });
                  },
                ),
              ],
            ),
          ),

        // Editing Message Preview Bar
        if (_editingMessage != null)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            color: AppColors.surfaceRaised,
            child: Row(
              children: [
                const Icon(Icons.edit, color: AppColors.primary, size: 18),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Text(
                        "Editing Message",
                        style: TextStyle(
                          color: AppColors.primaryText,
                          fontSize: 12,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        _editingMessage!['text'] ?? '',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            color: AppColors.textSecondary, fontSize: 12),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  icon:
                      const Icon(Icons.close, color: AppColors.textMuted, size: 18),
                  onPressed: () {
                    setState(() {
                      _editingMessage = null;
                      _chatInputController.clear();
                    });
                  },
                ),
              ],
            ),
          ),

        // Message input row
        Container(
          padding: const EdgeInsets.all(8.0),
          color: AppColors.surface,
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _chatInputController,
                  style: const TextStyle(color: AppColors.textPrimary, fontSize: 15),
                  decoration: InputDecoration(
                    hintText: "Message",
                    hintStyle: const TextStyle(color: AppColors.textMuted),
                    // Emoji picker lives in the field, so the shortcuts
                    // don't read as reaction buttons.
                    prefixIcon: PopupMenuButton<String>(
                      tooltip: "Add emoji",
                      icon: const Icon(Icons.emoji_emotions_outlined,
                          color: AppColors.textSecondary),
                      onSelected: (emoji) {
                        final c = _chatInputController;
                        final sel = c.selection;
                        final start = sel.isValid ? sel.start : c.text.length;
                        final end = sel.isValid ? sel.end : c.text.length;
                        c.value = TextEditingValue(
                          text: c.text.replaceRange(start, end, emoji),
                          selection: TextSelection.collapsed(
                              offset: start + emoji.length),
                        );
                      },
                      itemBuilder: (context) => [
                        PopupMenuItem<String>(
                          enabled: false,
                          child: Wrap(
                            spacing: 4,
                            runSpacing: 4,
                            children: [
                              '👍', '❤️', '😂', '😮', '😢', '🎉', '🎸', '🎵', '🔥'
                            ]
                                .map((e) => InkWell(
                                      borderRadius: BorderRadius.circular(8),
                                      onTap: () => Navigator.pop(context, e),
                                      child: Padding(
                                        padding: const EdgeInsets.all(6),
                                        child: Text(e,
                                            style:
                                                const TextStyle(fontSize: 22)),
                                      ),
                                    ))
                                .toList(),
                          ),
                        ),
                      ],
                    ),
                    filled: true,
                    fillColor: AppColors.surfaceRaised,
                    contentPadding:
                        const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(20),
                      borderSide: BorderSide.none,
                    ),
                  ),
                  onSubmitted: (_) => _sendChatMessage(webrtc, auth),
                ),
              ),
              const SizedBox(width: 8),
              IconButton(
                icon: const Icon(Icons.send, color: AppColors.primaryText),
                tooltip: "Send",
                onPressed: () => _sendChatMessage(webrtc, auth),
              ),
            ],
          ),
        ),
      ],
    );
  }

  void _showChatOptions(BuildContext context, Map<String, dynamic> msg,
      bool isSelf, WebRTCService webrtc, AuthService auth) {
    showModalBottomSheet(
      context: context,
      backgroundColor: AppColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.only(
          topLeft: Radius.circular(20),
          topRight: Radius.circular(20),
        ),
      ),
      builder: (context) {
        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: const Icon(Icons.reply, color: AppColors.textPrimary),
                title:
                    const Text("Reply", style: TextStyle(color: AppColors.textPrimary)),
                onTap: () {
                  Navigator.pop(context);
                  setState(() {
                    _replyingTo = msg;
                    _editingMessage = null; // Clear edit when replying
                  });
                },
              ),
              if (isSelf) ...[
                ListTile(
                  leading: const Icon(Icons.edit, color: AppColors.textPrimary),
                  title: const Text("Edit Message",
                      style: TextStyle(color: AppColors.textPrimary)),
                  onTap: () {
                    Navigator.pop(context);
                    setState(() {
                      _editingMessage = msg;
                      _replyingTo = null; // Clear reply when editing
                      _chatInputController.text = msg['text'] ?? '';
                    });
                  },
                ),
                ListTile(
                  leading: const Icon(Icons.delete, color: AppColors.danger),
                  title: const Text("Delete Message",
                      style: TextStyle(color: AppColors.dangerText)),
                  onTap: () async {
                    Navigator.pop(context);
                    await _deleteChatMessage(msg['id'], webrtc, auth);
                  },
                ),
              ],
            ],
          ),
        );
      },
    );
  }

  Future<void> _deleteChatMessage(
      String messageId, WebRTCService webrtc, AuthService auth) async {
    if (auth.isMockMode) {
      webrtc.deleteMockChatMessage(messageId);
    } else {
      final roomId = _viewingRoomId;
      if (roomId == null) return;
      try {
        await _backend.chat.deleteMessage(roomId, messageId);
      } catch (e) {
        debugPrint("Error deleting message: $e");
      }
    }
  }

  void _showMobileChatBottomSheet(
      BuildContext context, WebRTCService webrtc, AuthService auth) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.only(
          topLeft: Radius.circular(20),
          topRight: Radius.circular(20),
        ),
      ),
      builder: (context) {
        return Padding(
          padding: EdgeInsets.only(
            bottom: MediaQuery.of(context).viewInsets.bottom,
          ),
          child: SizedBox(
            height: MediaQuery.of(context).size.height * 0.65,
            child: Column(
              children: [
                // Header
                Padding(
                  padding: const EdgeInsets.all(16.0),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text(
                        "Chat",
                        style: TextStyle(
                            color: AppColors.textPrimary,
                            fontWeight: FontWeight.bold,
                            fontSize: 16),
                      ),
                      IconButton(
                        icon: const Icon(Icons.close,
                            color: AppColors.textMuted, size: 20),
                        onPressed: () {
                          _isChatOpen = false;
                          Navigator.pop(context);
                        },
                      ),
                    ],
                  ),
                ),
                const Divider(color: AppColors.outline, height: 1),
                Expanded(
                  child: _buildChatPanel(webrtc, auth, isMobile: true),
                ),
              ],
            ),
          ),
        );
      },
    ).then((_) {
      _isChatOpen = false;
    });
  }

  Future<void> _sendSystemCallMessage(String roomId, AuthService auth) async {
    if (auth.isMockMode) return;
    try {
      await _backend.chat.sendMessage(roomId, {
        'senderId': auth.currentUser!.uid,
        'senderName': 'System',
        'text': '${auth.currentUser!.displayName} started a video call',
        'type': 'system',
      });
    } catch (e) {
      debugPrint("Error sending system call message: $e");
    }
  }

  Future<void> _leaveCall(WebRTCService service, AuthService auth) async {
    final roomId = service.roomId;
    _roomSubscription?.cancel();
    _lobbySubscription?.cancel();
    if (service.isScreenSharing) {
      await _stopScreenShare(service, auth);
    }
    await service.leave();
    if (roomId != null) {
      if (!auth.isMockMode) {
        try {
          await _backend.rooms
              .removeActiveCallParticipant(roomId, auth.currentUser!.uid);
        } catch (e) {
          debugPrint("Error removing from activeCallParticipants: $e");
        }
      } else {
        // Mock presence update
        final idx = _mockRooms.indexWhere((r) => r['roomId'] == roomId);
        if (idx != -1) {
          final activeList = List<String>.from(_mockRooms[idx]['activeCallParticipants'] ?? []);
          activeList.remove(auth.currentUser?.uid ?? 'mockUser');
          setState(() {
            _mockRooms[idx]['activeCallParticipants'] = activeList;
          });
        }
      }
    }
  }

  Widget _buildSubHeader(AuthService auth) {
    if (auth.isMockMode) {
      final roomId = _viewingRoomId;
      final room = _mockRooms.firstWhere((r) => r['roomId'] == roomId, orElse: () => 
                    _mockDMs.firstWhere((d) => d['roomId'] == roomId, orElse: () => {}));
      final activeUids = List<String>.from(room['activeCallParticipants'] ?? []);
      if (activeUids.isNotEmpty) {
        return Row(
          children: [
            Container(
              width: 6,
              height: 6,
              decoration: const BoxDecoration(color: AppColors.success, shape: BoxShape.circle),
            ),
            const SizedBox(width: 6),
            const Text(
              "Lesson in progress",
              style: TextStyle(color: AppColors.success, fontSize: 12, fontWeight: FontWeight.w600),
            ),
          ],
        );
      }
      return Text(
        _isViewingDM ? "Direct message" : "Class chat and notes",
        style: const TextStyle(color: AppColors.textMuted, fontSize: 12),
      );
    }

    final activeUids = List<String>.from(_firestoreRoomData?['activeCallParticipants'] ?? []);
    if (activeUids.isNotEmpty) {
      final namesMap = Map<String, dynamic>.from(_firestoreRoomData?['participantNames'] ?? {});
      final myUid = auth.currentUser?.uid;
      final otherNames = activeUids
          .where((uid) => uid != myUid)
          .map((uid) => namesMap[uid] ?? 'Someone')
          .toList();

      String statusText;
      if (activeUids.contains(myUid)) {
        statusText = "You're in this lesson";
      } else if (otherNames.isNotEmpty) {
        statusText = "Lesson in progress with ${otherNames.join(', ')}";
      } else {
        statusText = "Lesson in progress";
      }

      return Row(
        children: [
          Container(
            width: 6,
            height: 6,
            decoration: const BoxDecoration(color: AppColors.success, shape: BoxShape.circle),
          ),
          const SizedBox(width: 6),
          Text(
            statusText,
            style: const TextStyle(color: AppColors.success, fontSize: 12, fontWeight: FontWeight.w600),
          ),
        ],
      );
    }

    return Text(
      _isViewingDM ? "Direct message" : "Class chat and notes",
      style: const TextStyle(color: AppColors.textMuted, fontSize: 12),
    );
  }

  Widget _buildWaitingPlaceholderTile(WebRTCService service) {
    return Container(
      decoration: BoxDecoration(
        color: AppColors.surfaceRaised,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.outline),
      ),
      child: Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const Icon(Icons.group_add_outlined, color: AppColors.primaryText, size: 32),
            const SizedBox(height: 14),
            const Text(
              "Waiting for others to join",
              style: TextStyle(color: AppColors.textPrimary, fontSize: 15, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 6),
            const Text(
              "Send them the invite link to join.",
              style: TextStyle(color: AppColors.textSecondary, fontSize: 13),
            ),
            const SizedBox(height: 16),
            ElevatedButton.icon(
              style: ElevatedButton.styleFrom(
                backgroundColor: AppColors.primary,
                foregroundColor: AppColors.onPrimary,
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
              ),
              icon: const Icon(Icons.link, size: 18),
              label: const Text("Copy invite link", style: TextStyle(fontSize: 14)),
              onPressed: () => _copyInviteLink(service.roomId ?? ''),
            ),
          ],
        ),
      ),
    );
  }
}
