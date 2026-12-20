import 'package:client/backend/memory/memory_backend.dart';
import 'package:client/backend/ports.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late MemoryStore store;
  late Backend backend;
  var clock = DateTime(2026, 12, 20, 10);

  setUp(() {
    store = MemoryStore()..now = () => clock;
    backend = memoryBackend(store);
  });

  test('lobby: join request, accept, and presence', () async {
    final rooms = backend.rooms;
    await rooms.createRoom('lesson', {
      'roomId': 'lesson',
      'hostId': 'teacher',
      'allowedUserIds': ['teacher'],
      'pendingRequests': [],
    });
    final updates = <Map<String, dynamic>>[];
    final sub = rooms.watchRoom('lesson').listen(updates.add);

    final request = {'uid': 'student', 'displayName': 'S', 'email': 's@x'};
    await rooms.addJoinRequest('lesson', request);
    await rooms.acceptJoinRequest('lesson', 'student', Map.of(request));
    await rooms.addActiveCallParticipant('lesson', 'student');
    await pumpEventQueue();

    final room = updates.last;
    expect(room['id'], 'lesson');
    expect(room['allowedUserIds'], ['teacher', 'student']);
    expect(room['pendingRequests'], isEmpty);
    expect(room['activeCallParticipants'], ['student']);
    expect(room['createdAt'], clock);
    await sub.cancel();

    expect(await rooms.getRoom('missing'), isNull);
    await rooms.saveRoomKey('lesson', 'k');
    expect(await rooms.getRoomKey('lesson'), 'k');
  });

  test('chat: send, filter by time, edit, delete, unread count', () async {
    final chat = backend.chat;
    await chat.sendMessage('lesson', {'text': 'old'});
    final joinedAt = clock = clock.add(const Duration(minutes: 5));
    await chat.sendMessage('lesson', {'text': 'new'});

    final all = await chat.watchMessages('lesson').first;
    expect(all.map((m) => m['text']), ['old', 'new']);
    expect(all.first['timestamp'], isA<DateTime>());

    final sinceJoin = await chat.watchMessages('lesson', since: joinedAt).first;
    expect(sinceJoin.map((m) => m['text']), ['new']);

    expect(await chat.watchCountSince('lesson', DateTime(2000)).first, 2);
    await chat.updateMessage('lesson', all.last['id'], {'text': 'edited'});
    await chat.deleteMessage('lesson', all.first['id']);
    final after = await chat.watchMessages('lesson').first;
    expect(after.map((m) => m['text']), ['edited']);
  });

  test('read state feeds unread counts', () async {
    expect(await backend.users.watchLastReadAt('u', 'lesson').first, isNull);
    await backend.users.markRoomRead('u', 'lesson');
    expect(await backend.users.watchLastReadAt('u', 'lesson').first, clock);
  });

  test('meetings: host or invitee sees them', () async {
    await backend.meetings.scheduleMeeting({
      'hostId': 'teacher',
      'invitees': ['s@x'],
      'scheduledTime': clock,
    });
    expect(
        await backend.meetings
            .watchMeetingsFor(uid: 'teacher', email: 't@x')
            .first,
        hasLength(1));
    expect(
        await backend.meetings
            .watchMeetingsFor(uid: 'other', email: 's@x')
            .first,
        hasLength(1));
    expect(
        await backend.meetings
            .watchMeetingsFor(uid: 'other', email: 'o@x')
            .first,
        isEmpty);
  });

  test('user search matches name or email prefix', () async {
    await backend.users
        .saveProfile(uid: 'j', displayName: 'Jimi', email: 'jimi@ead.com');
    await backend.users
        .saveProfile(uid: 'p', displayName: 'Page', email: 'page@ead.com');
    // Like Firestore, name and email matches come back separately; the
    // screen removes duplicates.
    final found = await backend.users.searchUsers('Ji');
    expect(found.map((u) => u['uid']).toSet(), {'j'});
    final byEmail = await backend.users.searchUsers('page@');
    expect(byEmail.map((u) => u['uid']), ['p']);
  });

  test('server directory emits published URLs', () async {
    final dir = backend.serverDirectory as MemoryServerDirectory;
    final urls = <String>[];
    final sub = dir.watchServerUrl().listen(urls.add);
    dir.publish('wss://a.example/ws');
    dir.publish('wss://b.example/ws');
    await pumpEventQueue();
    expect(urls, ['wss://a.example/ws', 'wss://b.example/ws']);
    await sub.cancel();
  });

  test('invites: host adds and removes emails on an existing room', () async {
    final rooms = backend.rooms;
    await rooms.createRoom('lesson', {
      'roomId': 'lesson',
      'hostId': 'teacher',
      'invitedEmails': ['a@x.com'],
    });
    await rooms.inviteEmails('lesson', ['b@x.com', 'a@x.com']);
    expect((await rooms.getRoom('lesson'))!['invitedEmails'],
        ['a@x.com', 'b@x.com']);
    await rooms.uninviteEmail('lesson', 'a@x.com');
    expect((await rooms.getRoom('lesson'))!['invitedEmails'], ['b@x.com']);
  });

  test('deleteRoom removes the room, its chat and its key', () async {
    await backend.rooms.createRoom('old', {'roomId': 'old', 'hostId': 't'});
    await backend.rooms.saveRoomKey('old', 'k');
    await backend.chat.sendMessage('old', {'senderId': 't'});
    await backend.rooms.deleteRoom('old');
    expect(await backend.rooms.getRoom('old'), isNull);
    expect(await backend.rooms.getRoomKey('old'), isNull);
    expect(await backend.chat.watchMessages('old').first, isEmpty);
  });

  test('hidden rooms are per user and can be shown again', () async {
    final users = backend.users;
    final seen = <Set<String>>[];
    final sub = users.watchHiddenRooms('u1').listen(seen.add);
    await users.setRoomHidden('u1', 'old', true);
    await users.setRoomHidden('u2', 'other', true);
    await users.setRoomHidden('u1', 'old', false);
    await pumpEventQueue();
    expect(seen.first, isEmpty);
    expect(seen.any((s) => s.length == 1 && s.contains('old')), isTrue);
    expect(seen.last, isEmpty);
    expect(await users.watchHiddenRooms('u2').first, {'other'});
    await sub.cancel();
  });
}
