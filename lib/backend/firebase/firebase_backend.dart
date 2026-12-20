import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';

import '../ports.dart';
import 'firebase_identity.dart';
import 'firestore_repositories.dart';

/// Wires every port to Firebase Auth and Cloud Firestore.
Backend firebaseBackend(FirebaseAuth auth, FirebaseFirestore db) => Backend(
      identity: FirebaseIdentityProvider(auth),
      users: FirestoreUserRepository(db),
      rooms: FirestoreRoomRepository(db),
      chat: FirestoreChatRepository(db),
      meetings: FirestoreMeetingRepository(db),
      serverDirectory: FirestoreServerDirectory(db),
    );
