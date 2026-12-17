import 'package:material_ui/material_ui.dart';

import '../core/quark_step_indicator.dart';
import '../models/cloud_import_file.dart';
import '../models/cloud_import_provider.dart';
import '../models/cloud_import_status.dart';
import '../models/cloud_import_step.dart';
import '../models/upload_target.dart';
import '../theme/quark_tokens.dart';
import 'quark_cloud_import_wizard/cloud_import_instructions_step.dart';
import 'quark_cloud_import_wizard/cloud_import_progress_step.dart';
import 'quark_cloud_import_wizard/cloud_import_provider_step.dart';
import 'quark_cloud_import_wizard/cloud_import_step_sidebar.dart';
import 'quark_cloud_import_wizard/cloud_import_upload_step.dart';

/// Guided four-step wizard for importing data archives from cloud providers
/// such as Google Takeout, Apple iCloud, Amazon Photos, Microsoft OneDrive,
/// Dropbox, or generic `.zip` backups (#904).
///
/// Renders a step sidebar beside the active panel on wide viewports and a
/// compact [QuarkStepIndicator] above the step on narrow viewports. All
/// domain state — selected provider, destination drive, folder name, queued
/// files, and import progress — lives in the caller; this widget renders the
/// active [step] and emits callbacks for every action.
///
/// Key prefixes: `cloud_import_wizard`, `cloud_import_step_sidebar`,
/// `cloud_import_provider_<id>`, `cloud_import_next_instructions`,
/// `cloud_import_open_export_url`, `cloud_import_multi_zip_tip`,
/// `cloud_import_back`, `cloud_import_next_upload`,
/// `cloud_import_drive_picker_<serial>`, `cloud_import_retry_drives`,
/// `cloud_import_folder_field`, `cloud_import_drop_zone`,
/// `cloud_import_pick_files`, `cloud_import_file_warning`,
/// `cloud_import_file_list`, `cloud_import_remove_file_<id>`,
/// `cloud_import_disclosure`, `cloud_import_start`,
/// `cloud_import_running_card`, `cloud_import_status_label`,
/// `cloud_import_detail_label`, `cloud_import_percent`,
/// `cloud_import_progress_bar`, `cloud_import_cancel`,
/// `cloud_import_done_card`, `cloud_import_done_location`,
/// `cloud_import_open_photos`, `cloud_import_open_files`,
/// `cloud_import_more`, `cloud_import_error_card`,
/// `cloud_import_error_message`, `cloud_import_retry`, and
/// `cloud_import_back_to_files`.
///
/// ```dart
/// QuarkCloudImportWizard(
///   step: CloudImportStep.chooseProvider,
///   selectedProviderId: CloudImportProviderId.googleTakeout,
///   drives: drives,
///   selectedDriveSerial: '',
///   targetFolderName: 'Google Takeout 2026-12-17',
///   files: queuedFiles,
///   progress: const CloudImportProgress(),
///   onSelectProvider: controller.selectProvider,
///   onNextStep: controller.nextStep,
///   onPreviousStep: controller.previousStep,
///   onSelectDrive: controller.selectDrive,
///   onTargetFolderChanged: controller.setTargetFolderName,
///   onPickFiles: controller.pickFiles,
///   onRemoveFile: controller.removeFile,
///   onStartImport: controller.startImport,
/// );
/// ```
class QuarkCloudImportWizard extends StatelessWidget {
  /// Creates the cloud import wizard.
  const QuarkCloudImportWizard({
    required this.step,
    required this.selectedProviderId,
    required this.drives,
    required this.selectedDriveSerial,
    required this.targetFolderName,
    required this.files,
    required this.progress,
    required this.onSelectProvider,
    required this.onNextStep,
    required this.onPreviousStep,
    required this.onSelectDrive,
    required this.onTargetFolderChanged,
    required this.onPickFiles,
    required this.onRemoveFile,
    required this.onStartImport,
    this.providers = CloudImportProvider.builtIn,
    this.drivesLoading = false,
    this.drivesError,
    this.onRetryDrives,
    this.fileWarning,
    this.validationError,
    this.onOpenExportUrl,
    this.onCancelImport,
    this.onRetryImport,
    this.onBackToFiles,
    this.onOpenPhotos,
    this.onOpenFiles,
    this.onImportMore,
    this.dropZoneWrapper,
    super.key,
  });

  /// Active wizard step.
  final CloudImportStep step;

  /// Available cloud providers; defaults to [CloudImportProvider.builtIn].
  final List<CloudImportProvider> providers;

  /// Currently selected provider id, or null on step 1 before choosing.
  final CloudImportProviderId? selectedProviderId;

  /// Available destination storage drives.
  final List<UploadTarget> drives;

  /// Whether destination storage drives are still loading.
  final bool drivesLoading;

  /// Error text when loading drives failed, or null.
  final String? drivesError;

  /// Called when the user retries loading drives.
  final VoidCallback? onRetryDrives;

  /// Serial of the chosen destination drive (`''` for internal), or null.
  final String? selectedDriveSerial;

  /// Destination folder name under the user's home directory.
  final String targetFolderName;

  /// Queued `.zip` archives for upload.
  final List<CloudImportFile> files;

  /// Non-blocking warning about skipped files (e.g. non-zip files).
  final String? fileWarning;

  /// Inline validation error for the destination folder field.
  final String? validationError;

  /// Current progress, completion, or failure state for step 4.
  final CloudImportProgress progress;

  /// Called when the user selects a provider on step 1.
  final ValueChanged<CloudImportProviderId> onSelectProvider;

  /// Called when the user advances from step 1 or step 2.
  final VoidCallback onNextStep;

  /// Called when the user goes back from step 2 or step 3.
  final VoidCallback onPreviousStep;

  /// Called when the user opens a provider's external export page.
  final ValueChanged<String>? onOpenExportUrl;

  /// Called when the user changes the destination drive on step 3.
  final ValueChanged<String> onSelectDrive;

  /// Called when the user edits the destination folder name on step 3.
  final ValueChanged<String> onTargetFolderChanged;

  /// Called when the user taps **Choose .zip files** on step 3.
  final VoidCallback onPickFiles;

  /// Called with a file's id when the user removes it from the queue.
  final ValueChanged<String> onRemoveFile;

  /// Called when the user taps **Start import** on step 3.
  final VoidCallback onStartImport;

  /// Called when the user cancels an active upload on step 4.
  final VoidCallback? onCancelImport;

  /// Called when the user taps **Try again** on step 4 after an error.
  final VoidCallback? onRetryImport;

  /// Called when the user taps **Back to files** on step 4 after an error.
  final VoidCallback? onBackToFiles;

  /// Called when the user taps **Open in Photos** on step 4 after completion.
  final VoidCallback? onOpenPhotos;

  /// Called when the user taps **Open in Files** on step 4 after completion.
  final VoidCallback? onOpenFiles;

  /// Called when the user taps **Import more** on step 4 after completion.
  final VoidCallback? onImportMore;

  /// Optional wrapper supplied by the app to attach drag-and-drop around the
  /// drop zone container on step 3.
  final Widget Function(Widget child)? dropZoneWrapper;

  static const double _sidebarBreakpoint = 840;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final activeProvider = selectedProviderId == null
        ? providers.first
        : providers.firstWhere(
            (p) => p.id == selectedProviderId,
            orElse: () => providers.first,
          );
    final isCompleted =
        step == CloudImportStep.progress &&
        progress.phase == CloudImportPhase.completed;
    final stepLabels = [
      CloudImportStep.labels[0],
      CloudImportStep.labels[1],
      CloudImportStep.labels[2],
      isCompleted ? 'Done' : CloudImportStep.labels[3],
    ];

    final stepBody = switch (step) {
      CloudImportStep.chooseProvider => CloudImportProviderStep(
        providers: providers,
        selectedProviderId: selectedProviderId,
        onSelectProvider: onSelectProvider,
        onNext: selectedProviderId == null ? null : onNextStep,
      ),
      CloudImportStep.instructions => CloudImportInstructionsStep(
        provider: activeProvider,
        onBack: onPreviousStep,
        onNext: onNextStep,
        onOpenExportUrl: onOpenExportUrl,
      ),
      CloudImportStep.upload => CloudImportUploadStep(
        provider: activeProvider,
        drives: drives,
        drivesLoading: drivesLoading,
        drivesError: drivesError,
        onRetryDrives: onRetryDrives,
        selectedDriveSerial: selectedDriveSerial,
        targetFolderName: targetFolderName,
        files: files,
        fileWarning: fileWarning,
        validationError: validationError,
        onSelectDrive: onSelectDrive,
        onTargetFolderChanged: onTargetFolderChanged,
        onPickFiles: onPickFiles,
        onRemoveFile: onRemoveFile,
        onBack: onPreviousStep,
        onStartImport: onStartImport,
        dropZoneWrapper: dropZoneWrapper,
      ),
      CloudImportStep.progress => CloudImportProgressStep(
        provider: activeProvider,
        progress: progress,
        onCancel: onCancelImport,
        onRetry: onRetryImport,
        onBackToFiles: onBackToFiles,
        onOpenPhotos: onOpenPhotos,
        onOpenFiles: onOpenFiles,
        onImportMore: onImportMore,
      ),
    };

    return LayoutBuilder(
      key: const ValueKey('cloud_import_wizard'),
      builder: (context, constraints) {
        final showSidebar = constraints.maxWidth >= _sidebarBreakpoint;
        if (showSidebar) {
          return Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1040),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  CloudImportStepSidebar(
                    steps: stepLabels,
                    currentIndex: step.index,
                    isCompleted: isCompleted,
                  ),
                  SizedBox(width: tokens.spacingLg),
                  Expanded(child: stepBody),
                ],
              ),
            ),
          );
        }

        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            QuarkStepIndicator(steps: stepLabels, currentIndex: step.index),
            SizedBox(height: tokens.spacingLg),
            stepBody,
          ],
        );
      },
    );
  }
}
