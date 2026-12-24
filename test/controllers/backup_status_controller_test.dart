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
      checkHashes: (hashes) async => BackupHashesResult(
        known: {hashes.first},
        unavailable: {hashes.last},
        indexComplete: true,
        hashEpoch: 42,
      ),
    );
    addTearDown(controller.dispose);

    final res = await controller.verifyHashes(['hash-a', 'hash-b']);
    expect(res.known, {'hash-a'});
    expect(res.unavailable, {'hash-b'});
    expect(res.hashEpoch, 42);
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
