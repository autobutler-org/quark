import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/quark_loader.dart';
import '../theme/quark_tokens.dart';

/// Delivery status rendered by [ChatOutboxDeliveryMark] in plain household
/// words (#3702).
enum ChatOutboxDeliveryState {
  /// Saved locally and waiting for a connection or its turn to send
  /// (`"Waiting to send"`).
  waiting,

  /// Uploading an attachment or posting to the Quark (`"Sending…"`).
  sending,

  /// Confirmed stored on the Quark (`"Sent"`).
  sent,

  /// Failed to send (`"Couldn't send. Tap to try again"`).
  failed,

  /// Held waiting on a channel key or identity verification review.
  paused,
}

/// Plain-language delivery mark for chat messages (#3702).
///
/// Renders the delivery states defined in `docs/design/chat-offline.md` —
/// `"Waiting to send"`, `"Sent"`, and `"Couldn't send. Tap to try again"` (as
/// well as `"Sending…"` and paused hold reasons) — using `QuarkTokens`,
/// `QuarkIcons`, and `QuarkLoader`. When [state] is
/// [ChatOutboxDeliveryState.failed] and [onTap] is provided, renders a 48dp
/// minimum touch target so tapping the mark retries sending.
///
/// Key prefixes: `chat_outbox_delivery_mark_<id>` on the root mark and
/// `chat_outbox_delivery_tap_<id>` on the tappable retry wrapper when [onTap]
/// is active.
///
/// ```dart
/// ChatOutboxDeliveryMark(
///   id: 'msg-1',
///   state: ChatOutboxDeliveryState.waiting,
/// );
/// ```
class ChatOutboxDeliveryMark extends StatelessWidget {
  /// Creates a delivery mark for [id] in [state].
  const ChatOutboxDeliveryMark({
    required this.id,
    required this.state,
    this.label,
    this.onTap,
    super.key,
  });

  /// Stable identifier used to build deterministic `ValueKey`s.
  final String id;

  /// Current delivery state to render.
  final ChatOutboxDeliveryState state;

  /// Plain-language copy overriding the default label for [state].
  final String? label;

  /// Optional tap handler (used on [ChatOutboxDeliveryState.failed] to retry
  /// when tapped).
  final VoidCallback? onTap;

  /// Default plain-word label for [state].
  static String defaultLabelFor(ChatOutboxDeliveryState state) =>
      switch (state) {
        ChatOutboxDeliveryState.waiting => 'Waiting to send',
        ChatOutboxDeliveryState.sending => 'Sending…',
        ChatOutboxDeliveryState.sent => 'Sent',
        ChatOutboxDeliveryState.failed => "Couldn't send. Tap to try again",
        ChatOutboxDeliveryState.paused => 'Paused',
      };

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final isWarning =
        state == ChatOutboxDeliveryState.failed ||
        state == ChatOutboxDeliveryState.paused;
    final color = isWarning ? tokens.warning : tokens.mutedForeground;
    final text = label ?? defaultLabelFor(state);

    final row = Row(
      key: ValueKey('chat_outbox_delivery_mark_$id'),
      mainAxisSize: MainAxisSize.min,
      children: [
        switch (state) {
          ChatOutboxDeliveryState.waiting => Icon(
            QuarkIcons.schedule_rounded,
            size: 14,
            color: color,
          ),
          ChatOutboxDeliveryState.sending => const QuarkLoader(size: 14),
          ChatOutboxDeliveryState.sent => Icon(
            QuarkIcons.check,
            size: 14,
            color: color,
          ),
          ChatOutboxDeliveryState.failed => Icon(
            QuarkIcons.error_outline,
            size: 14,
            color: color,
          ),
          ChatOutboxDeliveryState.paused => Icon(
            QuarkIcons.warning_amber,
            size: 14,
            color: color,
          ),
        },
        SizedBox(width: tokens.spacingXs),
        Flexible(
          child: Text(
            text,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 12, color: color),
          ),
        ),
      ],
    );

    final tap = onTap;
    if (tap == null) return row;
    return InkWell(
      mouseCursor: WidgetStateMouseCursor.clickable,
      key: ValueKey('chat_outbox_delivery_tap_$id'),
      onTap: tap,
      borderRadius: BorderRadius.circular(tokens.radiusSm),
      child: ConstrainedBox(
        constraints: const BoxConstraints(
          minHeight: kMinInteractiveDimension,
          minWidth: kMinInteractiveDimension,
        ),
        child: Align(
          alignment: AlignmentDirectional.centerStart,
          widthFactor: 1,
          child: Padding(
            padding: EdgeInsets.symmetric(vertical: tokens.spacingXs),
            child: row,
          ),
        ),
      ),
    );
  }
}
