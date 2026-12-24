import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/quark_loader.dart';
import '../models/chat_outbox_item.dart';
import '../theme/quark_tokens.dart';

/// One outbound chat message the Quark has not stored yet (#3702).
///
/// Drawn above the composer — never inside `QuarkMessageList` — so queued,
/// sending, paused, and failed messages stay visibly distinct from stored
/// history:
/// - [ChatOutboxItemState.queued]: schedule icon, [ChatOutboxItem.statusLabel]
///   (e.g. `"Waiting to send"`), optional [ChatOutboxItem.writtenLabel], and
///   **Copy to draft** / **Discard**.
/// - [ChatOutboxItemState.paused]: warning icon, plain-language hold reason,
///   and **Copy to draft** / **Discard**.
/// - [ChatOutboxItemState.sending]: `QuarkLoader` and `"Sending…"`, with no
///   destructive actions while the HTTP request is in flight.
/// - [ChatOutboxItemState.failed]: warning tint, error icon, plain-language
///   [ChatOutboxItem.error], and **Retry** / **Copy to draft** / **Discard**.
///
/// Key prefixes: `chat_outbox_row_<id>` on the container,
/// `chat_outbox_queued_<id>`, `chat_outbox_paused_<id>`,
/// `chat_outbox_sending_<id>`, and `chat_outbox_failed_<id>` on the leading
/// indicator, and `chat_outbox_retry_<id>`, `chat_outbox_draft_<id>`, and
/// `chat_outbox_discard_<id>` on the action buttons.
///
/// ```dart
/// ChatOutboxRow(
///   item: const ChatOutboxItem(
///     id: 'msg-1',
///     text: 'Picking up groceries now',
///     state: ChatOutboxItemState.queued,
///   ),
///   onCopyToDraft: () {},
///   onDiscard: () {},
/// );
/// ```
class ChatOutboxRow extends StatelessWidget {
  /// Creates a row for [item].
  const ChatOutboxRow({
    required this.item,
    this.onRetry,
    this.onCopyToDraft,
    this.onDiscard,
    super.key,
  });

  /// The unsent message to render.
  final ChatOutboxItem item;

  /// Called when **Retry** is tapped on a [ChatOutboxItemState.failed] row.
  final VoidCallback? onRetry;

  /// Called when **Copy to draft** is tapped on a queued, paused, or failed
  /// row whose [ChatOutboxItem.canCopyToDraft] is true.
  final VoidCallback? onCopyToDraft;

  /// Called when **Discard** is tapped on a queued, paused, or failed row.
  final VoidCallback? onDiscard;

  static const _buttonStyle = ButtonStyle(
    minimumSize: WidgetStatePropertyAll(
      Size(kMinInteractiveDimension, kMinInteractiveDimension),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final state = item.state;
    final isWarning =
        state == ChatOutboxItemState.failed ||
        state == ChatOutboxItemState.paused;
    final accent = isWarning ? tokens.warning : tokens.mutedForeground;
    final statusLine = switch (state) {
      ChatOutboxItemState.failed => item.error ?? item.statusLabel,
      ChatOutboxItemState.queued when item.writtenLabel != null =>
        '${item.statusLabel} · ${item.writtenLabel}',
      _ => item.statusLabel,
    };
    final showRetry = state == ChatOutboxItemState.failed && onRetry != null;
    final showCopyToDraft =
        state != ChatOutboxItemState.sending &&
        item.canCopyToDraft &&
        onCopyToDraft != null;
    final showDiscard =
        state != ChatOutboxItemState.sending && onDiscard != null;

    return DecoratedBox(
      key: ValueKey('chat_outbox_row_${item.id}'),
      decoration: BoxDecoration(
        color: isWarning
            ? tokens.warning.withValues(alpha: 0.12)
            : tokens.sidebar,
        border: Border(top: BorderSide(color: tokens.border)),
      ),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: tokens.spacingMd,
          vertical: tokens.spacingXs,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: switch (state) {
                    ChatOutboxItemState.queued => Icon(
                      QuarkIcons.schedule_rounded,
                      key: ValueKey('chat_outbox_queued_${item.id}'),
                      size: 18,
                      color: accent,
                    ),
                    ChatOutboxItemState.paused => Icon(
                      QuarkIcons.warning_amber,
                      key: ValueKey('chat_outbox_paused_${item.id}'),
                      size: 18,
                      color: accent,
                    ),
                    ChatOutboxItemState.sending => QuarkLoader(
                      key: ValueKey('chat_outbox_sending_${item.id}'),
                      size: 18,
                    ),
                    ChatOutboxItemState.failed => Icon(
                      QuarkIcons.error_outline,
                      key: ValueKey('chat_outbox_failed_${item.id}'),
                      size: 18,
                      color: accent,
                    ),
                  },
                ),
                SizedBox(width: tokens.spacingSm),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        item.text,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: tokens.foreground),
                      ),
                      Text(
                        statusLine,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 12, color: accent),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            if (showRetry || showCopyToDraft || showDiscard)
              Wrap(
                spacing: tokens.spacingXs,
                runSpacing: 0,
                alignment: WrapAlignment.end,
                children: [
                  if (showRetry)
                    TextButton(
                      key: ValueKey('chat_outbox_retry_${item.id}'),
                      style: _buttonStyle,
                      onPressed: onRetry,
                      child: const Text('Retry'),
                    ),
                  if (showCopyToDraft)
                    TextButton(
                      key: ValueKey('chat_outbox_draft_${item.id}'),
                      style: _buttonStyle,
                      onPressed: onCopyToDraft,
                      child: const Text('Copy to draft'),
                    ),
                  if (showDiscard)
                    TextButton(
                      key: ValueKey('chat_outbox_discard_${item.id}'),
                      style: _buttonStyle,
                      onPressed: onDiscard,
                      child: const Text('Discard'),
                    ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}
