import 'package:flutter_test/flutter_test.dart';
import 'package:client/services/auth_service.dart';

void main() {
  test('wrong password reads as wrong password', () {
    expect(signInErrorMessage(Exception('[firebase_auth/email-already-in-use] x')),
        'Wrong password for this email.');
    expect(signInErrorMessage(Exception('[firebase_auth/invalid-credential] x')),
        'Wrong password for this email.');
  });

  test('short password and unknown errors', () {
    expect(signInErrorMessage(Exception('[firebase_auth/weak-password] x')),
        'Password must be at least 6 characters.');
    expect(signInErrorMessage(Exception('boom')), startsWith('Sign-in failed: '));
  });
}
