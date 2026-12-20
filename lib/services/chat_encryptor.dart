import 'dart:convert';
import 'package:encrypt/encrypt.dart' as enc;

class ChatEncryptor {
  // Generate a random 256-bit key in Base64 format
  static String generateRandomKey() {
    final key = enc.Key.fromSecureRandom(32);
    return key.base64;
  }

  // Derive a deterministic 256-bit key from a roomId (for Mock Mode)
  static String deriveKeyFromRoomId(String roomId) {
    final bytes = utf8.encode(roomId);
    final keyBytes = List<int>.filled(32, 0);
    for (int i = 0; i < bytes.length; i++) {
      keyBytes[i % 32] ^= bytes[i];
    }
    return base64.encode(keyBytes);
  }

  // Encrypt JSON map payload using AES-CBC with a random IV
  static String encrypt(Map<String, dynamic> payload, String base64Key) {
    try {
      final key = enc.Key.fromBase64(base64Key);
      final iv = enc.IV.fromSecureRandom(16);
      final encrypter = enc.Encrypter(enc.AES(key, mode: enc.AESMode.cbc));
      
      final encrypted = encrypter.encrypt(jsonEncode(payload), iv: iv);
      // Format: IV_base64 : Ciphertext_base64
      return "${iv.base64}:${encrypted.base64}";
    } catch (e) {
      return "ENCRYPTION_ERROR: $e";
    }
  }

  // Decrypt JSON map payload from combined IV and Ciphertext
  static Map<String, dynamic> decrypt(String combinedText, String base64Key) {
    try {
      final parts = combinedText.split(':');
      if (parts.length != 2) {
        throw Exception("Invalid encrypted text format");
      }
      final key = enc.Key.fromBase64(base64Key);
      final iv = enc.IV.fromBase64(parts[0]);
      final encrypted = enc.Encrypted.fromBase64(parts[1]);
      final encrypter = enc.Encrypter(enc.AES(key, mode: enc.AESMode.cbc));
      
      final decryptedStr = encrypter.decrypt(encrypted, iv: iv);
      return jsonDecode(decryptedStr) as Map<String, dynamic>;
    } catch (e) {
      return {
        'text': "[Undecryptable Message: Key mismatch or corrupted data]",
        'error': e.toString(),
      };
    }
  }
}
