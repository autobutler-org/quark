import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:quark/controllers/restore_library_controller.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/services/storage_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/widgets/system/storage_tab.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/secure_storage.dart';
import '../../support/tap_target_guidelines.dart' show setViewport;

/// An admin restores albums and favorites from the snapshot-backup drive
/// (#4214). The Quark is a fake on the controller, so the test never derives a password.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final calls = <(String, String)>[];

  setUpAll(mockSecureStorage);

  setUp(() async {
    calls.clear();
    SharedPreferences.setMockInitialValues({
      'hosts': jsonEncode([
        {'name': 'Home', 'hostAddress': 'http://quark.local'},
      ]),
      'activeHostIndex': 0,
    });
    await AppSettings.instance.load();
    AppSettings.instance.isAdmin.value = true;
    StorageService.invalidateDeviceCache();
    resetSharedHttpClient();
    sharedHttpClientFactory = () => MockClient((request) async {
      if (request.url.path == '$apiBasePath/storage/devices/status') {
        return http.Response(
          jsonEncode({
            'devices': [
              {
                'name': 'Backups',
                'usbInfo': {'serial': 'USB2'},
                'mountPoint': '/mnt/backups',
                'role': 'snapshot-backup',
                'isEnabled': true,
              },
            ],
          }),
          200,
        );
      }
      return http.Response(jsonEncode({'error': ''}), 404);
    });
  });

  tearDown(() {
    AppSettings.instance.isAdmin.value = false;
    resetSharedHttpClient();
    sharedHttpClientFactory = buildLocalTrustHttpClient;
  });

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
  ) async {
    setViewport(tester, const Size(1280, 800));
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: StorageTab(restoreLibrary: restore)),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> confirm(WidgetTester tester, String password) async {
    await tester.tap(
      find.byKey(const ValueKey('device_card_restore_library_USB2')),
    );
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('restore_library_password')),
      password,
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('restore_library_confirm')));
    await tester.pumpAndSettle();
  }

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
          'This brings back everyone\'s albums, favorites and personal '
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
}
