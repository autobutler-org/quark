import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

void main() {
  /// The form reports what is typed, shows the caller's count and typo hints,
  /// and only continues when the caller says the key is whole.
  group('DriveRestoreKeyForm', () {
    Widget form({
      int wordsEntered = 0,
      List<String> unknownWords = const [],
      String? error,
      bool isChecking = false,
      List<BackupRunItem> earlierBackups = const [],
      ValueChanged<String>? onChanged,
      VoidCallback? onSubmit,
      VoidCallback? onCancel,
      ValueChanged<String>? onTryEarlier,
    }) => SingleChildScrollView(
      child: DriveRestoreKeyForm(
        driveName: 'Backup A',
        wordsEntered: wordsEntered,
        unknownWords: unknownWords,
        error: error,
        isChecking: isChecking,
        earlierBackups: earlierBackups,
        onChanged: onChanged ?? (_) {},
        onSubmit: onSubmit,
        onCancel: onCancel ?? () {},
        onTryEarlier: onTryEarlier,
      ),
    );

    testBothViewports('shows the count, the typos and the refusal', (
      tester,
      size,
    ) async {
      await pumpAt(
        tester,
        form(
          wordsEntered: 3,
          unknownWords: const ['zzzz'],
          error: 'Those words do not open this drive.',
          earlierBackups: const [
            BackupRunItem(id: '2026-11-01 09.00', time: 'Nov 1, 09.00'),
          ],
        ),
        size: size,
      );

      expect(find.text('3 of 16 words'), findsOneWidget);
      expect(find.textContaining('"zzzz" is not one of the words'), findsOne);
      expect(find.text('Those words do not open this drive.'), findsOneWidget);
      expect(find.text('Try the backup from Nov 1, 09.00'), findsOneWidget);
      expect(find.text('Set up as a brand-new Quark instead'), findsOneWidget);
      expect(tester.takeException(), isNull);
      expectNoClippedText(tester);
    });

    testWidgets('typing calls out, and an incomplete key cannot continue', (
      tester,
    ) async {
      final typed = <String>[];
      await pumpAt(tester, form(onChanged: typed.add));

      await tester.enterText(
        find.byKey(const ValueKey('drive_restore_key_field')),
        'abandon ability',
      );
      expect(typed, ['abandon ability']);
      final submit = tester.widget<FilledButton>(
        find.byKey(const ValueKey('drive_restore_key_submit')),
      );
      expect(submit.onPressed, isNull);
    });

    testWidgets('a whole key continues, cancels and tries an earlier backup', (
      tester,
    ) async {
      final events = <String>[];
      await pumpAt(
        tester,
        form(
          wordsEntered: 16,
          earlierBackups: const [BackupRunItem(id: 'run-1', time: 'Nov 1')],
          onSubmit: () => events.add('submit'),
          onCancel: () => events.add('cancel'),
          onTryEarlier: (id) => events.add('earlier $id'),
        ),
      );

      await tester.tap(find.byKey(const ValueKey('drive_restore_key_submit')));
      await tester.tap(
        find.byKey(const ValueKey('drive_restore_key_earlier_run-1')),
      );
      await tester.tap(find.byKey(const ValueKey('drive_restore_key_cancel')));
      expect(events, ['submit', 'earlier run-1', 'cancel']);
    });

    testWidgets('checking disables the form and says to wait', (tester) async {
      await pumpAt(
        tester,
        form(
          wordsEntered: 16,
          isChecking: true,
          onSubmit: () => fail('a form that is checking does not submit'),
        ),
      );

      expect(find.byType(QuarkLoader), findsOneWidget);
      expect(find.textContaining('Checking the backup'), findsOneWidget);
      await tester.tap(
        find.byKey(const ValueKey('drive_restore_key_submit')),
        warnIfMissed: false,
      );
      final cancel = tester.widget<TextButton>(
        find.byKey(const ValueKey('drive_restore_key_cancel')),
      );
      expect(cancel.onPressed, isNull);
    });
  });

  /// The dialog asks for the password first and lists the words only once the
  /// caller has them.
  group('DriveRestoreKeyReveal', () {
    const words = [
      'abandon',
      'ability',
      'able',
      'about',
      'above',
      'absent',
      'absorb',
      'abstract',
      'absurd',
      'abuse',
      'access',
      'accident',
      'account',
      'accuse',
      'achieve',
      'acid',
    ];

    testWidgets('asks for the password and sends it out', (tester) async {
      final events = <String>[];
      await pumpAt(
        tester,
        DriveRestoreKeyReveal(
          error: 'That password is not right. Try again.',
          onSubmit: (password) => events.add('submit $password'),
          onClose: () => events.add('close'),
        ),
      );

      expect(find.text('That password is not right. Try again.'), findsOne);
      expect(
        find.byKey(const ValueKey('drive_restore_reveal_word_1')),
        findsNothing,
      );
      var submit = tester.widget<FilledButton>(
        find.byKey(const ValueKey('drive_restore_reveal_submit')),
      );
      expect(submit.onPressed, isNull);

      await tester.enterText(
        find.byKey(const ValueKey('drive_restore_reveal_password')),
        'hunter2',
      );
      await tester.pump();
      await tester.tap(
        find.byKey(const ValueKey('drive_restore_reveal_submit')),
      );
      await tester.tap(
        find.byKey(const ValueKey('drive_restore_reveal_close')),
      );
      expect(events, ['submit hunter2', 'close']);
    });

    testWidgets('working disables the form', (tester) async {
      await pumpAt(
        tester,
        DriveRestoreKeyReveal(
          isWorking: true,
          onSubmit: (_) => fail('a working dialog does not submit'),
          onClose: () => fail('a working dialog does not close'),
        ),
      );

      expect(find.byType(QuarkLoader), findsOneWidget);
      final close = tester.widget<TextButton>(
        find.byKey(const ValueKey('drive_restore_reveal_close')),
      );
      expect(close.onPressed, isNull);
    });

    testBothViewports('lists the words in order with no password field', (
      tester,
      size,
    ) async {
      var closed = 0;
      await pumpAt(
        tester,
        DriveRestoreKeyReveal(
          words: words,
          onSubmit: (_) {},
          onClose: () => closed++,
        ),
        size: size,
      );

      expect(find.text('1. abandon'), findsOneWidget);
      expect(find.text('16. acid'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('drive_restore_reveal_password')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('drive_restore_reveal_submit')),
        findsNothing,
      );
      expect(find.text('Done'), findsOneWidget);
      expect(tester.takeException(), isNull);
      expectNoClippedText(tester);

      await tester.tap(
        find.byKey(const ValueKey('drive_restore_reveal_close')),
      );
      expect(closed, 1);
    });

    testBothViewports(
      'confirmation mode shows purpose sentence, words, and sampled-word check',
      (tester, size) async {
        final events = <String>[];
        // Step 1: password prompt with purpose sentence and Not now.
        await pumpAt(
          tester,
          DriveRestoreKeyReveal(
            requireConfirmation: true,
            onSubmit: (p) => events.add('submit $p'),
            onClose: () => events.add('not-now'),
          ),
          size: size,
        );

        expect(find.text('Write down your Backup Key'), findsOneWidget);
        expect(
          find.textContaining(
            'If this Quark is ever lost, these words bring everything back on a new one.',
          ),
          findsOneWidget,
        );
        expect(find.text('Not now'), findsOneWidget);
        expect(tester.takeException(), isNull);
        expectNoClippedText(tester);

        // Step 2: 16 words with I wrote it down + Not now.
        await pumpAt(
          tester,
          DriveRestoreKeyReveal(
            words: words,
            requireConfirmation: true,
            checkIndexes: const [2, 7, 13],
            onSubmit: (_) {},
            onContinueToCheck: () => events.add('continue'),
            onClose: () => events.add('not-now'),
          ),
          size: size,
        );

        expect(find.text('1. abandon'), findsOneWidget);
        expect(find.text('16. acid'), findsOneWidget);
        expect(find.text('I wrote it down'), findsOneWidget);
        expect(find.text('Not now'), findsOneWidget);
        await tester.tap(
          find.byKey(const ValueKey('drive_restore_reveal_continue')),
        );
        expect(events, ['continue']);
        expect(tester.takeException(), isNull);
        expectNoClippedText(tester);

        // Step 3: sampled-word check hides the 16 words and reports typed answers.
        List<String>? confirmedTyped;
        await pumpAt(
          tester,
          DriveRestoreKeyReveal(
            words: words,
            requireConfirmation: true,
            confirming: true,
            checkIndexes: const [2, 7, 13],
            checkError:
                'Word 3 does not match. Check your paper and try again.',
            onSubmit: (_) {},
            onBackToWords: () => events.add('back'),
            onConfirmWords: (typed) => confirmedTyped = typed,
            onClose: () => events.add('not-now'),
          ),
          size: size,
        );

        expect(
          find.byKey(const ValueKey('drive_restore_reveal_word_1')),
          findsNothing,
        );
        expect(find.text('Word 3'), findsOneWidget);
        expect(find.text('Word 8'), findsOneWidget);
        expect(find.text('Word 14'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('drive_restore_reveal_check_error')),
          findsOneWidget,
        );

        await tester.enterText(
          find.byKey(const ValueKey('drive_restore_reveal_check_3')),
          '  Able ',
        );
        await tester.enterText(
          find.byKey(const ValueKey('drive_restore_reveal_check_8')),
          'abstract',
        );
        await tester.enterText(
          find.byKey(const ValueKey('drive_restore_reveal_check_14')),
          'ACCUSE',
        );
        await tester.tap(
          find.byKey(const ValueKey('drive_restore_reveal_confirm')),
        );
        expect(confirmedTyped, ['able', 'abstract', 'accuse']);

        await tester.tap(
          find.byKey(const ValueKey('drive_restore_reveal_back')),
        );
        expect(events, ['continue', 'back']);
        expect(tester.takeException(), isNull);
        expectNoClippedText(tester);
      },
    );
  });
}
