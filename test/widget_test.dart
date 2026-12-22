import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:linkdrop/link.dart';
import 'package:linkdrop/pairing_store.dart';
import 'package:linkdrop/phone_screen.dart';

class _EmptyStore implements PairingStore {
  @override
  Future<Pairing?> load() async => null;

  @override
  Future<void> save(Pairing pairing) async {}

  @override
  Future<void> clear() async {}

  @override
  Future<File?> historyFile() async => null;

  @override
  Future<File?> settingsFile() async => null;
}

void main() {
  testWidgets('an unpaired phone rejects a bad pairing link', (tester) async {
    await tester.pumpWidget(
      MaterialApp(home: PhoneScreen(store: _EmptyStore())),
    );
    await tester.enterText(find.byType(TextField), 'not a link');
    await tester.tap(find.text('Pair with link'));
    await tester.pump();

    expect(find.text('That is not a LinkDrop pairing link.'), findsOneWidget);
  });
}
