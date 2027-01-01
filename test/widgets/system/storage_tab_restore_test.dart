import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/restore_chat_controller.dart';
import 'package:quark/controllers/restore_library_controller.dart';
import 'package:quark/controllers/restore_vault_controller.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/storage_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/widgets/system/storage_tab.dart';

import '../../support/app_settings.dart';
import '../../support/fake_quark_http.dart';
import '../../support/pump.dart';

const _missingAccount =
    'the backup has a vault for an account this Quark does not have; add an '
    'account with the same username, letter for letter, and restore again '
    '(carol, dave)';

const _keyExists =
    'an account the backup has a vault for already has a vault on this Quark, '
    'and a restore never replaces one; that account can delete its empty '
    'vault, then restore again (carol)';

Future<void> _pumpStorageTab(WidgetTester tester, StorageTab tab) => pumpApp(
  tester,
  tab,
  size: const Size(1280, 800),
  brightness: Brightness.light,
  scaffold: true,
  settle: true,
);

Future<void> _confirmRestore(
  WidgetTester tester, {
  required String buttonKey,
  required String passwordKey,
  required String confirmKey,
  required String password,
}) async {
  await tester.tap(find.byKey(ValueKey(buttonKey)));
  await tester.pumpAndSettle();
  await tester.enterText(find.byKey(ValueKey(passwordKey)), password);
  await tester.pump();
  await tester.tap(find.byKey(ValueKey(confirmKey)));
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final calls = <(String, String)>[];

  useFakeQuark();

  setUp(() async {
    calls.clear();
    await useTestAppSettings(
      hosts: [HostEntry(name: 'Home', hostAddress: 'http://quark.local')],
    );
    AppSettings.instance.isAdmin.value = true;
    StorageService.invalidateDeviceCache();
    answerRoutes({
      '$apiBasePath/storage/devices/status': (_) => http.Response(
        '{"devices":[{"name":"Backups","usbInfo":{"serial":"USB2"},'
        '"mountPoint":"/mnt/backups","role":"snapshot-backup",'
        '"isEnabled":true}]}',
        200,
      ),
    }, fallback: (_) => http.Response('{"error":""}', 404));
  });

  tearDown(() => AppSettings.instance.isAdmin.value = false);

  // An admin restores the chat from the snapshot-backup drive (#2428). The
  // Quark is a fake on the controller, so the test never derives a password.
  group('restore chat', () {
    RestoreChatController controller({
      Object? error,
      ChatRestoreResult? result,
    }) {
      final restore = RestoreChatController(
        restoreChat:
            ({
              required String deviceSerial,
              required String password,
              String? run,
            }) async {
              calls.add((deviceSerial, password));
              if (error != null) throw error;
              return result ??
                  const ChatRestoreResult(
                    channels: 3,
                    messages: 12,
                    unmatchedUsers: ['carol'],
                  );
            },
      );
      addTearDown(restore.dispose);
      return restore;
    }

    Future<void> pumpTab(WidgetTester tester, RestoreChatController restore) =>
        _pumpStorageTab(tester, StorageTab(restoreChat: restore));

    Future<void> confirm(WidgetTester tester, String password) =>
        _confirmRestore(
          tester,
          buttonKey: 'device_card_restore_chat_USB2',
          passwordKey: 'restore_chat_password',
          confirmKey: 'restore_chat_confirm',
          password: password,
        );

    testWidgets('an admin sees Restore chat and a non-admin does not', (
      tester,
    ) async {
      await pumpTab(tester, controller());
      expect(find.text('Restore chat'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('device_card_restore_chat_USB2')),
        findsOneWidget,
      );

      AppSettings.instance.isAdmin.value = false;
      await tester.pumpAndSettle();
      expect(find.text('Restore chat'), findsNothing);
    });

    testWidgets(
      'the dialog says it replaces an empty chat and to create the accounts '
      'first, and Cancel sends nothing',
      (tester) async {
        await pumpTab(tester, controller());
        await tester.tap(
          find.byKey(const ValueKey('device_card_restore_chat_USB2')),
        );
        await tester.pumpAndSettle();

        expect(find.text('Restore chat from this drive'), findsOneWidget);
        expect(
          find.text(
            'The restore replaces an empty chat. If chat already has messages '
            'or channels, it is refused and nothing changes.',
          ),
          findsOneWidget,
        );
        expect(
          find.text(
            'It only goes back onto the accounts the backup was taken from. If an '
            'account was renamed or made again in a different order since, or is '
            'still waiting for approval, it is refused and nothing changes. '
            'The same goes for a group a channel is shared with. '
            'An account made again in the same order, with the same username, is '
            'taken as the same account.',
          ),
          findsOneWidget,
        );

        await tester.tap(find.byKey(const ValueKey('restore_chat_cancel')));
        await tester.pumpAndSettle();

        expect(calls, isEmpty);
        expect(find.text('Restore chat from this drive'), findsNothing);
      },
    );

    testWidgets('confirm restores that drive with the typed password', (
      tester,
    ) async {
      await pumpTab(tester, controller());

      await confirm(tester, 'secret');

      expect(calls, [('USB2', 'secret')]);
    });

    testWidgets('a successful restore shows the counts and unmatched names', (
      tester,
    ) async {
      await pumpTab(tester, controller());

      await confirm(tester, 'secret');

      expect(
        find.text(
          'Restored 3 channels and 12 messages. No account here matched these '
          'usernames, so their messages show no author: carol.',
        ),
        findsOneWidget,
      );
    });

    for (final (name, error, shown) in <(String, Object, String)>[
      (
        'a chat that is not empty',
        const MessageException('chat already has channels or messages'),
        'Chat already has channels or messages.',
      ),
      ('a drive with no backups', const ApiException(404), Errors.noBackupsYet),
    ]) {
      testWidgets('$name shows the message', (tester) async {
        await pumpTab(tester, controller(error: error));

        await confirm(tester, 'secret');

        expect(find.text(shown), findsOneWidget);
      });
    }
  });

  // An admin restores albums and favorites from the snapshot-backup drive
  // (#4214). The Quark is a fake on the controller, so the test never derives a password.
  group('restore library', () {
    RestoreLibraryController controller({
      Object? error,
      LibraryRestoreResult? result,
    }) {
      final restore = RestoreLibraryController(
        restoreLibrary:
            ({
              required String deviceSerial,
              required String password,
              String? run,
            }) async {
              calls.add((deviceSerial, password));
              if (error != null) throw error;
              return result ??
                  const LibraryRestoreResult(
                    albums: 3,
                    favorites: 12,
                    unattachedDriveItems: 2,
                    unmatchedUsers: ['carol'],
                  );
            },
      );
      addTearDown(restore.dispose);
      return restore;
    }

    Future<void> pumpTab(
      WidgetTester tester,
      RestoreLibraryController restore,
    ) => _pumpStorageTab(tester, StorageTab(restoreLibrary: restore));

    Future<void> confirm(WidgetTester tester, String password) =>
        _confirmRestore(
          tester,
          buttonKey: 'device_card_restore_library_USB2',
          passwordKey: 'restore_library_password',
          confirmKey: 'restore_library_confirm',
          password: password,
        );

    testWidgets(
      'an admin sees Restore albums and favorites and a non-admin does not',
      (tester) async {
        await pumpTab(tester, controller());
        expect(find.text('Restore albums and favorites'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('device_card_restore_library_USB2')),
          findsOneWidget,
        );

        AppSettings.instance.isAdmin.value = false;
        await tester.pumpAndSettle();
        expect(find.text('Restore albums and favorites'), findsNothing);
      },
    );

    testWidgets(
      'the dialog says it is refused once anyone has albums and to create the '
      'accounts first, and Cancel sends nothing',
      (tester) async {
        await pumpTab(tester, controller());
        await tester.tap(
          find.byKey(const ValueKey('device_card_restore_library_USB2')),
        );
        await tester.pumpAndSettle();

        expect(
          find.text('Restore albums and favorites from this drive'),
          findsOneWidget,
        );
        expect(
          find.text(
            "This brings back everyone's albums, favorites and personal "
            'settings. If anyone already has albums or favorites, it is '
            'refused and nothing changes.',
          ),
          findsOneWidget,
        );
        expect(
          find.text(
            'It only goes back onto the accounts the backup was taken from. If an '
            'account was renamed or made again in a different order since, or is '
            'still waiting for approval, it is refused and nothing changes. '
            'An account made again in the same order, with the same username, is '
            'taken as the same account.',
          ),
          findsOneWidget,
        );

        await tester.tap(find.byKey(const ValueKey('restore_library_cancel')));
        await tester.pumpAndSettle();

        expect(calls, isEmpty);
        expect(
          find.text('Restore albums and favorites from this drive'),
          findsNothing,
        );
      },
    );

    testWidgets('confirm restores that drive with the typed password', (
      tester,
    ) async {
      await pumpTab(tester, controller());

      await confirm(tester, 'secret');

      expect(calls, [('USB2', 'secret')]);
    });

    testWidgets('a successful restore shows the counts and unmatched names', (
      tester,
    ) async {
      await pumpTab(tester, controller());

      await confirm(tester, 'secret');

      expect(
        find.text(
          'Restored 3 albums and 12 favorites. 2 photos are on a drive that is '
          'not plugged in, and show again once it is. No account here matched '
          'these usernames, so their albums and favorites were left out: carol.',
        ),
        findsOneWidget,
      );
    });

    for (final (name, error, shown) in <(String, Object, String)>[
      (
        'a library that is not empty',
        const MessageException('an account already has albums or favorites'),
        'An account already has albums or favorites.',
      ),
      ('a drive with no backups', const ApiException(404), Errors.noBackupsYet),
    ]) {
      testWidgets('$name shows the message', (tester) async {
        await pumpTab(tester, controller(error: error));

        await confirm(tester, 'secret');

        expect(find.text(shown), findsOneWidget);
      });
    }
  });

  // An admin restores vaults from the snapshot-backup drive. The Quark is a
  // fake on the controller, so the test never derives a password.
  group('restore vault', () {
    RestoreVaultController controller({
      Object? error,
      VaultRestoreResult? result,
    }) {
      final restore = RestoreVaultController(
        restoreVault:
            ({
              required String deviceSerial,
              required String password,
              String? run,
            }) async {
              calls.add((deviceSerial, password));
              if (error != null) throw error;
              return result ??
                  const VaultRestoreResult(
                    accounts: 2,
                    items: 5,
                    backupPasswordAccounts: ['alice', 'bob'],
                  );
            },
      );
      addTearDown(restore.dispose);
      return restore;
    }

    Future<void> pumpTab(WidgetTester tester, RestoreVaultController restore) =>
        _pumpStorageTab(tester, StorageTab(restoreVault: restore));

    Future<void> confirm(WidgetTester tester, String password) =>
        _confirmRestore(
          tester,
          buttonKey: 'device_card_restore_USB2',
          passwordKey: 'restore_vault_password',
          confirmKey: 'restore_vault_confirm',
          password: password,
        );

    testWidgets('an admin sees Restore vaults and a non-admin does not', (
      tester,
    ) async {
      await pumpTab(tester, controller());
      expect(find.text('Restore vaults'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('device_card_restore_USB2')),
        findsOneWidget,
      );

      AppSettings.instance.isAdmin.value = false;
      await tester.pumpAndSettle();
      expect(find.text('Restore vaults'), findsNothing);
    });

    testWidgets(
      'the dialog states the three warnings, and Cancel sends nothing',
      (tester) async {
        await pumpTab(tester, controller());
        await tester.tap(
          find.byKey(const ValueKey('device_card_restore_USB2')),
        );
        await tester.pumpAndSettle();

        expect(find.text('Restore vaults from this drive'), findsOneWidget);
        expect(
          find.text(
            'Each vault goes to the account with exactly the same username. '
            'Carol is not carol.',
          ),
          findsOneWidget,
        );
        expect(
          find.text(
            'Every vault in the backup must have its account here first, or '
            'nothing is restored.',
          ),
          findsOneWidget,
        );
        expect(
          find.text(
            'After a move to new hardware, each person unlocks their vault '
            'with the Quark password they had when the backup was taken.',
          ),
          findsOneWidget,
        );

        await tester.tap(find.byKey(const ValueKey('restore_vault_cancel')));
        await tester.pumpAndSettle();

        expect(calls, isEmpty);
        expect(find.text('Restore vaults from this drive'), findsNothing);
      },
    );

    testWidgets('confirm restores that drive with the typed password', (
      tester,
    ) async {
      await pumpTab(tester, controller());

      await confirm(tester, 'secret');

      expect(calls, [('USB2', 'secret')]);
    });

    testWidgets('a successful restore shows the summary', (tester) async {
      await pumpTab(tester, controller());

      await confirm(tester, 'secret');

      expect(
        find.text(
          'Restored 2 vaults and 5 entries. alice and bob unlock with the '
          'Quark password they had when the backup was taken.',
        ),
        findsOneWidget,
      );
    });

    for (final (name, error, shown) in <(String, Object, String)>[
      (
        'items already stored',
        const MessageException('a vault already has items'),
        'A vault already has items.',
      ),
      (
        'a missing account',
        const MessageException(_missingAccount),
        'The backup has a vault for an account this Quark does not have; add '
            'an account with the same username, letter for letter, and restore '
            'again (carol, dave).',
      ),
      (
        'a vault key that already exists',
        const MessageException(_keyExists),
        'An account the backup has a vault for already has a vault on this '
            'Quark, and a restore never replaces one; that account can delete '
            'its empty vault, then restore again (carol).',
      ),
      ('a drive with no backups', const ApiException(404), Errors.noBackupsYet),
      (
        'no vault backup',
        const MessageException('the drive holds no vault backup'),
        'The drive holds no vault backup.',
      ),
    ]) {
      testWidgets('$name shows the message', (tester) async {
        await pumpTab(tester, controller(error: error));

        await confirm(tester, 'secret');

        expect(find.text(shown), findsOneWidget);
      });
    }
  });
}
