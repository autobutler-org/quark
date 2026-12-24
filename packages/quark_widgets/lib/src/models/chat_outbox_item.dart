import 'package:flutter/foundation.dart';

/// Visual state of one row in `ChatOutboxRow`.
enum ChatOutboxItemState {
  /// Persisted locally and waiting for a connection or its turn in the queue.
  queued,

  /// Held locally while the channel waits on a key or identity review.
  paused,

  /// Currently being posted to the Quark.
  sending,

  /// Permanently refused or expired; awaits user action.
  failed,
}

/// Data model for one unsent chat message drawn by `ChatOutboxRow`.
///
/// Built by the app's chat controller from a `ChatOutboxEntry` and plain
/// `Errors` copy; never inserted into `QuarkMessageList` so unsent messages
/// never look delivered before the Quark stores them.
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
  });

  /// Stable identifier for this send (typically its `clientMessageId`), used to
  /// build deterministic `ValueKey`s.
  final String id;

  /// Plaintext preview of the outbound message.
  final String text;

  /// Current lifecycle state of the send.
  final ChatOutboxItemState state;

  /// Short plain-language status shown under [text] while queued, paused, or
  /// sending (for example `"Waiting to send"` or `"Sending…"`).
  final String statusLabel;

  /// Optional formatted time when the message was composed (shown when the
  /// message has waited longer than a minute).
  final String? writtenLabel;

  /// Plain-language failure sentence supplied by the app's `Errors` helper when
  /// [state] is [ChatOutboxItemState.failed].
  final String? error;

  /// Whether **Copy to draft** may be offered (false for bundled stickers).
  final bool canCopyToDraft;
}
