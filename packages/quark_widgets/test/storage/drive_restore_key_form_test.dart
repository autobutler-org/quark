import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// The form reports what is typed, shows the caller's count and typo hints,
/// and only continues when the caller says the key is whole.
void main() {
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
}
