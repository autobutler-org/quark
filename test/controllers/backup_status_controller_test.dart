import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/backup_status_controller.dart';
import 'package:quark/controllers/phone_backup_controller.dart';
import 'package:quark/models/backup_status.dart';
import 'package:quark/models/phone_backup.dart';
import 'package:quark/models/photo_backup_device.dart';
import 'package:quark/services/phone_backup_background.dart';
import 'package:quark/services/phone_backup_ledger.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/upload_session_record.dart';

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

  test('verifyHashes delegates to injected batched hash checker', () async {
    final controller = BackupStatusController(
      checkHashes: (hashes, {onProgress}) async {
        onProgress?.call(2, 2);
        return BackupHashesResult(
          known: {hashes.first},
          unavailable: {hashes.last},
          indexComplete: true,
          hashEpoch: 42,
        );
      },
    );
    addTearDown(controller.dispose);

    final res = await controller.verifyHashes(['hash-a', 'hash-b']);
    expect(res.known, {'hash-a'});
    expect(res.unavailable, {'hash-b'});
    expect(res.hashEpoch, 42);
    expect(controller.lastVerifiedEpoch, 42);
    expect(controller.progressMessage, isNull);
  });

  test('recomputes every phone and Quark edit/delete transition without a full '
      'rescan across multiple libraries and shared albums', () async {
    var hashChecks = 0;
    final retried = <List<String>>[];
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
        safeCount: 3,
        pendingCount: 0,
        lastFinishedAt: t0,
      ),
      readLocalRecords: () async => [
        BackupStatusPhotoRecord(
          id: 'p1',
          libraryId: 'personal',
          libraryName: 'Personal library',
          libraryKind: BackupLibraryKind.personal,
          fileName: 'IMG_0001.HEIC',
          sha256: 'hash-p1',
          modified: t0,
          uploadedSha256: 'hash-p1',
          uploadedModified: t0,
          isSafe: true,
        ),
        BackupStatusPhotoRecord(
          id: 's1',
          libraryId: 'shared_library',
          libraryName: 'Shared library',
          libraryKind: BackupLibraryKind.sharedLibrary,
          fileName: 'IMG_0002.HEIC',
          sha256: 'hash-s1',
          modified: t0,
          uploadedSha256: 'hash-s1',
          uploadedModified: t0,
          isSafe: true,
        ),
        BackupStatusPhotoRecord(
          id: 'a1',
          libraryId: 'album:7',
          libraryName: 'Summer trip',
          libraryKind: BackupLibraryKind.sharedAlbum,
          fileName: 'IMG_0003.JPG',
          sha256: 'hash-a1',
          modified: t0,
          uploadedSha256: 'hash-a1',
          uploadedModified: t0,
          isSafe: true,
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
              itemCount: 1,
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
      checkHashes: (hashes, {onProgress}) async {
        hashChecks++;
        final list = hashes.toList();
        onProgress?.call(list.length, list.length);
        return BackupHashesResult(
          known: list.toSet(),
          indexComplete: true,
          hashEpoch: 10,
        );
      },
      retryItems: (ids) async => retried.add(List.of(ids)),
    );
    addTearDown(controller.dispose);

    // 1. Initial load verifies hashes once and populates 3 libraries.
    await controller.load();
    expect(hashChecks, 1);
    expect(controller.libraries, hasLength(3));
    expect(controller.notYetItems, isEmpty);
    expect(
      controller.devices.single.headline,
      'All 3 photos on this phone are safe',
    );

    // 2. Second load with unchanged hashEpoch (< 24h) skips full rescan (0 calls).
    await controller.load();
    expect(hashChecks, 1);

    // 3. Phone adds a new photo waiting for Wi-Fi (no rescan).
    controller.applyLocalAdd(
      BackupStatusPhotoRecord(
        id: 'p2',
        libraryId: 'personal',
        libraryName: 'Personal library',
        libraryKind: BackupLibraryKind.personal,
        fileName: 'IMG_0004.HEIC',
        sha256: 'hash-p2',
        modified: t1,
        waitingForWifi: true,
      ),
    );
    expect(hashChecks, 1);
    expect(controller.notYetItems, hasLength(1));
    expect(controller.notYetItems.single.reason, 'Waiting for Wi-Fi');

    // 4. Phone edits a backed-up photo in the shared album -> "File changed since upload" (no rescan).
    controller.applyLocalEdit('a1', modified: t1, newSha256: 'hash-a1-v2');
    expect(hashChecks, 1);
    expect(controller.notYetItems, hasLength(2));
    expect(
      controller.notYetItems.firstWhere((i) => i.id == 'a1').reason,
      'File changed since upload',
    );

    // 5. Filtering by shared album shows only its not-yet item.
    controller.selectLibrary('album:7');
    expect(controller.notYetTitle, 'Not yet in Summer trip');
    expect(controller.notYetItems.map((i) => i.id), ['a1']);
    controller.selectLibrary('album:7'); // toggle off
    expect(controller.notYetItems, hasLength(2));

    // 6. Quark delete marks shared library photo "Deleted on your Quark" (no rescan).
    controller.applyQuarkDelete({'hash-s1'}, newHashEpoch: 11);
    expect(hashChecks, 1);
    expect(
      controller.notYetItems.firstWhere((i) => i.id == 's1').reason,
      'Deleted on your Quark',
    );

    // 7. Quark restore returns it to safe immediately (no rescan).
    controller.applyQuarkRestore({'hash-s1'}, newHashEpoch: 12);
    expect(controller.notYetItems.where((i) => i.id == 's1'), isEmpty);

    // 8. Quark edit preserving original keeps p1 safe (no false deleted).
    controller.applyQuarkEdit(originalSha256: 'hash-p1', newHashEpoch: 13);
    expect(controller.notYetItems.where((i) => i.id == 'p1'), isEmpty);

    // 9. Phone deletes p2 -> immediately leaves not-yet list (no rescan).
    controller.applyLocalDelete('p2');
    expect(controller.notYetItems.map((i) => i.id), ['a1']);

    // 10. Retry action retries a1 and restores all-safe status.
    await controller.retryItem('a1');
    expect(retried, [
      ['a1'],
    ]);
    expect(controller.notYetItems, isEmpty);
    expect(
      controller.devices.single.headline,
      'All 3 photos on this phone are safe',
    );
  });

  test(
    'emits determinate progress messages while checking a large library',
    () async {
      final seenMessages = <String>[];
      final seenFractions = <double?>[];
      late BackupStatusController controller;
      controller = BackupStatusController(
        checkHashes: (hashes, {onProgress}) async {
          onProgress?.call(0, 100000);
          onProgress?.call(1000, 100000);
          onProgress?.call(50000, 100000);
          onProgress?.call(100000, 100000);
          return const BackupHashesResult(
            known: {},
            indexComplete: true,
            hashEpoch: 99,
          );
        },
      );
      controller.addListener(() {
        if (controller.progressMessage != null) {
          seenMessages.add(controller.progressMessage!);
          seenFractions.add(controller.progressFraction);
        }
      });
      addTearDown(controller.dispose);

      await controller.verifyHashes(['h1', 'h2']);
      expect(seenMessages, [
        'Checking 0 of 100,000 photos…',
        'Checking 1,000 of 100,000 photos…',
        'Checking 50,000 of 100,000 photos…',
        'Checking 100,000 of 100,000 photos…',
      ]);
      expect(seenFractions, [0.0, 0.01, 0.5, 1.0]);
      expect(controller.progressMessage, isNull);
    },
  );

  test('surfaces Errors.backupStatus when retry fails', () async {
    final controller = BackupStatusController(
      retryItems: (_) async => throw const ApiException(500),
    );
    addTearDown(controller.dispose);
    controller.setLocalRecords([
      BackupStatusPhotoRecord(
        id: 'fail-1',
        libraryId: 'personal',
        libraryName: 'Personal library',
        fileName: 'IMG_1.JPG',
        sha256: 'h1',
        modified: now,
        waitingForWifi: true,
      ),
    ]);

    await controller.retryItem('fail-1');
    expect(controller.errorAction, 'retry that photo');
    expect(
      Errors.backupStatus(controller.error, controller.errorAction),
      isNotEmpty,
    );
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
      background: const _NoBackground(),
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
}

class _NoBackground implements PhoneBackupBackground {
  const _NoBackground();

  @override
  bool get isAvailable => false;

  @override
  bool get canHandOff => false;

  @override
  void listen({
    required Future<bool> Function(PhoneBackupWake wake) onWake,
    required VoidCallback onStop,
  }) {}

  @override
  Future<void> schedule({
    required bool enabled,
    required bool chargingOnly,
    required bool wifiOnly,
  }) async {}

  @override
  Future<void> progress({
    required String title,
    required String text,
    required bool foreground,
  }) async {}

  @override
  Future<void> requestNotifications() async {}

  @override
  Future<bool> handOff({
    required String id,
    required String sessionId,
    required String path,
    required int offset,
    required int total,
    required bool wifiOnly,
    required Map<String, dynamic> tag,
  }) async => false;

  @override
  Future<({Set<String> inFlight, List<PhoneBackupHandOffResult> finished})>
  takeHandOffs() async => (
    inFlight: const <String>{},
    finished: const <PhoneBackupHandOffResult>[],
  );
}
