import 'package:client/services/webrtc_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('joinErrorText', () {
    test('maps server join errors to plain messages', () {
      expect(joinErrorText('Room is full'), 'This lesson is full.');
      expect(joinErrorText('Forbidden: you are not approved for this room'),
          contains('guest list'));
      expect(joinErrorText('Room not found'), contains("doesn't exist"));
      expect(joinErrorText('Unauthorized: token expired'),
          contains('sign-in has expired'));
      expect(joinErrorText('something else'), contains('Try again'));
    });
  });

  group('connect', () {
    test('reports an unreachable server instead of claiming to be connected',
        () async {
      final service = WebRTCService();
      final error = await service.connect(
          'ws://127.0.0.1:1/ws', 'room-1', 'dev-token-u1', 'Ana',
          callType: 'sfu');
      expect(error, callServerUnreachable);
      expect(service.isJoined, isFalse);
    });
  });

  group('mock chat outside a call', () {
    test('keeps messages per room on this device', () {
      final service = WebRTCService();
      service.sendMockChatMessage('Hello class',
          roomId: 'room-a', senderId: 'u1', senderName: 'Ana');
      service.sendMockChatMessage('Other room',
          roomId: 'room-b', senderId: 'u1', senderName: 'Ana');

      final a = service.mockMessagesFor('room-a');
      expect(a.map((m) => m.text), ['Hello class']);
      expect(a.single.senderId, 'u1');
      expect(service.mockMessagesFor('room-b').single.text, 'Other room');
    });

    test('edits and deletes offline messages', () {
      final service = WebRTCService();
      service.sendMockChatMessage('Helo',
          roomId: 'room-a', senderId: 'u1', senderName: 'Ana');
      final id = service.mockMessagesFor('room-a').single.id;

      service.editMockChatMessage(id, 'Hello');
      expect(service.mockMessagesFor('room-a').single.text, 'Hello');
      expect(service.mockMessagesFor('room-a').single.isEdited, isTrue);

      service.deleteMockChatMessage(id);
      expect(service.mockMessagesFor('room-a'), isEmpty);
    });
  });
}
