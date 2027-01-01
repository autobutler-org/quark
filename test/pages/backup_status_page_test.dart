import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/backup_status_controller.dart';
import 'package:quark/controllers/phone_backup_controller.dart';
import 'package:quark/models/backup_status.dart';
import 'package:quark/models/phone_backup.dart';
import 'package:quark/models/photo_backup_device.dart';
import 'package:quark/models/shared_library.dart';
import 'package:quark/pages/photo_backup_page.dart';
import 'package:quark/router.dart';
import 'package:quark/services/phone_backup_ledger.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/upload_session_record.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/fake_phone_backup_background.dart';
import '../support/fake_resumable_upload.dart';
import '../support/tap_target_guidelines.dart' show setViewport;

void main() {
  final now = DateTime.utc(2026, 12, 24, 12);

  for (final size in const [Size(360, 640), Size(1280, 800)]) {
    testWidgets('shows plain-English per-phone status and opens pending list '
        '(${size.width.toInt()} wide)', (tester) async {
      setViewport(tester, size);
      final controller = BackupStatusController(
        deviceId: () async => 'phone-1',
        platform: () => 'ios',
        now: () => now,
        readLocalPhone: () async => LocalPhoneBackupSnapshot(
          label: "Mom's iPhone",
          backupEnabled: true,
          access: BackupLibraryAccess.full,
          libraryCount: 4250,
          safeCount: 4212,
          pendingCount: 38,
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
            }) async {},
        listStatus: () async => BackupDevicesStatusResponse(
          devices: [
            PhotoBackupDevice(
              id: 'phone-2',
              label: "Dad's Pixel",
              platform: 'android',
              backupEnabled: true,
              library: DeviceLibrary(
                access: BackupLibraryAccess.full,
                count: 4212,
                safeCount: 4212,
                pendingCount: 0,
                checkedAt: now.subtract(const Duration(hours: 1)),
              ),
            ),
          ],
        ),
      );
      addTearDown(controller.dispose);

      final router = GoRouter(
        routes: [
          GoRoute(
            path: '/',
            builder: (_, _) => PhotoBackupPage(statusController: controller),
          ),
          GoRoute(
            path: AppRoutes.phoneBackupPending,
            builder: (_, _) => const Scaffold(body: Text('pending screen')),
          ),
        ],
      );
      addTearDown(router.dispose);

      await tester.pumpWidget(
        MaterialApp.router(
          theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
          routerConfig: router,
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('38 not yet on your Quark'), findsOneWidget);
      expect(find.text('38 not yet'), findsOneWidget);
      expect(
        find.text("Dad's Pixel: all 4,212 photos were safe"),
        findsOneWidget,
      );

      await tester.tap(
        find.byKey(const ValueKey('backup_status_pending_phone-1')),
      );
      await tester.pumpAndSettle();
      expect(find.text('pending screen'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('displays Errors.backupStatus message when load fails', (
    tester,
  ) async {
    setViewport(tester, const Size(390, 844));
    final controller = BackupStatusController(
      deviceId: () async => 'phone-1',
      platform: () => 'web',
      readLibrary: ({prompt = false}) async => null,
      listStatus: () async => throw const ApiException(413),
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
        home: PhotoBackupPage(statusController: controller),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.text(Errors.backupStatus(const ApiException(413), 'check')),
      findsOneWidget,
    );
  });

  for (final size in const [Size(360, 640), Size(1280, 800)]) {
    testWidgets('shows per-library view, not-yet reasons, and retry action '
        '(${size.width.toInt()} wide)', (tester) async {
      setViewport(tester, size);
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
          libraryCount: 2,
          safeCount: 0,
          pendingCount: 2,
          lastFinishedAt: t0,
        ),
        readLocalRecords: () async => [
          BackupStatusPhotoRecord(
            id: 'wifi-1',
            libraryId: 'personal',
            libraryName: 'Personal library',
            libraryKind: BackupLibraryKind.personal,
            fileName: 'IMG_4812.HEIC',
            sha256: 'h-wifi',
            modified: t1,
            waitingForWifi: true,
          ),
          BackupStatusPhotoRecord(
            id: 'edit-1',
            libraryId: 'album:9',
            libraryName: 'Summer trip',
            libraryKind: BackupLibraryKind.sharedAlbum,
            fileName: 'IMG_4815.JPG',
            sha256: 'h-edit-v2',
            modified: t1,
            uploadedSha256: 'h-edit-v1',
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
          library: BackupLibrarySummary(indexComplete: true, hashEpoch: 3),
          devices: [],
        ),
        retryItems: (ids) async {
          retried.add(List.of(ids));
          return ids.toSet();
        },
      );
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
          home: PhotoBackupPage(statusController: controller),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Personal library'), findsWidgets);
      expect(find.text('Summer trip'), findsOneWidget);
      expect(find.text('Shared album'), findsOneWidget);
      expect(find.text('Waiting for Wi-Fi · Personal library'), findsOneWidget);
      expect(
        find.text('File changed since upload · Summer trip'),
        findsOneWidget,
      );

      // Tap Summer trip library card to filter not-yet list to that shared album.
      await tester.tap(
        find.byKey(const ValueKey('backup_status_library_card_album:9')),
      );
      await tester.pumpAndSettle();
      expect(find.text('Not yet in Summer trip'), findsOneWidget);
      expect(find.text('Waiting for Wi-Fi · Personal library'), findsNothing);

      // Tap Retry on IMG_4815.JPG (scroll into view on narrow phone viewport).
      final retryButton = find.byKey(
        const ValueKey('backup_status_not_yet_retry_edit-1'),
      );
      await tester.ensureVisible(retryButton);
      await tester.pumpAndSettle();
      await tester.tap(retryButton);
      await tester.pumpAndSettle();
      expect(retried, [
        ['edit-1'],
      ]);
      expect(tester.takeException(), isNull);
    });
  }

  for (final size in const [Size(360, 640), Size(1280, 800)]) {
    testWidgets(
      'preserves 4,211 of 4,212 counts on first open and keeps unconfirmed '
      'retry in not-yet until upload lands (${size.width.toInt()} wide)',
      (tester) async {
        setViewport(tester, size);
        final t0 = DateTime(2026, 12, 24, 10);
        final ledger = InMemoryPhoneBackupLedger();
        for (var i = 0; i < 4211; i++) {
          await ledger.record(
            PhoneBackupLedgerEntry(
              assetId: 'safe-$i',
              part: PhoneBackupFile.mainPart,
              modified: t0,
              size: 8,
              sha256: 'sha-safe-$i',
              path: 'Phone backup/safe-$i.jpg',
            ),
          );
        }

        var onWifi = false;
        final uploadClient = FakeResumableUploadClient();
        final phone = PhoneBackupController(
          background: FakePhoneBackupBackground.unavailable(),
          client: uploadClient,
          openLedger: (_) async => ledger,
          openSessions: (_) async => InMemoryUploadSessionStore(),
          loadSettings: (_) async => const PhoneBackupSettings(
            enabled: true,
            serial: '',
            phoneName: "Mom's iPhone",
            wifiOnly: true,
          ),
          getSharedLibrary: () async => const SharedLibrary.off(),
          access: ({bool request = false}) async => PhoneBackupAccess.full,
          isOnWifi: () async => onWifi,
          chunkRetryBackoff: Duration.zero,
          knownHashesStatus: (hashes) async => BackupHashesResult(
            known: hashes.where((h) => h.startsWith('sha-safe-')).toSet(),
            indexComplete: true,
            hashEpoch: 4,
          ),
          setModifiedTime: (path, {serial, required modifiedAt}) async {},
          listDevices: () async => const [],
          listAssets: () async => [
            for (var i = 0; i < 4211; i++)
              PhoneBackupAsset(id: 'safe-$i', modified: t0, created: t0),
            PhoneBackupAsset(id: 'pending-1', modified: t0, created: t0),
          ],
          openAsset: (asset) async => PhoneBackupFiles([
            PhoneBackupFile(
              part: PhoneBackupFile.mainPart,
              name: 'IMG_4212.JPG',
              source: FakeUploadChunkSource(8),
              hash: () async => 'sha-${asset.id}',
            ),
          ], release: () async {}),
          account: () => (key: 'quark-ada', home: '/users/ada'),
          isSupported: () => true,
        );
        addTearDown(phone.dispose);

        final controller = BackupStatusController.forPhone(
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
              }) async {},
          listStatus: () async => const BackupDevicesStatusResponse(
            library: BackupLibrarySummary(indexComplete: true, hashEpoch: 4),
            devices: [],
          ),
        );
        addTearDown(controller.dispose);

        await tester.pumpWidget(
          MaterialApp(
            theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
            home: PhotoBackupPage(statusController: controller),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('4,211 of 4,212 photos are safe.'), findsOneWidget);
        await tester.scrollUntilVisible(
          find.text('4,211 of 4,212 photos on this phone are safe.'),
          200,
        );
        expect(
          find.text('4,211 of 4,212 photos on this phone are safe.'),
          findsOneWidget,
        );
        expect(find.text('0 of 1 photos are safe.'), findsNothing);

        // Retry while off Wi-Fi must not fake success.
        final retryButton = find.byKey(
          const ValueKey('backup_status_not_yet_retry_pending-1'),
        );
        await tester.scrollUntilVisible(retryButton, -200);
        await tester.ensureVisible(retryButton);
        await tester.pumpAndSettle();
        await tester.tap(retryButton);
        await tester.pumpAndSettle();

        expect(
          find.text('Waiting for Wi-Fi · Personal library'),
          findsOneWidget,
        );
        expect(
          find.text('All 4,212 photos on this phone are safe'),
          findsNothing,
        );

        // Connect Wi-Fi and retry -> upload lands and status becomes all-safe.
        onWifi = true;
        await tester.tap(retryButton);
        await tester.pumpAndSettle();

        expect(find.text('All 4,212 photos are safe'), findsOneWidget);
        await tester.scrollUntilVisible(
          find.text('All 4,212 photos on this phone are safe'),
          200,
        );
        expect(
          find.text('All 4,212 photos on this phone are safe'),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      },
    );
  }
}
