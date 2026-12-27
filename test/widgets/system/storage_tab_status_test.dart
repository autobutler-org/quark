// cspell:words reallocated celsius
import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/restore_vault_controller.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/auth_service.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/services/chat_crypto.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/services/storage_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/widgets/storage_devices/credentials_dialog.dart';
import 'package:quark/widgets/storage_devices/role_dialog.dart';
import 'package:quark/widgets/storage_devices/snapshot_backup_dialog.dart';
import 'package:quark/widgets/system/storage_tab.dart';

import '../../support/app_settings.dart';
import '../../support/auth_salt.dart';
import '../../support/fake_quark_http.dart';
import '../../support/pump.dart';

const _runsPath = '$apiBasePath/storage/devices/snapshot-backup/runs';

Future<void> _pumpStorageTab(
  WidgetTester tester, {
  Stream<FileEvent>? events,
  RestoreVaultController? restoreVault,
}) => pumpApp(
  tester,
  StorageTab(events: events, restoreVault: restoreVault),
  size: const Size(1280, 800),
  brightness: Brightness.light,
  scaffold: true,
  settle: true,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  useFakeQuark();

  setUp(() async {
    await useTestAppSettings(
      hosts: [HostEntry(name: 'Home', hostAddress: 'http://quark.local')],
    );
    StorageService.invalidateDeviceCache();
  });

  tearDown(() {
    AppSettings.instance.isAdmin.value = false;
    authHttpClientFactory = () => sharedHttpClient;
  });

  // #4044: an admin sees each backup drive's backups on its card, collapsed
  // at first, and deletes one after a confirm; a deletion anywhere reloads
  // the backups and the protection status. #4032: Restore vaults names the
  // backup it reads and can read another.
  group('backup runs', () {
    late List<Map<String, Object?>> runs;
    late int deleteStatus;
    late List<Object?> deletes;
    late int runsCalls;
    late int protectionCalls;
    late StreamController<FileEvent> events;

    setUp(() {
      AppSettings.instance.isAdmin.value = true;
      runs = [
        {
          'folder': '2026-11-02 09.00',
          'completedAt': '2026-11-02T12:00:00Z',
          'sizeBytes': 2048,
          'drives': [
            {'folder': 'Built-in storage', 'serial': '', 'name': ''},
          ],
        },
        {
          'folder': '2026-10-26 09.00',
          'completedAt': '2026-10-26T12:00:00Z',
          'sizeBytes': 1024,
          'drives': [
            {'folder': 'Built-in storage', 'serial': '', 'name': ''},
          ],
        },
      ];
      deleteStatus = 200;
      deletes = [];
      runsCalls = 0;
      protectionCalls = 0;
      events = StreamController<FileEvent>.broadcast(sync: true);
      addTearDown(events.close);
      answerWith((request) {
        switch ((request.method, request.url.path)) {
          case (_, '$apiBasePath/storage/devices/status'):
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
          case (_, '$apiBasePath/storage/protection'):
            protectionCalls++;
            return http.Response(
              jsonEncode({'level': 'basic', 'sentence': 'One copy.'}),
              200,
            );
          case ('GET', _runsPath):
            runsCalls++;
            return http.Response(jsonEncode({'runs': runs}), 200);
          case ('DELETE', _runsPath):
            final body = jsonDecode(request.body) as Map<String, Object?>;
            deletes.add(body);
            if (deleteStatus != 200) {
              return http.Response(
                jsonEncode({'error': 'the drive is busy'}),
                deleteStatus,
              );
            }
            runs.removeWhere((r) => r['folder'] == body['run']);
            return http.Response(jsonEncode({'run': body}), 200);
        }
        return http.Response(jsonEncode({'error': ''}), 404);
      });
    });

    const summary = ValueKey('backup_runs_USB2');
    const deleteOlder = ValueKey('backup_run_delete_USB2_1');

    testWidgets('the backups are collapsed, then each run shows', (
      tester,
    ) async {
      await _pumpStorageTab(tester, events: events.stream);

      expect(find.text('2 backups · newest Nov 2'), findsOneWidget);
      expect(find.text('Oct 26, 09.00'), findsNothing);

      await tester.tap(find.byKey(summary));
      await tester.pumpAndSettle();

      expect(find.text('Nov 2, 09.00'), findsOneWidget);
      expect(find.text('Oct 26, 09.00'), findsOneWidget);
      expect(find.text('1.0 KB · Built-in storage'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a backup dated in the future says why old ones are kept', (
      tester,
    ) async {
      const kept = ValueKey('backup_runs_kept_USB2');
      await _pumpStorageTab(tester, events: events.stream);
      expect(find.byKey(kept), findsNothing);

      runs.first['futureDated'] = true;
      events.add(const FileEvent(kind: 'backup_completed', path: ''));
      await tester.pumpAndSettle();

      expect(
        tester.widget<Text>(find.byKey(kept)).data,
        allOf(
          contains('backup of Nov 2, 09.00'),
          contains('delete that backup'),
        ),
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('delete asks first, then reloads the backups and protection', (
      tester,
    ) async {
      await _pumpStorageTab(tester, events: events.stream);
      await tester.tap(find.byKey(summary));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(deleteOlder));
      await tester.pumpAndSettle();
      expect(find.textContaining("can't be undone"), findsOneWidget);
      expect(find.textContaining('free less space'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('delete_backup_run_cancel')));
      await tester.pumpAndSettle();
      expect(deletes, isEmpty);

      final protectionBefore = protectionCalls;
      await tester.tap(find.byKey(deleteOlder));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('delete_backup_run_confirm')));
      await tester.pumpAndSettle();

      expect(deletes, [
        {'deviceSerial': 'USB2', 'run': '2026-10-26 09.00'},
      ]);
      expect(find.text('Deleted the backup of Oct 26, 09.00.'), findsOneWidget);
      expect(find.text('1 backup · newest Nov 2'), findsOneWidget);
      expect(find.text('Oct 26, 09.00'), findsNothing);
      expect(protectionCalls, greaterThan(protectionBefore));
    });

    testWidgets('a busy drive says so and keeps the backup', (tester) async {
      deleteStatus = 409;
      await _pumpStorageTab(tester, events: events.stream);
      await tester.tap(find.byKey(summary));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(deleteOlder));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('delete_backup_run_confirm')));
      await tester.pumpAndSettle();

      expect(find.text(Errors.backupDriveBusy), findsOneWidget);
      expect(find.text('Oct 26, 09.00'), findsOneWidget);
    });

    testWidgets('backup_deleted reloads the backups and protection', (
      tester,
    ) async {
      await _pumpStorageTab(tester, events: events.stream);
      final runsBefore = runsCalls;
      final protectionBefore = protectionCalls;

      runs.removeLast();
      events.add(
        const FileEvent(
          kind: 'backup_deleted',
          path: '',
          data: {'deviceSerial': 'USB2', 'run': '2026-10-26 09.00'},
        ),
      );
      await tester.pumpAndSettle();

      expect(runsCalls, greaterThan(runsBefore));
      expect(protectionCalls, greaterThan(protectionBefore));
      expect(find.text('1 backup · newest Nov 2'), findsOneWidget);
    });

    testWidgets('a non-admin sees no backups and lists none', (tester) async {
      AppSettings.instance.isAdmin.value = false;
      await _pumpStorageTab(tester, events: events.stream);

      expect(find.byKey(summary), findsNothing);
      expect(runsCalls, 0);
    });

    testWidgets('Restore vaults names the newest backup and sends the picked', (
      tester,
    ) async {
      final calls = <String?>[];
      final restore = RestoreVaultController(
        restoreVault:
            ({
              required String deviceSerial,
              required String password,
              String? run,
            }) async {
              calls.add(run);
              return VaultRestoreResult(accounts: 1, items: 2, run: run);
            },
      );
      addTearDown(restore.dispose);
      await _pumpStorageTab(
        tester,
        events: events.stream,
        restoreVault: restore,
      );

      await tester.tap(find.byKey(const ValueKey('device_card_restore_USB2')));
      await tester.pumpAndSettle();
      expect(find.text('From the backup of Nov 2, 09.00.'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('backup_run_picker')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Oct 26, 09.00 · 1.0 KB').last);
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('restore_vault_password')),
        'secret',
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('restore_vault_confirm')));
      await tester.pumpAndSettle();

      expect(calls, ['2026-10-26 09.00']);
      expect(
        find.text('Restored 1 vault and 2 entries, backed up Oct 26, 09.00.'),
        findsOneWidget,
      );
    });
  });

  // Drive health on the Storage tab: the verdict the Quark sent, the stronger
  // warning when default storage would move to a worse drive, and the
  // acknowledgment a Replace soon drive requires.
  group('health', () {
    final sent = <http.Request>[];

    Map<String, Object?> drive({
      required String verdict,
      String reason = 'This spinning drive is heavily used.',
      bool worseThanDefault = false,
      String role = 'unassigned',
      bool backup = false,
    }) {
      return {
        'name': 'Stick',
        'devicePath': '/dev/sdb1',
        'mountPoint': '/mnt/stick',
        'fileSystem': 'ext4',
        'isInternal': false,
        'isEnabled': true,
        'role': role,
        'usbInfo': {'serial': 'USB1'},
        'health': {
          'verdict': verdict,
          'reason': reason,
          'smartStatus': 'failed',
          'reallocatedSectors': 12,
          'pendingSectors': 3,
          'powerOnHours': 60000,
          'temperatureCelsius': 41,
          'media': 'spinning',
          'linkSpeed': 'USB 2.0',
          'worseThanDefault': worseThanDefault,
        },
        'diskProbe': {'speedClass': 'slow'},
      };
    }

    setUpAll(() async {
      // Complete libsodium outside the tester's fake clock. A load that finishes
      // inside pump's zone leaves the next test waiting on that future forever.
      await ChatCrypto.load();
    });

    setUp(() {
      sent.clear();
      AppSettings.instance.isAdmin.value = true;
    });

    /// Serves [deviceJson] as the device list, after [others].
    void serve(
      Map<String, Object?> deviceJson, {
      List<Map<String, Object?>> others = const [],
    }) {
      resetSharedHttpClient();
      sharedHttpClientFactory = () => AuthSaltClient(
        MockClient((request) async {
          sent.add(request);
          final path = request.url.path;
          if (path == '$apiBasePath/storage/devices/status') {
            return http.Response(
              jsonEncode({
                'devices': [...others, deviceJson],
              }),
              200,
            );
          }
          if (path == '$apiBasePath/storage/devices/role') {
            return http.Response(
              jsonEncode({'serial': 'USB1', 'role': 'default-storage'}),
              200,
            );
          }
          if (path == '$apiBasePath/storage/devices/snapshot-backup') {
            return http.Response(jsonEncode({'jobId': 'job-1'}), 200);
          }
          return http.Response(jsonEncode({'error': ''}), 404);
        }),
      );
    }

    Future<void> signIn(WidgetTester tester) async {
      await tester.enterText(
        find.widgetWithText(TextField, 'Username'),
        'grace',
      );
      await tester.enterText(find.widgetWithText(TextField, 'Password'), 'pw');
      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();
      // The role or backup request derives its auth key on the real event loop.
      await pumpWhileDeriving(tester);
    }

    testWidgets('shows each reading the Quark sent, and no manufacture year', (
      tester,
    ) async {
      serve(
        drive(
          verdict: 'replace-soon',
          reason: 'This spinning drive is heavily used.',
        ),
      );
      await _pumpStorageTab(tester);

      expect(find.text('Replace soon'), findsOneWidget);
      expect(find.text('Healthy'), findsNothing);
      expect(find.text('This spinning drive is heavily used.'), findsOneWidget);

      await tester.tap(find.text('Show details'));
      await tester.pumpAndSettle();

      expect(find.text('failed'), findsOneWidget);
      expect(find.text('12'), findsOneWidget);
      expect(find.text('3'), findsOneWidget);
      expect(find.text('60000 hours'), findsOneWidget);
      expect(find.text('41°C'), findsOneWidget);
      expect(find.text('Spinning'), findsOneWidget);
      expect(find.text('USB 2.0'), findsOneWidget);
      expect(find.text('Slow'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('unknown shows the Quark sentence and never Healthy', (
      tester,
    ) async {
      serve(
        drive(verdict: 'unknown', reason: 'The health tool is not installed.'),
      );
      await _pumpStorageTab(tester);

      expect(find.text('Unknown'), findsOneWidget);
      expect(find.text('Healthy'), findsNothing);
      expect(find.text('The health tool is not installed.'), findsOneWidget);
    });

    testWidgets('a non-admin sees the verdict and no drive actions', (
      tester,
    ) async {
      AppSettings.instance.isAdmin.value = false;
      serve(drive(verdict: 'watch'));
      await _pumpStorageTab(tester);

      expect(find.text('Watch'), findsOneWidget);
      expect(find.text('This spinning drive is heavily used.'), findsOneWidget);
      expect(find.text('Set Role'), findsNothing);
      expect(find.text('Back up onto this drive'), findsNothing);
    });

    testWidgets(
      'replace soon default storage warns and sends the acknowledgment',
      (tester) async {
        serve(drive(verdict: 'replace-soon', worseThanDefault: true));
        await _pumpStorageTab(tester);

        await tester.tap(find.text('Set Role'));
        await tester.pumpAndSettle();
        expect(find.text('Replace soon'), findsWidgets);
        await tester.tap(find.text('Default Storage'));
        await tester.pumpAndSettle();

        expect(find.text('This drive is in worse shape'), findsOneWidget);
        expect(
          find.text(
            'This drive is in worse health than the current default storage.',
          ),
          findsOneWidget,
        );
        expect(find.text('Files already on this drive stay.'), findsOneWidget);
        expect(find.text('Use this drive anyway'), findsOneWidget);

        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
        expect(sent.where((r) => r.url.path.endsWith('/role')), isEmpty);

        await tester.tap(find.text('Set Role'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Default Storage'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Use this drive anyway'));
        await tester.pumpAndSettle();
        expect(find.byType(CredentialsDialog), findsOneWidget);
        await signIn(tester);

        final role = sent.where((r) => r.url.path.endsWith('/role'));
        expect(role, hasLength(1));
        expect(jsonDecode(role.single.body)['acknowledgeHealth'], isTrue);
      },
    );

    testWidgets('watch does not block a backup role', (tester) async {
      serve(drive(verdict: 'watch', worseThanDefault: true));
      await _pumpStorageTab(tester);

      await tester.tap(find.text('Set Role'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Backup drive'));
      await tester.pumpAndSettle();

      expect(find.text('Use this drive anyway'), findsNothing);
      expect(find.text('This drive is in worse shape'), findsNothing);
      expect(find.byType(CredentialsDialog), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(sent.where((r) => r.url.path.endsWith('/role')), isEmpty);
    });

    testWidgets(
      'watch on a worse drive warns before becoming default storage',
      (tester) async {
        serve(drive(verdict: 'watch', worseThanDefault: true));
        await _pumpStorageTab(tester);

        await tester.tap(find.text('Set Role'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Default Storage'));
        await tester.pumpAndSettle();

        expect(find.text('This drive is in worse shape'), findsOneWidget);
        expect(find.text('Continue'), findsOneWidget);
        expect(find.text('Use this drive anyway'), findsNothing);

        await tester.tap(
          find.byKey(const ValueKey('drive_health_ack_USB1_confirm')),
        );
        await tester.pumpAndSettle();
        await signIn(tester);

        final role = sent.where((r) => r.url.path.endsWith('/role'));
        expect(role, hasLength(1));
        expect(
          jsonDecode(role.single.body).containsKey('acknowledgeHealth'),
          isFalse,
        );
      },
    );

    testWidgets('starting a backup on replace soon sends the acknowledgment', (
      tester,
    ) async {
      // A data drive to copy: with none, Start Backup is off.
      serve(
        drive(verdict: 'replace-soon', role: 'snapshot-backup'),
        others: [
          {
            'name': 'Built-in storage',
            'isInternal': true,
            'mountPoint': '/',
            'role': 'unassigned',
            'isEnabled': true,
          },
        ],
      );
      await _pumpStorageTab(tester);

      await tester.tap(find.text('Back up onto this drive'));
      await tester.pumpAndSettle();
      expect(
        find.text(
          'Files already on this drive stay. The backup is added beside them.',
        ),
        findsOneWidget,
      );
      await tester.tap(find.text('Use this drive anyway'));
      await tester.pumpAndSettle();
      // A backup asks for no password (#3460): the confirmation is next.
      await tester.tap(find.widgetWithText(TextButton, 'Start Backup'));
      await tester.pumpAndSettle();

      final backup = sent.where(
        (r) => r.method == 'POST' && r.url.path.endsWith('/snapshot-backup'),
      );
      expect(backup, hasLength(1));
      expect(jsonDecode(backup.single.body)['acknowledgeHealth'], isTrue);
    });
  });

  // The Storage tab shows the protection status the Quark reported and follows
  // its next step into the existing drive dialogs. Back up now starts onto
  // each connected backup drive, and no drive card carries the level (#4037).
  group('protection', () {
    const devices = {
      'devices': [
        {
          'name': 'Stick',
          'devicePath': '/dev/sdb1',
          'mountPoint': '/mnt/stick',
          'fileSystem': 'exfat',
          'isInternal': false,
          'isEnabled': true,
          'role': 'unassigned',
          'usbInfo': {'serial': 'USB1'},
        },
        {
          'name': 'Backups',
          'devicePath': '/dev/sdc1',
          'mountPoint': '/mnt/backups',
          'fileSystem': 'ext4',
          'isInternal': false,
          'isEnabled': true,
          'role': 'snapshot-backup',
          'usbInfo': {'serial': 'USB2'},
        },
      ],
    };

    /// The target of every backup the tab started.
    final started = <String>[];

    setUp(started.clear);

    void serve(
      Map<String, Object?> protection, {
      Map<String, Object?>? devicesBody,
    }) {
      answerWith((request) {
        final path = request.url.path;
        if (path == '$apiBasePath/storage/devices/status') {
          return http.Response(jsonEncode(devicesBody ?? devices), 200);
        }
        if (path == '$apiBasePath/storage/protection') {
          return http.Response(jsonEncode(protection), 200);
        }
        if (path == '$apiBasePath/storage/devices/snapshot-backup') {
          started.add(jsonDecode(request.body)['targetDeviceSerial'] as String);
          return http.Response(jsonEncode({'jobId': '${started.length}'}), 202);
        }
        return http.Response(jsonEncode({'error': ''}), 404);
      });
    }

    testWidgets('an admin follows assign-backup-role into Set Role', (
      tester,
    ) async {
      AppSettings.instance.isAdmin.value = true;
      serve({
        'level': 'unprotected',
        'sentence': 'Your files are only on this Quark.',
        'nextStep': 'assign-backup-role',
        'dataDrives': [
          {'serial': 'USB1', 'name': 'Stick', 'level': 'unprotected'},
        ],
        'backupDrives': [
          {
            'serial': 'USB2',
            'name': 'Backups',
            'state': 'no-copies',
            'holds': <Object?>[],
            'newestCopy': null,
          },
        ],
      });

      await _pumpStorageTab(tester);

      expect(find.text('Your files are only on this Quark.'), findsOneWidget);
      expect(find.text('Not backed up'), findsOneWidget);
      expect(find.text('No copies yet.'), findsOneWidget);

      await tester.tap(find.text('Assign the backup role'));
      await tester.pumpAndSettle();

      expect(find.byType(RoleDialog), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('Back up now starts onto each connected backup drive', (
      tester,
    ) async {
      AppSettings.instance.isAdmin.value = true;
      Map<String, Object?> backup(String serial, String state) => {
        'serial': serial,
        'name': serial,
        'state': state,
        'holds': <Object?>[],
        'newestCopy': null,
      };
      serve({
        'level': 'basic',
        'sentence':
            'Every drive has a copy on one backup drive. Back up onto your other backup drive.',
        'nextStep': 'start-backup',
        'dataDrives': <Object?>[],
        'backupDrives': [
          backup('USB2', 'behind'),
          backup('AWAY', 'away'),
          backup('BUSY', 'receiving'),
        ],
      });

      await _pumpStorageTab(tester);

      expect(find.text('Start a backup'), findsNothing);
      await tester.tap(
        find.byKey(const ValueKey('data_protection_back_up_now')),
      );
      await tester.pumpAndSettle();

      expect(find.byType(SnapshotBackupDialog), findsNothing);
      expect(started, ['USB2']);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a non-admin reads the card and the explainer', (tester) async {
      AppSettings.instance.isAdmin.value = false;
      serve({
        'level': 'protected',
        'sentence':
            'Your files are on 3 drives. Keep one backup drive somewhere else.',
        'nextStep': 'keep-one-elsewhere',
        'dataDrives': <Object?>[],
        'backupDrives': [
          {
            'serial': 'USB2',
            'name': 'Backups',
            'state': 'current',
            'holds': <Object?>[],
            'newestCopy': null,
          },
        ],
      });

      await _pumpStorageTab(tester);

      expect(
        find.text(
          'Your files are on 3 drives. Keep one backup drive somewhere else.',
        ),
        findsWidgets,
      );
      expect(find.text('Assign the backup role'), findsNothing);
      expect(find.text('Start a backup'), findsNothing);
      expect(find.text('Back up onto this drive'), findsNothing);
      expect(find.text('Back up now'), findsNothing);

      await tester.tap(find.byKey(const ValueKey('data_protection_next_step')));
      await tester.pumpAndSettle();

      expect(find.text('Why two backup drives?'), findsWidgets);
      expect(find.text('One copy'), findsOneWidget);
      expect(
        find.text('A fire, a theft, or a failed drive takes everything.'),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const ValueKey('quark_sheet_close')));
      await tester.pumpAndSettle();
      expect(find.text('One copy'), findsNothing);

      await tester.tap(find.byKey(const ValueKey('data_protection_explain')));
      await tester.pumpAndSettle();
      expect(find.text('One copy'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    const builtIn = {
      'name': 'Quark',
      'devicePath': '/dev/mmcblk0p2',
      'mountPoint': '/',
      'fileSystem': 'ext4',
      'isInternal': true,
      'isEnabled': true,
      'role': 'unassigned',
    };
    Map<String, Object?> stick(String role) => {
      'name': 'Stick',
      'devicePath': '/dev/sdb1',
      'mountPoint': '/mnt/stick',
      'fileSystem': 'exfat',
      'isInternal': false,
      'isEnabled': true,
      'role': role,
      'usbInfo': {'serial': 'USB1'},
    };
    const assignRole = {
      'level': 'unprotected',
      'sentence': 'Your files are only on this Quark.',
      'nextStep': 'assign-backup-role',
    };

    testWidgets('assign-backup-role skips built-in storage while it is main', (
      tester,
    ) async {
      AppSettings.instance.isAdmin.value = true;
      serve(
        assignRole,
        devicesBody: {
          'devices': [builtIn, stick('unassigned')],
        },
      );

      await _pumpStorageTab(tester);
      await tester.tap(find.text('Assign the backup role'));
      await tester.pumpAndSettle();

      expect(find.byType(RoleDialog), findsOneWidget);
      expect(
        tester.widget<RoleDialog>(find.byType(RoleDialog)).isInternal,
        false,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('assign-backup-role offers built-in once a USB drive is main', (
      tester,
    ) async {
      AppSettings.instance.isAdmin.value = true;
      serve(
        assignRole,
        devicesBody: {
          'devices': [builtIn, stick('default-storage')],
        },
      );

      await _pumpStorageTab(tester);
      await tester.tap(find.text('Assign the backup role'));
      await tester.pumpAndSettle();

      expect(
        tester.widget<RoleDialog>(find.byType(RoleDialog)).isInternal,
        true,
      );
      expect(find.text('Other drives are backed up onto it'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('assign-backup-role is not offered on the main drive alone', (
      tester,
    ) async {
      AppSettings.instance.isAdmin.value = true;
      serve(
        assignRole,
        devicesBody: {
          'devices': [builtIn],
        },
      );

      await _pumpStorageTab(tester);

      expect(find.text('Assign the backup role'), findsNothing);
    });
  });
}
