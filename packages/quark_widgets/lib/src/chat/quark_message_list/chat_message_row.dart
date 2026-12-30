import 'package:material_ui/material_ui.dart';
import 'package:flutter/semantics.dart' show CustomSemanticsAction;
import 'package:quark_icons/quark_icons.dart';

import '../../core/quark_menu_button.dart';
import '../../core/show_quark_menu.dart';
import '../../models/chat_attachment_item.dart';
import '../../models/chat_message_item.dart';
import '../../models/chat_poll_answer.dart';
import '../../models/quark_menu_entry.dart';
import '../../theme/quark_tokens.dart';
import '../chat_mentions.dart';
import '../chat_outbox_delivery_mark.dart';
import '../chat_sticker_image.dart';
import '../quark_link_preview_card.dart';
import '../quark_poll_card.dart';
import '../chat_emoji_picker.dart';
import 'chat_message_row/chat_branch_chip.dart';
import 'chat_message_row/chat_in_voice_line.dart';
import 'chat_message_row/chat_message_attachment.dart';
import 'chat_message_row/chat_message_body.dart';
import 'chat_message_row/chat_message_context_menu.dart';
import 'chat_message_row/chat_message_quote.dart';
import 'chat_message_row/chat_name_label.dart';
import 'chat_message_row/chat_reaction_bar.dart';
import 'chat_message_row/chat_reaction_picker.dart';

/// One message a person sent, with the author's avatar, name and time above
/// it when it starts a group, or indented under the group's header when it
/// does not.
///
/// Draws the body of a text message, a poll's `QuarkPollCard`, the "waiting
/// for key" placeholder, or a deleted message's tombstone, according to
/// [ChatMessageItem.kind]. A text message's [ChatMessageItem.attachments]
/// are under the body: a photo or a video [thumbnailBuilder] draws is a
/// `ChatMessageAttachment`, the picture with no card or buttons, and anything
/// else is a `ChatAttachmentTile`. An empty body with attachments
/// shows only those. A sticker message ([ChatMessageItem.sticker], #4410)
/// is a `ChatStickerImage`, the picture alone with no bubble or buttons,
/// in place of its body. One that says its author is in voice
/// ([ChatMessageItem.isInVoice], #5944) is a `ChatInVoiceLine` with
/// [roomButtonBuilder]'s button. A text message's [ChatMessageItem.linkPreview] is a
/// `QuarkLinkPreviewCard` under the body, whose tap opens its address through
/// [onOpenLink] like the link in the text; it draws only the bytes the
/// message carries and fetches nothing. Save actions on a tile call
/// [onSaveAttachmentsToDevice] and [onSaveAttachmentsToFiles]; for a message
/// with a photo or a video they are in its menu too, for every attachment,
/// and the menu a hold on one picture opens saves that one. A poll's card answers with [onAnswerPoll],
/// closes with [onClosePoll], exports with [onExportPoll] and opens its
/// event with [onOpenPlan]. System
/// lines are a `ChatSystemLine` instead. A text message's reactions sit under
/// its body as a `ChatReactionBar`, and [onReact] adds a `ChatReactionPicker`
/// at the row's end as the quick way to react. "More emoji" there, and in the
/// menu, opens the full picker, or [pickMoreEmoji] when the caller supplies
/// one.
///
/// A text message's actions are "Copy text" with [onCopy], "Reply" with
/// [onReply], "Forward" with [onForward], "Save to device" and "Save to my
/// files" for a photo or a video, "Save voice messages from here…" for a
/// voice message with [onSaveVoicesFrom], "Save message" with [onToggleSaved]
/// ("Remove from saved" once [ChatMessageItem.isSaved]), "Pin message" with
/// [onTogglePinned] ("Unpin message" once [ChatMessageItem.isPinned]),
/// "Remind me…" with [onRemind] ("Cancel reminder" once
/// [ChatMessageItem.hasReminder]), "Start side conversation" with
/// [onStartBranch] ("Open side conversation" once it has one), "Add
/// reaction" with [onReact], "Edit" with [onEdit], and "Delete" with
/// [onDelete]. A null callback leaves its
/// action out, and with all of them null there are none. A message with a
/// side conversation ([ChatMessageItem.branch]) draws a `ChatBranchChip`
/// under its body, whose tap fires [onOpenBranch]. An edited message says "(edited)" under
/// its body. A reply draws the message it quotes above its body as a
/// `ChatMessageQuote`, and a tap on that fires [onOpenQuote]. A forwarded
/// copy ([ChatMessageItem.isForwarded]) says "Forwarded" above its body and
/// nothing of where it came from. [highlighted]
/// tints the row the way an open menu does, for a message just gone to. They come in one of
/// two presentations, which [touchMenu] picks:
///
/// - **Pointer** (the default, and what `QuarkMessageList` uses on the
///   desktop platforms): a menu through `showQuarkMenu`, opened at the
///   pointer by a right-click or by the three-dot button at the row's end,
///   which the keyboard reaches. "Add reaction" opens the picker's emoji and
///   "More emoji" as a second menu in the same place. Holding the button
///   down on a photo or a video opens it too. Any other long press is left
///   to whatever is above the row, such as a `SelectionArea`.
/// - **Touch** (iOS and Android): a long press opens a
///   `ChatMessageContextMenu`, which lifts a copy of the message over a
///   blurred page, with the emoji as a bar above it and the other actions
///   in full under it, all clear of the keyboard. There is no three-dot
///   button, and a screen reader finds every action on the row as a custom
///   action, "Add reaction" opening the context menu at its bar. A
///   right-click still opens the pointer menu.
///
/// With [onOpenLink] set, the web addresses in a text message are links (see
/// `ChatMessageBody`), except in a message whose sender is unverified: an
/// address from someone who may not be who they claim is not put one tap
/// away. With [onCopyCode] set, a code block in a text message has a copy
/// button that hands it the block's code.
///
/// Each `:name:` in a text message that names one of [householdEmoji] is drawn
/// as its picture (#5366), in an unverified sender's message too, and so is a
/// reaction that is one.
///
/// Each `@name` in a text message that names one of [mentionNames] is drawn
/// as a mention (see `ChatMessageBody`). A message that mentions [selfName],
/// the reader, stands on a tint of the primary color with a bar down its
/// leading edge, and a screen reader hears "Mentions you". An unverified
/// message draws no mentions: its text is not the sender's.
///
/// While a menu a long press or right-click opened is open, the row stands
/// on a tint of the primary color. It clears when an action is chosen or the
/// menu is dismissed, and "Add reaction" keeps it until its emoji menu closes.
///
/// A part of `QuarkMessageList`, tested through it.
///
/// Key prefixes: `message_menu_open_<id>` on the row's tint (its color is
/// null when no menu is open), `message_mention_<id>` on the highlight of a message that
/// mentions the reader, `message_body_<id>` on a text message's body,
/// `message_menu_<id>` on the menu button, `message_copy_<id>`,
/// `message_reply_<id>`, `message_forward_<id>`,
/// `message_save_device_<id>`, `message_save_files_<id>`,
/// `message_save_voices_<id>`, `message_save_<id>`,
/// `message_pin_<id>`, `message_pinned_<id>` on a pinned message's mark,
/// `message_remind_<id>`, `message_start_branch_<id>`, `message_menu_react_<id>`, `message_edit_<id>`
/// and `message_delete_<id>` on the menu's entries, those of `ChatMessageQuote`
/// and `ChatBranchChip`, `message_forwarded_<id>` on the "Forwarded" mark,
/// `message_edited_<id>` on the "(edited)" marker, `message_sticker_<id>` on
/// a sticker message's picture, `message_in_voice_<id>` on the line that says
/// who is in voice
/// (the touch menu has no `message_menu_react_<id>`: its bar replaces it),
/// `message_menu_react_<id>_<emoji>` on each emoji "Add reaction" or the
/// touch menu's bar offers, `message_menu_react_<id>_more` on their "More
/// emoji", `message_context_copy_<id>` and `message_context_lift_<id>` on the
/// touch menu's copy of the message, and those of `ChatReactionBar`,
/// `ChatReactionPicker`, `ChatAttachmentTile`, `ChatMessageAttachment`,
/// `QuarkLinkPreviewCard` (its
/// id is the message's) and `QuarkPollCard`. While the
/// touch menu is open its copy is a second row, so the row's own keys are
/// found twice.
class ChatMessageRow extends StatefulWidget {
  /// Creates the row for [message].
  const ChatMessageRow({
    required this.message,
    required this.avatar,
    this.avatarSize = 32,
    this.onCopy,
    this.onReply,
    this.onForward,
    this.onToggleSaved,
    this.onTogglePinned,
    this.onRemind,
    this.onOpenQuote,
    this.onStartBranch,
    this.onOpenBranch,
    this.highlighted = false,
    this.onEdit,
    this.onDelete,
    this.onReact,
    this.pickMoreEmoji,
    this.onOpenLink,
    this.onCopyCode,
    this.onAnswerPoll,
    this.onClosePoll,
    this.onExportPoll,
    this.onOpenPlan,
    this.onOpenAttachment,
    this.onPlayAttachment,
    this.onSaveAttachmentsToDevice,
    this.onSaveAttachmentsToFiles,
    this.thumbnailBuilder,
    this.voiceBuilder,
    this.roomButtonBuilder,
    this.onSaveVoicesFrom,
    this.mentionNames = const [],
    this.mentionLabels = const {},
    this.selfName,
    this.householdEmoji = const {},
    this.touchMenu = false,
    super.key,
  });

  /// The message to draw.
  final ChatMessageItem message;

  /// The author's avatar, which also means this row starts a group and shows
  /// the author's name and the time. Null indents the row under the group
  /// above it.
  final Widget? avatar;

  /// The width reserved for the avatar, so grouped rows line up under it.
  final double avatarSize;

  /// Copies the message's text. Null leaves "Copy text" out of the menu.
  final VoidCallback? onCopy;

  /// Starts a reply quoting the message. Null leaves "Reply" out of the menu.
  final VoidCallback? onReply;

  /// Sends a copy of the message somewhere else (#4638); picking where is
  /// the caller's. Null leaves "Forward" out of the menu.
  final VoidCallback? onForward;

  /// Puts the message on the reader's own saved list, or takes it off when
  /// [ChatMessageItem.isSaved] (#3562). Null leaves "Save message" out of the
  /// menu.
  final VoidCallback? onToggleSaved;

  /// Pins the message in its channel, or unpins it when
  /// [ChatMessageItem.isPinned] (#5498). Null leaves "Pin message" out of
  /// the menu.
  final VoidCallback? onTogglePinned;

  /// Sets or cancels an on-device reminder for this message (#5500). Null
  /// leaves "Remind me…" out of the menu.
  final VoidCallback? onRemind;

  /// Goes to the message this one quotes. Null leaves the quote inert.
  final VoidCallback? onOpenQuote;

  /// Opens the side conversation branched from the message, starting it
  /// when there is none (#3561). Null leaves "Start side conversation" out
  /// of the menu.
  final VoidCallback? onStartBranch;

  /// Opens the side conversation branched from the message from its chip.
  /// Null leaves the chip out.
  final VoidCallback? onOpenBranch;

  /// Whether the row stands on the tint an open menu gives it, as a message
  /// just gone to from a quote does.
  final bool highlighted;

  /// Starts editing the message. Null leaves "Edit" out of the menu.
  final VoidCallback? onEdit;

  /// Deletes the message. Null leaves "Delete" out of the menu.
  final VoidCallback? onDelete;

  /// Adds or takes back a reaction, with its emoji, from the picker, the menu
  /// or a reaction chip. Null leaves the picker and the menu's "Add reaction"
  /// out and the chips inert.
  final ValueChanged<String>? onReact;

  /// Asks for an emoji beyond the quick six. Null opens the built-in picker.
  /// A null result adds no reaction.
  final Future<String?> Function(BuildContext context, String messageId)?
  pickMoreEmoji;

  /// Called with a web address in the message's text when it is tapped. Null
  /// draws the text with no links, as an unverified message always is.
  final ValueChanged<Uri>? onOpenLink;

  /// Called with a code block's code when its copy button is pressed. Null
  /// leaves code blocks without one.
  final Future<void> Function(String code)? onCopyCode;

  /// Answers a poll message. Null draws its card's inputs disabled.
  final ValueChanged<ChatPollAnswer>? onAnswerPoll;

  /// Closes a poll message. Null leaves its card's "Close poll" out.
  final VoidCallback? onClosePoll;

  /// Exports a poll message's results. Null leaves its card's "Export" out.
  final VoidCallback? onExportPoll;

  /// Opens the event a poll message asks about. Null leaves its card's "Open
  /// in Calendar" out.
  final VoidCallback? onOpenPlan;

  /// Called with an image or a file attached to this message when its tile
  /// is tapped. Null leaves those tiles inert.
  final ValueChanged<ChatAttachmentItem>? onOpenAttachment;

  /// Called with a video attached to this message when its play control is
  /// tapped. Null leaves the control disabled.
  final ValueChanged<ChatAttachmentItem>? onPlayAttachment;

  /// Called with the attachments "Save to device" was chosen for: one from
  /// its card or a hold on its picture, all of them from the message's menu.
  /// Null leaves that action out.
  final ValueChanged<List<ChatAttachmentItem>>? onSaveAttachmentsToDevice;

  /// Called with the attachments "Save to my files" was chosen for, as
  /// [onSaveAttachmentsToDevice] is. Null leaves that action out.
  final ValueChanged<List<ChatAttachmentItem>>? onSaveAttachmentsToFiles;

  /// Builds the picture of a photo or a video, which fills the box it is
  /// given. An image it returns null for keeps its card, and with no builder
  /// so does a video.
  final Widget? Function(BuildContext context, ChatAttachmentItem item)?
  thumbnailBuilder;

  /// Builds the player of a voice message (#5837). Null draws a card.
  final Widget Function(BuildContext context, ChatAttachmentItem item)?
  voiceBuilder;

  /// Builds the button that joins the voice room, for a message with
  /// [ChatMessageItem.isInVoice] (#5944). Null draws none.
  final Widget Function(BuildContext context, String messageId)?
  roomButtonBuilder;

  /// Starts picking the voice messages from this one on, to save as one file
  /// (#5839). Null leaves "Save voice messages from here…" out of a voice
  /// message's menu.
  final VoidCallback? onSaveVoicesFrom;

  /// The names an `@mention` in the message can resolve to. Empty draws none.
  final List<String> mentionNames;

  /// The nickname drawn for each of [mentionNames] that has one (#5386).
  final Map<String, String> mentionLabels;

  /// The reader's own name. A message that mentions it is highlighted. Null
  /// highlights nothing.
  final String? selfName;

  /// The household's own emoji by name, each with its picture. One in the
  /// text or a reaction is drawn, and the built-in reaction picker offers
  /// them all.
  final Map<String, ImageProvider> householdEmoji;

  /// Whether the row uses the touch presentation: a long press opens the
  /// `ChatMessageContextMenu`, there is no three-dot button, and the actions
  /// are the row's semantics custom actions. False is the pointer
  /// presentation, which leaves the long press to whatever is above the row,
  /// such as a `SelectionArea`.
  final bool touchMenu;

  /// [pickMoreEmoji], or the built-in picker with [householdEmoji].
  Future<String?> _pickMoreEmoji(BuildContext context, String messageId) =>
      pickMoreEmoji?.call(context, messageId) ??
      showChatEmojiPicker(
        context,
        messageId: messageId,
        householdEmoji: householdEmoji,
      );

  /// The files the menu's save actions are for: every one of them when the
  /// message has a photo, a video or a voice message, which have no buttons of
  /// their own, and none otherwise.
  List<ChatAttachmentItem> get _savedFromMenu =>
      message.attachments.any((a) => a.kind != ChatAttachmentKind.file)
      ? message.attachments
      : const [];

  /// Whether this is a voice message.
  bool get _isVoice =>
      message.attachments.any((a) => a.kind == ChatAttachmentKind.voice);

  /// The actions of a text message, as menu entries; empty for anything
  /// else. The save actions are for [saving], or for every attachment when
  /// it is null. [reactionMenuAt] is where "Add reaction" opens its emoji, read
  /// when it does, and [onReactionMenu] gets that menu's future. A null
  /// [reactionMenuAt] leaves "Add reaction" out, for the touch menu, whose
  /// bar offers the emoji instead.
  List<QuarkMenuEntry> menuEntries(
    BuildContext context, {
    Offset Function()? reactionMenuAt,
    ValueChanged<Future<void>>? onReactionMenu,
    ChatAttachmentItem? saving,
  }) {
    final saved = saving == null ? _savedFromMenu : [saving];
    final onSaveToDevice = onSaveAttachmentsToDevice;
    final onSaveToFiles = onSaveAttachmentsToFiles;
    final onSaveVoicesFrom = this.onSaveVoicesFrom;
    final onCopy = this.onCopy;
    final onReply = this.onReply;
    final onForward = this.onForward;
    final onToggleSaved = this.onToggleSaved;
    final onTogglePinned = this.onTogglePinned;
    final onRemind = this.onRemind;
    final onStartBranch = this.onStartBranch;
    final onEdit = this.onEdit;
    final onDelete = this.onDelete;
    final onReact = this.onReact;
    if (message.kind != ChatMessageKind.text) return const [];
    return [
      if (onCopy != null)
        QuarkMenuEntry(
          key: ValueKey('message_copy_${message.id}'),
          label: 'Copy text',
          icon: QuarkIcons.content_copy,
          onSelected: onCopy,
        ),
      if (onReply != null)
        QuarkMenuEntry(
          key: ValueKey('message_reply_${message.id}'),
          label: 'Reply',
          icon: QuarkIcons.reply,
          onSelected: onReply,
        ),
      if (onForward != null)
        QuarkMenuEntry(
          key: ValueKey('message_forward_${message.id}'),
          label: 'Forward',
          tooltip: 'Send a copy to another channel or person',
          icon: QuarkIcons.forward,
          onSelected: onForward,
        ),
      if (onSaveToDevice != null && saved.isNotEmpty)
        QuarkMenuEntry(
          key: ValueKey('message_save_device_${message.id}'),
          label: 'Save to device',
          icon: QuarkIcons.download_outlined,
          onSelected: () => onSaveToDevice(saved),
        ),
      if (onSaveToFiles != null && saved.isNotEmpty)
        QuarkMenuEntry(
          key: ValueKey('message_save_files_${message.id}'),
          label: 'Save to my files',
          icon: QuarkIcons.folder,
          onSelected: () => onSaveToFiles(saved),
        ),
      if (onSaveVoicesFrom != null && _isVoice)
        QuarkMenuEntry(
          key: ValueKey('message_save_voices_${message.id}'),
          label: 'Save voice messages from here…',
          tooltip: 'Save several voice messages as one audio file',
          icon: QuarkIcons.download_outlined,
          onSelected: onSaveVoicesFrom,
        ),
      if (onToggleSaved != null)
        QuarkMenuEntry(
          key: ValueKey('message_save_${message.id}'),
          label: message.isSaved ? 'Remove from saved' : 'Save message',
          tooltip: message.isSaved
              ? null
              : 'Keep it on your own list to find again',
          icon: message.isSaved
              ? QuarkIcons.saved_message_filled
              : QuarkIcons.saved_message,
          onSelected: onToggleSaved,
        ),
      if (onTogglePinned != null)
        QuarkMenuEntry(
          key: ValueKey('message_pin_${message.id}'),
          label: message.isPinned ? 'Unpin message' : 'Pin message',
          tooltip: message.isPinned
              ? null
              : 'Keep it pinned in this channel for everyone',
          icon: message.isPinned
              ? QuarkIcons.pinned_message_filled
              : QuarkIcons.pinned_message,
          onSelected: onTogglePinned,
        ),
      if (onRemind != null)
        QuarkMenuEntry(
          key: ValueKey('message_remind_${message.id}'),
          label: message.hasReminder ? 'Cancel reminder' : 'Remind me…',
          tooltip: message.hasReminder
              ? null
              : 'Get brought back to this message on this device',
          icon: message.hasReminder
              ? QuarkIcons.notifications_off_outlined
              : QuarkIcons.notifications_outlined,
          onSelected: onRemind,
        ),
      if (onStartBranch != null)
        QuarkMenuEntry(
          key: ValueKey('message_start_branch_${message.id}'),
          label: message.branch == null
              ? 'Start side conversation'
              : 'Open side conversation',
          icon: QuarkIcons.side_conversation,
          onSelected: onStartBranch,
        ),
      if (onReact != null && reactionMenuAt != null)
        QuarkMenuEntry(
          key: ValueKey('message_menu_react_${message.id}'),
          label: 'Add reaction',
          icon: QuarkIcons.add_reaction_outlined,
          onSelected: () {
            if (!context.mounted) return;
            final emojiMenu = showQuarkMenu(
              context,
              position: reactionMenuAt(),
              entries: [
                for (final emoji in ChatReactionPicker.choices)
                  QuarkMenuEntry(
                    key: ValueKey('message_menu_react_${message.id}_$emoji'),
                    label: emoji,
                    onSelected: () => onReact(emoji),
                  ),
                QuarkMenuEntry(
                  key: ValueKey('message_menu_react_${message.id}_more'),
                  label: 'More emoji',
                  icon: QuarkIcons.search,
                  onSelected: () => requestMoreEmoji(
                    context,
                    messageId: message.id,
                    onPick: onReact,
                    pickMore: _pickMoreEmoji,
                  ),
                ),
              ],
            );
            onReactionMenu?.call(emojiMenu);
          },
        ),
      if (onEdit != null)
        QuarkMenuEntry(
          key: ValueKey('message_edit_${message.id}'),
          label: 'Edit',
          icon: QuarkIcons.edit_outlined,
          onSelected: onEdit,
        ),
      if (onDelete != null)
        QuarkMenuEntry(
          key: ValueKey('message_delete_${message.id}'),
          label: 'Delete',
          icon: QuarkIcons.delete_outline,
          destructive: true,
          onSelected: onDelete,
        ),
    ];
  }

  /// The widest a message's text runs before it wraps, about 80 characters
  /// of body text: a line across a desktop window is too long to read
  /// (#3257).
  static const double maxBodyWidth = 600;

  /// The time drawn beside the author's name, as `HH:mm`.
  static String timeOf(DateTime at) =>
      '${at.hour.toString().padLeft(2, '0')}:'
      '${at.minute.toString().padLeft(2, '0')}';

  @override
  State<ChatMessageRow> createState() => _ChatMessageRowState();
}

/// The state of a [ChatMessageRow]: whether a menu it opened is open, which
/// tints the row until that menu, and the emoji menu "Add reaction" opens in
/// its place, has closed.
class _ChatMessageRowState extends State<ChatMessageRow> {
  bool _menuOpen = false;

  /// [handler] called with [value], or null when there is no handler.
  static VoidCallback? _calling<T>(ValueChanged<T>? handler, T value) =>
      handler == null ? null : () => handler(value);

  /// Tints the row until [menu] has closed.
  Future<void> _tintWhile(Future<void> Function() menu) async {
    setState(() => _menuOpen = true);
    try {
      await menu();
    } finally {
      if (mounted) setState(() => _menuOpen = false);
    }
  }

  /// Opens the pointer menu at [position], its save actions for [saving]
  /// alone when set.
  Future<void> _openMenu(Offset position, {ChatAttachmentItem? saving}) =>
      _tintWhile(() async {
        // "Add reaction" opens its emoji menu as the first one closes; that
        // future is waited on too, so the tint does not blink off between them.
        Future<void>? emojiMenu;
        await showQuarkMenu(
          context,
          position: position,
          entries: widget.menuEntries(
            context,
            reactionMenuAt: () => position,
            onReactionMenu: (menu) => emojiMenu = menu,
            saving: saving,
          ),
        );
        await emojiMenu;
      });

  /// Opens the touch menu over this row, its save actions for [saving] alone
  /// when set.
  Future<void> _openContextMenu({ChatAttachmentItem? saving}) => _tintWhile(() {
    final row = widget;
    final onReact = row.onReact;
    final tokens = QuarkTokens.of(context);
    return showChatMessageContextMenu(
      context,
      messageId: row.message.id,
      indent: tokens.spacingMd + row.avatarSize + tokens.spacingSm,
      // The row as it looks, with nothing to tap: no menu and no picker.
      copy: ChatMessageRow(
        message: row.message,
        avatar: row.avatar,
        avatarSize: row.avatarSize,
        onOpenLink: row.onOpenLink,
        thumbnailBuilder: row.thumbnailBuilder,
        voiceBuilder: row.voiceBuilder,
        mentionNames: row.mentionNames,
        mentionLabels: row.mentionLabels,
        selfName: row.selfName,
        householdEmoji: row.householdEmoji,
        touchMenu: true,
      ),
      entries: row.menuEntries(context, saving: saving),
      onReact: onReact,
      onMoreEmoji: onReact == null
          ? null
          : () => requestMoreEmoji(
              context,
              messageId: row.message.id,
              onPick: onReact,
              pickMore: row._pickMoreEmoji,
            ),
    );
  });

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final message = widget.message;
    final avatarSize = widget.avatarSize;
    final onCopy = widget.onCopy;
    final onReply = widget.onReply;
    final onStartBranch = widget.onStartBranch;
    final onOpenBranch = widget.onOpenBranch;
    final branch = message.branch;
    final onEdit = widget.onEdit;
    final onDelete = widget.onDelete;
    final onOpenLink = widget.onOpenLink;
    final touchMenu = widget.touchMenu;
    final avatar = widget.avatar;
    final onReact = widget.onReact;
    final reacts = message.kind == ChatMessageKind.text;
    final selfName = widget.selfName;
    final mentionNames = reacts && !message.isUnverified
        ? widget.mentionNames
        : const <String>[];
    final mentionsSelf =
        selfName != null &&
        ChatMentions.mentions(message.body, mentionNames, selfName);
    final hasMenu =
        reacts &&
        (onCopy != null ||
            onReply != null ||
            widget.onForward != null ||
            widget.onToggleSaved != null ||
            widget.onTogglePinned != null ||
            widget.onRemind != null ||
            onStartBranch != null ||
            onReact != null ||
            onEdit != null ||
            onDelete != null ||
            (widget.onSaveVoicesFrom != null && widget._isVoice) ||
            ((widget.onSaveAttachmentsToDevice != null ||
                    widget.onSaveAttachmentsToFiles != null) &&
                widget._savedFromMenu.isNotEmpty));
    final poll = message.poll;
    final linkPreview = message.linkPreview;
    final muted = TextStyle(
      color: tokens.mutedForeground,
      fontStyle: FontStyle.italic,
    );

    final body = switch (message.kind) {
      ChatMessageKind.waitingForKey => Row(
        children: [
          Icon(QuarkIcons.key, size: 16, color: tokens.mutedForeground),
          SizedBox(width: tokens.spacingXs),
          Flexible(
            child: Text(
              'Waiting for the key to read this message',
              style: muted,
            ),
          ),
        ],
      ),
      ChatMessageKind.deleted => Row(
        children: [
          Icon(
            QuarkIcons.delete_outline,
            size: 16,
            color: tokens.mutedForeground,
          ),
          SizedBox(width: tokens.spacingXs),
          Flexible(child: Text('This message was deleted', style: muted)),
        ],
      ),
      ChatMessageKind.poll =>
        poll == null
            ? const SizedBox.shrink()
            // The card's border would touch the author's name above it.
            : Padding(
                padding: EdgeInsets.only(top: tokens.spacingXs),
                child: QuarkPollCard(
                  id: message.id,
                  poll: poll,
                  onAnswer: widget.onAnswerPoll,
                  onClose: widget.onClosePoll,
                  onExport: widget.onExportPoll,
                  onOpenPlan: widget.onOpenPlan,
                ),
              ),
      ChatMessageKind.text when message.sticker != null => Padding(
        padding: EdgeInsets.only(top: tokens.spacingXs),
        child: ChatStickerImage(
          key: ValueKey('message_sticker_${message.id}'),
          sticker: message.sticker!,
        ),
      ),
      ChatMessageKind.text when message.isInVoice => ChatInVoiceLine(
        key: ValueKey('message_in_voice_${message.id}'),
        text: message.body,
        time: avatar == null ? ChatMessageRow.timeOf(message.sentAt) : null,
        button: widget.roomButtonBuilder?.call(context, message.id),
      ),
      ChatMessageKind.text || ChatMessageKind.system => ChatMessageBody(
        key: ValueKey('message_body_${message.id}'),
        text: message.body,
        style: TextStyle(
          color: message.isUnverified ? tokens.warning : tokens.foreground,
        ),
        onOpenLink: reacts && !message.isUnverified ? onOpenLink : null,
        onCopyCode: reacts ? widget.onCopyCode : null,
        mentionNames: mentionNames,
        mentionLabels: widget.mentionLabels,
        selfName: selfName,
        householdEmoji: widget.householdEmoji,
      ),
    };

    final tinted = DecoratedBox(
      key: ValueKey('message_menu_open_${message.id}'),
      decoration: BoxDecoration(
        color: _menuOpen || widget.highlighted
            ? tokens.primary.withValues(alpha: 0.16)
            : null,
      ),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        // A right-click handler alone is announced as a tap action, and on
        // the web that swallows the clicks that select text. The three-dot
        // button is the pointer menu's way in for a screen reader.
        excludeFromSemantics: !touchMenu,
        onLongPress: hasMenu && touchMenu ? _openContextMenu : null,
        onSecondaryTapUp: hasMenu
            ? (details) => _openMenu(details.globalPosition)
            : null,
        child: Padding(
          padding: EdgeInsetsDirectional.only(
            start: tokens.spacingMd,
            top: avatar == null ? tokens.spacingXs : tokens.spacingSm,
            end: tokens.spacingMd,
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(width: avatarSize, child: avatar),
              SizedBox(width: tokens.spacingSm),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (avatar != null)
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.baseline,
                        textBaseline: TextBaseline.alphabetic,
                        children: [
                          Flexible(
                            child: Text(
                              message.authorName,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: tokens.foreground,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          if (message.authorLabel case final label?) ...[
                            SizedBox(width: tokens.spacingSm),
                            Flexible(child: ChatNameLabel(label)),
                          ],
                          SizedBox(width: tokens.spacingSm),
                          Text(
                            ChatMessageRow.timeOf(message.sentAt),
                            style: TextStyle(
                              color: tokens.mutedForeground,
                              fontSize: 12,
                            ),
                          ),
                        ],
                      ),
                    // The buttons stand beside the body, not the header: their
                    // 48dp sets the height of a short message, and beside the
                    // header they would set it short of the rest (#2890). They
                    // sit at the body's foot, level with its reactions: a
                    // reversed list grows a row upward, and from the top the
                    // first reaction moved the button just used from under the
                    // pointer and the focus ring (#3257).
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Expanded(
                          // At least as tall as the buttons, with the body at
                          // its top, so the buttons' foot is the body's.
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(
                              minHeight: kMinInteractiveDimension,
                            ),
                            child: Align(
                              alignment: AlignmentDirectional.topStart,
                              heightFactor: 1,
                              child: ConstrainedBox(
                                constraints: const BoxConstraints(
                                  maxWidth: ChatMessageRow.maxBodyWidth,
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    if (reacts && message.isPinned)
                                      Row(
                                        key: ValueKey(
                                          'message_pinned_${message.id}',
                                        ),
                                        children: [
                                          Icon(
                                            QuarkIcons.pinned_message_filled,
                                            size: 13,
                                            color: tokens.primary,
                                          ),
                                          SizedBox(width: tokens.spacingXs),
                                          Flexible(
                                            child: Text(
                                              'Pinned',
                                              style: TextStyle(
                                                color: tokens.primary,
                                                fontSize: 12,
                                                fontWeight: FontWeight.w500,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                    if (reacts && message.isForwarded)
                                      Row(
                                        key: ValueKey(
                                          'message_forwarded_${message.id}',
                                        ),
                                        children: [
                                          Icon(
                                            QuarkIcons.forward,
                                            size: 14,
                                            color: tokens.mutedForeground,
                                          ),
                                          SizedBox(width: tokens.spacingXs),
                                          Flexible(
                                            child: Text(
                                              'Forwarded',
                                              style: TextStyle(
                                                color: tokens.mutedForeground,
                                                fontSize: 12,
                                                fontStyle: FontStyle.italic,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                    if (reacts && message.quote != null)
                                      ChatMessageQuote(
                                        replyId: message.id,
                                        quote: message.quote!,
                                        onTap: widget.onOpenQuote,
                                        householdEmoji: widget.householdEmoji,
                                      ),
                                    if (message.body.isNotEmpty ||
                                        message.kind != ChatMessageKind.text ||
                                        message.attachments.isEmpty)
                                      body,
                                    if (reacts && linkPreview != null)
                                      Padding(
                                        padding: EdgeInsets.only(
                                          top: tokens.spacingXs,
                                        ),
                                        child: QuarkLinkPreviewCard(
                                          id: message.id,
                                          preview: linkPreview,
                                          onOpen:
                                              onOpenLink == null ||
                                                  message.isUnverified
                                              ? null
                                              : () =>
                                                    onOpenLink(linkPreview.url),
                                        ),
                                      ),
                                    if (reacts && message.isEdited)
                                      Text(
                                        '(edited)',
                                        key: ValueKey(
                                          'message_edited_${message.id}',
                                        ),
                                        style: TextStyle(
                                          color: tokens.mutedForeground,
                                          fontSize: 12,
                                        ),
                                      ),
                                    if (reacts && message.deliveryLabel != null)
                                      Padding(
                                        padding: EdgeInsets.only(
                                          top: tokens.spacingXs,
                                        ),
                                        child: ChatOutboxDeliveryMark(
                                          id: 'sent_${message.id}',
                                          state: ChatOutboxDeliveryState.sent,
                                          label: message.deliveryLabel,
                                        ),
                                      ),
                                    if (reacts)
                                      for (final attachment
                                          in message.attachments)
                                        Padding(
                                          padding: EdgeInsets.only(
                                            top: tokens.spacingXs,
                                          ),
                                          child: ChatMessageAttachment(
                                            item: attachment,
                                            thumbnailBuilder:
                                                widget.thumbnailBuilder,
                                            voiceBuilder: widget.voiceBuilder,
                                            onOpen: _calling(
                                              widget.onOpenAttachment,
                                              attachment,
                                            ),
                                            onPlay: _calling(
                                              widget.onPlayAttachment,
                                              attachment,
                                            ),
                                            onSaveToDevice: _calling(
                                              widget.onSaveAttachmentsToDevice,
                                              [attachment],
                                            ),
                                            onSaveToFiles: _calling(
                                              widget.onSaveAttachmentsToFiles,
                                              [attachment],
                                            ),
                                            onHold: !hasMenu
                                                ? null
                                                : (position) => touchMenu
                                                      ? _openContextMenu(
                                                          saving: attachment,
                                                        )
                                                      : _openMenu(
                                                          position,
                                                          saving: attachment,
                                                        ),
                                          ),
                                        ),
                                    if (reacts && message.reactions.isNotEmpty)
                                      ChatReactionBar(
                                        messageId: message.id,
                                        reactions: message.reactions,
                                        onToggle: onReact,
                                        householdEmoji: widget.householdEmoji,
                                        touchTargets: touchMenu,
                                      ),
                                    if (branch != null && onOpenBranch != null)
                                      ChatBranchChip(
                                        messageId: message.id,
                                        branch: branch,
                                        onOpen: onOpenBranch,
                                      ),
                                    if (message.isUnverified)
                                      Row(
                                        children: [
                                          Icon(
                                            QuarkIcons.warning_amber,
                                            size: 14,
                                            color: tokens.warning,
                                          ),
                                          SizedBox(width: tokens.spacingXs),
                                          Flexible(
                                            child: Text(
                                              'Unverified',
                                              style: TextStyle(
                                                color: tokens.warning,
                                                fontSize: 12,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                        if (reacts && onReact != null)
                          ChatReactionPicker(
                            messageId: message.id,
                            onPick: onReact,
                            pickMoreEmoji: widget._pickMoreEmoji,
                          ),
                        if (hasMenu && !touchMenu)
                          // The same 48dp touch target as the picker beside it,
                          // so the two glyphs share a center (#2605). The
                          // Builder makes the button the anchor of "Add
                          // reaction".
                          Builder(
                            builder: (context) => QuarkMenuButton(
                              key: ValueKey('message_menu_${message.id}'),
                              tooltip: 'Message actions',
                              iconSize: 18,
                              entries: widget.menuEntries(
                                context,
                                reactionMenuAt: () => quarkMenuAnchor(context),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
    // On a touch screen the row is the menu's only way in, so a screen
    // reader gets its actions here.
    final row = hasMenu && touchMenu
        ? Semantics(
            container: true,
            customSemanticsActions: {
              for (final entry in widget.menuEntries(context))
                CustomSemanticsAction(label: entry.label): ?entry.onSelected,
              if (onReact != null)
                const CustomSemanticsAction(label: 'Add reaction'):
                    _openContextMenu,
            },
            child: tinted,
          )
        : tinted;
    if (!mentionsSelf) return row;
    return Semantics(
      label: 'Mentions you',
      child: DecoratedBox(
        key: ValueKey('message_mention_${message.id}'),
        decoration: BoxDecoration(
          color: tokens.primary.withValues(alpha: 0.08),
          border: BorderDirectional(
            start: BorderSide(color: tokens.primary, width: 3),
          ),
        ),
        child: row,
      ),
    );
  }
}
