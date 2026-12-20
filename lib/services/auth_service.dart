import 'package:flutter/foundation.dart';

import '../backend/ports.dart';

class UserProfile {
  final String uid;
  final String displayName;
  final String email;

  UserProfile({
    required this.uid,
    required this.displayName,
    required this.email,
  });

  Map<String, dynamic> toMap() {
    return {
      'uid': uid,
      'displayName': displayName,
      'email': email,
    };
  }
}

/// Session state for the signed-in user. Talks to the identity provider and
/// the user profile store only through their ports, so any provider works.
/// Without them (Firebase could not start) it runs in mock mode.
class AuthService extends ChangeNotifier {
  final IdentityProvider? _identity;
  final UserRepository? _users;

  bool _isMockMode = false;
  UserProfile? _currentUser;
  bool _isLoading = false;
  String? _lastError;

  /// Why the last sign-in failed, in words the user can act on.
  String? get lastError => _lastError;

  AuthService({IdentityProvider? identity, UserRepository? users})
      : _identity = identity,
        _users = users {
    if (_identity == null || _users == null) {
      _isMockMode = true;
      debugPrint("AuthService initialized in Mock Mode.");
    } else {
      // Listen to auth state changes
      _identity.authStateChanges().listen(_onAuthStateChanged);
    }
  }

  bool get isMockMode => _isMockMode;
  UserProfile? get currentUser => _currentUser;
  bool get isLoading => _isLoading;
  bool get isAuthenticated => _currentUser != null;

  void setLoading(bool val) {
    _isLoading = val;
    notifyListeners();
  }

  Future<void> _onAuthStateChanged(AuthUser? user) async {
    if (user == null) {
      _currentUser = null;
      notifyListeners();
      return;
    }

    _currentUser = UserProfile(
      uid: user.uid,
      displayName: user.displayName ?? user.email?.split('@').first ?? 'User',
      email: user.email ?? '',
    );
    notifyListeners();
  }

  // Sign In / Register using Dev mode (Mock) or the identity provider
  Future<bool> signIn(String email, String password, {String? displayName}) async {
    setLoading(true);
    _lastError = null;
    try {
      if (_isMockMode) {
        // Mock success
        final mockUid = email.replaceAll(RegExp(r'[^a-zA-Z0-9]'), '');
        _currentUser = UserProfile(
          uid: mockUid,
          displayName: displayName ?? email.split('@').first,
          email: email,
        );
        setLoading(false);
        return true;
      }

      // Sign in, or register when the account does not exist yet
      final user = await _identity!
          .signInOrRegister(email, password, displayName: displayName);

      // Sync the profile (LGPD Data Minimization: uid, displayName, email)
      await _users!.saveProfile(
        uid: user.uid,
        displayName: displayName ?? user.displayName ?? email.split('@').first,
        email: email,
      );
      setLoading(false);
      return true;
    } catch (e) {
      debugPrint("Sign in error: $e");
      _lastError = signInErrorMessage(e);
      setLoading(false);
      return false;
    }
  }

  // Get authentication token (for WebSocket header/query)
  Future<String> getIdToken() async {
    if (_isMockMode) {
      return "dev-token-${_currentUser?.uid ?? 'anonymous'}";
    }
    return await _identity?.getIdToken() ?? '';
  }

  // Sign Out
  Future<void> signOut() async {
    if (_isMockMode) {
      _currentUser = null;
      notifyListeners();
      return;
    }
    await _identity!.signOut();
  }

  // LGPD right to erasure: delete user auth and firestore profile
  Future<bool> deleteAccount() async {
    if (_currentUser == null) return false;
    setLoading(true);
    try {
      final uid = _currentUser!.uid;

      if (_isMockMode) {
        _currentUser = null;
        setLoading(false);
        return true;
      }

      // 1. Delete the stored profile
      await _users!.deleteProfile(uid);

      // 2. Delete the account itself
      await _identity!.deleteCurrentUser();

      _currentUser = null;
      setLoading(false);
      return true;
    } catch (e) {
      debugPrint("Error deleting account (LGPD Erasure): $e");
      setLoading(false);
      return false;
    }
  }
}

/// Maps an identity-provider error to a message the user can act on.
/// Matches on the error code text so this file stays provider-agnostic.
String signInErrorMessage(Object error) {
  final text = error.toString();
  if (text.contains('email-already-in-use') ||
      text.contains('wrong-password') ||
      text.contains('invalid-credential')) {
    return 'Wrong password for this email.';
  }
  if (text.contains('weak-password')) {
    return 'Password must be at least 6 characters.';
  }
  if (text.contains('invalid-email')) return 'That email address is not valid.';
  if (text.contains('too-many-requests')) {
    return 'Too many attempts. Wait a few minutes and try again.';
  }
  if (text.contains('network-request-failed')) {
    return 'No connection to the sign-in service. Check your internet.';
  }
  if (text.contains('operation-not-allowed')) {
    return 'Email sign-in is turned off for this app.';
  }
  if (text.contains('user-disabled')) return 'This account has been disabled.';
  return 'Sign-in failed: $text';
}
