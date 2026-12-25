import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/chat_controller.dart';
import 'package:quark/utils/chat_config.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/widgets/chat/show_chat_deliver_later_sheet.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The open side conversation (#4348) as a `QuarkBranchPanel`, fed from
/// [chat]: its parent, its replies as a `QuarkMessageList` that offers no
/// further branch, and a composer that replies with
/// [ChatController.sendInBranch], with "Also send to channel" from
/// [ChatController.branchAlsoToChannel] (#4350), any draft carried over from
/// a quote-reply suggestion via [ChatController.branchDraft] (#4435), or edits
/// a reply after [ChatController.startEdit] put one there.
///
/// Replies that haven't sent wait above the composer with their own retry
/// and discard, as the channel's do. A reply picked from the saved list
/// (#3562) is gone to through [ChatController.branchJumpId]. Copy, forward,
/// save, delete, react, links, edits and closing are the page's, through the callbacks, so their confirmations
/// and errors read the same as in the channel. [composerEpoch] remounts the
/// composer, as the page does after a failed edit.
///
/// Keys: `chat_branch_messages_<rootId>` on the replies and
/// `chat_branch_composer_<rootId>_<editing id>_<epoch>` on the composer;
/// the rest are `QuarkBranchPanel`'s, `QuarkMessageList`'s and
/// `ChatOutboxRow`'s.
class ChatBranchPane extends StatelessWidget {
  /// Creates the pane for [chat]'s open side conversation.
  const ChatBranchPane({
    required this.chat,
    required this.onClose,
    required this.onCopy,
    required this.onForward,
    required this.onToggleSaved,
    this.onTogglePinned,
    this.onRemind,
    required this.onDelete,
    required this.onReact,
    required this.onSubmitEdit,
    this.onSubmitEditWaiting,
    required this.onOpenLink,
    required this.onCopyCode,
    required this.avatarBuilder,
    this.householdEmoji = const {},
    this.pickMoreEmoji,
    this.onAddEmoji,
    this.onRemoveEmoji,
    this.composerEpoch = 0,
    super.key,
  });

  /// The chat page's controller, with a side conversation open.
  final ChatController chat;

  /// Closes the side conversation.
  final VoidCallback onClose;

  /// Copies a reply's text, by id.
  final ValueChanged<String> onCopy;

  /// Forwards a copy of a reply elsewhere (#4638), by id.
  final ValueChanged<String> onForward;

  /// Saves a reply to this account's own list, or takes it off (#3562).
  final ValueChanged<String> onToggleSaved;

  /// Pins a reply in the channel, or unpins it (#5498).
  final ValueChanged<String>? onTogglePinned;

  /// Sets or cancels a private on-device reminder on a reply (#5500).
  final ValueChanged<String>? onRemind;

  /// Deletes a reply, by id, after whatever confirmation the page asks.
  final ValueChanged<String> onDelete;

  /// Adds or takes back a reaction on a reply.
  final void Function(String messageId, String emoji) onReact;

  /// Saves the reply being edited as the text given.
  final ValueChanged<String> onSubmitEdit;

  /// Saves the waiting outbox reply being edited as the text given (#3702).
  final ValueChanged<String>? onSubmitEditWaiting;

  /// Opens a link in a reply.
  final ValueChanged<Uri> onOpenLink;

  /// Copies the code of a code block in a reply.
  final Future<void> Function(String code) onCopyCode;

  /// Builds an author's avatar, by account id.
  final Widget Function(BuildContext context, String userId) avatarBuilder;

  /// The household's own emoji (#5366) on this device, by name.
  final Map<String, ImageProvider> householdEmoji;

  /// Opens the full picker for a reaction to a reply, by id; the package's own
  /// when null.
  final Future<String?> Function(BuildContext context, String messageId)?
  pickMoreEmoji;

  /// Adds a household emoji; null where the Quark has none to add to.
  final VoidCallback? onAddEmoji;

  /// Removes a household emoji, by name; null for anyone but an admin.
  final ValueChanged<String>? onRemoveEmoji;

  /// Bumped by the page to remount the composer.
  final int composerEpoch;

  @override
  Widget build(BuildContext context) {
    final c = chat;
    final rootId = c.branchId;
    final parent = c.branchParent;
    final editing = c.isEditingInBranch ? c.editingMessageId : null;
    final editingWaiting = c.isEditingOutboxInBranch ? c.editingOutboxId : null;
    final isEditingAny = editing != null || editingWaiting != null;
    final error = c.branchError;
    final permissions = c.selectedPermissions;
    return QuarkBranchPanel(
      parent: parent,
      onClose: onClose,
      householdEmoji: householdEmoji,
      parentAvatar: parent == null
          ? null
          : avatarBuilder(context, parent.authorId),
      messages: QuarkMessageList(
        key: ValueKey('chat_branch_messages_$rootId'),
        messages: c.branchItems,
        householdEmoji: householdEmoji,
        isBranch: true,
        isLoading: c.isLoadingBranch,
        error: error == null
            ? null
            : Errors.message(error, 'load the side conversation'),
        hasMore: c.hasOlderInBranch,
        onLoadOlder: c.loadOlderInBranch,
        onAtBottomChanged: c.setBranchAtBottom,
        permissions: permissions,
        currentUserId: c.currentUserKey,
        mentionNames: c.mentionNames,
        mentionLabels: c.mentionLabels,
        mentionEveryoneAuthorIds: c.mentionEveryoneAuthorIds,
        currentUserName: c.currentUserName,
        onCopy: onCopy,
        onForward: onForward,
        onToggleSaved: onToggleSaved,
        onTogglePinned: onTogglePinned,
        onRemind: onRemind,
        jumpToId: c.branchJumpId,
        onJumped: c.clearJump,
        onEdit: c.startEdit,
        onDelete: onDelete,
        onReact: onReact,
        pickMoreEmoji: pickMoreEmoji,
        onOpenLink: onOpenLink,
        onCopyCode: onCopyCode,
        avatarBuilder: avatarBuilder,
      ),
      composer: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final item in c.branchOutboundItems)
            ChatOutboxRow(
              item: item,
              householdEmoji: householdEmoji,
              onSendNow: item.canSendNow
                  ? () => unawaited(c.sendScheduledOutboxNow(item.id))
                  : null,
              onRetry: item.canRetry ? () => unawaited(c.retry(item.id)) : null,
              onEdit: item.canEdit ? () => c.startEditWaiting(item.id) : null,
              onCopyToDraft: item.canCopyToDraft
                  ? () => unawaited(c.copyOutboxToDraft(item.id))
                  : null,
              onCancel: c.canCancelOutbox(item.id)
                  ? () => unawaited(c.cancelOutbox(item.id))
                  : null,
              onDiscard: () => c.discard(item.id),
            ),
          if (editing != null)
            QuarkComposerContextBar(
              householdEmoji: householdEmoji,
              icon: QuarkIcons.edit_outlined,
              title: 'Editing message',
              text: c.nicknamed(c.editingText),
              cancelTooltip: 'Stop editing',
              onCancel: c.cancelEdit,
            ),
          if (editingWaiting != null)
            QuarkComposerContextBar(
              householdEmoji: householdEmoji,
              icon: QuarkIcons.edit_outlined,
              title: 'Editing waiting message',
              text: c.nicknamed(c.editingOutboxText),
              cancelTooltip: 'Stop editing',
              onCancel: c.cancelEditWaiting,
            ),
          QuarkEdgeInset(
            child: QuarkMessageComposer(
              key: ValueKey(
                'chat_branch_composer_${rootId}_'
                '${editing ?? editingWaiting ?? ''}_'
                '$composerEpoch',
              ),
              initialText: editing != null
                  ? c.editingText
                  : editingWaiting != null
                  ? c.editingOutboxText
                  : c.branchDraft,
              hintText: editingWaiting != null
                  ? 'Edit waiting message'
                  : editing != null
                  ? 'Edit message'
                  : 'Reply',
              // Editing is authorship, not send_messages (#2426).
              permissions: isEditingAny
                  ? {...permissions, ChatPermission.sendMessages}
                  : permissions,
              isWaitingForKey: c.isWaitingForKey,
              maxLength: ChatConfig.maxMessageLength,
              mentionNames: c.mentionNames,
              mentionLabels: c.mentionLabels,
              householdEmoji: householdEmoji,
              onAddEmoji: onAddEmoji,
              onRemoveEmoji: onRemoveEmoji,
              onSend: editing != null
                  ? onSubmitEdit
                  : editingWaiting != null
                  ? (onSubmitEditWaiting ??
                        (text) => unawaited(c.submitEditWaiting(text)))
                  : c.sendInBranch,
              onScheduleSend: isEditingAny
                  ? null
                  : (text) async {
                      final when = await showChatDeliverLaterSheet(context);
                      if (when == null) return false;
                      await c.sendInBranch(text, scheduledFor: when);
                      final error = c.outboxEnqueueError;
                      if (error != null) {
                        c.clearOutboxEnqueueError();
                        return false;
                      }
                      return true;
                    },
              // An edit is not a post, so slow mode never holds it (#4434).
              slowModeUntil: isEditingAny ? null : c.slowModeUntil,
              // An edit stays where it is (#4350). Slow mode would refuse the
              // channel copy right after the reply (#4434).
              alsoToChannel:
                  isEditingAny || (c.selectedChannel?.slowModeApplies ?? false)
                  ? null
                  : c.branchAlsoToChannel,
              onAlsoToChannelChanged: c.setBranchAlsoToChannel,
            ),
          ),
        ],
      ),
    );
  }
}
