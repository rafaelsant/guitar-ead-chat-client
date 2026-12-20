import 'package:client/backend/firebase/firestore_values.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'dart:io';

void main() {
  test('Firestore Timestamps become DateTime, nested too', () {
    final when = DateTime(2026, 12, 20, 18, 30);
    final out = fromFirestore({
      'createdAt': Timestamp.fromDate(when),
      'screenShare': {'since': Timestamp.fromDate(when)},
      'history': [Timestamp.fromDate(when), 'text'],
      'name': 'room',
    }) as Map<String, dynamic>;
    expect(out['createdAt'], when);
    expect(out['screenShare']['since'], when);
    expect(out['history'], [when, 'text']);
    expect(out['name'], 'room');
  });

  test('only the Firebase adapters and main.dart import Firebase', () {
    final offenders = Directory('lib')
        .listSync(recursive: true)
        .whereType<File>()
        .where((f) => f.path.endsWith('.dart'))
        .where((f) =>
            !f.path.contains(
                '${Platform.pathSeparator}backend${Platform.pathSeparator}firebase') &&
            !f.path.endsWith('main.dart') &&
            !f.path.endsWith('firebase_options.dart'))
        .where((f) => RegExp(r"import 'package:(firebase_|cloud_firestore)")
            .hasMatch(f.readAsStringSync()))
        .map((f) => f.path)
        .toList();
    expect(offenders, isEmpty);
  });
}
