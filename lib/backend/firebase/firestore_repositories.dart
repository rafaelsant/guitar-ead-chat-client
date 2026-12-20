import 'package:cloud_firestore/cloud_firestore.dart';

import '../ports.dart';
import 'firestore_values.dart';

// Firestore adapters. Collections:
//   users/{uid}                         profile
//   users/{uid}/roomStates/{roomId}     lastReadAt, hidden
//   rooms/{roomId}                      room, lobby, call presence
//   rooms/{roomId}/secrets/keys         chat encryption key
//   rooms/{roomId}/messages/{id}        chat
//   meetings/{id}                       scheduled lessons
//   config/server                       wsUrl written by the signaling server

class FirestoreUserRepository implements UserRepository {
  final FirebaseFirestore _db;

  FirestoreUserRepository(this._db);

  @override
  Future<void> saveProfile(
      {required String uid,
      required String displayName,
      required String email}) {
    // LGPD data minimization: uid, displayName, email.
    return _db.collection('users').doc(uid).set({
      'uid': uid,
      'displayName': displayName,
      'email': email,
      'lastLogin': FieldValue.serverTimestamp(),
    }, SetOptions(merge: true));
  }

  @override
  Future<void> deleteProfile(String uid) =>
      _db.collection('users').doc(uid).delete();

  @override
  Future<List<Map<String, dynamic>>> searchUsers(String query,
      {int limit = 5}) async {
    final q = query.toLowerCase();
    final byName = await _db
        .collection('users')
        .where('displayName', isGreaterThanOrEqualTo: query)
        .where('displayName', isLessThan: '$query\uf8ff')
        .limit(limit)
        .get();
    final byEmail = await _db
        .collection('users')
        .where('email', isGreaterThanOrEqualTo: q)
        .where('email', isLessThan: '$q\uf8ff')
        .limit(limit)
        .get();
    return [
      ...byName.docs
          .map((d) => fromFirestore(d.data()) as Map<String, dynamic>),
      ...byEmail.docs
          .map((d) => fromFirestore(d.data()) as Map<String, dynamic>),
    ];
  }

  DocumentReference<Map<String, dynamic>> _roomState(
          String uid, String roomId) =>
      _db.collection('users').doc(uid).collection('roomStates').doc(roomId);

  @override
  Future<void> markRoomRead(String uid, String roomId) =>
      _roomState(uid, roomId).set({'lastReadAt': FieldValue.serverTimestamp()},
          SetOptions(merge: true));

  @override
  Stream<DateTime?> watchLastReadAt(String uid, String roomId) =>
      _roomState(uid, roomId).snapshots().map((snap) {
        final ts = snap.data()?['lastReadAt'];
        return ts is Timestamp ? ts.toDate() : null;
      });

  @override
  Stream<Set<String>> watchHiddenRooms(String uid) => _db
      .collection('users')
      .doc(uid)
      .collection('roomStates')
      .where('hidden', isEqualTo: true)
      .snapshots()
      .map((snap) => snap.docs.map((d) => d.id).toSet());

  @override
  Future<void> setRoomHidden(String uid, String roomId, bool hidden) =>
      _roomState(uid, roomId).set({'hidden': hidden}, SetOptions(merge: true));
}

class FirestoreRoomRepository implements RoomRepository {
  final FirebaseFirestore _db;

  FirestoreRoomRepository(this._db);

  DocumentReference<Map<String, dynamic>> _room(String roomId) =>
      _db.collection('rooms').doc(roomId);

  DocumentReference<Map<String, dynamic>> _keys(String roomId) =>
      _room(roomId).collection('secrets').doc('keys');

  @override
  Stream<List<Map<String, dynamic>>> watchRooms() => _db
      .collection('rooms')
      .snapshots()
      .map((snap) => snap.docs.map(docWithId).toList());

  @override
  Stream<Map<String, dynamic>> watchRoom(String roomId) =>
      _room(roomId).snapshots().where((snap) => snap.exists).map(docWithId);

  @override
  Future<Map<String, dynamic>?> getRoom(String roomId) async {
    final snap = await _room(roomId).get();
    return snap.exists ? docWithId(snap) : null;
  }

  @override
  Future<void> createRoom(String roomId, Map<String, dynamic> data) =>
      _room(roomId).set({
        ...data,
        'createdAt': FieldValue.serverTimestamp(),
      });

  @override
  Future<void> addAllowedUser(String roomId, String uid) =>
      _room(roomId).update({
        'allowedUserIds': FieldValue.arrayUnion([uid])
      });

  @override
  Future<void> inviteEmails(String roomId, List<String> emails) =>
      _room(roomId).update({'invitedEmails': FieldValue.arrayUnion(emails)});

  @override
  Future<void> uninviteEmail(String roomId, String email) =>
      _room(roomId).update({
        'invitedEmails': FieldValue.arrayRemove([email])
      });

  @override
  Future<void> deleteRoom(String roomId) async {
    // Firestore keeps subcollections when a document is deleted, so the chat
    // and the key go first (the rules check the room's hostId for these).
    final messages = _room(roomId).collection('messages');
    while (true) {
      final page = await messages.limit(400).get();
      if (page.docs.isEmpty) break;
      final batch = _db.batch();
      for (final doc in page.docs) {
        batch.delete(doc.reference);
      }
      await batch.commit();
    }
    final secrets = await _room(roomId).collection('secrets').get();
    for (final doc in secrets.docs) {
      await doc.reference.delete();
    }
    await _room(roomId).delete();
  }

  @override
  Future<void> addJoinRequest(String roomId, Map<String, dynamic> request) =>
      _room(roomId).update({
        'pendingRequests': FieldValue.arrayUnion([request])
      });

  @override
  Future<void> acceptJoinRequest(
      String roomId, String uid, Map<String, dynamic> request) {
    final roomRef = _room(roomId);
    return _db.runTransaction((transaction) async {
      transaction.update(roomRef, {
        'allowedUserIds': FieldValue.arrayUnion([uid]),
        'pendingRequests': FieldValue.arrayRemove([request]),
      });
    });
  }

  @override
  Future<void> removeJoinRequest(String roomId, Map<String, dynamic> request) =>
      _room(roomId).update({
        'pendingRequests': FieldValue.arrayRemove([request]),
      });

  @override
  Future<void> addActiveCallParticipant(String roomId, String uid) =>
      _room(roomId).update({
        'activeCallParticipants': FieldValue.arrayUnion([uid])
      });

  @override
  Future<void> removeActiveCallParticipant(String roomId, String uid) =>
      _room(roomId).update({
        'activeCallParticipants': FieldValue.arrayRemove([uid])
      });

  @override
  Future<void> setScreenSharer(String roomId, String sharerUid) =>
      _room(roomId).update({
        'screenShare': {
          'active': true,
          'sharerUid': sharerUid,
        }
      });

  @override
  Future<void> clearScreenSharer(String roomId) =>
      _room(roomId).update({'screenShare': FieldValue.delete()});

  @override
  Future<void> setShowHistoryToGuests(String roomId, bool show) =>
      _room(roomId).update({'showHistoryToGuests': show});

  @override
  Future<String?> getRoomKey(String roomId) async {
    final snap = await _keys(roomId).get();
    return snap.exists ? (snap.data()?['roomKey'] as String?) : null;
  }

  @override
  Future<void> saveRoomKey(String roomId, String key) => _keys(roomId).set({
        'roomKey': key,
        'createdAt': FieldValue.serverTimestamp(),
      });
}

class FirestoreChatRepository implements ChatRepository {
  final FirebaseFirestore _db;

  FirestoreChatRepository(this._db);

  CollectionReference<Map<String, dynamic>> _messages(String roomId) =>
      _db.collection('rooms').doc(roomId).collection('messages');

  @override
  Stream<List<Map<String, dynamic>>> watchMessages(String roomId,
      {DateTime? since}) {
    Query<Map<String, dynamic>> query = _messages(roomId);
    if (since != null) {
      query = query.where('timestamp', isGreaterThanOrEqualTo: since);
    }
    return query
        .orderBy('timestamp', descending: false)
        .snapshots()
        .map((snap) => snap.docs.map(docWithId).toList());
  }

  @override
  Stream<int> watchCountSince(String roomId, DateTime after) =>
      _messages(roomId)
          .where('timestamp', isGreaterThan: after)
          .snapshots()
          .map((snap) => snap.size);

  @override
  Future<void> sendMessage(String roomId, Map<String, dynamic> message) =>
      _messages(roomId).add({
        ...message,
        'timestamp': FieldValue.serverTimestamp(),
      });

  @override
  Future<void> updateMessage(
          String roomId, String messageId, Map<String, dynamic> fields) =>
      _messages(roomId).doc(messageId).update(fields);

  @override
  Future<void> deleteMessage(String roomId, String messageId) =>
      _messages(roomId).doc(messageId).delete();
}

class FirestoreMeetingRepository implements MeetingRepository {
  final FirebaseFirestore _db;

  FirestoreMeetingRepository(this._db);

  @override
  Stream<List<Map<String, dynamic>>> watchMeetingsFor(
          {required String uid, required String email}) =>
      _db
          .collection('meetings')
          .where(
            Filter.or(
              Filter('hostId', isEqualTo: uid),
              Filter('invitees', arrayContains: email),
            ),
          )
          .snapshots()
          .map((snap) => snap.docs.map(docWithId).toList());

  @override
  Future<void> scheduleMeeting(Map<String, dynamic> meeting) =>
      _db.collection('meetings').add({
        ...meeting,
        'createdAt': FieldValue.serverTimestamp(),
      });
}

class FirestoreServerDirectory implements ServerDirectory {
  final FirebaseFirestore _db;

  FirestoreServerDirectory(this._db);

  @override
  Stream<String> watchServerUrl() => _db
      .collection('config')
      .doc('server')
      .snapshots()
      .map((snap) => snap.data()?['wsUrl'])
      .where((url) => url is String && url.isNotEmpty)
      .cast<String>();
}
