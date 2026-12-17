import 'package:flutter/foundation.dart';

/// A writable Quark storage drive offered as a Google Drive import target.
@immutable
class GoogleDriveDestinationDrive {
  /// Creates a destination drive descriptor.
  const GoogleDriveDestinationDrive({
    required this.serial,
    required this.name,
    required this.isInternal,
    required this.freeBytes,
  });

  /// Device serial; empty string identifies the internal drive.
  final String serial;

  /// Human-readable display label for the drive.
  final String name;

  /// Whether this entry is the Quark's built-in internal storage.
  final bool isInternal;

  /// Available free space on this drive in bytes.
  final int freeBytes;
}

/// Lifecycle phase of a Google Drive library import job.
enum GoogleDriveImportPhase {
  /// Listing owned, non-trashed Drive files before the first transfer starts.
  listing,

  /// Downloading binary blobs and converting Workspace files.
  transferring,

  /// Import finished, report written, and Google credential revoked.
  completed,

  /// Paused cleanly because the destination drive ran out of free space.
  pausedDiskFull,

  /// Canceled by the user and Google credential revoked.
  canceled,

  /// Stopped due to an unexpected error.
  failed,
}

/// Snapshot of a Google Drive import job displayed by
/// [QuarkGoogleDriveImportView].
@immutable
class GoogleDriveImportJob {
  /// Creates an import job snapshot.
  const GoogleDriveImportJob({
    required this.id,
    required this.name,
    required this.status,
    required this.progress,
    required this.phase,
    required this.destinationSerial,
    required this.destinationPath,
    this.reportPath = '',
    this.totalFiles = 0,
    this.completedFiles = 0,
    this.exportedFiles = 0,
    this.skippedFiles = 0,
    this.failedFiles = 0,
    this.blobBytesTotal = 0,
    this.bytesWritten = 0,
    this.freeSpaceBytes = 0,
    this.requiredBytesEstimate = 0,
    this.currentFile = '',
    this.rateLimited = false,
    this.message = '',
    this.hasToken = false,
  });

  /// Background job ID on the Quark.
  final int id;

  /// Display title of the job.
  final String name;

  /// Raw job queue status (`pending`, `running`, `completed`, `failed`,
  /// `canceled`).
  final String status;

  /// Fractional progress in `[0, 1]`.
  final double progress;

  /// Current import lifecycle phase.
  final GoogleDriveImportPhase phase;

  /// Target drive serial (`''` for internal drive).
  final String destinationSerial;

  /// Relative destination folder path (e.g. `Google Drive 2026-12-17`).
  final String destinationPath;

  /// Relative path to `Import report.txt` once written.
  final String reportPath;

  /// Total number of files planned for download or conversion.
  final int totalFiles;

  /// Number of files completed and committed to disk.
  final int completedFiles;

  /// Number of Google Workspace files converted and saved.
  final int exportedFiles;

  /// Number of Drive items skipped (Forms, Sites, Maps, Jamboard, Apps Script).
  final int skippedFiles;

  /// Number of conversions or file transfers that failed.
  final int failedFiles;

  /// Sum of binary blob `size` fields reported by Google Drive.
  final int blobBytesTotal;

  /// Bytes written to the destination drive so far.
  final int bytesWritten;

  /// Latest free space reading on the destination drive in bytes.
  final int freeSpaceBytes;

  /// Estimated total bytes required (blobs plus already-written exports).
  final int requiredBytesEstimate;

  /// Relative path of the file currently being transferred, if any.
  final String currentFile;

  /// Whether transfers are currently waiting out a Drive API rate limit.
  final bool rateLimited;

  /// Short status description from the importer.
  final String message;

  /// Whether a persisted refresh token is still available to resume this job.
  final bool hasToken;

  /// Whether the job is currently pending or actively running.
  bool get isActive => status == 'pending' || status == 'running';

  /// Whether the job can be resumed using its checkpoint and stored token.
  bool get canResume =>
      hasToken &&
      (status == 'failed' || phase == GoogleDriveImportPhase.pausedDiskFull);
}

/// Active PKCE authorization session awaiting browser consent completion.
@immutable
class GoogleDriveAuthSession {
  /// Creates an authorization session descriptor.
  const GoogleDriveAuthSession({
    required this.state,
    required this.authUrl,
    required this.redirectUri,
    required this.mode,
  });

  /// One-time state parameter minted by the Quark.
  final String state;

  /// Google OAuth 2.0 consent URL containing the S256 PKCE code challenge.
  final String authUrl;

  /// Redirect URI registered for this authorization attempt.
  final String redirectUri;

  /// Authorization mode: `'desktop'` or `'relay'`.
  final String mode;

  /// Whether this session uses an operator-configured relay callback.
  bool get isRelay => mode == 'relay';
}
