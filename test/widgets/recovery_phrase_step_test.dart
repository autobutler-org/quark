import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/recovery_phrase_file.dart';
import 'package:quark/widgets/setup/recovery_phrase_step.dart';

import '../support/tap_target_guidelines.dart' show setViewport;

/// #2023, #6078: the step warned "don't store it digitally on this device"
/// directly above a Copy button — a contradiction on the one screen where a
/// user is deciding whether to trust what they just set up. The guidance and
/// the buttons have to agree, and saving as a file warns that the file is
/// plain, unprotected text.
void main() {
  const samplePhrase = 'alpha-bravo-charlie-delta-echo-foxtrot';

  Future<void> pumpStep(
    WidgetTester tester, {
    String? username = 'alice',
    bool acknowledged = false,
    VoidCallback? onContinue,
    RecoveryPhraseByteSaver? saveBytes,
    bool isWeb = false,
    DateTime Function()? now,
    Size size = const Size(700, 1600),
  }) async {
    setViewport(tester, size);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: RecoveryPhraseStep(
              phrase: samplePhrase,
              username: username,
              acknowledged: acknowledged,
              onAcknowledgedChanged: (_) {},
              onContinue: onContinue ?? () {},
              saveBytes: saveBytes,
              isWeb: isWeb,
              now: now,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('the copy and save buttons sit beside matching advice', (
    tester,
  ) async {
    await pumpStep(tester);

    expect(find.text('Copy to a password manager'), findsOneWidget);
    expect(find.byKey(const ValueKey('recovery_phrase_save')), findsOneWidget);
    expect(find.text('Save to a file'), findsOneWidget);
    // And what the clipboard and unprotected file cost, next to the buttons.
    expect(find.textContaining('clipboard is shared'), findsOneWidget);
    expect(find.textContaining('plain, unprotected text'), findsOneWidget);
    expect(find.textContaining('save it as a file'), findsOneWidget);
  });

  testWidgets('the acknowledgement covers saving it, however it was saved', (
    tester,
  ) async {
    await pumpStep(tester);

    expect(
      find.text('I have saved my recovery phrase somewhere safe.'),
      findsOneWidget,
    );
  });

  testWidgets('continue stays locked until the box is ticked', (tester) async {
    await pumpStep(tester);
    expect(
      tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
      isNull,
    );

    await pumpStep(tester, acknowledged: true);
    expect(
      tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
      isNotNull,
    );
  });

  testWidgets(
    'saving writes the plain-text file, confirms on native, and keeps words and checkbox intact',
    (tester) async {
      final saved = <(String, String)>[];
      await pumpStep(
        tester,
        username: 'alice',
        now: () => DateTime(2027, 1, 5),
        saveBytes: (Uint8List bytes, String fileName) async {
          saved.add((fileName, utf8.decode(bytes)));
          return '/tmp/$fileName';
        },
      );

      await tester.tap(find.byKey(const ValueKey('recovery_phrase_save')));
      await tester.pumpAndSettle();

      expect(saved, hasLength(1));
      expect(saved.single.$1, 'quark-recovery-phrase-alice.txt');
      expect(saved.single.$2, contains('Account: alice'));
      expect(saved.single.$2, contains('Saved: 2027-01-05'));
      expect(saved.single.$2, contains(samplePhrase));
      expect(
        find.byKey(const ValueKey('recovery_phrase_saved')),
        findsOneWidget,
      );
      expect(find.text(recoveryPhraseSavedMessage), findsOneWidget);
      expect(find.text(samplePhrase), findsOneWidget);
      expect(
        tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNull,
      );
    },
  );

  testWidgets('canceling save shows no error and no saved message', (
    tester,
  ) async {
    await pumpStep(tester, saveBytes: (_, _) async => null);

    await tester.tap(find.byKey(const ValueKey('recovery_phrase_save')));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('recovery_phrase_saved')), findsNothing);
    expect(
      find.byKey(const ValueKey('recovery_phrase_save_error')),
      findsNothing,
    );
    expect(find.text(samplePhrase), findsOneWidget);
  });

  testWidgets('web download does not claim the file was saved', (tester) async {
    var calls = 0;
    await pumpStep(
      tester,
      isWeb: true,
      saveBytes: (_, fileName) async {
        calls++;
        return fileName;
      },
    );

    await tester.tap(find.byKey(const ValueKey('recovery_phrase_save')));
    await tester.pumpAndSettle();

    expect(calls, 1);
    expect(find.byKey(const ValueKey('recovery_phrase_saved')), findsNothing);
    expect(find.text(recoveryPhraseSavedMessage), findsNothing);
    expect(
      find.byKey(const ValueKey('recovery_phrase_save_error')),
      findsNothing,
    );
  });

  testWidgets(
    'failed save shows Errors.message without leaking the phrase and keeps words on screen',
    (tester) async {
      const failure = FileSystemException('disk full');
      await pumpStep(tester, saveBytes: (_, _) async => throw failure);

      await tester.tap(find.byKey(const ValueKey('recovery_phrase_save')));
      await tester.pumpAndSettle();

      final expected = Errors.message(failure, 'save the recovery phrase');
      expect(
        find.byKey(const ValueKey('recovery_phrase_save_error')),
        findsOneWidget,
      );
      expect(find.text(expected), findsOneWidget);
      expect(expected, isNot(contains(samplePhrase)));
      expect(find.byKey(const ValueKey('recovery_phrase_saved')), findsNothing);
      expect(find.text(samplePhrase), findsOneWidget);
    },
  );

  for (final size in const [Size(360, 640), Size(1280, 800)]) {
    testWidgets('lays out cleanly at $size', (tester) async {
      await pumpStep(tester, size: size);
      expect(tester.takeException(), isNull);
    });
  }
}
