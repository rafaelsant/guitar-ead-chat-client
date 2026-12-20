import 'package:flutter_test/flutter_test.dart';
import 'package:client/services/chat_encryptor.dart';

void main() {
  group('ChatEncryptor Tests', () {
    test('generateRandomKey returns a valid Base64 string of 32 bytes', () {
      final key = ChatEncryptor.generateRandomKey();
      expect(key, isNotEmpty);
      expect(key.length, greaterThanOrEqualTo(44)); // 32 bytes in base64 is 44 characters
    });

    test('deriveKeyFromRoomId derives same key deterministically', () {
      const roomId = 'rock-lounge';
      final key1 = ChatEncryptor.deriveKeyFromRoomId(roomId);
      final key2 = ChatEncryptor.deriveKeyFromRoomId(roomId);

      expect(key1, equals(key2));
      expect(key1, isNotEmpty);
    });

    test('encrypt and decrypt a simple text message payload successfully', () {
      final key = ChatEncryptor.generateRandomKey();
      final payload = {'text': 'Hey everyone!'};

      final encrypted = ChatEncryptor.encrypt(payload, key);
      expect(encrypted, isNotEmpty);
      expect(encrypted, contains(':')); // Separator between IV and ciphertext

      final decrypted = ChatEncryptor.decrypt(encrypted, key);
      expect(decrypted['text'], equals('Hey everyone!'));
    });

    test('encrypt and decrypt a reply message payload with metadata successfully', () {
      final key = ChatEncryptor.generateRandomKey();
      final payload = {
        'text': 'I agree with that chord progression!',
        'replyToId': 'msg123',
        'replyToSenderName': 'Jimi',
        'replyToText': 'Try playing a C major there.'
      };

      final encrypted = ChatEncryptor.encrypt(payload, key);
      final decrypted = ChatEncryptor.decrypt(encrypted, key);

      expect(decrypted['text'], equals('I agree with that chord progression!'));
      expect(decrypted['replyToId'], equals('msg123'));
      expect(decrypted['replyToSenderName'], equals('Jimi'));
      expect(decrypted['replyToText'], equals('Try playing a C major there.'));
    });

    test('encrypt and decrypt an edited message payload successfully', () {
      final key = ChatEncryptor.generateRandomKey();
      final payload = {
        'text': 'This is the edited text.',
        'isEdited': true,
      };

      final encrypted = ChatEncryptor.encrypt(payload, key);
      final decrypted = ChatEncryptor.decrypt(encrypted, key);

      expect(decrypted['text'], equals('This is the edited text.'));
      expect(decrypted['isEdited'], isTrue);
    });

    test('decrypt returns error message when using an invalid key', () {
      final key1 = ChatEncryptor.generateRandomKey();
      final key2 = ChatEncryptor.generateRandomKey();
      final payload = {'text': 'Super secret content'};

      final encrypted = ChatEncryptor.encrypt(payload, key1);
      final decrypted = ChatEncryptor.decrypt(encrypted, key2);

      // Decrypting with wrong key should fail and return a fallback message indicating decryption failure
      expect(decrypted['text'], contains('[Undecryptable Message'));
      expect(decrypted['error'], isNotNull);
    });
  });
}
