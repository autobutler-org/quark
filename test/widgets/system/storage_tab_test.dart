import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/services/storage_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/widgets/storage_devices/backup_schedule_dialog.dart';
import 'package:quark/widgets/storage_devices/credentials_dialog.dart';
import 'package:quark/widgets/storage_devices/eject_drive_dialog.dart';
import 'package:quark/widgets/storage_devices/snapshot_backup_dialog.dart';
import 'package:quark/widgets/system/storage_tab.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/secure_storage.dart';
import '../../support/tap_target_guidelines.dart' show setViewport;

/// The Storage tab's dialogs: the credentials dialog owns its text
/// controllers, so closing it and letting it animate out never rebuilds a
/// field with a disposed controller (#3102), a snapshot backup asks for
/// no password at all (#3460), and Eject asks before it unmounts (#1664).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  /// The body of the last snapshot backup the tab started.
  Object? backupBody;

  /// The method and path of every unmount the tab sent.
  final ejectRequests = <String>[];

  /// The body of the last schedule the tab saved.
  Object? scheduleBody;

  /// The paths of every backup status the tab polled.
  final statusPolls = <String>[];

  /// Optional job id reported on the backup drive in the device list.
  String? activeJobId;

  /// HTTP status returned by snapshot-backup status polls.
  int statusCode = 404;

  /// Status string returned when [statusCode] is 200.
  String jobStatus = 'COPYING';

  setUpAll(mockSecureStorage);

  setUp(() async {
    backupBody = null;
    scheduleBody = null;
    statusPolls.clear();
    ejectRequests.clear();
    activeJobId = null;
    statusCode = 404;
    jobStatus = 'COPYING';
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
                'serial': 'USB2',
                'usbInfo': {'serial': 'USB2'},
                'mountPoint': '/mnt/backups',
                'role': 'snapshot-backup',
                'isEnabled': true,
                'activeBackupJobId': ?activeJobId,
              },
              {
                'name': 'Built-in storage',
                'isInternal': true,
                'mountPoint': '/',
                'role': 'unassigned',
                'isEnabled': true,
              },
              {
                'name': 'Photos',
                'usbInfo': {'serial': 'USB3'},
                'mountPoint': '/mnt/photos',
                'role': 'default-storage',
                'isEnabled': true,
              },
              {
                'name': 'Unplugged',
                'usbInfo': {'serial': 'USB4'},
                'mountPoint': '',
                'role': 'unassigned',
                'isEnabled': false,
              },
            ],
          }),
          200,
        );
      }
      if (request.url.path == '$apiBasePath/storage/devices/usb/USB2') {
        ejectRequests.add('${request.method} ${request.url.path}');
        return http.Response(jsonEncode({'message': 'ok'}), 200);
      }
      if (request.url.path == '$apiBasePath/storage/devices/snapshot-backup') {
        backupBody = jsonDecode(request.body);
        return http.Response(jsonEncode({'jobId': '7'}), 202);
      }
      if (request.url.path ==
          '$apiBasePath/storage/devices/snapshot-backup/schedule') {
        if (request.method == 'GET') {
          return http.Response(
            jsonEncode({
              'deviceSerial': request.url.queryParameters['deviceSerial'],
              'cadence': 'off',
              'sourceSerials': <String>[],
              'due': false,
              'waitingForDrive': false,
            }),
            200,
          );
        }
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        scheduleBody = body;
        // Due and attached, so the Quark started the backup.
        return http.Response(
          jsonEncode({...body, 'due': true, 'jobId': '8'}),
          200,
        );
      }
      if (request.url.path.startsWith(
        '$apiBasePath/storage/devices/snapshot-backup/status/',
      )) {
        statusPolls.add(request.url.path);
        return http.Response(
          jsonEncode({
            'id': request.url.pathSegments.last,
            'status': jobStatus,
            'progress': 0.42,
            'targetName': 'Backup A',
            'sourceNames': ['Built-in storage', 'Photos'],
            'currentSource': 'Built-in storage',
          }),
          statusCode,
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

  /// Pumps the tab and taps [button] on the drive's card.
  Future<void> openFromCard(WidgetTester tester, String button) async {
    setViewport(tester, const Size(1280, 800));
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: StorageTab())),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text(button).first);
    await tester.pumpAndSettle();
  }

  /// Taps [label] and pumps the dialog's exit animation frame by frame, which
  /// is where a field rebuilding with a disposed controller would throw.
  Future<void> closeWith(WidgetTester tester, String label) async {
    await tester.tap(find.text(label));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(tester.takeException(), isNull);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  }

  testWidgets('the credentials dialog closes without a disposed controller', (
    tester,
  ) async {
    await openFromCard(tester, 'Set Role');
    await tester.tap(find.text('Unassigned'));
    await tester.pumpAndSettle();
    expect(find.byType(CredentialsDialog), findsOneWidget);
    await tester.enterText(find.widgetWithText(TextField, 'Username'), 'grace');
    await tester.enterText(find.widgetWithText(TextField, 'Password'), 'pw');

    await closeWith(tester, 'Cancel');

    expect(find.byType(CredentialsDialog), findsNothing);
  });

  testWidgets('a snapshot backup asks for no password', (tester) async {
    await openFromCard(tester, 'Back up onto this drive');

    expect(find.byType(CredentialsDialog), findsNothing);
    expect(find.byType(SnapshotBackupDialog), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(SnapshotBackupDialog),
        matching: find.byType(TextField),
      ),
      findsNothing,
    );

    await closeWith(tester, 'Cancel');

    expect(find.byType(SnapshotBackupDialog), findsNothing);
    expect(backupBody, isNull);
  });

  testWidgets('the dialog names the data drives it copies onto the target', (
    tester,
  ) async {
    await openFromCard(tester, 'Back up onto this drive');

    expect(find.text('Choose the drives to copy onto Backups.'), findsOne);
    // The backup drive and an unplugged drive are not offered.
    expect(
      find.descendant(
        of: find.byType(SnapshotBackupDialog),
        matching: find.byType(CheckboxListTile),
      ),
      findsNWidgets(2),
    );
    expect(find.byKey(const ValueKey('backup_source_')), findsOne);
    expect(find.byKey(const ValueKey('backup_source_USB3')), findsOne);

    await closeWith(tester, 'Cancel');
  });

  testWidgets('Start Backup with every drive sends the target and nothing '
      'else', (tester) async {
    await openFromCard(tester, 'Back up onto this drive');

    await closeWith(tester, 'Start Backup');

    // No sourceSerials: a drive attached later is still copied (#3984).
    expect(backupBody, {'targetDeviceSerial': 'USB2'});
    // Unmounts the tab, which stops its status poll.
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Start Backup sends only the drives left checked', (
    tester,
  ) async {
    await openFromCard(tester, 'Back up onto this drive');
    await tester.tap(find.byKey(const ValueKey('backup_source_USB3')));
    await tester.pump();

    await closeWith(tester, 'Start Backup');

    expect(backupBody, {
      'targetDeviceSerial': 'USB2',
      'sourceSerials': [''],
    });
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Schedule saves the cadence and the drives left checked, and '
      'follows the backup it started', (tester) async {
    await openFromCard(tester, 'Schedule');
    expect(find.byType(BackupScheduleDialog), findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey('backup_schedule_cadence_weekly')),
    );
    await tester.tap(find.byKey(const ValueKey('backup_source_USB3')));
    await tester.pump();

    await closeWith(tester, 'Save');

    expect(scheduleBody, {
      'deviceSerial': 'USB2',
      'cadence': 'weekly',
      'sourceSerials': [''],
    });
    expect(find.text('Backs up weekly.'), findsOneWidget);
    await tester.pump(const Duration(seconds: 2));
    expect(statusPolls, contains(endsWith('/status/8')));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Eject asks first, then unmounts the drive', (tester) async {
    await openFromCard(tester, 'Eject');
    expect(find.byType(EjectDriveDialog), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('eject_dialog_confirm')));
    await tester.pumpAndSettle();

    expect(ejectRequests, ['DELETE $apiBasePath/storage/devices/usb/USB2']);
    expect(find.text('Backups is safe to unplug'), findsOneWidget);
  });

  testWidgets('canceling Eject sends nothing', (tester) async {
    await openFromCard(tester, 'Eject');

    await closeWith(tester, 'Cancel');

    expect(find.byType(EjectDriveDialog), findsNothing);
    expect(ejectRequests, isEmpty);
  });

  group('backup polling (#3084, #4037)', () {
    const pollEvery = Duration(seconds: 2);

    Future<void> poll(WidgetTester tester, int ticks) async {
      for (var i = 0; i < ticks; i++) {
        await tester.pump(pollEvery);
      }
    }

    Future<void> startBackup(WidgetTester tester) async {
      await openFromCard(tester, 'Back up onto this drive');
      await tester.tap(find.text('Start Backup'));
      await tester.pump();
    }

    testWidgets('a 404 stops the poll and drops the job', (tester) async {
      statusCode = 404;
      await startBackup(tester);
      await poll(tester, 1);
      final callsAt404 = statusPolls.length;
      expect(callsAt404, greaterThan(0), reason: 'the poll never started');

      await poll(tester, 5);

      expect(
        statusPolls.length,
        callsAt404,
        reason: 'polled again after a 404',
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('a 500 keeps the poll going', (tester) async {
      statusCode = 500;
      await startBackup(tester);
      await poll(tester, 1);
      final callsAt500 = statusPolls.length;
      expect(callsAt500, greaterThan(0), reason: 'the poll never started');

      await poll(tester, 4);

      expect(
        statusPolls.length,
        callsAt500 + 4,
        reason: 'the poll stopped on a 500',
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets(
      'a backup started elsewhere shows, holds the actions, and clears',
      (tester) async {
        activeJobId = 'job-1';
        statusCode = 200;
        setViewport(tester, const Size(1280, 800));
        await tester.pumpWidget(
          const MaterialApp(home: Scaffold(body: StorageTab())),
        );
        await tester.pumpAndSettle();
        await poll(tester, 1);

        expect(
          find.text('Copying Built-in storage onto Backup A · 42%'),
          findsOneWidget,
        );
        final backUp = tester.widget<ButtonStyleButton>(
          find.ancestor(
            of: find.text('Back up onto this drive'),
            matching: find.bySubtype<ButtonStyleButton>(),
          ),
        );
        expect(backUp.onPressed, isNull);

        activeJobId = null;
        jobStatus = 'COMPLETED';
        await poll(tester, 1);
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('backup_progress_text')),
          findsNothing,
        );
        expect(find.text('Backup completed successfully'), findsOneWidget);
        final after = statusPolls.length;
        await poll(tester, 3);
        expect(statusPolls.length, after, reason: 'polled a finished backup');
        expect(tester.takeException(), isNull);
      },
    );
  });

  testWidgets(
    'multi-instance mode shows shared-storage explanation and disables hardware actions',
    (tester) async {
      StorageService.invalidateDeviceCache();
      resetSharedHttpClient();
      sharedHttpClientFactory = () => MockClient((request) async {
        if (request.url.path == '$apiBasePath/storage/devices/status') {
          return http.Response(
            jsonEncode({
              'multiInstance': true,
              'count': 1,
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
        }
        return http.Response(jsonEncode({'error': ''}), 404);
      });

      setViewport(tester, const Size(1280, 800));
      await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: StorageTab())),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('storage_hardware_unavailable_note')),
        findsOneWidget,
      );
      expect(
        find.text(Errors.storageHardwareUnavailable('multi_instance')),
        findsOneWidget,
      );
      expect(find.text('Set Role'), findsNothing);
      expect(find.text('Mount'), findsNothing);
      expect(find.text('Eject'), findsNothing);
    },
  );

  // #5458: under the NixOS service module the Quark is one service among
  // others, so it offers no drive actions and says why.
  testWidgets('a shared host explains itself and offers no drive actions', (
    tester,
  ) async {
    StorageService.invalidateDeviceCache();
    resetSharedHttpClient();
    sharedHttpClientFactory = () => MockClient((request) async {
      if (request.url.path == '$apiBasePath/storage/devices/status') {
        return http.Response(
          jsonEncode({
            'multiInstance': false,
            'hardware': {'available': false, 'reason': 'shared_host'},
            'count': 1,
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
      }
      return http.Response(jsonEncode({'error': ''}), 404);
    });

    setViewport(tester, const Size(1280, 800));
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: StorageTab())),
    );
    await tester.pumpAndSettle();

    expect(StorageService.hardwareUnavailableReason, 'shared_host');
    expect(
      find.byKey(const ValueKey('storage_hardware_unavailable_note')),
      findsOneWidget,
    );
    expect(
      find.text(Errors.storageHardwareUnavailable('shared_host')),
      findsOneWidget,
    );
    expect(find.text('Set Role'), findsNothing);
    expect(find.text('Mount'), findsNothing);
    expect(find.text('Eject'), findsNothing);
  });
}
