import 'dart:async';

import '../ports.dart';

// In-memory adapters for every port: no network, no Firebase. Used by tests
// as fakes, and by mock mode (local development without Firebase).

/// Shared store and change feed for the in-memory adapters.
class MemoryStore {
  final Map<String, Map<String, dynamic>> users = {};
  final Map<String, DateTime> lastReadAt = {}; // '$uid/$roomId'
  final Map<String, Set<String>> hiddenRooms = {}; // uid -> roomIds
  final Map<String, Map<String, dynamic>> rooms = {};
  final Map<String, String> roomKeys = {};
  final Map<String, List<Map<String, dynamic>>> messages = {};
  final Map<String, Map<String, dynamic>> meetings = {};
  String? serverUrl;

  /// Clock for stamped fields; tests can replace it.
  DateTime Function() now = DateTime.now;

  int _nextId = 0;
  String newId() => 'mem${_nextId++}';

  final _changes = StreamController<void>.broadcast(sync: true);

  void changed() => _changes.add(null);

  /// Emits [read]'s result now and after every change.
  Stream<T> watch<T>(T Function() read) => Stream<T>.multi((controller) {
        controller.add(read());
        final sub = _changes.stream.listen((_) => controller.add(read()));
        controller.onCancel = sub.cancel;
      });
}

Map<String, dynamic> _copy(Map<String, dynamic> m) =>
    Map<String, dynamic>.from(m);

class MemoryIdentityProvider implements IdentityProvider {
  final Map<String, ({String password, AuthUser user})> _accounts = {};
  final _state = StreamController<AuthUser?>.broadcast();
  AuthUser? currentUser;

  @override
  Stream<AuthUser?> authStateChanges() => _state.stream;

  @override
  Future<AuthUser> signInOrRegister(String email, String password,
      {String? displayName}) async {
    final existing = _accounts[email];
    if (existing != null && existing.password != password) {
      throw StateError('wrong password');
    }
    final user = existing?.user ??
        AuthUser(
            uid: email.replaceAll(RegExp(r'[^a-zA-Z0-9]'), ''),
            displayName: displayName,
            email: email);
    _accounts[email] = (password: password, user: user);
    currentUser = user;
    _state.add(user);
    return user;
  }

  @override
  Future<String> getIdToken() async =>
      currentUser == null ? '' : 'dev-token-${currentUser!.uid}';

  @override
  Future<void> signOut() async {
    currentUser = null;
    _state.add(null);
  }

  @override
  Future<void> deleteCurrentUser() async {
    _accounts.removeWhere((_, a) => a.user.uid == currentUser?.uid);
    await signOut();
  }
}

class MemoryUserRepository implements UserRepository {
  final MemoryStore store;
  MemoryUserRepository(this.store);

  @override
  Future<void> saveProfile(
      {required String uid,
      required String displayName,
      required String email}) async {
    store.users[uid] = {
      ...?store.users[uid],
      'uid': uid,
      'displayName': displayName,
      'email': email,
      'lastLogin': store.now(),
    };
    store.changed();
  }

  @override
  Future<void> deleteProfile(String uid) async {
    store.users.remove(uid);
    store.changed();
  }

  @override
  Future<List<Map<String, dynamic>>> searchUsers(String query,
      {int limit = 5}) async {
    final q = query.toLowerCase();
    final byName = store.users.values
        .where((u) => (u['displayName'] as String? ?? '').startsWith(query))
        .take(limit);
    final byEmail = store.users.values
        .where((u) => (u['email'] as String? ?? '').startsWith(q))
        .take(limit);
    return [...byName, ...byEmail].map(_copy).toList();
  }

  @override
  Future<void> markRoomRead(String uid, String roomId) async {
    store.lastReadAt['$uid/$roomId'] = store.now();
    store.changed();
  }

  @override
  Stream<DateTime?> watchLastReadAt(String uid, String roomId) =>
      store.watch(() => store.lastReadAt['$uid/$roomId']);

  @override
  Stream<Set<String>> watchHiddenRooms(String uid) =>
      store.watch(() => Set<String>.of(store.hiddenRooms[uid] ?? const {}));

  @override
  Future<void> setRoomHidden(String uid, String roomId, bool hidden) async {
    final set = store.hiddenRooms.putIfAbsent(uid, () => {});
    hidden ? set.add(roomId) : set.remove(roomId);
    store.changed();
  }
}

class MemoryRoomRepository implements RoomRepository {
  final MemoryStore store;
  MemoryRoomRepository(this.store);

  Map<String, dynamic> _room(String roomId) {
    final room = store.rooms[roomId];
    if (room == null) throw StateError('room $roomId does not exist');
    return room;
  }

  void _arrayUnion(String roomId, String field, Object value) {
    final room = _room(roomId);
    final list = List<dynamic>.from(room[field] ?? const []);
    if (!list.any((v) => _sameValue(v, value))) list.add(value);
    room[field] = list;
  }

  void _arrayRemove(String roomId, String field, Object value) {
    final room = _room(roomId);
    room[field] = List<dynamic>.from(room[field] ?? const [])
      ..removeWhere((v) => _sameValue(v, value));
  }

  static bool _sameValue(dynamic a, dynamic b) {
    if (a is Map && b is Map) {
      return a.length == b.length &&
          a.keys.every((k) => b.containsKey(k) && a[k] == b[k]);
    }
    return a == b;
  }

  Map<String, dynamic> _withId(String id, Map<String, dynamic> data) =>
      _copy(data)..['id'] = id;

  @override
  Stream<List<Map<String, dynamic>>> watchRooms() => store.watch(
      () => store.rooms.entries.map((e) => _withId(e.key, e.value)).toList());

  @override
  Stream<Map<String, dynamic>> watchRoom(String roomId) => store
      .watch(() => store.rooms[roomId])
      .where((room) => room != null)
      .map((room) => _withId(roomId, room!));

  @override
  Future<Map<String, dynamic>?> getRoom(String roomId) async {
    final room = store.rooms[roomId];
    return room == null ? null : _withId(roomId, room);
  }

  @override
  Future<void> createRoom(String roomId, Map<String, dynamic> data) async {
    store.rooms[roomId] = {..._copy(data), 'createdAt': store.now()};
    store.changed();
  }

  Future<void> _update(void Function() change) async {
    change();
    store.changed();
  }

  @override
  Future<void> addAllowedUser(String roomId, String uid) =>
      _update(() => _arrayUnion(roomId, 'allowedUserIds', uid));

  @override
  Future<void> inviteEmails(String roomId, List<String> emails) => _update(() {
        for (final email in emails) {
          _arrayUnion(roomId, 'invitedEmails', email);
        }
      });

  @override
  Future<void> uninviteEmail(String roomId, String email) =>
      _update(() => _arrayRemove(roomId, 'invitedEmails', email));

  @override
  Future<void> deleteRoom(String roomId) => _update(() {
        store.rooms.remove(roomId);
        store.roomKeys.remove(roomId);
        store.messages.remove(roomId);
      });

  @override
  Future<void> addJoinRequest(String roomId, Map<String, dynamic> request) =>
      _update(() => _arrayUnion(roomId, 'pendingRequests', request));

  @override
  Future<void> acceptJoinRequest(
          String roomId, String uid, Map<String, dynamic> request) =>
      _update(() {
        _arrayUnion(roomId, 'allowedUserIds', uid);
        _arrayRemove(roomId, 'pendingRequests', request);
      });

  @override
  Future<void> removeJoinRequest(String roomId, Map<String, dynamic> request) =>
      _update(() => _arrayRemove(roomId, 'pendingRequests', request));

  @override
  Future<void> addActiveCallParticipant(String roomId, String uid) =>
      _update(() => _arrayUnion(roomId, 'activeCallParticipants', uid));

  @override
  Future<void> removeActiveCallParticipant(String roomId, String uid) =>
      _update(() => _arrayRemove(roomId, 'activeCallParticipants', uid));

  @override
  Future<void> setScreenSharer(String roomId, String sharerUid) =>
      _update(() => _room(roomId)['screenShare'] = {
            'active': true,
            'sharerUid': sharerUid,
          });

  @override
  Future<void> clearScreenSharer(String roomId) =>
      _update(() => _room(roomId).remove('screenShare'));

  @override
  Future<void> setShowHistoryToGuests(String roomId, bool show) =>
      _update(() => _room(roomId)['showHistoryToGuests'] = show);

  @override
  Future<String?> getRoomKey(String roomId) async => store.roomKeys[roomId];

  @override
  Future<void> saveRoomKey(String roomId, String key) async {
    store.roomKeys[roomId] = key;
  }
}

class MemoryChatRepository implements ChatRepository {
  final MemoryStore store;
  MemoryChatRepository(this.store);

  List<Map<String, dynamic>> _list(String roomId) =>
      store.messages.putIfAbsent(roomId, () => []);

  @override
  Stream<List<Map<String, dynamic>>> watchMessages(String roomId,
          {DateTime? since}) =>
      store.watch(() => _list(roomId)
          .where((m) =>
              since == null || !(m['timestamp'] as DateTime).isBefore(since))
          .map(_copy)
          .toList());

  @override
  Stream<int> watchCountSince(String roomId, DateTime after) =>
      store.watch(() => _list(roomId)
          .where((m) => (m['timestamp'] as DateTime).isAfter(after))
          .length);

  @override
  Future<void> sendMessage(String roomId, Map<String, dynamic> message) async {
    _list(roomId).add(
        {..._copy(message), 'id': store.newId(), 'timestamp': store.now()});
    store.changed();
  }

  @override
  Future<void> updateMessage(
      String roomId, String messageId, Map<String, dynamic> fields) async {
    final msg = _list(roomId).firstWhere((m) => m['id'] == messageId,
        orElse: () => throw StateError('message $messageId not found'));
    msg.addAll(fields);
    store.changed();
  }

  @override
  Future<void> deleteMessage(String roomId, String messageId) async {
    _list(roomId).removeWhere((m) => m['id'] == messageId);
    store.changed();
  }
}

class MemoryMeetingRepository implements MeetingRepository {
  final MemoryStore store;
  MemoryMeetingRepository(this.store);

  @override
  Stream<List<Map<String, dynamic>>> watchMeetingsFor(
          {required String uid, required String email}) =>
      store.watch(() => store.meetings.entries
          .where((e) =>
              e.value['hostId'] == uid ||
              ((e.value['invitees'] as List?)?.contains(email) ?? false))
          .map((e) => _copy(e.value)..['id'] = e.key)
          .toList());

  @override
  Future<void> scheduleMeeting(Map<String, dynamic> meeting) async {
    store.meetings[store.newId()] = {
      ..._copy(meeting),
      'createdAt': store.now()
    };
    store.changed();
  }
}

class MemoryServerDirectory implements ServerDirectory {
  final MemoryStore store;
  MemoryServerDirectory(this.store);

  void publish(String url) {
    store.serverUrl = url;
    store.changed();
  }

  @override
  Stream<String> watchServerUrl() => store
      .watch(() => store.serverUrl)
      .where((url) => url != null && url.isNotEmpty)
      .cast<String>()
      .distinct();
}

/// Every port wired to one in-memory store.
Backend memoryBackend([MemoryStore? store]) {
  final s = store ?? MemoryStore();
  return Backend(
    identity: MemoryIdentityProvider(),
    users: MemoryUserRepository(s),
    rooms: MemoryRoomRepository(s),
    chat: MemoryChatRepository(s),
    meetings: MemoryMeetingRepository(s),
    serverDirectory: MemoryServerDirectory(s),
  );
}
