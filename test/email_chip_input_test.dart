import 'package:client/widgets/email_chip_input.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('validates and normalizes addresses', () {
    expect(isValidEmail(normalizeEmail('  Ana@Example.COM ')), isTrue);
    expect(normalizeEmail('  Ana@Example.COM '), 'ana@example.com');
    for (final bad in ['ana', 'ana@', '@x.com', 'ana@x', 'a b@x.com']) {
      expect(isValidEmail(bad), isFalse, reason: bad);
    }
  });

  test('splits on commas, semicolons, spaces and newlines', () {
    expect(splitEmails('a@x.com, B@x.com;c@x.com\nd@x.com  '),
        ['a@x.com', 'b@x.com', 'c@x.com', 'd@x.com']);
  });

  test('commitPending keeps bad entries in the field with an error', () {
    final c = EmailChipController()
      ..blocked = {'me@x.com': "That's you"};
    c.text.text = 'a@x.com nope me@x.com A@x.com';
    expect(c.commitPending(), isFalse);
    expect(c.emails, ['a@x.com']);
    expect(c.text.text, 'nope me@x.com');
    expect(c.error, contains('nope'));

    c.text.text = 'b@x.com';
    expect(c.commitPending(), isTrue);
    expect(c.emails, ['a@x.com', 'b@x.com']);
    expect(c.error, isNull);
  });

  testWidgets('typing a comma turns the address into a chip', (tester) async {
    final c = EmailChipController();
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(body: EmailChipInput(controller: c))));
    await tester.enterText(find.byType(TextField), 'ana@x.com,');
    await tester.pump();
    expect(c.emails, ['ana@x.com']);
    expect(find.widgetWithText(InputChip, 'ana@x.com'), findsOneWidget);

    await tester.tap(find.byTooltip('Remove ana@x.com'));
    await tester.pump();
    expect(c.emails, isEmpty);
  });

  testWidgets('editing the field clears the error', (tester) async {
    final c = EmailChipController();
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(body: EmailChipInput(controller: c))));
    await tester.enterText(find.byType(TextField), 'nope ');
    await tester.pump();
    expect(c.error, isNotNull);
    await tester.enterText(find.byType(TextField), '');
    await tester.pump();
    expect(c.error, isNull);
  });
}
