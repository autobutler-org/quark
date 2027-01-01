import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/backup_status.dart';
import 'package:quark/models/phone_backup.dart';
import 'package:quark/models/photo_backup_device.dart';
import 'package:quark/utils/backup_status_verdict.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

void main() {
  final now = DateTime.utc(2026, 12, 24, 12);

  group('photoBackupDeviceVerdict', () {
    test('priority 1: denied photo access', () {
      final local = photoBackupDeviceVerdict(
        name: "Mom's iPhone",
        isThisDevice: true,
        now: now,
        access: BackupLibraryAccess.denied,
        pendingCount: 38,
      );
      expect(local.tone, BackupStatusTone.warning);
      expect(local.headline, "Quark can't see this phone's photos");

      final remote = photoBackupDeviceVerdict(
        name: "Mom's iPhone",
        isThisDevice: false,
        now: now,
        access: BackupLibraryAccess.denied,
      );
      expect(remote.headline, "Mom's iPhone hasn't allowed photo access");
    });

    test('priority 2: unplugged target USB drive', () {
      final local = photoBackupDeviceVerdict(
        name: "Mom's iPhone",
        isThisDevice: true,
        now: now,
        access: BackupLibraryAccess.full,
        targetDriveOnline: false,
        targetDriveName: 'Family Drive',
      );
      expect(local.tone, BackupStatusTone.warning);
      expect(local.headline, 'Waiting for Family Drive to be plugged in');

      final remote = photoBackupDeviceVerdict(
        name: "Mom's iPhone",
        isThisDevice: false,
        now: now,
        targetDriveOnline: false,
        targetDriveName: 'Family Drive',
      );
      expect(remote.headline, "Mom's iPhone is waiting for Family Drive");
    });

    test('priority 3: actively uploading on this phone', () {
      final verdict = photoBackupDeviceVerdict(
        name: 'Pixel 8',
        isThisDevice: true,
        now: now,
        access: BackupLibraryAccess.full,
        backupEnabled: true,
        isUploading: true,
        libraryCount: 4212,
        safeCount: 4174,
        pendingCount: 38,
      );
      expect(verdict.tone, BackupStatusTone.progress);
      expect(verdict.headline, 'Backing up 4,174 of 4,212');
      expect(verdict.detail, '38 left');
    });

    test('priority 4: failed items offer Retry all on this phone', () {
      final verdict = photoBackupDeviceVerdict(
        name: 'Pixel 8',
        isThisDevice: true,
        now: now,
        access: BackupLibraryAccess.full,
        backupEnabled: true,
        safeCount: 4171,
        failedCount: 3,
      );
      expect(verdict.tone, BackupStatusTone.error);
      expect(verdict.headline, "3 couldn't be backed up");
      expect(verdict.detail, '4,171 photos are safe.');
      expect(verdict.canRetryAll, isTrue);
    });

    test('priority 5: remote deletions on Quark after last check-in', () {
      final verdict = photoBackupDeviceVerdict(
        name: "Mom's iPhone",
        isThisDevice: false,
        now: now,
        access: BackupLibraryAccess.full,
        safeCount: 4212,
        deletedSinceReport: 12,
        checkedAt: now.subtract(const Duration(hours: 3)),
      );
      expect(verdict.tone, BackupStatusTone.warning);
      expect(
        verdict.headline,
        "12 photos from Mom's iPhone were deleted on your Quark",
      );
      expect(verdict.detail, contains('Checked 3 hours ago.'));
    });

    test('priority 6: pending items show "38 not yet" chip and headline', () {
      final local = photoBackupDeviceVerdict(
        name: "Mom's iPhone",
        isThisDevice: true,
        now: now,
        access: BackupLibraryAccess.full,
        backupEnabled: true,
        libraryCount: 4250,
        safeCount: 4212,
        pendingCount: 38,
        removedOnQuarkCount: 5,
      );
      expect(local.tone, BackupStatusTone.warning);
      expect(local.headline, '38 not yet on your Quark');
      expect(local.pendingLabel, '38 not yet');
      expect(local.bannerText, '38 not yet');
      expect(
        local.detail,
        '4,212 of 4,250 photos on this phone are safe. '
        '5 deleted on your Quark.',
      );
      expect(local.canBackUpNow, isTrue);
    });

    test('priority 7: iCloud-only items remaining after local items safe', () {
      final verdict = photoBackupDeviceVerdict(
        name: "Mom's iPhone",
        isThisDevice: true,
        now: now,
        access: BackupLibraryAccess.full,
        backupEnabled: true,
        safeCount: 4180,
        pendingCount: 0,
        waitingICloudCount: 32,
      );
      expect(verdict.tone, BackupStatusTone.info);
      expect(
        verdict.headline,
        '4,180 photos on this phone are safe · 32 are only in iCloud',
      );
    });

    test('priority 8: stale after 7 days without a backup', () {
      final verdict = photoBackupDeviceVerdict(
        name: "Mom's iPhone",
        isThisDevice: true,
        now: now,
        access: BackupLibraryAccess.full,
        backupEnabled: true,
        safeCount: 4212,
        pendingCount: 0,
        lastFinishedAt: now.subtract(const Duration(days: 9)),
      );
      expect(verdict.tone, BackupStatusTone.warning);
      expect(verdict.headline, "This phone hasn't backed up in 9 days");
    });

    test('priority 9: limited photo access never claims whole phone', () {
      final verdict = photoBackupDeviceVerdict(
        name: "Mom's iPhone",
        isThisDevice: true,
        now: now,
        access: BackupLibraryAccess.limited,
        backupEnabled: true,
        libraryCount: 840,
        safeCount: 840,
        pendingCount: 0,
        lastFinishedAt: now.subtract(const Duration(hours: 2)),
      );
      expect(verdict.tone, BackupStatusTone.info);
      expect(verdict.headline, 'All 840 photos you shared with Quark are safe');
      expect(verdict.canChangeAccess, isTrue);
    });

    test('priority 10: browser / unsupported library', () {
      final verdict = photoBackupDeviceVerdict(
        name: 'Web browser',
        isThisDevice: true,
        now: now,
        access: BackupLibraryAccess.unsupported,
        photoCount: 412,
        lastUploadAt: DateTime.utc(2026, 10, 14),
      );
      expect(verdict.tone, BackupStatusTone.neutral);
      expect(verdict.headline, '412 photos copied from this browser');
      expect(verdict.detail, contains('Last copied Oct 14, 2026.'));
    });

    test('priority 11: backup off with nothing safe', () {
      final verdict = photoBackupDeviceVerdict(
        name: 'Pixel 8',
        isThisDevice: true,
        now: now,
        access: BackupLibraryAccess.full,
        backupEnabled: false,
        safeCount: 0,
      );
      expect(verdict.tone, BackupStatusTone.neutral);
      expect(verdict.headline, 'Phone backup is off');
    });

    test('priority 12: offline check on this phone', () {
      final verdict = photoBackupDeviceVerdict(
        name: "Mom's iPhone",
        isThisDevice: true,
        now: now,
        access: BackupLibraryAccess.full,
        backupEnabled: true,
        safeCount: 4212,
        pendingCount: 0,
        lastFinishedAt: now.subtract(const Duration(days: 1)),
        isQuarkUnverified: true,
      );
      expect(verdict.tone, BackupStatusTone.neutral);
      expect(verdict.headline, '4,212 photos were safe as of yesterday');
      expect(verdict.bannerText, '4,212 photos safe as of yesterday · Offline');
    });

    test('priority 13: full verified safe headline matches plain words', () {
      final verdict = photoBackupDeviceVerdict(
        name: "Mom's iPhone",
        isThisDevice: true,
        now: now,
        access: BackupLibraryAccess.full,
        backupEnabled: true,
        libraryCount: 4212,
        safeCount: 4212,
        pendingCount: 0,
        lastFinishedAt: now.subtract(const Duration(hours: 2)),
      );
      expect(verdict.tone, BackupStatusTone.safe);
      expect(verdict.headline, 'All 4,212 photos on this phone are safe');
      expect(
        verdict.bannerText,
        'All 4,212 photos on this phone are safe · 2 hours ago',
      );
      expect(verdict.pendingLabel, isNull);

      final empty = photoBackupDeviceVerdict(
        name: "Mom's iPhone",
        isThisDevice: true,
        now: now,
        access: BackupLibraryAccess.full,
        backupEnabled: true,
        libraryCount: 0,
        safeCount: 0,
      );
      expect(empty.headline, 'No photos on this phone yet');
    });

    test('maps server PhotoBackupDevice with label into item', () {
      final item = backupStatusItemFromDevice(
        PhotoBackupDevice(
          id: 'phone-1',
          label: "Mom's iPhone",
          platform: 'ios',
          backupEnabled: true,
          photoCount: 4212,
          lastFinishedAt: now.subtract(const Duration(hours: 2)),
          library: DeviceLibrary(
            access: BackupLibraryAccess.full,
            count: 4212,
            safeCount: 4212,
            pendingCount: 0,
            checkedAt: now.subtract(const Duration(hours: 2)),
          ),
        ),
        isThisDevice: false,
        now: now,
      );
      expect(item.name, "Mom's iPhone");
      expect(item.headline, "Mom's iPhone: all 4,212 photos were safe");
      expect(item.tone, BackupStatusTone.safe);
    });

    test('classifies every not-yet reason with plain-English copy', () {
      final t0 = DateTime.utc(2026, 12, 24, 10);
      final t1 = DateTime.utc(2026, 12, 24, 11);

      final wifi = BackupStatusPhotoRecord(
        id: '1',
        libraryId: 'personal',
        libraryName: 'Personal library',
        fileName: 'a.jpg',
        sha256: 'h1',
        modified: t0,
        waitingForWifi: true,
      );
      expect(
        Errors.backupStatusNotYetReason(backupStatusNotYetReasonOf(wifi)),
        'Waiting for Wi-Fi',
      );

      final edited = BackupStatusPhotoRecord(
        id: '2',
        libraryId: 'personal',
        libraryName: 'Personal library',
        fileName: 'b.jpg',
        sha256: 'h2-new',
        modified: t1,
        uploadedSha256: 'h2-old',
        uploadedModified: t0,
      );
      expect(
        Errors.backupStatusNotYetReason(backupStatusNotYetReasonOf(edited)),
        'File changed since upload',
      );

      final deleted = BackupStatusPhotoRecord(
        id: '3',
        libraryId: 'personal',
        libraryName: 'Personal library',
        fileName: 'c.jpg',
        sha256: 'h3',
        modified: t0,
        removedOnQuark: true,
      );
      expect(
        Errors.backupStatusNotYetReason(backupStatusNotYetReasonOf(deleted)),
        'Deleted on your Quark',
      );

      final failed = BackupStatusPhotoRecord(
        id: '4',
        libraryId: 'personal',
        libraryName: 'Personal library',
        fileName: 'd.jpg',
        sha256: 'h4',
        modified: t0,
        failureReason: PhoneBackupFailureReason.mismatch,
      );
      expect(
        Errors.backupStatusNotYetReason(backupStatusNotYetReasonOf(failed)),
        "It didn't reach your Quark intact",
      );
    });

    test('formats large-library checking and index progress messages', () {
      expect(
        backupStatusProgressMessage(12000, 100000),
        'Checking 12,000 of 100,000 photos…',
      );
      expect(
        backupStatusIndexProgressMessage(
          const BackupLibrarySummary(
            indexComplete: false,
            indexIndexed: 8400,
            indexTotal: 12100,
          ),
        ),
        'Finishing library check (8,400 of 12,100 checked).',
      );
      expect(
        backupStatusIndexProgressMessage(
          const BackupLibrarySummary(indexComplete: true),
        ),
        isNull,
      );
    });

    test('builds per-library items for local records and shared albums', () {
      final mixed = backupStatusLibraryItemFromRecords(
        id: 'personal',
        name: 'Personal library',
        kind: BackupLibraryKind.personal,
        baseSafeCount: 4211,
        records: [
          BackupStatusPhotoRecord(
            id: 'pending-1',
            libraryId: 'personal',
            libraryName: 'Personal library',
            fileName: 'IMG_4212.JPG',
            modified: now,
            waitingForWifi: true,
          ),
        ],
      );
      expect(mixed.headline, '1 not yet on your Quark');
      expect(
        mixed.detail,
        '4,211 of 4,212 photos are safe. 1 waiting for Wi-Fi.',
      );

      final allSafe = backupStatusLibraryItemFromRecords(
        id: 'personal',
        name: 'Personal library',
        kind: BackupLibraryKind.personal,
        baseSafeCount: 4212,
        records: const [],
      );
      expect(allSafe.headline, 'All 4,212 photos are safe');
      expect(allSafe.tone, BackupStatusTone.safe);

      final albumItem = backupStatusLibraryItemFromBucket(
        const BackupLibraryBucket(
          id: 'album:5',
          name: 'Summer trip',
          kind: BackupLibraryKind.sharedAlbum,
          itemCount: 42,
          ownerUsername: 'bob',
        ),
      );
      expect(albumItem.kindLabel, 'Shared album');
      expect(albumItem.headline, '42 photos on your Quark');
      expect(albumItem.detail, 'Shared by bob');
    });
  });
}
