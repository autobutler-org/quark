import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/invite_controller.dart';
import 'package:quark/models/user_invitation.dart';
import 'package:quark/pages/invite_page.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/phone_backup_config.dart';
import 'package:quark/utils/recovery_phrase_file.dart';

/// The mobile data question the invitation's photo backup step asks (#5565),
/// and saving the invitation recovery words to a file (#6078).
void main() {
  const code = 'abcdefghijklmnopqrstuvwxyz234567';
  const phrase = 'apple banana cedar';

  Future<InviteController> pumpInviteAtPhraseStep(
    WidgetTester tester, {
    required RecoveryPhraseByteSaver savePhraseBytes,
    bool isWeb = false,
  }) async {
    final uri = Uri.parse('/invite?c=$code');
    final backup = ChangeNotifier();
    final connection = ChangeNotifier();
    final controller = InviteController(
      uri: uri,
      // Web-style `/invite?c=...` links carry no host/cert parameters.
      isWeb: true,
      checkInvitation: (_) async => CheckedInvitation(
        username: 'grandma',
        quarkName: 'kitchen',
        expiresAt: DateTime.utc(2027),
      ),
      acceptInvitation:
          ({
            required String code,
            required String username,
            required String password,
          }) async => const AcceptedInvitation(
            sessionToken: 'tok',
            username: 'grandma',
            recoveryPhrase: phrase,
            apps: ['photos'],
            landingApp: 'photos',
          ),
      acceptSession: (_) async {},
      triggerRemoteAccess: () async {},
      supportsPhoneBackup: () => false,
      enablePhoneBackup: ({required pick, required askMobileData}) async {},
      phoneBackupListenable: backup,
      connectionListenable: connection,
      readBackupEnabled: () => false,
      readBackupRunning: () => false,
      readBackupAccessDenied: () => false,
      readBackupStatusText: () => null,
      readRemoteAccessReady: () => false,
    );
    final router = GoRouter(
      initialLocation: '/invite',
      routes: [
        GoRoute(
          path: '/invite',
          builder: (_, _) => InvitePage(
            uri: uri,
            controller: controller,
            savePhraseBytes: savePhraseBytes,
            isWeb: isWeb,
            now: () => DateTime(2027, 1, 5),
          ),
        ),
      ],
    );
    addTearDown(backup.dispose);
    addTearDown(connection.dispose);
    addTearDown(controller.dispose);
    addTearDown(router.dispose);

    await tester.pumpWidget(MaterialApp.router(routerConfig: router));
    await tester.pumpAndSettle();
    await controller.submitPassword('sunny morning 2026');
    await tester.pumpAndSettle();
    return controller;
  }

  testWidgets(
    'saves invitation recovery words as a file on native and confirms',
    (tester) async {
      final saved = <(String, String)>[];
      final controller = await pumpInviteAtPhraseStep(
        tester,
        savePhraseBytes: (Uint8List bytes, String fileName) async {
          saved.add((fileName, utf8.decode(bytes)));
          return '/tmp/$fileName';
        },
      );

      final save = find.byKey(const ValueKey('invite_phrase_save'));
      await tester.ensureVisible(save);
      await tester.tap(save);
      await tester.pumpAndSettle();

      expect(saved, hasLength(1));
      expect(saved.single.$1, 'quark-recovery-phrase-grandma.txt');
      expect(saved.single.$2, contains('Account: grandma'));
      expect(saved.single.$2, contains('Saved: 2027-01-05'));
      expect(saved.single.$2, contains(phrase));
      expect(
        find.byKey(const ValueKey('invite_phrase_save_status')),
        findsOneWidget,
      );
      expect(find.text(recoveryPhraseSavedMessage), findsOneWidget);
      expect(find.text(phrase), findsOneWidget);
      expect(controller.phraseAcknowledged, isFalse);
    },
  );

  testWidgets('canceling invitation phrase save shows nothing', (tester) async {
    await pumpInviteAtPhraseStep(tester, savePhraseBytes: (_, _) async => null);

    final save = find.byKey(const ValueKey('invite_phrase_save'));
    await tester.ensureVisible(save);
    await tester.tap(save);
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('invite_phrase_save_status')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('invite_phrase_save_error')),
      findsNothing,
    );
    expect(find.text(phrase), findsOneWidget);
  });

  testWidgets('web invitation phrase download does not claim saved', (
    tester,
  ) async {
    var calls = 0;
    await pumpInviteAtPhraseStep(
      tester,
      isWeb: true,
      savePhraseBytes: (_, fileName) async {
        calls++;
        return fileName;
      },
    );

    final save = find.byKey(const ValueKey('invite_phrase_save'));
    await tester.ensureVisible(save);
    await tester.tap(save);
    await tester.pumpAndSettle();

    expect(calls, 1);
    expect(
      find.byKey(const ValueKey('invite_phrase_save_status')),
      findsNothing,
    );
    expect(find.text(recoveryPhraseSavedMessage), findsNothing);
    expect(
      find.byKey(const ValueKey('invite_phrase_save_error')),
      findsNothing,
    );
  });

  testWidgets(
    'failed invitation phrase save shows Errors.message without leaking the phrase',
    (tester) async {
      const failure = FileSystemException('disk full');
      await pumpInviteAtPhraseStep(
        tester,
        savePhraseBytes: (_, _) async => throw failure,
      );

      final save = find.byKey(const ValueKey('invite_phrase_save'));
      await tester.ensureVisible(save);
      await tester.tap(save);
      await tester.pumpAndSettle();

      final expected = Errors.message(failure, 'save the recovery phrase');
      expect(
        find.byKey(const ValueKey('invite_phrase_save_error')),
        findsOneWidget,
      );
      expect(find.text(expected), findsOneWidget);
      expect(expected, isNot(contains(phrase)));
      expect(find.text(phrase), findsOneWidget);
    },
  );

  for (final (name, expected, act) in [
    (
      'Use mobile data',
      true,
      (WidgetTester tester) => tester.tap(
        find.byKey(const ValueKey('phone_backup_mobile_data_confirm')),
      ),
    ),
    (
      'Wi-Fi only',
      false,
      (WidgetTester tester) => tester.tap(
        find.byKey(const ValueKey('phone_backup_mobile_data_cancel')),
      ),
    ),
    (
      'a dismissal',
      false,
      (WidgetTester tester) => tester.tapAt(const Offset(4, 4)),
    ),
  ]) {
    testWidgets('turning on photo backup asks about mobile data: $name', (
      tester,
    ) async {
      final uri = Uri.parse('/invite?c=$code');
      final answers = <bool?>[];
      final backup = ChangeNotifier();
      final connection = ChangeNotifier();
      final controller = InviteController(
        uri: uri,
        isWeb: true,
        checkInvitation: (_) async => CheckedInvitation(
          username: 'grandma',
          quarkName: 'kitchen',
          expiresAt: DateTime.utc(2027),
        ),
        acceptInvitation:
            ({
              required String code,
              required String username,
              required String password,
            }) async => const AcceptedInvitation(
              sessionToken: 'tok',
              username: 'grandma',
              recoveryPhrase: 'apple banana cedar',
              apps: ['photos'],
              landingApp: 'photos',
            ),
        acceptSession: (_) async {},
        triggerRemoteAccess: () async {},
        supportsPhoneBackup: () => true,
        enablePhoneBackup: ({required pick, required askMobileData}) async =>
            answers.add(await askMobileData()),
        phoneBackupListenable: backup,
        connectionListenable: connection,
        readBackupEnabled: () => answers.isNotEmpty,
        readBackupRunning: () => false,
        readBackupAccessDenied: () => false,
        readBackupStatusText: () => null,
        readRemoteAccessReady: () => false,
      );
      final router = GoRouter(
        initialLocation: '/invite',
        routes: [
          GoRoute(
            path: '/invite',
            builder: (_, _) => InvitePage(uri: uri, controller: controller),
          ),
        ],
      );
      addTearDown(backup.dispose);
      addTearDown(connection.dispose);
      addTearDown(controller.dispose);
      addTearDown(router.dispose);

      await tester.pumpWidget(MaterialApp.router(routerConfig: router));
      await tester.pumpAndSettle();
      await controller.submitPassword('sunny morning 2026');
      controller.setPhraseAcknowledged(true);
      await controller.continueFromPhrase();
      await tester.pump(const Duration(seconds: 1));

      final enable = find.byKey(const ValueKey('invite_backup_enable'));
      await tester.ensureVisible(enable);
      await tester.tap(enable);
      await tester.pump(const Duration(seconds: 1));

      expect(find.text(PhoneBackupText.mobileDataTitle), findsOneWidget);
      expect(answers, isEmpty);

      await act(tester);
      await tester.pump(const Duration(seconds: 1));

      expect(answers, [expected]);
      expect(find.text(PhoneBackupText.mobileDataTitle), findsNothing);
    });
  }
}
