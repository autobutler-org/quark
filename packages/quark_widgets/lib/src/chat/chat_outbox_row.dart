import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/quark_loader.dart';
import '../models/chat_outbox_item.dart';
import '../theme/quark_tokens.dart';
import 'chat_preview_text.dart';

/// One outbound chat message tracked by the durable outbox (#3702).
///
/// Drawn above the composer — never inside `QuarkMessageList` — so queued,
/// sending, paused, and failed messages stay visibly distinct from stored
/// history:
/// - [ChatOutboxItemState.scheduled]: schedule icon,
///   [ChatOutboxItem.statusLabel] (e.g. `"Scheduled for 20:00"`), and
///   **Send now** / **Edit** / **Copy to draft** / **Cancel** (#5499).
/// - [ChatOutboxItemState.queued]: schedule icon, [ChatOutboxItem.statusLabel]
///   (e.g. `"Waiting to send"`), optional [ChatOutboxItem.writtenLabel],
///   staged attachment badges, and **Edit** / **Copy to draft** / **Cancel**
///   (or **Discard**).
/// - [ChatOutboxItemState.paused]: warning icon, plain-language hold reason,
///   and **Edit** / **Copy to draft** / **Cancel** (or **Discard**).
/// - [ChatOutboxItemState.sending]: `QuarkLoader`, `"Sending…"` (or upload
///   progress with determinate `LinearProgressIndicator`), and optional
///   **Cancel** while uploading attachments.
/// - [ChatOutboxItemState.sent]: check icon and `"Sent"`, with no destructive
///   actions.
/// - [ChatOutboxItemState.failed]: warning tint, error icon, plain-language
///   [ChatOutboxItem.error] (e.g. `"Couldn't send. Tap to try again"`), tap-to-
///   retry when [ChatOutboxItem.canRetry] is true, and **Retry** / **Edit** /
///   **Copy to draft** / **Cancel** (or **Discard**).
///
/// Key prefixes: `chat_outbox_row_<id>` on the container,
/// `chat_outbox_scheduled_<id>`, `chat_outbox_queued_<id>`,
/// `chat_outbox_paused_<id>`, `chat_outbox_sending_<id>`,
/// `chat_outbox_sent_<id>`, and `chat_outbox_failed_<id>` on the leading
/// indicator,
/// `chat_outbox_tap_retry_<id>` on the tap-to-retry surface of a failed row,
/// `chat_outbox_progress_<id>` on the attachment upload progress bar,
/// `chat_outbox_attachment_<attachmentId>` on each staged attachment chip, and
/// `chat_outbox_send_now_<id>`, `chat_outbox_retry_<id>`,
/// `chat_outbox_edit_<id>`, `chat_outbox_draft_<id>`,
/// `chat_outbox_cancel_<id>`, and `chat_outbox_discard_<id>` on the action
/// buttons.
///
/// ```dart
/// ChatOutboxRow(
///   item: const ChatOutboxItem(
///     id: 'msg-1',
///     text: 'Picking up groceries now',
///     state: ChatOutboxItemState.queued,
///     canEdit: true,
///   ),
///   onEdit: () {},
///   onCancel: () {},
/// );
/// ```
class ChatOutboxRow extends StatelessWidget {
  /// Creates a row for [item].
  const ChatOutboxRow({
    required this.item,
    this.onSendNow,
    this.onRetry,
    this.onEdit,
    this.onCopyToDraft,
    this.onCancel,
    this.onDiscard,
    this.householdEmoji = const {},
    super.key,
  });

  /// The outbound message to render.
  final ChatOutboxItem item;

  /// Called when **Send now** is tapped on a [ChatOutboxItemState.scheduled]
  /// row whose [ChatOutboxItem.canSendNow] is true (#5499).
  final VoidCallback? onSendNow;

  /// Called when **Retry** (or the failed row itself) is tapped on a
  /// [ChatOutboxItemState.failed] row whose [ChatOutboxItem.canRetry] is true.
  final VoidCallback? onRetry;

  /// Called when **Edit** is tapped on a queued, paused, or failed row whose
  /// [ChatOutboxItem.canEdit] is true.
  final VoidCallback? onEdit;

  /// Called when **Copy to draft** is tapped on a queued, paused, or failed
  /// row whose [ChatOutboxItem.canCopyToDraft] is true.
  final VoidCallback? onCopyToDraft;

  /// Called when **Cancel** is tapped on a queued, paused, failed, or
  /// attachment-uploading row.
  final VoidCallback? onCancel;

  /// Called when **Discard** is tapped on a queued, paused, or failed row
  /// (when [onCancel] is not provided).
  final VoidCallback? onDiscard;

  /// The household's own emoji by name (#5366), each with its picture, drawn in
  /// the message's text.
  final Map<String, ImageProvider> householdEmoji;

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
    final canTapRetry =
        state == ChatOutboxItemState.failed && item.canRetry && onRetry != null;
    final showSendNow =
        state == ChatOutboxItemState.scheduled &&
        item.canSendNow &&
        onSendNow != null;
    final showRetry = canTapRetry;
    final showEdit =
        state != ChatOutboxItemState.sending &&
        state != ChatOutboxItemState.sent &&
        item.canEdit &&
        onEdit != null;
    final showCopyToDraft =
        state != ChatOutboxItemState.sending &&
        state != ChatOutboxItemState.sent &&
        item.canCopyToDraft &&
        onCopyToDraft != null;
    final showCancel = state != ChatOutboxItemState.sent && onCancel != null;
    final showDiscard =
        !showCancel &&
        state != ChatOutboxItemState.sending &&
        state != ChatOutboxItemState.sent &&
        onDiscard != null;
    final uploadProgress = item.uploadProgress;

    final headerContent = Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 2),
          child: switch (state) {
            ChatOutboxItemState.scheduled => Icon(
              QuarkIcons.schedule_rounded,
              key: ValueKey('chat_outbox_scheduled_${item.id}'),
              size: 18,
              color: accent,
            ),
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
            ChatOutboxItemState.sent => Icon(
              QuarkIcons.check,
              key: ValueKey('chat_outbox_sent_${item.id}'),
              size: 18,
              color: accent,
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
              if (item.text.isNotEmpty)
                ChatPreviewText(
                  item.text,
                  maxLines: 2,
                  householdEmoji: householdEmoji,
                  style: TextStyle(color: tokens.foreground),
                ),
              if (item.attachments.isNotEmpty) ...[
                if (item.text.isNotEmpty) SizedBox(height: tokens.spacingXs),
                Wrap(
                  spacing: tokens.spacingXs,
                  runSpacing: tokens.spacingXs,
                  children: [
                    for (final att in item.attachments)
                      DecoratedBox(
                        key: ValueKey('chat_outbox_attachment_${att.id}'),
                        decoration: BoxDecoration(
                          color: tokens.background,
                          border: Border.all(color: tokens.border),
                          borderRadius: BorderRadius.circular(tokens.radiusSm),
                        ),
                        child: Padding(
                          padding: EdgeInsets.symmetric(
                            horizontal: tokens.spacingSm,
                            vertical: 2,
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                att.isUploaded
                                    ? QuarkIcons.check
                                    : QuarkIcons.attach_file,
                                size: 14,
                                color: tokens.mutedForeground,
                              ),
                              SizedBox(width: tokens.spacingXs),
                              Flexible(
                                child: Text(
                                  '${att.name} (${att.sizeLabel})',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: tokens.foreground,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
              ],
              if (state == ChatOutboxItemState.sending &&
                  uploadProgress != null) ...[
                SizedBox(height: tokens.spacingXs),
                LinearProgressIndicator(
                  key: ValueKey('chat_outbox_progress_${item.id}'),
                  value: uploadProgress.clamp(0.0, 1.0),
                ),
              ],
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
    );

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
            if (canTapRetry)
              InkWell(
                mouseCursor: WidgetStateMouseCursor.clickable,
                key: ValueKey('chat_outbox_tap_retry_${item.id}'),
                onTap: onRetry,
                borderRadius: BorderRadius.circular(tokens.radiusSm),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(
                    minHeight: kMinInteractiveDimension,
                  ),
                  child: Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: headerContent,
                  ),
                ),
              )
            else
              headerContent,
            if (showSendNow ||
                showRetry ||
                showEdit ||
                showCopyToDraft ||
                showCancel ||
                showDiscard)
              Wrap(
                spacing: tokens.spacingXs,
                runSpacing: 0,
                alignment: WrapAlignment.end,
                children: [
                  if (showSendNow)
                    TextButton(
                      key: ValueKey('chat_outbox_send_now_${item.id}'),
                      style: _buttonStyle,
                      onPressed: onSendNow,
                      child: const Text('Send now'),
                    ),
                  if (showRetry)
                    TextButton(
                      key: ValueKey('chat_outbox_retry_${item.id}'),
                      style: _buttonStyle,
                      onPressed: onRetry,
                      child: const Text('Retry'),
                    ),
                  if (showEdit)
                    TextButton(
                      key: ValueKey('chat_outbox_edit_${item.id}'),
                      style: _buttonStyle,
                      onPressed: onEdit,
                      child: const Text('Edit'),
                    ),
                  if (showCopyToDraft)
                    TextButton(
                      key: ValueKey('chat_outbox_draft_${item.id}'),
                      style: _buttonStyle,
                      onPressed: onCopyToDraft,
                      child: const Text('Copy to draft'),
                    ),
                  if (showCancel)
                    TextButton(
                      key: ValueKey('chat_outbox_cancel_${item.id}'),
                      style: _buttonStyle,
                      onPressed: onCancel,
                      child: const Text('Cancel'),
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
