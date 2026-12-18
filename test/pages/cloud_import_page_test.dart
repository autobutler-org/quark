import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/cloud_import_controller.dart';
import 'package:quark/models/job.dart';
import 'package:quark/models/takeout_import.dart';
import 'package:quark/pages/cloud_import_page.dart';
import 'package:quark/router.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/services/storage_service.dart';
import 'package:quark/utils/upload_tree_utils.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/tap_target_guidelines.dart';

void main() {
  const internalDrive = StorageDevice(
    name: 'Internal storage',
    devicePath: '/dev/sda',
    mountPoint: '/data',
    fileSystem: 'ext4',
    totalBytes: 1000000,
    usedBytes: 200000,
    availableBytes: 800000,
    isInternal: true,
    isEnabled: true,
    role: 'default-storage',
  );

  PendingUpload fakeZip(String name) => PendingUpload(
    relativeDir: '',
    name: name,
    sizeBytes: 2048,
    build: () async =>
        http.MultipartFile.fromBytes('files', Uint8List(16), filename: name),
  );

  testWidgets('walks through all 4 steps and navigates to Photos and Files', (
    tester,
  ) async {
    setViewport(tester, const Size(1280, 800));
    final fixedNow = DateTime(2026, 12, 17);
    final launchedUrls = <String>[];
    String? navigatedTo;

    final controller = CloudImportController(
      listDevices: () async => const [internalDrive],
      pickZipFiles: () async => [fakeZip('takeout-20261217T100000Z-001.zip')],
      createFolder: (path, name, {serial}) async {},
      uploadWhole:
          (
            uploadPath,
            files, {
            serial,
            overwrite = false,
            keepBoth = false,
          }) async => ['$uploadPath/${files.first.filename}'],
      startTakeoutImport: (archivePath, {serial}) async => QueuedTakeoutImport(
        jobId: 12,
        deviceSerial: '',
        relPath: 'Google Takeout 2026-12-17/Google Photos',
        archives: [archivePath],
      ),
      listJobs: ({required kinds}) async => [
        Job(
          id: 12,
          kind: JobKinds.takeoutImport,
          name: 'Import Google Photos',
          status: JobStatus.completed,
          progress: 1,
          createdAt: fixedNow,
        ),
      ],
      events: () => const Stream<FileEvent>.empty(),
      now: () => fixedNow,
      pollInterval: const Duration(milliseconds: 10),
    );
    addTearDown(controller.dispose);

    final testRouter = GoRouter(
      initialLocation: AppRoutes.cloudImport,
      routes: [
        GoRoute(
          path: AppRoutes.cloudImport,
          builder: (_, _) => CloudImportPage(
            controller: controller,
            onLaunchUrl: (url) async => launchedUrls.add(url),
          ),
        ),
        GoRoute(
          path: AppRoutes.photos,
          builder: (_, state) {
            navigatedTo = state.uri.toString();
            return const Scaffold(body: Text('Photos destination'));
          },
        ),
        GoRoute(
          path: '${AppRoutes.files}/:path(.*)',
          builder: (_, state) {
            navigatedTo = state.uri.toString();
            return const Scaffold(body: Text('Files destination'));
          },
        ),
      ],
    );
    addTearDown(testRouter.dispose);

    await tester.pumpWidget(
      MaterialApp.router(
        theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
        routerConfig: testRouter,
      ),
    );
    await tester.pumpAndSettle();

    // Step 1: pick Google Takeout and advance.
    expect(find.byKey(const ValueKey('cloud_import_page')), findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey('cloud_import_provider_googleTakeout')),
    );
    await tester.pump();
    await tester.tap(
      find.byKey(const ValueKey('cloud_import_next_instructions')),
    );
    await tester.pumpAndSettle();

    // Step 2: open external link and advance.
    await tester.tap(
      find.byKey(const ValueKey('cloud_import_open_export_url')),
    );
    expect(launchedUrls, ['https://takeout.google.com']);
    await tester.tap(find.byKey(const ValueKey('cloud_import_next_upload')));
    await tester.pumpAndSettle();

    // Step 3: pick a Takeout zip and start import.
    await tester.tap(find.byKey(const ValueKey('cloud_import_pick_files')));
    await tester.pumpAndSettle();
    expect(find.text('takeout-20261217T100000Z-001.zip'), findsOneWidget);

    final startButton = find.byKey(const ValueKey('cloud_import_start'));
    await tester.ensureVisible(startButton);
    await tester.tap(startButton);
    await tester.pumpAndSettle();

    // Step 4: done state.
    expect(
      find.byKey(const ValueKey('cloud_import_done_card')),
      findsOneWidget,
    );
    expect(
      find.text('Saved in Google Takeout 2026-12-17/Google Photos'),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const ValueKey('cloud_import_open_files')));
    await tester.pumpAndSettle();
    expect(find.text('Files destination'), findsOneWidget);
    expect(
      navigatedTo,
      AppRoutes.filesPath('Google Takeout 2026-12-17/Google Photos'),
    );
  });

  testWidgets('Open in Photos navigates to /photos and Import more resets', (
    tester,
  ) async {
    setViewport(tester, const Size(360, 640));
    final fixedNow = DateTime(2026, 12, 17);
    final controller = CloudImportController(
      listDevices: () async => const [internalDrive],
      pickZipFiles: () async => [fakeZip('icloud.zip')],
      createFolder: (path, name, {serial}) async {},
      uploadWhole:
          (
            uploadPath,
            files, {
            serial,
            overwrite = false,
            keepBoth = false,
          }) async => ['$uploadPath/${files.first.filename}'],
      listArchiveEntries: (filePath, {subPath = '', serial}) async => const [],
      extractFile: (path, {serial}) async {},
      now: () => fixedNow,
    );
    addTearDown(controller.dispose);

    final testRouter = GoRouter(
      initialLocation: AppRoutes.cloudImport,
      routes: [
        GoRoute(
          path: AppRoutes.cloudImport,
          builder: (_, _) => CloudImportPage(controller: controller),
        ),
        GoRoute(
          path: AppRoutes.photos,
          builder: (_, _) => const Scaffold(body: Text('Photos screen')),
        ),
      ],
    );
    addTearDown(testRouter.dispose);

    await tester.pumpWidget(
      MaterialApp.router(
        theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
        routerConfig: testRouter,
      ),
    );
    await tester.pumpAndSettle();

    await expectTapTargetGuidelines(tester);

    controller.selectProvider(CloudImportProviderId.appleICloud);
    controller.nextStep();
    controller.nextStep();
    await tester.pumpAndSettle();
    await controller.pickFiles();
    await controller.startImport();
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('cloud_import_done_card')),
      findsOneWidget,
    );

    final moreBtn = find.byKey(const ValueKey('cloud_import_more'));
    await tester.ensureVisible(moreBtn);
    await tester.tap(moreBtn);
    await tester.pumpAndSettle();
    expect(controller.step, CloudImportStep.chooseProvider);
    expect(controller.files, isEmpty);

    // Run again and verify Open in Photos navigation.
    controller.selectProvider(CloudImportProviderId.appleICloud);
    controller.nextStep();
    controller.nextStep();
    await controller.pickFiles();
    await controller.startImport();
    await tester.pumpAndSettle();

    final photosBtn = find.byKey(const ValueKey('cloud_import_open_photos'));
    await tester.ensureVisible(photosBtn);
    await tester.tap(photosBtn);
    await tester.pumpAndSettle();
    expect(find.text('Photos screen'), findsOneWidget);
  });
}
