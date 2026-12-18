import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../core/quark_loader.dart';
import '../../layout/quark_section.dart';
import '../../theme/quark_tokens.dart';
import '../google_drive_import_models.dart';
import 'google_drive_byte_format.dart';

/// Displays live progress, disk-full pause / resume controls, cancellation, or
/// completion links for one Google Drive import job.
class GoogleDriveJobCard extends StatelessWidget {
  /// Creates a card showing [job].
  const GoogleDriveJobCard({
    required this.job,
    required this.isBusy,
    required this.onResume,
    required this.onCancel,
    required this.onOpenFolder,
    required this.onOpenReport,
    super.key,
  });

  /// The import job snapshot to display.
  final GoogleDriveImportJob job;

  /// Whether an action on this job is currently in flight.
  final bool isBusy;

  /// Called when the user resumes a paused/failed import.
  final VoidCallback onResume;

  /// Called when the user cancels the import and revokes the Google token.
  final VoidCallback onCancel;

  /// Called to open the destination folder in Files.
  final VoidCallback onOpenFolder;

  /// Called to open `Import report.txt`.
  final VoidCallback onOpenReport;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final textTheme = Theme.of(context).textTheme;

    final String phaseLabel;
    final Color statusColor;
    switch (job.phase) {
      case GoogleDriveImportPhase.listing:
        phaseLabel = 'Listing My Drive files';
        statusColor = tokens.primary;
      case GoogleDriveImportPhase.transferring:
        phaseLabel = job.rateLimited
            ? 'Waiting on Google Drive rate limit'
            : 'Importing files';
        statusColor = job.rateLimited ? tokens.warning : tokens.primary;
      case GoogleDriveImportPhase.completed:
        phaseLabel = 'Completed';
        statusColor = tokens.success;
      case GoogleDriveImportPhase.pausedDiskFull:
        phaseLabel = 'Paused — destination drive is full';
        statusColor = tokens.warning;
      case GoogleDriveImportPhase.canceled:
        phaseLabel = 'Canceled';
        statusColor = tokens.secondaryForeground;
      case GoogleDriveImportPhase.failed:
        phaseLabel = 'Stopped';
        statusColor = tokens.error;
    }

    final isListing =
        job.isActive && job.phase == GoogleDriveImportPhase.listing;
    final showDeterminateProgress =
        job.isActive && job.phase == GoogleDriveImportPhase.transferring;

    return QuarkSection(
      key: ValueKey('gdrive_job_card_${job.id}'),
      title: job.destinationPath.isNotEmpty ? job.destinationPath : job.name,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              if (isListing) ...[
                const QuarkLoader(size: 18),
                SizedBox(width: tokens.spacingSm),
              ],
              Expanded(
                child: Text(
                  phaseLabel,
                  style: textTheme.bodyMedium?.copyWith(
                    color: statusColor,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              if (showDeterminateProgress)
                Text(
                  '${(job.progress.clamp(0.0, 1.0) * 100).round()}%',
                  style: textTheme.bodySmall?.copyWith(
                    color: tokens.secondaryForeground,
                    fontWeight: FontWeight.w600,
                  ),
                ),
            ],
          ),
          if (showDeterminateProgress) ...[
            SizedBox(height: tokens.spacingSm),
            LinearProgressIndicator(value: job.progress.clamp(0.0, 1.0)),
          ],
          if (job.totalFiles > 0 || job.bytesWritten > 0) ...[
            SizedBox(height: tokens.spacingSm),
            Text(
              'Files: ${job.completedFiles} of ${job.totalFiles}'
              '${job.exportedFiles > 0 ? ' (${job.exportedFiles} exported)' : ''}'
              '${job.skippedFiles > 0 ? ' · ${job.skippedFiles} skipped' : ''}'
              '${job.failedFiles > 0 ? ' · ${job.failedFiles} failed' : ''}',
              style: textTheme.bodySmall?.copyWith(color: tokens.foreground),
            ),
            SizedBox(height: tokens.spacingXs),
            Text(
              'Written: ${formatGoogleDriveBytes(job.bytesWritten)}'
              '${job.blobBytesTotal > 0 ? ' · Blobs total: ${formatGoogleDriveBytes(job.blobBytesTotal)}' : ''}'
              '${job.freeSpaceBytes > 0 ? ' · Free space: ${formatGoogleDriveBytes(job.freeSpaceBytes)}' : ''}',
              style: textTheme.bodySmall?.copyWith(
                color: tokens.secondaryForeground,
              ),
            ),
          ],
          if (job.currentFile.isNotEmpty && job.isActive) ...[
            SizedBox(height: tokens.spacingXs),
            Text(
              'Current file: ${job.currentFile}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: textTheme.bodySmall?.copyWith(
                color: tokens.secondaryForeground,
              ),
            ),
          ],
          if (job.phase == GoogleDriveImportPhase.pausedDiskFull) ...[
            SizedBox(height: tokens.spacingSm),
            Text(
              'Your downloaded files, checkpoint, and Google authorization '
              'have been preserved. Free up space on the destination drive, '
              'then tap Resume import to continue into the same folder.',
              style: textTheme.bodySmall?.copyWith(color: tokens.foreground),
            ),
          ] else if (job.message.isNotEmpty &&
              job.phase != GoogleDriveImportPhase.listing) ...[
            SizedBox(height: tokens.spacingXs),
            Text(
              job.message,
              style: textTheme.bodySmall?.copyWith(
                color: tokens.secondaryForeground,
              ),
            ),
          ],
          SizedBox(height: tokens.spacingMd),
          Wrap(
            spacing: tokens.spacingSm,
            runSpacing: tokens.spacingSm,
            children: [
              if (job.canResume)
                FilledButton.icon(
                  key: ValueKey('gdrive_resume_job_${job.id}'),
                  onPressed: isBusy ? null : onResume,
                  icon: const Icon(QuarkIcons.play_arrow),
                  label: const Text('Resume import'),
                ),
              if (job.isActive || job.hasToken)
                OutlinedButton.icon(
                  key: ValueKey('gdrive_cancel_job_${job.id}'),
                  onPressed: isBusy ? null : onCancel,
                  icon: const Icon(QuarkIcons.close),
                  label: Text(
                    job.isActive ? 'Cancel import' : 'Cancel and revoke access',
                  ),
                ),
              if (job.destinationPath.isNotEmpty)
                OutlinedButton.icon(
                  key: ValueKey('gdrive_open_folder_${job.id}'),
                  onPressed: onOpenFolder,
                  icon: const Icon(QuarkIcons.folder_open),
                  label: const Text('Open folder'),
                ),
              if (job.reportPath.isNotEmpty)
                FilledButton.icon(
                  key: ValueKey('gdrive_open_report_${job.id}'),
                  onPressed: onOpenReport,
                  icon: const Icon(QuarkIcons.description_outlined),
                  label: const Text('Open Import report.txt'),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
