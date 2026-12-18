import 'package:flutter/foundation.dart';

/// Lifecycle phase of an active or finished cloud import run (#904).
enum CloudImportPhase {
  /// No import has started yet.
  idle,

  /// Uploading `.zip` archives to the destination folder on the Quark.
  uploading,

  /// Inspecting uploaded archive headers to detect provider structure.
  inspecting,

  /// Running the Google Takeout import job or extracting archives in order.
  importing,

  /// Import completed successfully.
  completed,

  /// Import stopped due to an error or cancellation.
  failed,
}

/// Immutable snapshot of progress, counts, and outcome shown on step 4 of
/// `QuarkCloudImportWizard` (#904).
@immutable
class CloudImportProgress {
  /// Creates a progress snapshot.
  const CloudImportProgress({
    this.phase = CloudImportPhase.idle,
    this.statusLabel = '',
    this.detailLabel,
    this.currentFileIndex = 0,
    this.totalFiles = 0,
    this.bytesUploaded = 0,
    this.totalBytes = 0,
    this.fraction,
    this.usedTakeoutImporter = false,
    this.destinationFolder,
    this.importedArchiveCount = 0,
    this.failedArchives = const [],
    this.error,
  });

  /// Current lifecycle phase.
  final CloudImportPhase phase;

  /// Primary status headline while running, e.g. `Uploading file 1 of 3…`.
  final String statusLabel;

  /// Secondary line with byte counts, percentages, or the active archive name.
  final String? detailLabel;

  /// One-based index of the archive currently being uploaded or extracted.
  final int currentFileIndex;

  /// Total number of archives in this import run.
  final int totalFiles;

  /// Total bytes uploaded so far across the current batch.
  final int bytesUploaded;

  /// Total bytes to upload across the current batch, or 0 if unknown.
  final int totalBytes;

  /// Determinate progress from 0 to 1, or null for an indeterminate loader.
  final double? fraction;

  /// Whether this run dispatched through the Quark's Google Takeout importer.
  final bool usedTakeoutImporter;

  /// Destination folder path on the Quark where imported files landed.
  final String? destinationFolder;

  /// Number of archives uploaded and imported/extracted cleanly.
  final int importedArchiveCount;

  /// Names of archives that failed to extract, if any.
  final List<String> failedArchives;

  /// User-facing error text composed by the app via `Errors`, or null.
  final String? error;

  /// Whether the import is actively running.
  bool get isRunning =>
      phase == CloudImportPhase.uploading ||
      phase == CloudImportPhase.inspecting ||
      phase == CloudImportPhase.importing;
}
