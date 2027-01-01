import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/file_browser_controller.dart';
import 'package:quark/pages/file_browser_page.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/storage_service.dart';
import 'package:quark/services/upload_manager.dart';
import 'package:quark/utils/upload_tree_utils.dart';

import '../support/app_settings.dart';
import '../support/fake_quark_http.dart';
import '../support/pump.dart';

/// Coverage for #6092: large folder uploads in Files confirm past 2,000 files,
/// display the real total on the upload chip, allow canceling at any point,
/// and report anything left out both up front and in the final report.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  useFakeQuark();

  late UploadManager uploadManager;
  late List<String> sentNames;
  Completer<void>? gate;

  List<PendingUpload> makeUploads(int count) => List.generate(
    count,
    (i) => PendingUpload(
      relativeDir: 'trip',
      name: 'img_$i.jpg',
      build: () async =>
          http.MultipartFile.fromBytes('files', _bytes, filename: 'img_$i.jpg'),
    ),
  );

  setUp(() async {
    sentNames = [];
    gate = null;
    uploadManager = UploadManager.forTesting(
      concurrency: 2,
      sender:
          ({
            required currentPath,
            required selectedFiles,
            serial,
            conflict,
          }) async {
            if (gate != null) {
              await gate!.future;
            }
            for (final f in selectedFiles) {
              if (f.field == 'files') {
                sentNames.add(f.filename ?? '');
              }
            }
          },
    );

    answerWith((request) {
      final path = request.url.path;
      if (path.endsWith('/storage/devices/status')) {
        return http.Response(
          jsonEncode({
            'devices': [
              {
                'name': 'Built-in',
                'role': 'default-storage',
                'devicePath': '/dev/Built-in',
                'mountPoint': '/mnt/Built-in',
                'isInternal': true,
                'isEnabled': true,
              },
            ],
          }),
          200,
        );
      }
      return http.Response(path.endsWith('/health') ? '{}' : '[]', 200);
    });

    await useTestAppSettings(
      hosts: [HostEntry(name: 'Test', hostAddress: 'http://localhost:8080')],
    );
    StorageService.invalidateDeviceCache();
  });

  tearDown(() {
    if (gate case final g? when !g.isCompleted) {
      g.complete();
    }
    uploadManager.dispose();
    StorageService.invalidateDeviceCache();
  });

  Future<void> pumpFiles(
    WidgetTester tester, {
    required Future<DropFlattenResult> Function() pickFolder,
  }) => pumpApp(
    tester,
    FileBrowserPage(
      controller: FileBrowserController(
        pickFolder: pickFolder,
        isFolderPickerAvailable: () => true,
      ),
      uploadManager: uploadManager,
    ),
    size: const Size(1900, 1000),
    brightness: Brightness.light,
    settle: true,
  );

  Future<void> tapUploadFolder(WidgetTester tester) async {
    await tester.tap(find.byKey(const ValueKey('file_top_bar_upload')));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(MenuItemButton, 'Folder'));
    await tester.pumpAndSettle();
  }

  testWidgets('a folder of 2,000 files uploads immediately with no dialog', (
    tester,
  ) async {
    gate = Completer<void>();
    await pumpFiles(
      tester,
      pickFolder: () async => DropFlattenResult(uploads: makeUploads(2000)),
    );

    await tapUploadFolder(tester);

    expect(find.text('Upload 2,000 files?'), findsNothing);
    expect(uploadManager.isUploading, isTrue);
    expect(uploadManager.total, 2000);
    expect(find.text('0/2000'), findsOneWidget);

    uploadManager.cancel();
    gate!.complete();
    await tester.pump();
    await tester.pumpAndSettle();
  });

  testWidgets('a folder over 2,000 files asks first; dismissing uploads none, '
      'confirming shows the real total on the chip and cancels cleanly', (
    tester,
  ) async {
    gate = Completer<void>();
    final uploads = makeUploads(2500);
    await pumpFiles(
      tester,
      pickFolder: () async => DropFlattenResult(uploads: uploads),
    );

    // First try: dismiss the confirmation dialog.
    await tapUploadFolder(tester);

    expect(find.text('Upload 2,500 files?'), findsOneWidget);
    expect(
      find.text('This can take several hours. You can cancel at any time.'),
      findsOneWidget,
    );
    expect(uploadManager.isUploading, isFalse);
    expect(sentNames, isEmpty);

    await tester.tap(find.byKey(const ValueKey('confirm_large_upload_cancel')));
    await tester.pumpAndSettle();

    expect(uploadManager.isUploading, isFalse);
    expect(sentNames, isEmpty);

    // Second try: confirm the dialog.
    await tapUploadFolder(tester);
    expect(find.text('Upload 2,500 files?'), findsOneWidget);

    await tester.tap(
      find.byKey(const ValueKey('confirm_large_upload_confirm')),
    );
    await tester.pumpAndSettle();

    expect(uploadManager.isUploading, isTrue);
    expect(uploadManager.total, 2500);
    expect(find.text('0/2500'), findsOneWidget);

    // Cancel while workers are in flight: remaining 2,498 queued files drop,
    // the 2 in-flight files finish once released, and the final snackbar
    // names both uploaded and not-attempted counts.
    await tester.tap(find.byKey(const ValueKey('file_top_bar_upload')));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(MenuItemButton, 'Cancel upload'));
    await tester.pump();
    gate!.complete();
    await tester.pump();
    await tester.pumpAndSettle();

    expect(
      find.text('Upload canceled — 2 of 2,500 uploaded, 2,498 not attempted'),
      findsOneWidget,
    );
  });

  testWidgets(
    'skipped items under the threshold are announced at start and in the '
    'final report without an extra dialog',
    (tester) async {
      gate = Completer<void>();
      await pumpFiles(
        tester,
        pickFolder: () async => DropFlattenResult(
          uploads: makeUploads(3),
          skippedTooDeep: 2,
          skippedUnreadable: 1,
        ),
      );

      await tapUploadFolder(tester);

      // No confirmation dialog for 3 files, and the start snackbar immediately
      // tells the user what was left out.
      expect(
        find.byKey(const ValueKey('confirm_large_upload_confirm')),
        findsNothing,
      );
      expect(
        find.text(
          'Skipped 2 folders nested deeper than 16 levels; '
          'Skipped 1 unreadable item',
        ),
        findsOneWidget,
      );

      gate!.complete();
      await tester.pump();
      await tester.pumpAndSettle();

      expect(
        find.text(
          'Uploaded 3 files — Skipped 2 folders nested deeper than 16 levels; '
          'Skipped 1 unreadable item',
        ),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'when the file ceiling is hit, the dialog names the skipped count before '
    'uploading and the final report repeats it',
    (tester) async {
      await pumpFiles(
        tester,
        pickFolder: () async => DropFlattenResult(
          uploads: makeUploads(4),
          truncated: true,
          skippedOverLimit: 6,
          maxFiles: 4,
        ),
      );

      await tapUploadFolder(tester);

      expect(find.text('Upload 4 files?'), findsOneWidget);
      expect(
        find.text(
          'Skipped 6 files over the 4-file limit. You can cancel at any time.',
        ),
        findsOneWidget,
      );
      expect(sentNames, isEmpty);

      await tester.tap(
        find.byKey(const ValueKey('confirm_large_upload_confirm')),
      );
      await tester.pump();
      await tester.pumpAndSettle();

      expect(sentNames, hasLength(4));
      expect(
        find.text('Uploaded 4 files — Skipped 6 files over the 4-file limit'),
        findsOneWidget,
      );
    },
  );
}

final _bytes = Uint8List.fromList([1, 2, 3]);
