import 'package:cloud_firestore/cloud_firestore.dart';

/// Turns Firestore values into plain Dart ones (Timestamp -> DateTime),
/// so nothing outside the Firebase adapters sees a Firestore type.
dynamic fromFirestore(dynamic value) {
  if (value is Timestamp) return value.toDate();
  if (value is Map) {
    return value.map((k, v) => MapEntry(k as String, fromFirestore(v)));
  }
  if (value is List) return value.map(fromFirestore).toList();
  return value;
}

/// A document's fields as a plain map, with its id under 'id'.
Map<String, dynamic> docWithId(DocumentSnapshot<Map<String, dynamic>> doc) {
  final data =
      fromFirestore(doc.data() ?? <String, dynamic>{}) as Map<String, dynamic>;
  data['id'] = doc.id;
  return data;
}
