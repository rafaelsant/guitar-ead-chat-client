# Implementation Plan — Roadmap

> This document is forward-looking. It describes upcoming iterations only; completed work lives in git history.

---

# Iteration 3 — In-App Notifications

## Current State

The following features are live on `feature/focused-layout-and-fixes`:

- **Group chat default view** — selecting a room/channel in the sidebar immediately shows the chat history; the pre-join form was moved into a "Join Call" dialog triggered from the chat header.
- **Direct Messages** — the sidebar has a "DIRECT MESSAGES" section with a `+` button that opens a user-search dialog (by display name or email). A DM conversation is a Firestore room with `type: 'dm'` and a deterministic ID `dm_{uid1}_{uid2}` (sorted). Full E2E encryption is shared with regular rooms.

---

## Next Feature: In-App Notifications

Give users awareness of new messages and @mentions across rooms and DMs without leaving the current view.

### Goals

1. **Unread badge counts** — show a count of unread messages on each channel tile and DM tile in the sidebar.
2. **@mention support** — parse outgoing messages for `@displayName` patterns, store a `mentions` field on the message document, and visually flag messages that mention the current user.
3. **Notification bell** — a bell icon in the top bar that opens a panel listing recent unread items and @mentions; clicking one navigates to the relevant room.

### Out of scope (this iteration)

- Push notifications via FCM (requires Cloud Functions; planned for a later iteration).
- Email digests.

---

## Proposed Changes

### 1. Firestore Schema — `userRoomState`

Track per-user, per-room read position:

```
users/{uid}/roomStates/{roomId}
  lastReadAt: Timestamp
```

**Rules to add** (`firestore.rules`):

```
match /users/{userId}/roomStates/{roomId} {
  allow read, write: if isAuthenticated() && isOwner(userId);
}
```

### 2. Mark Room as Read (`_markRoomRead`)

Call this whenever the user actively opens a room (in `_selectRoom`, after messages are subscribed):

```dart
Future<void> _markRoomRead(String roomId, AuthService auth) async {
  if (auth.isMockMode) return;
  await FirebaseFirestore.instance
      .collection('users')
      .doc(auth.currentUser!.uid)
      .collection('roomStates')
      .doc(roomId)
      .set({'lastReadAt': FieldValue.serverTimestamp()}, SetOptions(merge: true));
}
```

### 3. Unread Count Stream (`_unreadCountStream`)

A helper that returns a `Stream<int>` of messages newer than `lastReadAt` for a given room:

```dart
Stream<int> _unreadCountStream(String roomId, Timestamp lastReadAt) {
  return FirebaseFirestore.instance
      .collection('rooms')
      .doc(roomId)
      .collection('messages')
      .where('timestamp', isGreaterThan: lastReadAt)
      .snapshots()
      .map((snap) => snap.size);
}
```

In mock mode, always return `Stream.value(0)`.

### 4. Badge on Sidebar Tiles

In `_buildRoomTile` and `_buildDMTile`, wrap the existing `trailing` widget inside a `StreamBuilder<int>` that listens to `_unreadCountStream`. Show a small circular badge (similar to Discord's style) when count > 0.

```dart
// Example badge widget
Widget _unreadBadge(int count) => Container(
  padding: const EdgeInsets.all(4),
  constraints: const BoxConstraints(minWidth: 18, minHeight: 18),
  decoration: BoxDecoration(color: const Color(0xFF8B5CF6), shape: BoxShape.circle),
  child: Text('$count', style: const TextStyle(color: Colors.white, fontSize: 10, fontWeight: FontWeight.bold)),
);
```

### 5. @Mention Parsing

Before `_sendChatMessage` writes to Firestore, extract mentions:

```dart
List<String> _parseMentionUids(String text, List<Map<String, dynamic>> roomMembers) {
  final pattern = RegExp(r'@(\w+)');
  final names = pattern.allMatches(text).map((m) => m.group(1)!.toLowerCase()).toSet();
  return roomMembers
      .where((m) => (m['displayName'] as String).toLowerCase().split(' ').first.contains(
            names.firstWhere((n) => (m['displayName'] as String).toLowerCase().contains(n), orElse: () => ''),
          ))
      .map((m) => m['uid'] as String)
      .toList();
}
```

Add `mentionedUids: [...]` to the message document on create.

Render mentioned messages with a left-border highlight in `_buildChatPanel`:

```dart
bool isMentioned = (msg['mentionedUids'] as List?)?.contains(myUid) ?? false;
// Wrap bubble in a Container with left border if isMentioned
```

### 6. Notification Bell (`_buildNotificationBell`)

Add a `IconButton` with `Icons.notifications_outlined` to the top-right of the app bar (both desktop sidebar header and mobile app bar).

Clicking it opens an `OverlayEntry` or `showDialog` panel that:

- Queries all rooms the user is a member of (reuse `_roomsStream`)
- For each room, reads `userRoomState` to get `lastReadAt`
- Lists rooms with unread count > 0 or recent @mentions
- Each item is tappable and calls `_selectRoom`

In mock mode, show an empty "No new notifications" state.

### 7. State Variables to Add

```dart
// Notification panel
bool _showNotificationPanel = false;
// Cached lastReadAt per room (populated lazily as rooms are opened)
final Map<String, Timestamp> _lastReadAtCache = {};
```

---

## Files to Modify

| File | Change |
|---|---|
| `lib/screens/room_screen.dart` | Add `_markRoomRead`, `_unreadCountStream`, badge widgets, mention parsing, notification bell |
| `firebase/firestore.rules` | Add `userRoomState` subcollection rule |

No new files needed — all notification state and UI lives in `room_screen.dart`.

---

## Verification Plan

### DM Feature (already built — regression check)

1. **Search by name**: Click `+` next to DIRECT MESSAGES → type "Slash" (mock) or a partial display name (live). Confirm matching users appear.
2. **Search by email**: Type a partial email address. Confirm the correct user appears.
3. **Open DM**: Tap a search result. Confirm the sidebar shows the new DM tile and the main panel switches to that conversation with the partner's name in the header.
4. **Send message in DM**: Type and send a message. Confirm it appears in the DM chat.
5. **Reopen existing DM**: Tap `+` and search for the same user again. Confirm no duplicate DM is created; the existing conversation opens.
6. **Mock mode**: Log in without Firebase. Search for Slash/Page/Jimi. Confirm mock DM tiles appear and chat is accessible.

### Notifications (new)

1. **Badge appears**: Open room A. Switch to room B and send a message from another session. Confirm room A tile shows an unread badge.
2. **Badge clears on open**: Click room A. Confirm the badge disappears.
3. **@mention highlight**: Send `@Hendrix hello` in a room where the current user's display name is Hendrix. Confirm the message bubble has the left-border highlight.
4. **Bell icon**: Click the bell icon. Confirm the panel lists rooms with unread messages.
5. **Navigate from bell**: Click an item in the notification panel. Confirm it navigates to the correct room and the badge clears.
6. **Mock mode**: Confirm no Firestore errors are thrown; bell shows empty state gracefully.

### Automated Tests

```bash
flutter test          # all unit tests must pass
flutter analyze       # zero errors
```

---

---

# Iteration 4 — Screen Share

## Goals

Allow any participant in a call (teacher or student) to share their screen as an additional video tile in the grid. Screen share coexists with the camera feed — it does not replace it.

## Design Decisions

- Uses `getDisplayMedia()` (browser native) to capture a screen, window, or tab.
- The screen share track is added to the existing WebRTC `RTCPeerConnection` as a new video sender via `renegotiation` (offer/answer cycle triggered by the track add).
- A Firestore signal on the room document (`screenShare: {active: true, sharerUid: uid}`) lets all peers know a share is in progress so they can request the new track.
- Only one screen share active at a time per room. If someone is already sharing, the "Share Screen" button is replaced with "Stop Sharing" for the sharer, and a locked indicator for others.
- Available in both group rooms and DMs (DM = 1:1, so layout is simple: two camera tiles + one screen tile).

## Proposed Changes

### 1. `WebRTCService` — `startScreenShare` / `stopScreenShare`

```dart
MediaStream? _screenStream;

Future<void> startScreenShare() async {
  _screenStream = await html.window.navigator.mediaDevices!
      .getDisplayMedia({'video': true, 'audio': false});
  final track = _screenStream!.getVideoTracks().first;
  // Add to all peer connections
  for (final pc in _peerConnections.values) {
    await pc.addTrack(track, _screenStream!);
  }
  // Signal in Firestore
  await _roomRef?.update({'screenShare': {'active': true, 'sharerUid': currentUid}});
  // Auto-stop when user dismisses browser's share dialog
  track.onEnded = (_) => stopScreenShare();
}

Future<void> stopScreenShare() async {
  _screenStream?.getTracks().forEach((t) => t.stop());
  _screenStream = null;
  await _roomRef?.update({'screenShare': FieldValue.delete()});
  notifyListeners();
}
```

### 2. Video Grid — Dynamic Tile Layout

The video grid currently renders a fixed set of camera tiles. Extend it to:

- Accept a list of `VideoTile` objects with a `type` field: `'camera'` or `'screen'`.
- Screen share tile renders larger by default (e.g. takes up 2/3 of the grid width on desktop).
- On mobile, screen share tile stacks above the camera row.

```dart
enum TileType { camera, screen }

class VideoTile {
  final String uid;
  final String displayName;
  final MediaStream stream;
  final TileType type;
}
```

### 3. UI — Share Button in Call Controls

Add a `Icons.screen_share` / `Icons.stop_screen_share` toggle button to the existing call controls bar (alongside mute/camera toggle).

In mock mode: button is visible but tapping shows a snackbar "Screen share not available in local dev mode."

### 4. Firestore Schema Change

Add to room document (transient — cleared when share stops):

```
rooms/{roomId}
  screenShare:
    active: bool
    sharerUid: string
```

No new Firestore rules needed — room update rule already allows host and approved members to update room fields.

## Files to Modify

| File | Change |
|---|---|
| `lib/services/webrtc_service.dart` | Add `startScreenShare`, `stopScreenShare`, `_screenStream` |
| `lib/screens/room_screen.dart` | Dynamic video grid with `VideoTile`, screen share button in call controls |

## Verification Plan

1. **Start share**: Click "Share Screen" during an active call. Confirm browser's screen picker appears. Select a window. Confirm a new tile appears in the grid for all participants.
2. **Auto-stop**: Close the screen share via the browser's built-in "Stop sharing" bar. Confirm the tile disappears for all participants.
3. **Stop button**: Click "Stop Sharing" in the call controls. Same outcome.
4. **Single share at a time**: While user A is sharing, confirm user B's "Share Screen" button shows as disabled.
5. **DM call**: Start a share in a 1:1 DM call. Confirm the layout adapts correctly.
6. **Mock mode**: Confirm button is visible but shows correct "not available" message.

---

---

# Iteration 5 — Metronome Tool

## Goals

Give the teacher a precision click track tool during a lesson. The core problem it solves: **audio latency**. Instead of the teacher playing to a metronome and the student hearing it delayed, the teacher chooses which side generates the click. Each client runs the beat independently using Web Audio API — no audio is transmitted over WebRTC.

## Design Decisions

- **Signal via Firestore**, not WebRTC data channel. Room document gets a `metronome` map. All clients listen to it in real time.
- **Web Audio API** (`AudioContext`) handles the actual tick generation client-side — sub-millisecond precision, no network jitter.
- **Target**: teacher picks who hears the click: `'me'`, `'them'`, or `'all'`. Client checks whether their own UID is in `targetUids` before starting the audio context.
- **Start synchronisation**: `startedAt` is a Firestore server timestamp. Each client computes how many beats have elapsed since `startedAt` and schedules the next tick accordingly — they join the beat in-phase even if they receive the signal slightly late.
- Available in both group rooms and DMs.

## Proposed Changes

### 1. Firestore Schema — `metronome` on Room Document

```
rooms/{roomId}
  metronome:
    active: bool
    bpm: int              // 40–240
    timeSig: string       // "4/4" | "3/4" | "6/8" | "2/4"
    targetUids: [string]  // UIDs that should hear the click
    startedAt: Timestamp  // server timestamp used for phase alignment
    startedBy: string     // uid of whoever started it
```

Cleared (set to `null` / deleted) when stopped.

No new Firestore rules — existing room update rule covers this.

### 2. New File: `lib/services/metronome_service.dart`

A lightweight `ChangeNotifier` that:

- Holds the current BPM, time signature, running state.
- Exposes `start(bpm, timeSig, startedAt)` and `stop()`.
- Internally uses `dart:js_interop` / `package:web` to access the browser `AudioContext`.
- Schedules ticks using the "lookahead scheduler" pattern (a repeating `Timer` that pre-schedules `AudioContext.createOscillator` nodes ~100ms ahead) for drift-free playback.
- Emits a visual tick event (`ValueNotifier<int> beatNotifier`) so the UI can animate a pendulum or flash without depending on audio.

```dart
class MetronomeService extends ChangeNotifier {
  AudioContext? _ctx;
  Timer? _scheduler;
  double _nextTickTime = 0;
  int _beatCount = 0;

  final ValueNotifier<int> beatNotifier = ValueNotifier(0);

  void start({required int bpm, required DateTime startedAt}) { ... }
  void stop() { ... }
  void _scheduleAhead() { ... } // called every 25ms by _scheduler
  void _scheduleTick(double time) { ... } // creates oscillator node
}
```

### 3. Metronome Panel UI (`_buildMetronomePanel`)

A collapsible panel (slide-in from the right, or a bottom sheet on mobile) showing:

- **BPM**: slider (40–240) + number display + tap-tempo button (`Icons.touch_app`)
- **Time signature**: segmented control (2/4 | 3/4 | 4/4 | 6/8)
- **Target**: toggle buttons — "My device" / "Their device" / "Everyone"
- **Start / Stop**: large button
- Visual beat indicator: a row of dots (one per beat in the bar) that pulse on each tick via `beatNotifier`

Panel is accessible from a `Icons.music_note` button in the call controls bar (same row as mute/camera/screen share). Visible during active calls and in chat-only mode (so a teacher can set up the metronome before the student joins).

### 4. Firestore Listener in `room_screen.dart`

Inside `_listenToRoomState`, extend the snapshot handler to read `metronome`:

```dart
final metro = data['metronome'] as Map<String, dynamic>?;
if (metro != null && (metro['active'] == true)) {
  final targetUids = List<String>.from(metro['targetUids'] ?? []);
  if (targetUids.isEmpty || targetUids.contains(myUid)) {
    final startedAt = (metro['startedAt'] as Timestamp).toDate();
    metronomeService.start(bpm: metro['bpm'], startedAt: startedAt);
  }
} else {
  metronomeService.stop();
}
```

### 5. Tap Tempo

Tap-tempo button records the last 4 tap timestamps and averages the interval to compute BPM:

```dart
final List<DateTime> _taps = [];

void onTapTempo() {
  _taps.add(DateTime.now());
  if (_taps.length > 4) _taps.removeAt(0);
  if (_taps.length >= 2) {
    final avgMs = _taps.last.difference(_taps.first).inMilliseconds / (_taps.length - 1);
    bpm = (60000 / avgMs).round().clamp(40, 240);
  }
}
```

## Files to Modify / Create

| File | Change |
|---|---|
| `lib/services/metronome_service.dart` | **New file** — Web Audio scheduler |
| `lib/main.dart` | Register `MetronomeService` as a Provider |
| `lib/screens/room_screen.dart` | Metronome panel UI, Firestore listener extension, call controls button |

## Verification Plan

1. **Start on my device**: Set BPM 120, target "My device", click Start. Confirm teacher hears click and visual dots pulse. Confirm student's `metronome.start()` is NOT called (their browser is silent).
2. **Start on their device**: Set target "Their device". Confirm student hears click; teacher is silent.
3. **Phase alignment**: Start metronome, wait 30 seconds, then open the room in a second browser tab. Confirm the new tab joins the beat in-phase (not restarting from beat 1).
4. **Tap tempo**: Tap the tap-tempo button 4+ times at ~100 BPM. Confirm displayed BPM converges to ~100.
5. **Stop**: Click Stop. Confirm click stops on all targeted clients within 1 second.
6. **Time signatures**: Switch to 3/4. Confirm the visual dot row shows 3 beats per bar.
7. **Mock mode**: Panel renders; start/stop buttons work visually but show "Sync not available in dev mode" (no Firestore write).

---

---

# Iteration 6 — File Sharing

## Goals

Allow participants to send files (sheet music PDFs, tab images, backing track audio, and any other file type) directly in the chat. Files are session-scoped: they auto-expire 24 hours after upload.

## Design Decisions

- **Storage**: Firebase Storage at path `rooms/{roomId}/files/{timestamp}_{filename}`.
- **Message type**: a chat message with `type: 'file'` stores metadata (URL, name, size, MIME type, `expiresAt`). The existing `_buildChatPanel` is extended to render file messages differently from text messages.
- **Auto-expiry**: `expiresAt = uploadedAt + 24h` is stored on the Firestore message document. Firebase TTL policy on the `messages` collection (configured in the Firebase console) auto-deletes expired documents. Firebase Storage files are cleaned up by a lightweight Cloud Function triggered on the TTL deletion event.
- **Inline rendering**: images → thumbnail with lightbox tap; audio (MP3/WAV/OGG) → `HtmlElementView` wrapping an `<audio controls>` element; PDF/other → file icon + filename + download link.
- **Upload UX**: clicking the paperclip icon (`Icons.attach_file`) in the chat input area opens a file picker. Upload progress is shown inline in the input bar before the message is sent.
- Available in both group rooms and DMs (same code path — room ID is all that differs).

## Proposed Changes

### 1. Firebase Storage Rules

```
rules_version = '2';
service firebase.storage {
  match /b/{bucket}/o {
    match /rooms/{roomId}/files/{allPaths=**} {
      allow read: if request.auth != null
        && request.auth.uid in firestore.get(
             /databases/(default)/documents/rooms/$(roomId)
           ).data.allowedUserIds;
      allow write: if request.auth != null
        && request.auth.uid in firestore.get(
             /databases/(default)/documents/rooms/$(roomId)
           ).data.allowedUserIds
        && request.resource.size < 50 * 1024 * 1024; // 50 MB limit
    }
  }
}
```

### 2. New `pubspec.yaml` Dependency

```yaml
firebase_storage: ^12.0.0
```

### 3. `_uploadFile(AuthService auth)` in `room_screen.dart`

```dart
Future<void> _uploadFile(AuthService auth) async {
  if (auth.isMockMode) {
    // Show snackbar: "File sharing not available in dev mode"
    return;
  }
  final result = await FilePicker.platform.pickFiles(withData: true);
  if (result == null || result.files.isEmpty) return;
  final file = result.files.first;
  final ext = file.extension ?? 'bin';
  final fileName = file.name;
  final bytes = file.bytes!;
  final expiresAt = DateTime.now().add(const Duration(hours: 24));

  final storageRef = FirebaseStorage.instance
      .ref('rooms/$_viewingRoomId/files/${DateTime.now().millisecondsSinceEpoch}_$fileName');

  setState(() => _uploadProgress = 0.0);
  final uploadTask = storageRef.putData(bytes);
  uploadTask.snapshotEvents.listen((snap) {
    setState(() => _uploadProgress = snap.bytesTransferred / snap.totalBytes);
  });
  final downloadUrl = await (await uploadTask).ref.getDownloadURL();
  setState(() => _uploadProgress = null);

  // Write file message to Firestore
  await _sendFileMessage(
    fileName: fileName,
    fileUrl: downloadUrl,
    fileSize: bytes.length,
    mimeType: lookupMimeType(fileName) ?? 'application/octet-stream',
    expiresAt: expiresAt,
    auth: auth,
  );
}
```

### 4. File Message Rendering in `_buildChatPanel`

Extend the message bubble builder to check `msg['type']`:

```dart
if (msg['type'] == 'file') {
  return _buildFileBubble(msg);
}
```

`_buildFileBubble` switches on MIME type:
- `image/*` → `Image.network(url)` with a tap-to-fullscreen `showDialog`
- `audio/*` → `HtmlElementView` with an `<audio controls src=url>` element
- `application/pdf` or fallback → `ListTile` with `Icons.insert_drive_file`, filename, size, and an `Icons.download` tap that opens the URL

Expired files (current time > `expiresAt`) render a greyed-out "File expired" placeholder instead.

### 5. Chat Input Bar — Paperclip Button

Add `IconButton(icon: Icon(Icons.attach_file))` to the left of the text field. Shows an upload progress `LinearProgressIndicator` above the input bar while `_uploadProgress != null`.

### 6. State Variables to Add

```dart
double? _uploadProgress; // null = no upload in progress
```

### 7. Firestore TTL Configuration

In the Firebase console → Firestore → TTL policies:
- Collection: `rooms/{roomId}/messages`
- TTL field: `expiresAt`

This auto-deletes expired file messages. A Cloud Function (`onDocumentDeleted`) on `rooms/{roomId}/messages/{messageId}` reads the `storagePath` field from the deleted document and calls `storage.ref(storagePath).delete()` to clean up the file.

## Files to Modify / Create

| File | Change |
|---|---|
| `pubspec.yaml` | Add `firebase_storage`, `file_picker`, `mime` |
| `lib/screens/room_screen.dart` | `_uploadFile`, `_sendFileMessage`, `_buildFileBubble`, paperclip button, progress indicator |
| `storage.rules` | **New file** — Firebase Storage security rules |
| Cloud Function (`functions/index.js`) | **New file** — TTL cleanup trigger (separate deploy step) |

## Verification Plan

1. **Upload image**: Click the paperclip, pick a PNG. Confirm progress bar appears, then image thumbnail appears in chat for all participants.
2. **Upload audio**: Pick an MP3. Confirm an inline audio player appears in chat.
3. **Upload PDF**: Pick a PDF. Confirm file icon + name + download button appears.
4. **50 MB limit**: Attempt to upload a file > 50 MB. Confirm Firebase Storage rejects it and a user-friendly error snackbar appears.
5. **Expiry display**: Manually set `expiresAt` to a past timestamp in Firestore. Reload the room. Confirm the file message shows "File expired" placeholder.
6. **TTL cleanup**: Wait for Firestore TTL to delete the message (or manually delete it). Confirm the Cloud Function deletes the corresponding Storage file.
7. **Access control**: Attempt to fetch a file URL for a room you are not a member of. Confirm Firebase Storage returns a 403.
8. **Mock mode**: Confirm paperclip button is visible but shows "not available in dev mode" snackbar with no crash.

---

---

# Iteration 7 — WebRTC, Permissions, and Call UX Presence Fixes

## Goals

1. **Fix startup Firestore permission errors** and restore notifications.
2. **Fix WebRTC screen sharing in P2P mode** (renegotiation offer routing and separate stream/tile rendering).
3. **Direct Call Joining**: Join calls directly from chat views without the configurations popup.
4. **Active Call Presence (Pulsing Green Dot)**: Show who is in a call in the sidebar and chat header.
5. **Inline System Messages**: Post a call start message in the chat with a "Join" button.
6. **Call Waiting Placeholder**: Render a placeholder card in the video grid when alone in a call.

## Proposed Changes

### 1. Firestore Rules (`firebase/firestore.rules`)
Update `/rooms/{roomId}` update rules to allow members in `allowedUserIds` to modify transient/session-related fields: `screenShare`, `metronome`, and `activeCallParticipants`.

### 2. WebRTC Service (`lib/services/webrtc_service.dart`)
- **P2P screen share offer**: In `startScreenShare()`, route the renegotiation offer to the specific peer (`_p2pPartnerId`) when in P2P mode.
- **P2P screen share render**: In `onTrack` for P2P mode, check if the incoming track is video and if a participant already exists. If so, add it as a screen share participant (`${targetUserId}_screen`) rather than adding it to the existing camera participant stream.

### 3. Room Screen UI & Lobby State (`lib/screens/room_screen.dart`)
- **Move _roomsStream**: Initialize `_roomsStream` in `didChangeDependencies()` rather than `initState()` to ensure authentication is loaded first.
- **Direct Joining**: In `_buildChannelChatView()`, make the "Join Call" button call `_handleJoinCall()` directly.
- **activeCallParticipants logic**: Update the array in Firestore when joining or leaving a call, and post an unencrypted system message to the chat.
- **Sidebar pulsing dots**: Pass the room data map to sidebar tiles and render a pulsing green dot if `activeCallParticipants` is not empty.
- **Inline system message rendering**: In `_buildChatPanel`, render system messages inline with a "Join" button next to call start alerts.
- **Call Waiting Placeholder**: Add a custom placeholder tile to the grid when `remoteParticipants.isEmpty`.

## Verification Plan

1. **Verify Startup**: Confirm no permission errors are thrown on app load.
2. **Verify Notifications & Rooms List**: Check that room updates and badges flow normally.
3. **Verify Direct Join**: Click "Join Call" and verify immediate connection.
4. **Verify Call Presence**: Verify green dots in the sidebar for active calls, header call status, and system message alerts.
5. **Verify Waiting Placeholder**: Join call alone and verify the copy-link helper card is rendered next to your camera feed.
6. **Verify P2P Screen Share**: Share screen in P2P call and verify separate tile rendering.
7. **Static Checks & Tests**: Run `flutter analyze` and `flutter test`.
