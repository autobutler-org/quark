import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/storage_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/quark_widget_items.dart';
import 'package:quark/widgets/storage_devices/device_card.dart';
import 'package:quark/widgets/storage_devices/storage_devices_body.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../../support/app_settings.dart';
import '../../support/pump.dart';
import '../../support/tap_target_guidelines.dart';

StorageDevice _device({
  String name = 'Stick',
  String devicePath = '/dev/sdb1',
  String mountPoint = '/mnt/usb',
  String fileSystem = 'ext4',
  int totalBytes = 0,
  int usedBytes = 0,
  int availableBytes = 0,
  bool isInternal = false,
  bool isEnabled = true,
  String serial = '',
  String role = 'unassigned',
  bool cameraCard = false,
  bool needsRestart = false,
  StorageDriveHealth? health,
  Map<String, int> categories = const {},
}) => StorageDevice(
  name: name,
  devicePath: devicePath,
  mountPoint: mountPoint,
  fileSystem: fileSystem,
  totalBytes: totalBytes,
  usedBytes: usedBytes,
  availableBytes: availableBytes,
  isInternal: isInternal,
  isEnabled: isEnabled,
  serial: serial,
  role: role,
  cameraCard: cameraCard,
  needsRestart: needsRestart,
  health: health,
  categories: categories,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // #2047: the Devices page led with "Root Volume" and `/ · overlay`, which
  // reads like a Linux admin panel rather than a household's own storage. The
  // backend stopped saying "Root Volume" (see `rootDeviceName`); the card now
  // says what the drive is before it says where it is mounted.
  group('plain language', () {
    StorageDevice device({
      required bool isInternal,
      String name = 'Built-in storage',
    }) => _device(
      name: name,
      devicePath: '/dev/root',
      mountPoint: '/',
      fileSystem: 'overlay',
      totalBytes: 100,
      usedBytes: 50,
      availableBytes: 50,
      isInternal: isInternal,
      isEnabled: true,
    );

    Future<void> pumpCard(WidgetTester tester, StorageDevice d) => pumpApp(
      tester,
      SingleChildScrollView(child: DeviceCard(device: d, isMounting: false)),
      size: const Size(700, 1200),
      brightness: Brightness.light,
      scaffold: true,
      settle: true,
    );

    testWidgets('the Quark\'s own disk says what it is', (tester) async {
      await pumpCard(tester, device(isInternal: true));

      expect(find.text('Inside your Quark'), findsOneWidget);
      expect(find.text('Built-in storage'), findsOneWidget);
    });

    testWidgets('an attached drive says what it is', (tester) async {
      await pumpCard(tester, device(isInternal: false, name: 'Backup'));

      expect(find.text('Plugged-in drive'), findsOneWidget);
    });

    testWidgets('the technical detail is still there, just not first', (
      tester,
    ) async {
      await pumpCard(tester, device(isInternal: true));

      final kind = tester.getRect(
        find.byKey(const ValueKey('device_card_kind')),
      );
      final path = tester.getRect(find.text('/  ·  overlay'));
      expect(path.top, greaterThan(kind.top));
    });
  });

  // #1664: a plugged-in drive offers Eject, which a running backup or an eject
  // already in flight disables, and an unmounted one says it is safe to unplug.
  group('eject', () {
    StorageDevice drive({
      bool isInternal = false,
      String mountPoint = '/mnt/usb',
      bool isEnabled = true,
    }) => _device(
      mountPoint: mountPoint,
      isInternal: isInternal,
      isEnabled: isEnabled,
      serial: isInternal ? '' : 'USB1',
    );

    Future<void> pumpCard(
      WidgetTester tester,
      StorageDevice device, {
      VoidCallback? onEject,
      bool isEjecting = false,
      bool isBackupRunning = false,
    }) => pumpApp(
      tester,
      DeviceCard(
        device: device,
        isMounting: false,
        onEject: onEject,
        isEjecting: isEjecting,
        isBackupRunning: isBackupRunning,
      ),
      brightness: Brightness.light,
      scaffold: true,
    );

    const ejectKey = ValueKey('device_card_eject_USB1');

    ButtonStyleButton eject(WidgetTester tester) =>
        tester.widget<ButtonStyleButton>(find.byKey(ejectKey));

    testWidgets('an enabled USB drive offers Eject', (tester) async {
      var ejected = 0;
      await pumpCard(tester, drive(), onEject: () => ejected++);

      await tester.tap(find.byKey(ejectKey));

      expect(ejected, 1);
    });

    testWidgets('no Eject without a callback or on built-in storage', (
      tester,
    ) async {
      await pumpCard(tester, drive());
      expect(find.text('Eject'), findsNothing);

      await pumpCard(tester, drive(isInternal: true), onEject: () {});
      expect(find.text('Eject'), findsNothing);
    });

    testWidgets('Eject is disabled while a backup runs', (tester) async {
      await pumpCard(tester, drive(), onEject: () {}, isBackupRunning: true);

      expect(eject(tester).onPressed, isNull);
    });

    testWidgets('Eject is disabled while it is in flight', (tester) async {
      await pumpCard(tester, drive(), onEject: () {}, isEjecting: true);

      expect(eject(tester).onPressed, isNull);
      expect(find.text('Ejecting…'), findsOneWidget);
    });

    testWidgets('an unmounted drive says it is safe to unplug', (tester) async {
      await pumpCard(tester, drive(mountPoint: '', isEnabled: false));
      expect(
        find.byKey(const ValueKey('device_card_safe_to_remove')),
        findsOneWidget,
      );

      await pumpCard(tester, drive());
      expect(
        find.byKey(const ValueKey('device_card_safe_to_remove')),
        findsNothing,
      );
    });
  });

  // #4186: a camera card offers Import photos, and a USB stick does not.
  group('import photos', () {
    setUp(() async {
      // The list draws only with a Quark to talk to.
      await useTestAppSettings(
        hosts: [HostEntry(name: 'Home', hostAddress: 'http://quark.local')],
      );
    });

    StorageDevice drive({required bool cameraCard}) => _device(
      name: 'EOS_DIGITAL',
      mountPoint: '/mnt/card',
      fileSystem: 'exfat',
      serial: 'CARD01',
      cameraCard: cameraCard,
    );

    const importKey = ValueKey('device_card_import_photos_CARD01');

    testWidgets('a camera card offers Import photos', (tester) async {
      var imported = 0;
      await pumpApp(
        tester,
        DeviceCard(
          device: drive(cameraCard: true),
          isMounting: false,
          onImportPhotos: () => imported++,
        ),
        brightness: Brightness.light,
        scaffold: true,
      );

      await tester.tap(find.byKey(importKey));

      expect(imported, 1);
    });

    testWidgets('a running backup disables Import photos', (tester) async {
      await pumpApp(
        tester,
        DeviceCard(
          device: drive(cameraCard: true),
          isMounting: false,
          isBackupRunning: true,
          onImportPhotos: () {},
        ),
        brightness: Brightness.light,
        scaffold: true,
      );

      expect(
        tester.widget<ButtonStyleButton>(find.byKey(importKey)).onPressed,
        isNull,
      );
    });

    test('the device status says whether a drive is a camera card', () {
      final device = StorageDevice.fromJson({
        'name': 'EOS_DIGITAL',
        'usbInfo': {'serial': 'CARD01'},
        'cameraCard': true,
      });
      expect(device.cameraCard, isTrue);
      expect(StorageDevice.fromJson({'name': 'Stick'}).cameraCard, isFalse);
    });

    testWidgets('the list offers the import only on a camera card', (
      tester,
    ) async {
      final imported = <String>[];
      Future<void> pumpBody(StorageDevice device) => pumpApp(
        tester,
        StorageDevicesBody(
          devices: [device],
          error: null,
          mounting: const {},
          onRefresh: () async {},
          onRetry: () {},
          onManageHosts: () {},
          onImportPhotos: (d) => imported.add(d.serial),
        ),
        brightness: Brightness.light,
        scaffold: true,
      );

      await pumpBody(drive(cameraCard: false));
      expect(find.byKey(importKey), findsNothing);

      await pumpBody(drive(cameraCard: true));
      await tester.tap(find.byKey(importKey));
      expect(imported, ['CARD01']);
    });
  });

  // #4018: a drive plugged into a container after it started has no device
  // node, so the Quark reports it as needing a restart. The card says so in
  // plain words, offers no Mount that would fail with raw `mount` output, and
  // does not claim its health "could not be read".
  group('needs restart', () {
    StorageDevice drive({required bool needsRestart}) => _device(
      name: 'Fake - Drive',
      devicePath: '',
      mountPoint: '',
      fileSystem: '',
      isEnabled: false,
      serial: '2641R5D03639',
      needsRestart: needsRestart,
      health: const StorageDriveHealth(verdict: 'unknown'),
    );

    Future<void> pumpCard(WidgetTester tester, StorageDevice device) => pumpApp(
      tester,
      SingleChildScrollView(
        child: DeviceCard(device: device, isMounting: false, onMount: () {}),
      ),
      brightness: Brightness.light,
      scaffold: true,
    );

    testWidgets('a drive that needs a restart says so and offers no Mount', (
      tester,
    ) async {
      await pumpCard(tester, drive(needsRestart: true));

      expect(find.text(Errors.driveNeedsRestart), findsOneWidget);
      expect(
        find.byKey(const ValueKey('device_card_needs_restart_2641R5D03639')),
        findsOneWidget,
      );
      expect(find.text('Mount'), findsNothing);
      expect(find.text('Not mounted · safe to unplug'), findsNothing);
      expect(
        find.byKey(const ValueKey('drive_health_badge_2641R5D03639')),
        findsNothing,
      );
      expect(find.textContaining('could not be read'), findsNothing);
    });

    testWidgets('an ordinary unmounted drive still offers Mount', (
      tester,
    ) async {
      await pumpCard(tester, drive(needsRestart: false));

      expect(find.text(Errors.driveNeedsRestart), findsNothing);
      expect(find.text('Mount'), findsOneWidget);
    });

    test('needsRestart is read from the device status', () {
      StorageDevice parse(Map<String, dynamic> extra) =>
          StorageDevice.fromJson({
            'name': 'Fake - Drive',
            'usbInfo': {'serial': '2641R5D03639'},
            ...extra,
          });

      expect(parse({'needsRestart': true}).needsRestart, isTrue);
      expect(parse({}).needsRestart, isFalse);
    });

    test('the copy names the restart and carries no mount output', () {
      expect(
        Errors.driveNeedsRestart,
        "Quark can't reach this drive until it restarts.",
      );
    });

    test('the upload picker names the restart, not Mount', () {
      expect(
        drive(needsRestart: true).toUploadTarget().unavailableReason,
        Errors.driveNeedsRestart,
      );
      expect(
        drive(needsRestart: false).toUploadTarget().unavailableReason,
        'Not enabled. Mount it under Settings > Storage.',
      );
    });
  });

  // #3984: a backup drive's card says how often it backs up, and that a due
  // backup waits for the drive, and offers Schedule when it is given one.
  group('schedule', () {
    const drive = StorageDevice(
      name: 'Backups',
      devicePath: '/dev/sdb1',
      mountPoint: '/mnt/backups',
      fileSystem: 'ext4',
      totalBytes: 0,
      usedBytes: 0,
      availableBytes: 0,
      isInternal: false,
      isEnabled: true,
      serial: 'USB2',
      role: 'snapshot-backup',
    );

    Future<void> pumpCard(
      WidgetTester tester, {
      BackupSchedule? schedule,
      VoidCallback? onSchedule,
    }) => pumpApp(
      tester,
      DeviceCard(
        device: drive,
        isMounting: false,
        schedule: schedule,
        onSchedule: onSchedule,
      ),
      brightness: Brightness.light,
      scaffold: true,
    );

    const text = ValueKey('device_card_schedule_text_USB2');

    testWidgets('says how often the drive backs up', (tester) async {
      await pumpCard(
        tester,
        schedule: const BackupSchedule(cadence: BackupCadence.weekly),
      );

      expect(tester.widget<Text>(find.byKey(text)).data, 'Backs up weekly.');
    });

    testWidgets('says a due backup waits for the drive', (tester) async {
      await pumpCard(
        tester,
        schedule: const BackupSchedule(
          cadence: BackupCadence.daily,
          waitingForDrive: true,
        ),
      );

      expect(
        tester.widget<Text>(find.byKey(text)).data,
        'Backs up daily. Due, will run when plugged in.',
      );
    });

    testWidgets('says nothing with the schedule off', (tester) async {
      await pumpCard(tester, schedule: const BackupSchedule());

      expect(find.byKey(text), findsNothing);
    });

    testWidgets('Schedule shows only with a callback, and calls it', (
      tester,
    ) async {
      const button = ValueKey('device_card_schedule_USB2');
      await pumpCard(tester);
      expect(find.byKey(button), findsNothing);

      var opened = 0;
      await pumpCard(tester, onSchedule: () => opened++);
      await tester.tap(find.byKey(button));

      expect(opened, 1);
    });
  });

  // #2939: the card's actions are 48dp on a phone and on a desktop, where
  // Material's own defaults would shrink them to 32px. The category chips are
  // labels, not targets, so they stay compact.
  group('tap targets', () {
    for (final platform in [TargetPlatform.android, TargetPlatform.linux]) {
      for (final size in [narrowViewport, wideViewport]) {
        final label = size == narrowViewport ? 'narrow' : 'wide';
        testWidgets('actions are 48dp on ${platform.name} ($label)', (
          tester,
        ) async {
          debugDefaultTargetPlatformOverride = platform;
          addTearDown(() => debugDefaultTargetPlatformOverride = null);
          await pumpApp(
            tester,
            Padding(
              padding: const EdgeInsets.all(16),
              child: DeviceCard(
                device: const StorageDevice(
                  name: 'Backup',
                  devicePath: '/dev/sda1',
                  mountPoint: '/mnt/backup',
                  fileSystem: 'ext4',
                  totalBytes: 100,
                  usedBytes: 50,
                  availableBytes: 50,
                  isInternal: false,
                  isEnabled: true,
                  categories: {'media': 10, 'documents': 20},
                ),
                isMounting: false,
                onSetRole: () {},
                onBackup: () {},
                onVerify: () {},
              ),
            ),
            size: size,
            theme: QuarkTheme.from(QuarkTokens.light, Brightness.light),
            scaffold: true,
          );

          for (final text in [
            'Set Role',
            'Back up onto this drive',
            'Verify',
          ]) {
            final button = find.ancestor(
              of: find.text(text),
              matching: find.bySubtype<ButtonStyleButton>(),
            );
            expect(tester.getSize(button).height, 48, reason: text);
          }
          await expectTapTargetGuidelines(tester);
          debugDefaultTargetPlatformOverride = null;
        });
      }
    }
  });
}
