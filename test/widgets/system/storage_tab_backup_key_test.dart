import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/auth_service.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/services/chat_crypto.dart';
import 'package:quark/services/storage_service.dart';
import 'package:quark/widgets/system/storage_tab.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../../support/app_settings.dart';
import '../../support/auth_salt.dart';
import '../../support/fake_quark_http.dart';
import '../../support/pump.dart';

/// Post-first-backup Backup Key confirmation prompt and Storage protection
/// card reminder (#6086).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  useFakeQuark();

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

  setUpAll(() async {
    await ChatCrypto.load();
  });

  setUp(() async {
    await useTestAppSettings(
      hosts: [HostEntry(name: 'Home', hostAddress: 'http://quark.local')],
      username: 'admin',
    );
    StorageService.invalidateDeviceCache();
  });

  tearDown(() {
    AppSettings.instance.isAdmin.value = false;
    authHttpClientFactory = () => sharedHttpClient;
  });

  testWidgets(
    'prompts an admin with an unconfirmed Backup Key, allows Not now, and clears after confirmation',
    (tester) async {
      AppSettings.instance.isAdmin.value = true;
      var confirmed = false;
      var confirmCalls = 0;

      resetSharedHttpClient();
      sharedHttpClientFactory = () => AuthSaltClient(
        MockClient((request) async {
          switch ((request.method, request.url.path)) {
            case ('GET', '$apiBasePath/storage/devices/status'):
              return http.Response(
                jsonEncode({
                  'devices': [
                    {
                      'name': 'Built-in storage',
                      'isInternal': true,
                      'mountPoint': '/',
                      'role': 'default-storage',
                      'isEnabled': true,
                    },
                    {
                      'name': 'Backup A',
                      'usbInfo': {'serial': 'USB2'},
                      'mountPoint': '/mnt/backups',
                      'role': 'snapshot-backup',
                      'isEnabled': true,
                    },
                  ],
                }),
                200,
              );
            case ('GET', '$apiBasePath/storage/protection'):
              return http.Response(
                jsonEncode({
                  'level': 'basic',
                  'sentence': 'Every drive has a copy on one backup drive.',
                  'nextStep': 'assign-backup-role',
                  'backupKeyConfirmed': confirmed,
                  'backupKeyNeedsConfirmation': !confirmed,
                  'dataDrives': <Object?>[],
                  'backupDrives': [
                    {
                      'serial': 'USB2',
                      'name': 'Backup A',
                      'state': 'current',
                      'holds': <Object?>[],
                      'newestCopy': '2026-11-02T12:00:00Z',
                    },
                  ],
                }),
                200,
              );
            case ('GET', '$apiBasePath/storage/drive-restore'):
              return http.Response(
                jsonEncode({'restored': false, 'leftOut': <String>[]}),
                200,
              );
            case ('POST', '$apiBasePath/storage/backup-key'):
              return http.Response(jsonEncode({'words': words}), 200);
            case ('POST', '$apiBasePath/storage/backup-key/confirm'):
              confirmCalls++;
              confirmed = true;
              return http.Response(
                jsonEncode({
                  'confirmed': true,
                  'confirmedAt': '2026-11-02T12:05:00Z',
                }),
                200,
              );
          }
          return http.Response(jsonEncode({'error': ''}), 404);
        }),
      );

      await pumpApp(
        tester,
        const StorageTab(),
        size: const Size(1280, 800),
        brightness: Brightness.light,
        scaffold: true,
        settle: true,
      );

      // The post-first-backup confirmation prompt opens automatically.
      expect(find.byType(DriveRestoreKeyReveal), findsOneWidget);
      expect(find.text('Write down your Backup Key'), findsOneWidget);
      expect(
        find.textContaining(
          'If this Quark is ever lost, these words bring everything back on a new one.',
        ),
        findsOneWidget,
      );

      // Not now dismisses the prompt while keeping the Storage protection card line.
      await tester.tap(
        find.byKey(const ValueKey('drive_restore_reveal_close')),
      );
      await tester.pumpAndSettle();
      expect(find.byType(DriveRestoreKeyReveal), findsNothing);
      expect(
        find.byKey(const ValueKey('data_protection_backup_key_notice')),
        findsOneWidget,
      );

      // Tapping the protection card button reopens the prompt.
      await tester.tap(
        find.byKey(const ValueKey('data_protection_confirm_backup_key')),
      );
      await tester.pumpAndSettle();
      expect(find.byType(DriveRestoreKeyReveal), findsOneWidget);

      // Enter password -> see 16 words -> I wrote it down -> type the 3 asked words.
      await tester.enterText(
        find.byKey(const ValueKey('drive_restore_reveal_password')),
        'pw',
      );
      await tester.pump();
      await tester.tap(
        find.byKey(const ValueKey('drive_restore_reveal_submit')),
      );
      await pumpWhileDeriving(tester);
      await tester.pumpAndSettle();

      expect(find.text('1. abandon'), findsOneWidget);
      await tester.tap(
        find.byKey(const ValueKey('drive_restore_reveal_continue')),
      );
      await tester.pumpAndSettle();

      // Fill each requested check field with its exact word from [words].
      for (var n = 1; n <= words.length; n++) {
        final field = find.byKey(ValueKey('drive_restore_reveal_check_$n'));
        if (field.evaluate().isNotEmpty) {
          await tester.enterText(field, words[n - 1]);
        }
      }
      await tester.tap(
        find.byKey(const ValueKey('drive_restore_reveal_confirm')),
      );
      await tester.pumpAndSettle();

      expect(confirmCalls, 1);
      expect(find.byType(DriveRestoreKeyReveal), findsNothing);
      expect(
        find.byKey(const ValueKey('data_protection_backup_key_notice')),
        findsNothing,
      );
    },
  );

  testWidgets('non-admin sees no Backup Key prompt or protection card line', (
    tester,
  ) async {
    AppSettings.instance.isAdmin.value = false;
    answerWith((request) {
      switch (request.url.path) {
        case '$apiBasePath/storage/devices/status':
          return http.Response(
            jsonEncode({
              'devices': [
                {
                  'name': 'Built-in storage',
                  'isInternal': true,
                  'mountPoint': '/',
                  'role': 'default-storage',
                  'isEnabled': true,
                },
              ],
            }),
            200,
          );
        case '$apiBasePath/storage/protection':
          return http.Response(
            jsonEncode({
              'level': 'basic',
              'sentence': 'Every drive has a copy on one backup drive.',
              'nextStep': 'assign-backup-role',
              'backupKeyConfirmed': false,
              'backupKeyNeedsConfirmation': true,
              'dataDrives': <Object?>[],
              'backupDrives': <Object?>[],
            }),
            200,
          );
        case '$apiBasePath/storage/drive-restore':
          return http.Response(
            jsonEncode({'restored': false, 'leftOut': <String>[]}),
            200,
          );
      }
      return http.Response(jsonEncode({'error': ''}), 404);
    });

    await pumpApp(
      tester,
      const StorageTab(),
      size: const Size(1280, 800),
      brightness: Brightness.light,
      scaffold: true,
      settle: true,
    );

    expect(find.byType(DriveRestoreKeyReveal), findsNothing);
    expect(
      find.byKey(const ValueKey('data_protection_backup_key_notice')),
      findsNothing,
    );
  });
}
