import 'package:firebase_auth/firebase_auth.dart';

import '../ports.dart';

/// [IdentityProvider] backed by Firebase Auth (email and password).
class FirebaseIdentityProvider implements IdentityProvider {
  final FirebaseAuth _auth;

  FirebaseIdentityProvider(this._auth);

  AuthUser? _toAuthUser(User? user) => user == null
      ? null
      : AuthUser(
          uid: user.uid, displayName: user.displayName, email: user.email);

  @override
  Stream<AuthUser?> authStateChanges() =>
      _auth.authStateChanges().map(_toAuthUser);

  @override
  Future<AuthUser> signInOrRegister(String email, String password,
      {String? displayName}) async {
    UserCredential cred;
    try {
      cred = await _auth.signInWithEmailAndPassword(
          email: email, password: password);
    } on FirebaseAuthException catch (e) {
      if (e.code == 'user-not-found' || e.code == 'invalid-credential') {
        cred = await _auth.createUserWithEmailAndPassword(
            email: email, password: password);
        if (displayName != null) {
          await cred.user?.updateDisplayName(displayName);
        }
      } else {
        rethrow;
      }
    }
    final user = cred.user;
    if (user == null) {
      throw StateError('Firebase returned no user after sign-in');
    }
    return _toAuthUser(user)!;
  }

  @override
  Future<String> getIdToken() async {
    final user = _auth.currentUser;
    if (user != null) {
      return await user.getIdToken() ?? '';
    }
    return '';
  }

  @override
  Future<void> signOut() => _auth.signOut();

  @override
  Future<void> deleteCurrentUser() async {
    final user = _auth.currentUser;
    if (user != null) {
      await user.delete();
    }
  }
}
