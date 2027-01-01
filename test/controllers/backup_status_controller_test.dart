import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/backup_status_controller.dart';
import 'package:quark/controllers/phone_backup_controller.dart';
import 'package:quark/models/backup_status.dart';
import 'package:quark/models/phone_backup.dart';
import 'package:quark/models/photo_backup_device.dart';
import 'package:quark/models/shared_library.dart';
import 'package:quark/models/upload_session.dart';
import 'package:quark/services/phone_backup_ledger.dart';
import 'package:quark/services/storage_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/upload_session_record.dart';

import '../support/fake_phone_backup_background.dart';
import '../support/fake_resumable_upload.dart';

void main() {
  final now = DateTime.utc(2026, 12, 24, 12);

  test(
    'publishes local phone snapshot and lists this phone first with plain words',
    () async {
      final reported = <String>[];
      final controller = BackupStatusController(
        deviceId: () async => 'moms-iphone-id',
        platform: () => 'ios',
        now: () => now,
        readLocalPhone: () async => LocalPhoneBackupSnapshot(
          label: "Mom's iPhone",
          backupEnabled: true,
          access: BackupLibraryAccess.full,
          libraryCount: 4212,
          safeCount: 4212,
          pendingCount: 0,
          lastFinishedAt: now.subtract(const Duration(hours: 2)),
        ),
        reportLibrary:
            (
              id,
              platform,
              library, {
              label,
              backupEnabled,
              targetSerial,
              lastFinishedAt,
            }) async {
              reported.add('$id:$label:${library?.safeCount}');
            },
        listStatus: () async => BackupDevicesStatusResponse(
          library: const BackupLibrarySummary(
            indexComplete: false,
            hashEpoch: 9,
          ),
          devices: [
            PhotoBackupDevice(
              id: 'dads-pixel-id',
              label: "Dad's Pixel",
              platform: 'android',
              backupEnabled: true,
              library: DeviceLibrary(
                access: BackupLibraryAccess.full,
                count: 4250,
                safeCount: 4212,
                pendingCount: 38,
                checkedAt: now.subtract(const Duration(hours: 1)),
              ),
            ),
            const PhotoBackupDevice(
              id: 'moms-iphone-id',
              label: "Mom's iPhone",
              platform: 'ios',
              backupEnabled: true,
            ),
          ],
        ),
      );
      addTearDown(controller.dispose);

      await controller.load();

      expect(reported, ["moms-iphone-id:Mom's iPhone:4212"]);
      expect(controller.devices, hasLength(2));
      expect(controller.devices.first.isThisDevice, isTrue);
      expect(
        controller.devices.first.headline,
        'All 4,212 photos on this phone are safe',
      );
      expect(controller.devices.last.id, 'dads-pixel-id');
      expect(controller.devices.last.pendingLabel, '38 not yet');
      expect(controller.indexNotice, isNotNull);
      expect(controller.library.hashEpoch, 9);
      expect(controller.error, isNull);
    },
  );

  test(
    'filters not-yet items across libraries and shared albums and only marks '
    'confirmed retries safe',
    () async {
      final retried = <List<String>>[];
      var confirmRetry = false;
      final t0 = DateTime.utc(2026, 12, 24, 10);
      final t1 = DateTime.utc(2026, 12, 24, 11);

      final controller = BackupStatusController(
        deviceId: () async => 'phone-1',
        platform: () => 'ios',
        now: () => now,
        readLocalPhone: () async => LocalPhoneBackupSnapshot(
          label: "Mom's iPhone",
          backupEnabled: true,
          access: BackupLibraryAccess.full,
          libraryCount: 3,
          safeCount: 1,
          pendingCount: 2,
          lastFinishedAt: t0,
        ),
        readLocalRecords: () async => [
          BackupStatusPhotoRecord(
            id: 'p2',
            libraryId: 'personal',
            libraryName: 'Personal library',
            libraryKind: BackupLibraryKind.personal,
            fileName: 'IMG_0004.HEIC',
            modified: t1,
            waitingForWifi: true,
          ),
          BackupStatusPhotoRecord(
            id: 'a1',
            libraryId: 'album:7',
            libraryName: 'Summer trip',
            libraryKind: BackupLibraryKind.sharedAlbum,
            fileName: 'IMG_0003.JPG',
            sha256: 'hash-a1-v2',
            modified: t1,
            uploadedSha256: 'hash-a1',
            uploadedModified: t0,
          ),
        ],
        reportLibrary:
            (
              id,
              platform,
              library, {
              label,
              backupEnabled,
              targetSerial,
              lastFinishedAt,
            }) async {},
        listStatus: () async => const BackupDevicesStatusResponse(
          library: BackupLibrarySummary(
            indexComplete: true,
            hashEpoch: 10,
            libraries: [
              BackupLibraryBucket(
                id: 'personal',
                name: 'Personal library',
                kind: BackupLibraryKind.personal,
                itemCount: 1,
              ),
              BackupLibraryBucket(
                id: 'shared_library',
                name: 'Shared library',
                kind: BackupLibraryKind.sharedLibrary,
                itemCount: 5,
              ),
              BackupLibraryBucket(
                id: 'album:7',
                name: 'Summer trip',
                kind: BackupLibraryKind.sharedAlbum,
                itemCount: 1,
                ownerUsername: 'bob',
              ),
            ],
          ),
          devices: [],
        ),
        retryItems: (ids) async {
          retried.add(List.of(ids));
          return confirmRetry ? ids.toSet() : const {};
        },
      );
      addTearDown(controller.dispose);

      await controller.load();
      expect(controller.libraries, hasLength(3));
      expect(controller.notYetItems, hasLength(2));
      expect(
        controller.notYetItems.firstWhere((i) => i.id == 'p2').reason,
        'Waiting for Wi-Fi',
      );
      expect(
        controller.notYetItems.firstWhere((i) => i.id == 'a1').reason,
        'File changed since upload',
      );

      // Filtering by shared album shows only its not-yet item.
      controller.selectLibrary('album:7');
      expect(controller.notYetTitle, 'Not yet in Summer trip');
      expect(controller.notYetItems.map((i) => i.id), ['a1']);
      controller.selectLibrary('album:7');
      expect(controller.notYetItems, hasLength(2));

      // Unconfirmed retry leaves all items in not-yet.
      await controller.retryItem('a1');
      expect(controller.notYetItems.map((i) => i.id), ['p2', 'a1']);

      // Confirmed retry marks the confirmed items safe.
      confirmRetry = true;
      await controller.retryAllNotYet();
      expect(retried, [
        ['a1'],
        ['p2', 'a1'],
      ]);
      expect(controller.notYetItems, isEmpty);
      expect(
        controller.devices.single.headline,
        'All 3 photos on this phone are safe',
      );
    },
  );

  test('emits determinate progress messages from PhoneBackupController batched '
      'hash reconciliation during load', () async {
    final t0 = DateTime(2026, 12, 24, 10);
    final ledger = InMemoryPhoneBackupLedger();
    for (var i = 0; i < 2500; i++) {
      await ledger.record(
        PhoneBackupLedgerEntry(
          assetId: 'photo-$i',
          part: PhoneBackupFile.mainPart,
          modified: t0,
          size: 100,
          sha256: 'sha-$i',
          path: 'Phone backup/photo-$i.jpg',
        ),
      );
    }

    final phone = PhoneBackupController(
      background: FakePhoneBackupBackground.unavailable(),
      openLedger: (_) async => ledger,
      openSessions: (_) async => InMemoryUploadSessionStore(),
      loadSettings: (_) async =>
          const PhoneBackupSettings(enabled: true, phoneName: 'Pixel 8'),
      getSharedLibrary: () async => const SharedLibrary.off(),
      access: ({bool request = false}) async => PhoneBackupAccess.full,
      knownHashesStatus: (hashes) async => BackupHashesResult(
        known: hashes.toSet(),
        indexComplete: true,
        hashEpoch: 99,
      ),
      listDevices: () async => const [],
      listAssets: () async => [
        for (var i = 0; i < 2500; i++)
          PhoneBackupAsset(id: 'photo-$i', modified: t0, created: t0),
      ],
      account: () => (key: 'quark-ada', home: '/users/ada'),
      isSupported: () => true,
    );
    addTearDown(phone.dispose);

    final seenMessages = <String>[];
    final seenFractions = <double?>[];
    late BackupStatusController controller;
    controller = BackupStatusController.forPhone(
      phone,
      deviceId: () async => 'phone-1',
      platform: () => 'android',
      now: () => now,
      reportLibrary:
          (
            id,
            platform,
            library, {
            label,
            backupEnabled,
            targetSerial,
            lastFinishedAt,
          }) async {},
      listStatus: () async => const BackupDevicesStatusResponse(
        library: BackupLibrarySummary(indexComplete: true, hashEpoch: 99),
        devices: [],
      ),
    );
    controller.addListener(() {
      if (controller.progressMessage != null) {
        seenMessages.add(controller.progressMessage!);
        seenFractions.add(controller.progressFraction);
      }
    });
    addTearDown(controller.dispose);

    await controller.load();
    expect(seenMessages, [
      'Checking 0 of 2,500 photos…',
      'Checking 1,000 of 2,500 photos…',
      'Checking 2,000 of 2,500 photos…',
      'Checking 2,500 of 2,500 photos…',
    ]);
    expect(seenFractions, [0.0, 0.4, 0.8, 1.0]);
    expect(controller.progressMessage, isNull);
  });

  test('surfaces Errors.backupStatus when retry throws', () async {
    final controller = BackupStatusController(
      deviceId: () async => 'phone-1',
      platform: () => 'ios',
      now: () => now,
      readLibrary: ({prompt = false}) async => null,
      readLocalRecords: () async => [
        BackupStatusPhotoRecord(
          id: 'fail-1',
          libraryId: 'personal',
          libraryName: 'Personal library',
          fileName: 'IMG_1.JPG',
          modified: now,
          waitingForWifi: true,
        ),
      ],
      reportLibrary:
          (
            id,
            platform,
            library, {
            label,
            backupEnabled,
            targetSerial,
            lastFinishedAt,
          }) async {},
      listStatus: () async => const BackupDevicesStatusResponse(devices: []),
      retryItems: (_) async => throw const ApiException(500),
    );
    addTearDown(controller.dispose);

    await controller.load();
    await controller.retryItem('fail-1');
    expect(controller.errorAction, 'retry that photo');
    expect(
      Errors.backupStatus(controller.error, controller.errorAction),
      isNotEmpty,
    );
    expect(controller.notYetItems.map((i) => i.id), ['fail-1']);
  });

  test('surfaces Errors.backupStatus on load and forget failures', () async {
    final controller = BackupStatusController(
      deviceId: () async => 'phone-1',
      platform: () => 'ios',
      readLibrary: ({prompt = false}) async => null,
      listStatus: () async => throw const ApiException(413),
      forgetDevice: (_) async => throw const ApiException(500),
    );
    addTearDown(controller.dispose);

    await controller.load();
    expect(
      Errors.backupStatus(controller.error, controller.errorAction),
      'Too many photos were checked at once. Try again.',
    );

    await controller.forget('phone-1');
    expect(controller.errorAction, 'remove the device');
  });

  test('PhoneBackupController keeps unavailable and un-indexed hashes safe '
      'without marking them deleted on Quark', () async {
    final ledger = InMemoryPhoneBackupLedger();
    for (final id in ['usb-photo', 'indexing-photo']) {
      await ledger.record(
        PhoneBackupLedgerEntry(
          assetId: id,
          part: PhoneBackupFile.mainPart,
          modified: DateTime(2026),
          size: 100,
          sha256: 'sha-$id',
          path: 'Phone backup/$id.jpg',
        ),
      );
    }

    final controller = PhoneBackupController(
      background: FakePhoneBackupBackground.unavailable(),
      openLedger: (_) async => ledger,
      openSessions: (_) async => InMemoryUploadSessionStore(),
      loadSettings: (_) async =>
          const PhoneBackupSettings(enabled: true, phoneName: 'Pixel 8'),
      access: ({bool request = false}) async => PhoneBackupAccess.full,
      knownHashesStatus: (hashes) async => const BackupHashesResult(
        known: {},
        unavailable: {'sha-usb-photo'},
        indexComplete: false,
        hashEpoch: 7,
      ),
      listDevices: () async => const [],
      listAssets: () async => [
        for (final id in ['usb-photo', 'indexing-photo'])
          PhoneBackupAsset(
            id: id,
            modified: DateTime(2026),
            created: DateTime(2026),
          ),
      ],
      account: () => (key: 'quark-ada', home: '/users/ada'),
      isSupported: () => true,
    );
    addTearDown(controller.dispose);

    await controller.load();
    await controller.checkLibrary();

    expect(controller.hasUnavailableDrive, isTrue);
    expect(controller.isIndexComplete, isFalse);
    expect(controller.lastHashEpoch, 7);
    expect(controller.pending, isEmpty);
    expect(
      ledger.entry('usb-photo', PhoneBackupFile.mainPart)?.removedOnQuark,
      isFalse,
    );
    expect(
      ledger.entry('indexing-photo', PhoneBackupFile.mainPart)?.removedOnQuark,
      isFalse,
    );
  });

  test(
    'loads pending records after checkLibrary on first open and preserves '
    '4,211 of 4,212 safe counts across device and library cards (#6026)',
    () async {
      final t0 = DateTime(2026, 12, 24, 10);
      final t1 = DateTime(2026, 12, 24, 11);
      final ledger = InMemoryPhoneBackupLedger();
      for (var i = 0; i < 4211; i++) {
        await ledger.record(
          PhoneBackupLedgerEntry(
            assetId: 'safe-$i',
            part: PhoneBackupFile.mainPart,
            modified: t0,
            size: 100,
            sha256: 'sha-safe-$i',
            path: 'Phone backup/safe-$i.jpg',
          ),
        );
      }
      // Record an earlier version of edited-1 so status classifies it as edited.
      await ledger.record(
        PhoneBackupLedgerEntry(
          assetId: 'edited-1',
          part: PhoneBackupFile.mainPart,
          modified: t0,
          size: 100,
          sha256: 'sha-edited-old',
          path: 'Phone backup/edited-1.jpg',
        ),
      );

      final phone = PhoneBackupController(
        background: FakePhoneBackupBackground.unavailable(),
        openLedger: (_) async => ledger,
        openSessions: (_) async => InMemoryUploadSessionStore(),
        loadSettings: (_) async => const PhoneBackupSettings(
          enabled: true,
          serial: '',
          phoneName: "Mom's iPhone",
        ),
        getSharedLibrary: () async => const SharedLibrary.off(),
        access: ({bool request = false}) async => PhoneBackupAccess.full,
        knownHashesStatus: (hashes) async => BackupHashesResult(
          known: hashes.toSet(),
          indexComplete: true,
          hashEpoch: 5,
        ),
        listDevices: () async => const [],
        listAssets: () async => [
          for (var i = 0; i < 4211; i++)
            PhoneBackupAsset(id: 'safe-$i', modified: t0, created: t0),
          PhoneBackupAsset(id: 'edited-1', modified: t1, created: t0),
        ],
        account: () => (key: 'quark-ada', home: '/users/ada'),
        isSupported: () => true,
      );
      addTearDown(phone.dispose);

      // Before first load(), phone.pending is null (checkLibrary has not run).
      expect(phone.pending, isNull);

      final reportedCounts = <String>[];
      final status = BackupStatusController.forPhone(
        phone,
        deviceId: () async => 'phone-1',
        platform: () => 'ios',
        now: () => now,
        reportLibrary:
            (
              id,
              platform,
              library, {
              label,
              backupEnabled,
              targetSerial,
              lastFinishedAt,
            }) async {
              reportedCounts.add(
                '${library?.safeCount}/${library?.count}:${library?.pendingCount}',
              );
            },
        listStatus: () async => const BackupDevicesStatusResponse(
          library: BackupLibrarySummary(indexComplete: true, hashEpoch: 5),
          devices: [],
        ),
      );
      addTearDown(status.dispose);

      await status.load();

      expect(reportedCounts, ['4211/4212:1']);
      expect(status.notYetItems.map((i) => i.id), ['edited-1']);
      expect(status.notYetItems.single.reason, 'File changed since upload');
      expect(status.devices.single.headline, '1 not yet on your Quark');
      expect(
        status.devices.single.detail,
        '4,211 of 4,212 photos on this phone are safe.',
      );
      expect(status.libraries.single.headline, '1 not yet on your Quark');
      expect(
        status.libraries.single.detail,
        '4,211 of 4,212 photos are safe. 1 changed since upload.',
      );
    },
  );

  test('retry never marks items safe when PhoneBackupController is offline, '
      'waiting for Wi-Fi, missing drive, or rejected, and updates once '
      'confirmed (#6026)', () async {
    final t0 = DateTime(2026, 12, 24, 10);
    final ledger = InMemoryPhoneBackupLedger();
    await ledger.record(
      PhoneBackupLedgerEntry(
        assetId: 'safe-1',
        part: PhoneBackupFile.mainPart,
        modified: t0,
        size: 8,
        sha256: 'sha-safe-1',
        path: 'Phone backup/safe-1.jpg',
      ),
    );

    var onWifi = false;
    var offline = false;
    var rejectChunks = false;
    var driveOnline = true;
    var settings = const PhoneBackupSettings(
      enabled: true,
      serial: '',
      phoneName: 'Pixel 8',
      wifiOnly: true,
    );
    final uploadClient = FakeResumableUploadClient();
    uploadClient.intercept = (attempt, start, end) async {
      if (offline) throw const SocketException('Network unreachable');
      if (rejectChunks) {
        return const ChunkRejected(statusCode: 500, message: 'server error');
      }
      return null;
    };

    final phone = PhoneBackupController(
      background: FakePhoneBackupBackground.unavailable(),
      client: uploadClient,
      openLedger: (_) async => ledger,
      openSessions: (_) async => InMemoryUploadSessionStore(),
      loadSettings: (_) async => settings,
      getSharedLibrary: () async => const SharedLibrary.off(),
      access: ({bool request = false}) async => PhoneBackupAccess.full,
      isOnWifi: () async => onWifi,
      chunkRetryBackoff: Duration.zero,
      knownHashesStatus: (hashes) async {
        if (offline) throw const SocketException('Network unreachable');
        return BackupHashesResult(
          known: hashes.where((h) => h == 'sha-safe-1').toSet(),
          indexComplete: true,
          hashEpoch: 3,
        );
      },
      setModifiedTime: (path, {serial, required modifiedAt}) async {},
      listDevices: () async => [
        if (driveOnline)
          const StorageDevice(
            name: 'Family Drive',
            serial: 'usb-1',
            devicePath: '/dev/sda1',
            mountPoint: '/mnt/usb-1',
            fileSystem: 'ext4',
            model: 'USB',
            totalBytes: 1000000,
            usedBytes: 100,
            availableBytes: 999900,
            isInternal: false,
            isEnabled: true,
          ),
      ],
      listAssets: () async => [
        PhoneBackupAsset(id: 'safe-1', modified: t0, created: t0),
        PhoneBackupAsset(id: 'pending-1', modified: t0, created: t0),
      ],
      openAsset: (asset) async => PhoneBackupFiles([
        PhoneBackupFile(
          part: PhoneBackupFile.mainPart,
          name: 'IMG_0002.JPG',
          source: FakeUploadChunkSource(8),
          hash: () async => 'sha-${asset.id}',
        ),
      ], release: () async {}),
      account: () => (key: 'quark-ada', home: '/users/ada'),
      isSupported: () => true,
    );
    addTearDown(phone.dispose);

    final reportedSafeCounts = <int?>[];
    final status = BackupStatusController.forPhone(
      phone,
      deviceId: () async => 'phone-1',
      platform: () => 'android',
      now: () => now,
      reportLibrary:
          (
            id,
            platform,
            library, {
            label,
            backupEnabled,
            targetSerial,
            lastFinishedAt,
          }) async {
            reportedSafeCounts.add(library?.safeCount);
          },
      listStatus: () async => const BackupDevicesStatusResponse(
        library: BackupLibrarySummary(indexComplete: true, hashEpoch: 3),
        devices: [],
      ),
    );
    addTearDown(status.dispose);

    await status.load();
    expect(status.notYetItems.map((i) => i.id), ['pending-1']);
    expect(status.devices.single.headline, '1 not yet on your Quark');
    expect(
      status.devices.single.detail,
      '1 of 2 photos on this phone are safe.',
    );

    // 1. Retry while waiting for Wi-Fi.
    await status.retryItem('pending-1');
    expect(status.notYetItems.map((i) => i.id), ['pending-1']);
    expect(status.notYetItems.single.reason, 'Waiting for Wi-Fi');
    expect(status.devices.single.headline, '1 not yet on your Quark');

    // 2. Retry all while target USB drive is unplugged.
    onWifi = true;
    driveOnline = false;
    settings = settings.copyWith(serial: 'usb-1');
    await status.retryAllNotYet();
    expect(status.notYetItems.map((i) => i.id), ['pending-1']);
    expect(status.notYetItems.single.reason, 'Waiting for storage drive');
    expect(
      status.devices.single.headline,
      'Waiting for its storage device to be plugged in',
    );

    // 3. Retry while offline (Quark unreachable).
    driveOnline = true;
    settings = settings.copyWith(serial: '');
    offline = true;
    await status.retryItem('pending-1');
    expect(status.notYetItems.map((i) => i.id), ['pending-1']);
    expect(status.devices.single.headline, '1 not yet on your Quark');

    // 4. Retry when upload chunk is rejected by server (records failure).
    offline = false;
    rejectChunks = true;
    await status.retryItem('pending-1');
    expect(status.notYetItems.map((i) => i.id), ['pending-1']);
    expect(status.notYetItems.single.reason, "Your Quark didn't accept it");
    expect(status.devices.single.headline, "1 couldn't be backed up");
    expect(status.devices.single.detail, '1 photo is safe.');

    // 5. Retry once server accepts upload -> confirmed in ledger, now safe.
    rejectChunks = false;
    await status.retryFailed();
    expect(status.notYetItems, isEmpty);
    expect(
      status.devices.single.headline,
      'All 2 photos on this phone are safe',
    );
    expect(status.libraries.single.headline, 'All 2 photos are safe');
    expect(reportedSafeCounts, [1, 2]);
  });
}
