import 'package:material_ui/material_ui.dart';

import '../core/quark_loader.dart';
import '../theme/quark_tokens.dart';
import 'google_drive_import_models.dart';
import 'quark_google_drive_import_view/google_drive_auth_section.dart';
import 'quark_google_drive_import_view/google_drive_destination_section.dart';
import 'quark_google_drive_import_view/google_drive_error_banner.dart';
import 'quark_google_drive_import_view/google_drive_job_card.dart';
import 'quark_google_drive_import_view/google_drive_overview_card.dart';

/// Full Google Drive library import flow: overview and conversion limits,
/// destination drive picker (internal or USB drive with free space), PKCE
/// OAuth authorization (Desktop OAuth client or operator relay), live job
/// progress with listing phase, disk-full pause/resume, cancel, and completion
/// links to the destination folder and `Import report.txt` (#3985).
///
/// Key prefixes:
/// - `gdrive_import_view` — root scroll view
/// - `gdrive_overview_section` — snapshot/limits overview card
/// - `gdrive_destination_section` and `gdrive_drive_<serial|internal>` — drive selector
/// - `gdrive_auth_section`, `gdrive_start_relay_auth`, `gdrive_start_desktop_auth`,
///   `gdrive_open_auth_url`, `gdrive_complete_relay_import`,
///   `gdrive_complete_desktop_import`, `gdrive_reset_auth` — OAuth controls
/// - `gdrive_job_card_<id>`, `gdrive_resume_job_<id>`, `gdrive_cancel_job_<id>`,
///   `gdrive_open_folder_<id>`, `gdrive_open_report_<id>` — import job controls
///
/// ```dart
/// QuarkGoogleDriveImportView(
///   isLoading: false,
///   isSubmitting: false,
///   relayConfigured: false,
///   drives: drives,
///   selectedDriveSerial: '',
///   jobs: jobs,
///   onSelectDrive: (serial) {},
///   onStartRelayAuth: () {},
///   onStartDesktopAuth: (clientId, clientSecret) {},
///   onOpenAuthUrl: (url) {},
///   onCompleteRelayImport: () {},
///   onCompleteDesktopImport: (codeOrUrl) {},
///   onResetAuth: () {},
///   onResumeJob: (id) {},
///   onCancelJob: (id) {},
///   onOpenDestinationFolder: (serial, path) {},
///   onOpenReportFile: (serial, reportPath) {},
/// )
/// ```
class QuarkGoogleDriveImportView extends StatelessWidget {
  /// Creates the decoupled Google Drive import view.
  const QuarkGoogleDriveImportView({
    required this.isLoading,
    required this.isSubmitting,
    required this.relayConfigured,
    required this.drives,
    required this.selectedDriveSerial,
    required this.jobs,
    required this.onSelectDrive,
    required this.onStartRelayAuth,
    required this.onStartDesktopAuth,
    required this.onOpenAuthUrl,
    required this.onCompleteRelayImport,
    required this.onCompleteDesktopImport,
    required this.onResetAuth,
    required this.onResumeJob,
    required this.onCancelJob,
    required this.onOpenDestinationFolder,
    required this.onOpenReportFile,
    this.authSession,
    this.error,
    super.key,
  });

  /// Whether initial configuration and job list are loading.
  final bool isLoading;

  /// Whether an OAuth, start, resume, or cancel action is in flight.
  final bool isSubmitting;

  /// Whether operator relay OAuth is configured on the Quark.
  final bool relayConfigured;

  /// Available writable destination drives on the Quark.
  final List<GoogleDriveDestinationDrive> drives;

  /// Currently selected destination drive serial (`''` for internal drive).
  final String selectedDriveSerial;

  /// Recent and active Google Drive import jobs, newest first.
  final List<GoogleDriveImportJob> jobs;

  /// Active PKCE authorization session awaiting completion, or null.
  final GoogleDriveAuthSession? authSession;

  /// Optional user-facing error message from the app's `Errors` helper.
  final String? error;

  /// Called when the user picks a destination drive.
  final ValueChanged<String> onSelectDrive;

  /// Called to begin relay OAuth sign-in.
  final VoidCallback onStartRelayAuth;

  /// Called to begin Desktop OAuth sign-in with client ID and optional secret.
  final void Function(String clientId, String clientSecret) onStartDesktopAuth;

  /// Called to launch Google's OAuth consent URL in the user's browser.
  final ValueChanged<String> onOpenAuthUrl;

  /// Called to finish relay OAuth and queue the import job.
  final VoidCallback onCompleteRelayImport;

  /// Called to finish Desktop OAuth with a pasted redirect URL or code.
  final ValueChanged<String> onCompleteDesktopImport;

  /// Called to discard the current pending OAuth session.
  final VoidCallback onResetAuth;

  /// Called to resume a paused or failed import job by ID.
  final ValueChanged<int> onResumeJob;

  /// Called to cancel an import job and revoke its Google token by ID.
  final ValueChanged<int> onCancelJob;

  /// Called to open the import destination folder in Files.
  final void Function(String serial, String relPath) onOpenDestinationFolder;

  /// Called to open `Import report.txt` for a completed import.
  final void Function(String serial, String reportPath) onOpenReportFile;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final sectionGap = SizedBox(height: tokens.spacingMd);

    if (isLoading && drives.isEmpty && jobs.isEmpty) {
      return const Center(
        key: ValueKey('gdrive_import_loading'),
        child: QuarkLoader(size: 32),
      );
    }

    final hasActiveJob = jobs.any((job) => job.isActive);

    return SingleChildScrollView(
      key: const ValueKey('gdrive_import_view'),
      padding: EdgeInsets.all(tokens.spacingMd),
      child: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (error != null && error!.isNotEmpty) ...[
                GoogleDriveErrorBanner(message: error!),
                sectionGap,
              ],
              const GoogleDriveOverviewCard(),
              sectionGap,
              for (final job in jobs) ...[
                GoogleDriveJobCard(
                  job: job,
                  isBusy: isSubmitting,
                  onResume: () => onResumeJob(job.id),
                  onCancel: () => onCancelJob(job.id),
                  onOpenFolder: () => onOpenDestinationFolder(
                    job.destinationSerial,
                    job.destinationPath,
                  ),
                  onOpenReport: () =>
                      onOpenReportFile(job.destinationSerial, job.reportPath),
                ),
                sectionGap,
              ],
              GoogleDriveDestinationSection(
                drives: drives,
                selectedSerial: selectedDriveSerial,
                enabled: !isSubmitting && !hasActiveJob,
                onSelectDrive: onSelectDrive,
              ),
              sectionGap,
              GoogleDriveAuthSection(
                relayConfigured: relayConfigured,
                isSubmitting: isSubmitting,
                authSession: authSession,
                hasWritableDrive: drives.isNotEmpty && !hasActiveJob,
                onStartRelayAuth: onStartRelayAuth,
                onStartDesktopAuth: onStartDesktopAuth,
                onOpenAuthUrl: onOpenAuthUrl,
                onCompleteRelayImport: onCompleteRelayImport,
                onCompleteDesktopImport: onCompleteDesktopImport,
                onResetAuth: onResetAuth,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
