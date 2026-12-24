import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/models/offsite_backup.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/offsite_backup_key.dart';
import 'package:quark/widgets/storage_devices/offsite_backup_setup_dialog.dart';

/// #5387: setting up the off-site copy: the bucket, the Backup Recovery Key
/// written down and checked, then the login password.
void main() {
  const words = [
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
    'acoustic',
    'abandon',
  ];
  const saved = OffsiteBackupStatus(
    configured: true,
    state: OffsiteCopyState.current,
    provider: 's3',
    endpoint: 'https://s3.example.com',
    bucket: 'family',
    schedule: 'overnight',
    speed: 'faster',
    hasRecoveryKey: true,
  );

  late List<({OffsiteBackupSettings settings, String password})> saves;
  Object? refuse;

  Future<List<bool?>> open(
    WidgetTester tester, {
    OffsiteBackupStatus? status,
  }) async {
    tester.view.physicalSize = const Size(800, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final popped = <bool?>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async => popped.add(
              await showDialog<bool>(
                context: context,
                builder: (_) => OffsiteBackupSetupDialog(
                  status: status,
                  generateKey: () => words,
                  save: (settings, {required password}) async {
                    saves.add((settings: settings, password: password));
                    if (refuse case final error?) throw error;
                  },
                ),
              ),
            ),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    return popped;
  }

  Future<void> tapKey(WidgetTester tester, String key) async {
    final finder = find.byKey(ValueKey(key));
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  Future<void> type(WidgetTester tester, String key, String text) async {
    await tester.enterText(find.byKey(ValueKey(key)), text);
    await tester.pump();
  }

  Future<void> fillForm(WidgetTester tester) async {
    await type(tester, 'offsite_setup_endpoint', 's3.example.com');
    await type(tester, 'offsite_setup_bucket', 'family');
    await type(tester, 'offsite_setup_key_id', 'id');
    await type(tester, 'offsite_setup_key', 'secret');
    await tapKey(tester, 'offsite_setup_submit');
  }

  /// The word numbers the dialog asks back, read from its check fields.
  List<int> asked(WidgetTester tester) => [
    for (var n = 1; n <= words.length; n++)
      if (find
          .byKey(ValueKey('backup_recovery_key_check_$n'))
          .evaluate()
          .isNotEmpty)
        n,
  ];

  setUp(() {
    saves = [];
    refuse = null;
  });

  testWidgets('a first setup shows the key, checks it, then saves', (
    tester,
  ) async {
    final popped = await open(tester);
    await fillForm(tester);

    expect(find.text('1. able'), findsOneWidget);
    expect(find.text('16. abandon'), findsOneWidget);
    await tapKey(tester, 'backup_recovery_key_continue');
    expect(find.text('1. able'), findsNothing);

    final numbers = asked(tester);
    expect(numbers, hasLength(offsiteBackupKeyChecks));
    for (final n in numbers) {
      await type(tester, 'backup_recovery_key_check_$n', words[n - 1]);
    }
    await tapKey(tester, 'backup_recovery_key_confirm');

    await type(tester, 'offsite_setup_password', 'hunter2');
    await tapKey(tester, 'offsite_setup_save');

    expect(popped, [true]);
    expect(saves, hasLength(1));
    expect(saves.single.password, 'hunter2');
    expect(saves.single.settings.provider, 'backblaze-b2');
    expect(saves.single.settings.bucket, 'family');
    expect(saves.single.settings.accessKeyId, 'id');
    expect(saves.single.settings.secretAccessKey, 'secret');
    expect(saves.single.settings.recoveryKey, words.join(' '));
  });

  testWidgets('a wrong word does not get past the check', (tester) async {
    await open(tester);
    await fillForm(tester);
    await tapKey(tester, 'backup_recovery_key_continue');

    final numbers = asked(tester);
    await type(tester, 'backup_recovery_key_check_${numbers.first}', 'wrong');
    await tapKey(tester, 'backup_recovery_key_confirm');

    expect(
      find.text(
        'Word ${numbers.first} does not match. Check your paper and try '
        'again.',
      ),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('offsite_setup_password')), findsNothing);
    expect(saves, isEmpty);
  });

  testWidgets('changing the schedule of a saved bucket asks for no new key', (
    tester,
  ) async {
    final popped = await open(tester, status: saved);

    await tapKey(tester, 'offsite_setup_schedule_weekly');
    await tapKey(tester, 'offsite_setup_submit');
    expect(
      find.byKey(const ValueKey('backup_recovery_key_continue')),
      findsNothing,
    );

    await type(tester, 'offsite_setup_password', 'hunter2');
    await tapKey(tester, 'offsite_setup_save');

    expect(popped, [true]);
    expect(saves.single.settings.schedule, 'weekly');
    expect(saves.single.settings.recoveryKey, isEmpty);
    expect(saves.single.settings.accessKeyId, isEmpty);
  });

  testWidgets(
    'a refusal is shown in the Quark\'s words and Back keeps the form',
    (tester) async {
      final popped = await open(tester, status: saved);
      refuse = const MessageException(
        'Your storage provider did not accept those keys.',
      );

      await type(tester, 'offsite_setup_key_id', 'id');
      await type(tester, 'offsite_setup_key', 'secret');
      await tapKey(tester, 'offsite_setup_submit');
      await type(tester, 'offsite_setup_password', 'hunter2');
      await tapKey(tester, 'offsite_setup_save');

      expect(popped, isEmpty);
      expect(
        find.text('Your storage provider did not accept those keys.'),
        findsOneWidget,
      );

      await tapKey(tester, 'offsite_setup_back');
      final keyId = tester.widget<TextField>(
        find.byKey(const ValueKey('offsite_setup_key_id')),
      );
      expect(keyId.controller?.text, 'id');
    },
  );

  testWidgets('Cancel closes without saving', (tester) async {
    final popped = await open(tester);

    await tapKey(tester, 'offsite_setup_cancel');

    expect(popped, [null]);
    expect(saves, isEmpty);
  });
}
