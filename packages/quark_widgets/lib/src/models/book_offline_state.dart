import 'package:flutter/foundation.dart';

/// Whether a book is saved on this device, currently downloading, or failed
/// (#4920).
enum BookOfflineStatus {
  /// Book is not saved locally.
  notSaved,

  /// Book download is actively running.
  downloading,

  /// Book is saved locally and ready to open with no connection.
  saved,

  /// The last attempt to save this book failed; partial chapters/pages may be
  /// staged for resume.
  failed,
}

/// Visual state of one book's on-device copy, passed into `quark_widgets`
/// components (#4920).
@immutable
class BookOfflineItemState {
  /// Creates an offline item state.
  const BookOfflineItemState({
    this.status = BookOfflineStatus.notSaved,
    this.progress = 0,
    this.bytes = 0,
    this.error,
  });

  /// Shortcut for a book that is not saved on this device.
  static const BookOfflineItemState notSaved = BookOfflineItemState();

  /// Current offline availability status.
  final BookOfflineStatus status;

  /// Normalized download completion in `[0.0, 1.0]` while [status] is
  /// [BookOfflineStatus.downloading].
  final double progress;

  /// Exact on-disk byte count when [status] is [BookOfflineStatus.saved].
  final int bytes;

  /// Plain-language failure message when [status] is
  /// [BookOfflineStatus.failed], already formatted by the app's `Errors`.
  final String? error;

  /// Whether the book is ready to read offline.
  bool get isSaved => status == BookOfflineStatus.saved;

  /// Whether a download is in progress.
  bool get isDownloading => status == BookOfflineStatus.downloading;

  /// Whether the last download attempt failed.
  bool get isFailed => status == BookOfflineStatus.failed;

  @override
  bool operator ==(Object other) =>
      other is BookOfflineItemState &&
      other.status == status &&
      other.progress == progress &&
      other.bytes == bytes &&
      other.error == error;

  @override
  int get hashCode => Object.hash(status, progress, bytes, error);
}
