import 'package:client/backend/memory/memory_backend.dart';
import 'package:client/backend/ports.dart';
import 'package:client/services/auth_service.dart';
import 'package:flutter_test/flutter_test.dart';

/// Identity fake that records calls and can fail sign-in.
class FakeIdentity extends MemoryIdentityProvider {
  bool failSignIn = false;
  int deletes = 0;

  @override
  Future<AuthUser> signInOrRegister(String email, String password,
      {String? displayName}) {
    if (failSignIn) throw StateError('provider down');
    return super.signInOrRegister(email, password, displayName: displayName);
  }

  @override
  Future<void> deleteCurrentUser() {
    deletes++;
    return super.deleteCurrentUser();
  }
}

void main() {
  late MemoryStore store;
  late FakeIdentity identity;
  late AuthService auth;

  setUp(() {
    store = MemoryStore();
    identity = FakeIdentity();
    auth = AuthService(identity: identity, users: MemoryUserRepository(store));
  });

  test('runs in mock mode without providers', () async {
    final mock = AuthService();
    expect(mock.isMockMode, isTrue);
    expect(await mock.signIn('jimi@ead.com', 'pw'), isTrue);
    expect(mock.currentUser!.uid, 'jimieadcom');
    expect(await mock.getIdToken(), 'dev-token-jimieadcom');
  });

  test('signs in through the identity port and saves the profile', () async {
    expect(auth.isMockMode, isFalse);
    expect(
        await auth.signIn('page@ead.com', 'pw', displayName: 'Page'), isTrue);
    await pumpEventQueue();

    expect(auth.currentUser!.uid, 'pageeadcom');
    expect(auth.currentUser!.displayName, 'Page');
    final profile = store.users['pageeadcom']!;
    expect(profile['displayName'], 'Page');
    expect(profile['email'], 'page@ead.com');
    expect(profile['lastLogin'], isA<DateTime>());
    expect(await auth.getIdToken(), 'dev-token-pageeadcom');
  });

  test('reports a failed sign-in without throwing', () async {
    identity.failSignIn = true;
    expect(await auth.signIn('x@ead.com', 'pw'), isFalse);
    expect(auth.isLoading, isFalse);
  });

  test('sign out and account deletion go through the ports', () async {
    await auth.signIn('slash@ead.com', 'pw', displayName: 'Slash');
    await pumpEventQueue();
    expect(await auth.deleteAccount(), isTrue);
    await pumpEventQueue();
    expect(identity.deletes, 1);
    expect(store.users, isEmpty);
    expect(auth.currentUser, isNull);
  });
}
