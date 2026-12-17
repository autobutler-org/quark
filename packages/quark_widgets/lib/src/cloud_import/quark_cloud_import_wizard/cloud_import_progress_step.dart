import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../core/quark_loader.dart';
import '../../models/cloud_import_file.dart';
import '../../models/cloud_import_provider.dart';
import '../../models/cloud_import_status.dart';
import '../../theme/quark_tokens.dart';

/// Step 4 of `QuarkCloudImportWizard`: live upload and import/extraction
/// progress, completion summary with navigation actions, and error recovery
/// (#904).
class CloudImportProgressStep extends StatelessWidget {
  /// Creates step 4.
  const CloudImportProgressStep({
    required this.provider,
    required this.progress,
    this.onCancel,
    this.onRetry,
    this.onBackToFiles,
    this.onOpenPhotos,
    this.onOpenFiles,
    this.onImportMore,
    super.key,
  });

  /// The provider being imported.
  final CloudImportProvider provider;

  /// Current progress snapshot.
  final CloudImportProgress progress;

  /// Called when the user cancels an active upload. Null hides Cancel.
  final VoidCallback? onCancel;

  /// Called when the user taps **Try again** after an error.
  final VoidCallback? onRetry;

  /// Called when the user taps **Back to files** after an error.
  final VoidCallback? onBackToFiles;

  /// Called when the user taps **Open in Photos** after completion.
  final VoidCallback? onOpenPhotos;

  /// Called when the user taps **Open in Files** after completion.
  final VoidCallback? onOpenFiles;

  /// Called when the user taps **Import more** after completion.
  final VoidCallback? onImportMore;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);

    if (progress.phase == CloudImportPhase.completed) {
      return Card(
        key: const ValueKey('cloud_import_done_card'),
        margin: EdgeInsets.zero,
        child: Padding(
          padding: EdgeInsets.all(tokens.spacingLg),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Icon(
                    QuarkIcons.check_circle_outline,
                    size: 32,
                    color: tokens.success,
                  ),
                  SizedBox(width: tokens.spacingSm),
                  Expanded(
                    child: Text(
                      'Import complete',
                      style: theme.textTheme.headlineSmall?.copyWith(
                        color: tokens.cardForeground,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
              SizedBox(height: tokens.spacingMd),
              Text(
                progress.usedTakeoutImporter
                    ? 'Your Google Takeout export has been imported. Capture '
                          'dates were preserved, JSON sidecars were stripped, '
                          'and albums were created.'
                    : progress.importedArchiveCount == 1
                    ? '1 ${provider.title} archive was uploaded and extracted.'
                    : '${progress.importedArchiveCount} ${provider.title} '
                          'archives were uploaded and extracted.',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: tokens.cardForeground,
                ),
              ),
              if (progress.destinationFolder != null &&
                  progress.destinationFolder!.isNotEmpty) ...[
                SizedBox(height: tokens.spacingSm),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      QuarkIcons.folder,
                      size: 18,
                      color: tokens.secondaryForeground,
                    ),
                    SizedBox(width: tokens.spacingXs),
                    Expanded(
                      child: Text(
                        'Saved in ${progress.destinationFolder}',
                        key: const ValueKey('cloud_import_done_location'),
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: tokens.secondaryForeground,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
              SizedBox(height: tokens.spacingLg),
              Wrap(
                spacing: tokens.spacingSm,
                runSpacing: tokens.spacingSm,
                children: [
                  if (onOpenPhotos != null)
                    FilledButton.icon(
                      key: const ValueKey('cloud_import_open_photos'),
                      onPressed: onOpenPhotos,
                      icon: const Icon(QuarkIcons.photo_library, size: 18),
                      label: const Text('Open in Photos'),
                    ),
                  if (onOpenFiles != null)
                    OutlinedButton.icon(
                      key: const ValueKey('cloud_import_open_files'),
                      onPressed: onOpenFiles,
                      icon: const Icon(QuarkIcons.folder_open, size: 18),
                      label: const Text('Open in Files'),
                    ),
                  if (onImportMore != null)
                    TextButton(
                      key: const ValueKey('cloud_import_more'),
                      onPressed: onImportMore,
                      child: const Text('Import more'),
                    ),
                ],
              ),
            ],
          ),
        ),
      );
    }

    if (progress.phase == CloudImportPhase.failed) {
      return Card(
        key: const ValueKey('cloud_import_error_card'),
        margin: EdgeInsets.zero,
        child: Padding(
          padding: EdgeInsets.all(tokens.spacingLg),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Icon(QuarkIcons.error_outline, size: 32, color: tokens.error),
                  SizedBox(width: tokens.spacingSm),
                  Expanded(
                    child: Text(
                      'Import stopped',
                      style: theme.textTheme.headlineSmall?.copyWith(
                        color: tokens.cardForeground,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
              if (progress.error != null) ...[
                SizedBox(height: tokens.spacingMd),
                Text(
                  progress.error!,
                  key: const ValueKey('cloud_import_error_message'),
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: tokens.error,
                  ),
                ),
              ],
              if (progress.importedArchiveCount > 0) ...[
                SizedBox(height: tokens.spacingSm),
                Text(
                  progress.importedArchiveCount == 1
                      ? '1 archive already finished and was kept in '
                            '${progress.destinationFolder ?? 'your folder'}.'
                      : '${progress.importedArchiveCount} archives already '
                            'finished and were kept in '
                            '${progress.destinationFolder ?? 'your folder'}.',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: tokens.secondaryForeground,
                  ),
                ),
              ],
              SizedBox(height: tokens.spacingLg),
              Wrap(
                spacing: tokens.spacingSm,
                runSpacing: tokens.spacingSm,
                children: [
                  if (onRetry != null)
                    FilledButton(
                      key: const ValueKey('cloud_import_retry'),
                      onPressed: onRetry,
                      child: const Text('Try again'),
                    ),
                  if (onBackToFiles != null)
                    OutlinedButton(
                      key: const ValueKey('cloud_import_back_to_files'),
                      onPressed: onBackToFiles,
                      child: const Text('Back to files'),
                    ),
                ],
              ),
            ],
          ),
        ),
      );
    }

    final fraction = progress.fraction;
    final percentText = fraction == null
        ? null
        : '${(fraction.clamp(0, 1) * 100).round()}%';
    final byteText =
        progress.phase == CloudImportPhase.uploading && progress.totalBytes > 0
        ? '${formatCloudImportBytes(progress.bytesUploaded)} of '
              '${formatCloudImportBytes(progress.totalBytes)}'
        : null;

    return Card(
      key: const ValueKey('cloud_import_running_card'),
      margin: EdgeInsets.zero,
      child: Padding(
        padding: EdgeInsets.all(tokens.spacingLg),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                if (fraction == null) ...[
                  const QuarkLoader(size: 24),
                  SizedBox(width: tokens.spacingSm),
                ],
                Expanded(
                  child: Text(
                    progress.statusLabel.isNotEmpty
                        ? progress.statusLabel
                        : 'Importing ${provider.title}…',
                    key: const ValueKey('cloud_import_status_label'),
                    style: theme.textTheme.titleMedium?.copyWith(
                      color: tokens.cardForeground,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                if (percentText != null)
                  Text(
                    percentText,
                    key: const ValueKey('cloud_import_percent'),
                    style: theme.textTheme.labelLarge?.copyWith(
                      color: tokens.secondaryForeground,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
              ],
            ),
            if (progress.detailLabel != null || byteText != null) ...[
              SizedBox(height: tokens.spacingXs),
              Text(
                [?progress.detailLabel, ?byteText].join(' · '),
                key: const ValueKey('cloud_import_detail_label'),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: tokens.secondaryForeground,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
            if (fraction != null) ...[
              SizedBox(height: tokens.spacingMd),
              LinearProgressIndicator(
                key: const ValueKey('cloud_import_progress_bar'),
                value: fraction.clamp(0, 1).toDouble(),
                color: tokens.primary,
                backgroundColor: tokens.border,
              ),
            ],
            if (onCancel != null &&
                progress.phase == CloudImportPhase.uploading) ...[
              SizedBox(height: tokens.spacingLg),
              Align(
                alignment: AlignmentDirectional.centerEnd,
                child: OutlinedButton(
                  key: const ValueKey('cloud_import_cancel'),
                  onPressed: onCancel,
                  child: const Text('Cancel'),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
