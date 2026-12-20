// Ports: the interfaces the app depends on for everything that lives outside
// the browser (sign-in, rooms, chat, scheduling, user profiles, server
// discovery). Screens and services use only these types, so a provider can be
// swapped by writing new adapters, without touching the UI.
//
// Adapters:
//   - lib/backend/firebase/  Firebase Auth + Cloud Firestore (production)
//   - lib/backend/memory/    in-memory, for mock mode and tests
//
// Documents travel as plain maps with an 'id' key. Dates are DateTime (never a
// provider type such as Firestore's Timestamp), and fields the provider stamps
// on write (createdAt, timestamp, lastLogin) are set by the adapter.

/// A signed-in account, as the identity provider reports it.
class AuthUser {
  final String uid;
  final String? displayName;
  final String? email;

  const AuthUser({required this.uid, this.displayName, this.email});
}

/// Sign-in and identity tokens (Firebase Auth today).
abstract class IdentityProvider {
  /// Emits the current account on sign-in and null on sign-out.
  Stream<AuthUser?> authStateChanges();

  /// Signs in, or creates the account when it does not exist yet.
  Future<AuthUser> signInOrRegister(String email, String password,
      {String? displayName});

  /// Token the signaling server verifies on join; empty when signed out.
  Future<String> getIdToken();

  Future<void> signOut();

  /// Deletes the signed-in account itself (LGPD erasure).
  Future<void> deleteCurrentUser();
}

/// User profiles, user search and per-user read state.
abstract class UserRepository {
  /// Saves the minimum profile (uid, displayName, email) and the login time.
  Future<void> saveProfile(
      {required String uid,
      required String displayName,
      required String email});

  Future<void> deleteProfile(String uid);

  /// Users whose display name or email starts with [query].
  Future<List<Map<String, dynamic>>> searchUsers(String query, {int limit = 5});

  /// Records that [uid] has read [roomId] up to now.
  Future<void> markRoomRead(String uid, String roomId);

  /// When [uid] last read [roomId]; null if never (or not yet saved).
  Stream<DateTime?> watchLastReadAt(String uid, String roomId);

  /// Rooms [uid] has hidden from their own channel list.
  Stream<Set<String>> watchHiddenRooms(String uid);

  /// Hides [roomId] from [uid]'s channel list, or shows it again.
  Future<void> setRoomHidden(String uid, String roomId, bool hidden);
}

/// Rooms (lesson channels and DMs), their lobby, call presence and chat key.
abstract class RoomRepository {
  Stream<List<Map<String, dynamic>>> watchRooms();

  /// Emits the room's data while it exists; nothing while it does not.
  Stream<Map<String, dynamic>> watchRoom(String roomId);

  /// The room's data, or null when there is no such room.
  Future<Map<String, dynamic>?> getRoom(String roomId);

  /// Creates the room with [data]; the adapter adds createdAt.
  Future<void> createRoom(String roomId, Map<String, dynamic> data);

  Future<void> addAllowedUser(String roomId, String uid);

  /// Adds [emails] (already lowercase) to the room's invite list. Invited
  /// people skip the lobby, even in an invite-only room. Host only.
  Future<void> inviteEmails(String roomId, List<String> emails);

  /// Takes [email] off the invite list. Host only.
  Future<void> uninviteEmail(String roomId, String email);

  /// Deletes the room with its chat messages and encryption key. Host only.
  Future<void> deleteRoom(String roomId);

  /// Puts [request] ({uid, displayName, email}) in the room's lobby.
  Future<void> addJoinRequest(String roomId, Map<String, dynamic> request);

  /// Lets [uid] in and takes [request] out of the lobby, in one step.
  Future<void> acceptJoinRequest(
      String roomId, String uid, Map<String, dynamic> request);

  Future<void> removeJoinRequest(String roomId, Map<String, dynamic> request);

  Future<void> addActiveCallParticipant(String roomId, String uid);

  Future<void> removeActiveCallParticipant(String roomId, String uid);

  Future<void> setScreenSharer(String roomId, String sharerUid);

  Future<void> clearScreenSharer(String roomId);

  Future<void> setShowHistoryToGuests(String roomId, bool show);

  /// The room's chat encryption key, or null when it has none.
  Future<String?> getRoomKey(String roomId);

  Future<void> saveRoomKey(String roomId, String key);
}

/// Room chat messages.
abstract class ChatRepository {
  /// Messages oldest first; only those sent at or after [since] when given.
  Stream<List<Map<String, dynamic>>> watchMessages(String roomId,
      {DateTime? since});

  /// Number of messages sent after [after].
  Stream<int> watchCountSince(String roomId, DateTime after);

  /// Adds a message; the adapter sets its 'timestamp'.
  Future<void> sendMessage(String roomId, Map<String, dynamic> message);

  Future<void> updateMessage(
      String roomId, String messageId, Map<String, dynamic> fields);

  Future<void> deleteMessage(String roomId, String messageId);
}

/// Scheduled lessons.
abstract class MeetingRepository {
  /// Meetings hosted by [uid] or inviting [email].
  Stream<List<Map<String, dynamic>>> watchMeetingsFor(
      {required String uid, required String email});

  /// Schedules a meeting; the adapter adds createdAt.
  Future<void> scheduleMeeting(Map<String, dynamic> meeting);
}

/// Where the signaling server is (its URL changes when its tunnel restarts).
abstract class ServerDirectory {
  /// Emits the server's WebSocket URL whenever it is published.
  Stream<String> watchServerUrl();
}

/// Every port the app needs, as one object to inject.
class Backend {
  final IdentityProvider identity;
  final UserRepository users;
  final RoomRepository rooms;
  final ChatRepository chat;
  final MeetingRepository meetings;
  final ServerDirectory serverDirectory;

  const Backend({
    required this.identity,
    required this.users,
    required this.rooms,
    required this.chat,
    required this.meetings,
    required this.serverDirectory,
  });
}
