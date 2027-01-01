import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/recovery_phrase_file.dart';
import 'package:quark/widgets/settings/new_recovery_phrase/new_recovery_phrase_dialog.dart';

/// #5225, #6078: anyone can make a new recovery phrase from Settings, so the
/// dialog says the old one stops working and an envelope holding it needs
/// replacing, and once rotated lets the user save the new phrase as a file
/// with errors visible inside the dialog.
void main() {
  testWidgets('says the old phrase stops working and its envelope needs '
      'replacing', (tester) async {
    final passwords = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: NewRecoveryPhraseDialog(
            onSubmit: passwords.add,
            onCancel: () {},
            onDone: () {},
          ),
        ),
      ),
    );

    expect(tester.takeException(), isNull);
    expect(find.textContaining('old phrase will stop working'), findsOneWidget);

    await tester.enterText(
      find.byKey(const ValueKey('new_recovery_phrase_password_field')),
      'hunter2',
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('new_recovery_phrase_submit')));
    expect(passwords, ['hunter2']);
  });

  testWidgets(
    'phrase step inside the Settings dialog saves with username and shows errors inline',
    (tester) async {
      const phrase = 'apple-banana-cedar-delta-ember-forest';
      const failure = FileSystemException('read-only disk');
      var shouldFail = false;
      final saved = <(String, String)>[];

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showDialog<void>(
                  context: context,
                  barrierDismissible: false,
                  builder: (_) => NewRecoveryPhraseDialog(
                    username: 'alice',
                    phrase: phrase,
                    isWeb: false,
                    now: () => DateTime(2027, 1, 5),
                    savePhraseBytes: (Uint8List bytes, String fileName) async {
                      if (shouldFail) throw failure;
                      saved.add((fileName, utf8.decode(bytes)));
                      return '/tmp/$fileName';
                    },
                    onSubmit: (_) {},
                    onCancel: () {},
                    onDone: () {},
                  ),
                ),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();

      final saveButton = find.byKey(const ValueKey('recovery_phrase_save'));
      await tester.ensureVisible(saveButton);
      await tester.tap(saveButton);
      await tester.pumpAndSettle();

      expect(saved, hasLength(1));
      expect(saved.single.$1, 'quark-recovery-phrase-alice.txt');
      expect(saved.single.$2, contains('Account: alice'));
      expect(saved.single.$2, contains(phrase));
      expect(find.text(recoveryPhraseSavedMessage), findsOneWidget);

      shouldFail = true;
      await tester.ensureVisible(saveButton);
      await tester.tap(saveButton);
      await tester.pumpAndSettle();

      final expectedError = Errors.message(failure, 'save the recovery phrase');
      expect(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text(expectedError),
        ),
        findsOneWidget,
      );
      expect(find.text(phrase), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
