import 'package:flutter/foundation.dart';

/// Visual state of one row in `ChatOutboxRow`.
enum ChatOutboxItemState {
  /// Sealed locally and scheduled to send at a chosen future time (#5499).
  scheduled,

  /// Persisted locally and waiting for a connection or its turn in the queue.
  queued,

  /// Held locally while the channel waits on a key or identity review.
  paused,

  /// Currently uploading attachments or posting to the Quark.
  sending,

  /// Confirmed stored on the Quark.
  sent,

  /// Permanently refused or expired; awaits user action.
  failed,
}

/// Summary of one attachment staged on a [ChatOutboxItem] (#3702).
@immutable
class ChatOutboxAttachmentBadge {
  /// Creates an attachment badge value.
  const ChatOutboxAttachmentBadge({
    required this.id,
    required this.name,
    required this.sizeLabel,
    this.progress,
    this.isUploaded = false,
  });

  /// Stable identifier for this attachment (used for `ValueKey`s).
  final String id;

  /// Original file name to display while waiting or uploading.
  final String name;

  /// Formatted file size (for example `"2.4 MB"`).
  final String sizeLabel;

  /// Determinate upload progress in `0.0..1.0`, or null when not uploading.
  final double? progress;

  /// Whether the Quark has already confirmed storing this attachment.
  final bool isUploaded;
}

/// Data model for one outbound chat message drawn by `ChatOutboxRow`.
///
/// Built by the app's chat controller from a `ChatOutboxEntry` and plain
/// `Errors` copy; unsent entries are never inserted into `QuarkMessageList` so
/// they never look delivered before the Quark stores them.
@immutable
class ChatOutboxItem {
  /// Creates an outbox row item.
  const ChatOutboxItem({
    required this.id,
    required this.text,
    required this.state,
    this.statusLabel = 'Waiting to send',
    this.writtenLabel,
    this.error,
    this.canCopyToDraft = true,
    this.canEdit = false,
    this.canRetry = true,
    this.canSendNow = false,
    this.attachments = const [],
    this.uploadProgress,
  });

  /// Stable identifier for this send (typically its `clientMessageId`), used to
  /// build deterministic `ValueKey`s.
  final String id;

  /// Plaintext preview of the outbound message (or caption for attachments).
  final String text;

  /// Current lifecycle state of the send.
  final ChatOutboxItemState state;

  /// Short plain-language status shown under [text] while queued, paused,
  /// sending, or sent (for example `"Waiting to send"`, `"Sending…"`, or
  /// `"Sent"`).
  final String statusLabel;

  /// Optional formatted time when the message was composed (shown when the
  /// message has waited longer than a minute).
  final String? writtenLabel;

  /// Plain-language failure sentence supplied by the app's `Errors` helper when
  /// [state] is [ChatOutboxItemState.failed] (for example
  /// `"Couldn't send. Tap to try again"`).
  final String? error;

  /// Whether **Copy to draft** may be offered (false for bundled stickers).
  final bool canCopyToDraft;

  /// Whether **Edit** (in-place edit while waiting) may be offered.
  final bool canEdit;

  /// Whether retrying this failed entry is meaningful (false when a staged
  /// attachment file is missing from the device).
  final bool canRetry;

  /// Whether **Send now** may be offered on a [ChatOutboxItemState.scheduled]
  /// entry (#5499).
  final bool canSendNow;

  /// Staged attachments carried by this outbound message, in order.
  final List<ChatOutboxAttachmentBadge> attachments;

  /// Overall determinate upload progress (`0.0..1.0`) while uploading
  /// attachments, or null when no attachment upload is active.
  final double? uploadProgress;
}
