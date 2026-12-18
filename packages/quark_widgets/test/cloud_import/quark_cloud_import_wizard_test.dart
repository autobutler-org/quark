import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

void main() {
  const drives = [
    UploadTarget(
      serial: '',
      name: 'Internal storage',
      isInternal: true,
      isDefault: true,
    ),
    UploadTarget(
      serial: 'USB-1',
      name: 'Passport 2TB',
      mountPoint: '/mnt/passport',
    ),
  ];

  const sampleFiles = [
    CloudImportFile(
      id: 'f1',
      name: 'takeout-20261217T100000Z-001.zip',
      sizeBytes: 2147483648,
    ),
    CloudImportFile(
      id: 'f2',
      name: 'takeout-20261217T100000Z-002.zip',
      sizeBytes: 524288000,
    ),
  ];

  Widget buildWizard({
    required CloudImportStep step,
    CloudImportProviderId? selectedProviderId =
        CloudImportProviderId.googleTakeout,
    List<UploadTarget> drivesList = drives,
    bool drivesLoading = false,
    String? drivesError,
    VoidCallback? onRetryDrives,
    String? selectedDriveSerial = '',
    String targetFolderName = 'Google Takeout 2026-12-17',
    List<CloudImportFile> files = sampleFiles,
    String? fileWarning,
    String? validationError,
    CloudImportProgress progress = const CloudImportProgress(),
    ValueChanged<CloudImportProviderId>? onSelectProvider,
    VoidCallback? onNextStep,
    VoidCallback? onPreviousStep,
    ValueChanged<String>? onOpenExportUrl,
    ValueChanged<String>? onSelectDrive,
    ValueChanged<String>? onTargetFolderChanged,
    VoidCallback? onPickFiles,
    ValueChanged<String>? onRemoveFile,
    VoidCallback? onStartImport,
    VoidCallback? onCancelImport,
    VoidCallback? onRetryImport,
    VoidCallback? onBackToFiles,
    VoidCallback? onOpenPhotos,
    VoidCallback? onOpenFiles,
    VoidCallback? onImportMore,
  }) {
    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: QuarkCloudImportWizard(
        step: step,
        selectedProviderId: selectedProviderId,
        drives: drivesList,
        drivesLoading: drivesLoading,
        drivesError: drivesError,
        onRetryDrives: onRetryDrives,
        selectedDriveSerial: selectedDriveSerial,
        targetFolderName: targetFolderName,
        files: files,
        fileWarning: fileWarning,
        validationError: validationError,
        progress: progress,
        onSelectProvider: onSelectProvider ?? (_) {},
        onNextStep: onNextStep ?? () {},
        onPreviousStep: onPreviousStep ?? () {},
        onOpenExportUrl: onOpenExportUrl,
        onSelectDrive: onSelectDrive ?? (_) {},
        onTargetFolderChanged: onTargetFolderChanged ?? (_) {},
        onPickFiles: onPickFiles ?? () {},
        onRemoveFile: onRemoveFile ?? (_) {},
        onStartImport: onStartImport ?? () {},
        onCancelImport: onCancelImport,
        onRetryImport: onRetryImport,
        onBackToFiles: onBackToFiles,
        onOpenPhotos: onOpenPhotos,
        onOpenFiles: onOpenFiles,
        onImportMore: onImportMore,
      ),
    );
  }

  group('CloudImportProvider catalog', () {
    test('defines all six providers with instructions and disclosures', () {
      expect(CloudImportProvider.builtIn, hasLength(6));
      for (final id in CloudImportProviderId.values) {
        final provider = CloudImportProvider.byId(id);
        expect(provider.title, isNotEmpty);
        expect(provider.subtitle, isNotEmpty);
        expect(provider.steps, isNotEmpty);
        expect(provider.cleanupDisclosure, isNotEmpty);
        expect(provider.defaultFolderPrefix, isNotEmpty);
      }
      expect(
        CloudImportProvider.byId(CloudImportProviderId.googleTakeout).exportUrl,
        'https://takeout.google.com',
      );
      expect(
        CloudImportProvider.byId(CloudImportProviderId.otherZip).exportUrl,
        isNull,
      );
    });

    test('formatCloudImportBytes formats human-readable sizes', () {
      expect(formatCloudImportBytes(0), '0 B');
      expect(formatCloudImportBytes(512), '512 B');
      expect(formatCloudImportBytes(1024), '1.0 KB');
      expect(formatCloudImportBytes(1536 * 1024), '1.5 MB');
      expect(formatCloudImportBytes(2 * 1024 * 1024 * 1024), '2.0 GB');
    });
  });

  group('Step 1 — provider selection', () {
    testBothViewports('renders providers, indicator/sidebar, and tap targets', (
      tester,
      size,
    ) async {
      CloudImportProviderId? picked;
      var advanced = false;

      await pumpAt(
        tester,
        buildWizard(
          step: CloudImportStep.chooseProvider,
          selectedProviderId: CloudImportProviderId.googleTakeout,
          onSelectProvider: (id) => picked = id,
          onNextStep: () => advanced = true,
        ),
        size: size,
      );

      for (final provider in CloudImportProvider.builtIn) {
        expect(
          find.byKey(ValueKey('cloud_import_provider_${provider.id.name}')),
          findsOneWidget,
        );
      }
      if (size == wideViewport) {
        expect(
          find.byKey(const ValueKey('cloud_import_step_sidebar')),
          findsOneWidget,
        );
      } else {
        expect(find.byType(QuarkStepIndicator), findsOneWidget);
      }

      await expectTapTargetGuidelines(tester);

      final icloud = find.byKey(
        const ValueKey('cloud_import_provider_appleICloud'),
      );
      await tester.ensureVisible(icloud);
      await tester.tap(icloud);
      await tester.pump();
      expect(picked, CloudImportProviderId.appleICloud);

      final nextButton = find.byKey(
        const ValueKey('cloud_import_next_instructions'),
      );
      await tester.ensureVisible(nextButton);
      await tester.tap(nextButton);
      await tester.pump();
      expect(advanced, isTrue);
    });

    testWidgets('disables Next when no provider is selected', (tester) async {
      await pumpAt(
        tester,
        buildWizard(
          step: CloudImportStep.chooseProvider,
          selectedProviderId: null,
        ),
      );
      final button = tester.widget<FilledButton>(
        find.byKey(const ValueKey('cloud_import_next_instructions')),
      );
      expect(button.onPressed, isNull);
    });
  });

  group('Step 2 — provider instructions', () {
    testBothViewports('renders steps, export link, multi-zip tip, actions', (
      tester,
      size,
    ) async {
      String? launchedUrl;
      var backed = false;
      var advanced = false;

      await pumpAt(
        tester,
        buildWizard(
          step: CloudImportStep.instructions,
          selectedProviderId: CloudImportProviderId.googleTakeout,
          onOpenExportUrl: (url) => launchedUrl = url,
          onPreviousStep: () => backed = true,
          onNextStep: () => advanced = true,
        ),
        size: size,
      );

      expect(find.text('Export from Google Takeout'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('cloud_import_multi_zip_tip')),
        findsOneWidget,
      );
      await expectTapTargetGuidelines(tester);

      final linkBtn = find.byKey(
        const ValueKey('cloud_import_open_export_url'),
      );
      await tester.ensureVisible(linkBtn);
      await tester.tap(linkBtn);
      expect(launchedUrl, 'https://takeout.google.com');

      final backBtn = find.byKey(const ValueKey('cloud_import_back'));
      await tester.ensureVisible(backBtn);
      await tester.tap(backBtn);
      expect(backed, isTrue);

      final nextBtn = find.byKey(const ValueKey('cloud_import_next_upload'));
      await tester.ensureVisible(nextBtn);
      await tester.tap(nextBtn);
      expect(advanced, isTrue);
    });
  });

  group('Step 3 — upload & import', () {
    testBothViewports('renders drive selector, files, disclosure, and start', (
      tester,
      size,
    ) async {
      String? removedId;
      String? editedFolder;
      var pickedFiles = false;
      var started = false;

      await pumpAt(
        tester,
        buildWizard(
          step: CloudImportStep.upload,
          onPickFiles: () => pickedFiles = true,
          onRemoveFile: (id) => removedId = id,
          onTargetFolderChanged: (value) => editedFolder = value,
          onStartImport: () => started = true,
        ),
        size: size,
      );

      expect(
        find.byKey(const ValueKey('cloud_import_drop_zone')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('cloud_import_file_list')),
        findsOneWidget,
      );
      expect(find.text('takeout-20261217T100000Z-001.zip'), findsOneWidget);
      expect(find.text('2.0 GB'), findsOneWidget);
      expect(find.text('500.0 MB'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('cloud_import_disclosure')),
        findsOneWidget,
      );
      expect(find.textContaining('photoTakenTime'), findsOneWidget);

      await expectTapTargetGuidelines(tester);

      await tester.enterText(
        find.byKey(const ValueKey('cloud_import_folder_field')),
        'My Photos 2026',
      );
      expect(editedFolder, 'My Photos 2026');

      final pickBtn = find.byKey(const ValueKey('cloud_import_pick_files'));
      await tester.ensureVisible(pickBtn);
      await tester.tap(pickBtn);
      expect(pickedFiles, isTrue);

      final removeBtn = find.byKey(
        const ValueKey('cloud_import_remove_file_f1'),
      );
      await tester.ensureVisible(removeBtn);
      await tester.tap(removeBtn);
      expect(removedId, 'f1');

      final startBtn = find.byKey(const ValueKey('cloud_import_start'));
      await tester.ensureVisible(startBtn);
      await tester.tap(startBtn);
      expect(started, isTrue);
    });

    testWidgets('shows QuarkLoader while drives load and disables start', (
      tester,
    ) async {
      await pumpAt(
        tester,
        buildWizard(
          step: CloudImportStep.upload,
          drivesLoading: true,
          files: const [],
        ),
      );

      expect(find.byType(QuarkLoader), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      final startButton = tester.widget<FilledButton>(
        find.byKey(const ValueKey('cloud_import_start')),
      );
      expect(startButton.onPressed, isNull);
    });

    testWidgets('shows drives error with retry button', (tester) async {
      var retried = false;
      await pumpAt(
        tester,
        buildWizard(
          step: CloudImportStep.upload,
          drivesError: "Couldn't load your storage drives.",
          onRetryDrives: () => retried = true,
        ),
      );
      expect(find.text("Couldn't load your storage drives."), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('cloud_import_retry_drives')));
      expect(retried, isTrue);
    });
  });

  group('Step 4 — progress, done, and error recovery', () {
    testBothViewports('renders uploading progress with cancel', (
      tester,
      size,
    ) async {
      var cancelled = false;
      await pumpAt(
        tester,
        buildWizard(
          step: CloudImportStep.progress,
          progress: const CloudImportProgress(
            phase: CloudImportPhase.uploading,
            statusLabel: 'Uploading file 1 of 2…',
            detailLabel: 'takeout-20261217T100000Z-001.zip',
            currentFileIndex: 1,
            totalFiles: 2,
            bytesUploaded: 512 * 1024 * 1024,
            totalBytes: 1024 * 1024 * 1024,
            fraction: 0.5,
          ),
          onCancelImport: () => cancelled = true,
        ),
        size: size,
      );

      expect(find.text('Uploading file 1 of 2…'), findsOneWidget);
      expect(find.text('50%'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('cloud_import_progress_bar')),
        findsOneWidget,
      );
      await expectTapTargetGuidelines(tester);

      await tester.tap(find.byKey(const ValueKey('cloud_import_cancel')));
      expect(cancelled, isTrue);
    });

    testWidgets('renders indeterminate QuarkLoader while inspecting', (
      tester,
    ) async {
      await pumpAt(
        tester,
        buildWizard(
          step: CloudImportStep.progress,
          progress: const CloudImportProgress(
            phase: CloudImportPhase.inspecting,
            statusLabel: 'Checking archive contents…',
          ),
        ),
      );

      expect(find.byType(QuarkLoader), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);
    });

    testBothViewports('renders completed state and fires navigation actions', (
      tester,
      size,
    ) async {
      var openedPhotos = false;
      var openedFiles = false;
      var importMore = false;

      await pumpAt(
        tester,
        buildWizard(
          step: CloudImportStep.progress,
          progress: const CloudImportProgress(
            phase: CloudImportPhase.completed,
            statusLabel: 'Import complete',
            usedTakeoutImporter: true,
            destinationFolder: 'Google Takeout 2026-12-17/Google Photos',
            importedArchiveCount: 2,
            fraction: 1,
          ),
          onOpenPhotos: () => openedPhotos = true,
          onOpenFiles: () => openedFiles = true,
          onImportMore: () => importMore = true,
        ),
        size: size,
      );

      expect(find.text('Import complete'), findsOneWidget);
      expect(
        find.text('Saved in Google Takeout 2026-12-17/Google Photos'),
        findsOneWidget,
      );
      await expectTapTargetGuidelines(tester);

      await tester.tap(find.byKey(const ValueKey('cloud_import_open_photos')));
      await tester.tap(find.byKey(const ValueKey('cloud_import_open_files')));
      await tester.tap(find.byKey(const ValueKey('cloud_import_more')));
      expect(openedPhotos, isTrue);
      expect(openedFiles, isTrue);
      expect(importMore, isTrue);
    });

    testBothViewports('renders failed state with retry and back actions', (
      tester,
      size,
    ) async {
      var retried = false;
      var wentBack = false;

      await pumpAt(
        tester,
        buildWizard(
          step: CloudImportStep.progress,
          progress: const CloudImportProgress(
            phase: CloudImportPhase.failed,
            error: "Couldn't extract part-2.zip.",
            destinationFolder: 'Dropbox 2026-12-17',
            importedArchiveCount: 1,
          ),
          onRetryImport: () => retried = true,
          onBackToFiles: () => wentBack = true,
        ),
        size: size,
      );

      expect(find.text('Import stopped'), findsOneWidget);
      expect(find.text("Couldn't extract part-2.zip."), findsOneWidget);
      expect(find.textContaining('1 archive already finished'), findsOneWidget);
      await expectTapTargetGuidelines(tester);

      await tester.tap(find.byKey(const ValueKey('cloud_import_retry')));
      await tester.tap(
        find.byKey(const ValueKey('cloud_import_back_to_files')),
      );
      expect(retried, isTrue);
      expect(wentBack, isTrue);
    });
  });

  group('Large text & light theme', () {
    for (final step in CloudImportStep.values) {
      testLargeText('step ${step.name} holds together', (tester, size) async {
        await pumpAt(
          tester,
          buildWizard(
            step: step,
            progress: const CloudImportProgress(
              phase: CloudImportPhase.completed,
              usedTakeoutImporter: true,
              destinationFolder: 'Google Takeout 2026-12-17/Google Photos',
              importedArchiveCount: 2,
              fraction: 1,
            ),
            onOpenExportUrl: (_) {},
            onOpenPhotos: () {},
            onOpenFiles: () {},
            onImportMore: () {},
          ),
          size: size,
          brightness: Brightness.light,
        );
        await expectHoldsTogether(tester, size);
      });
    }
  });
}
