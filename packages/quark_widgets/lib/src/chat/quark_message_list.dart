import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/empty_state_widget.dart';
import '../core/quark_avatar.dart';
import '../core/quark_loader.dart';
import '../models/chat_attachment_item.dart';
import '../models/chat_message_item.dart';
import '../models/chat_plan_item.dart';
import '../models/chat_poll_answer.dart';
import '../models/chat_permission.dart';
import '../theme/quark_tokens.dart';
import 'chat_mentions.dart';
import 'quark_message_list/chat_day_separator.dart';
import 'quark_message_list/chat_load_older_row.dart';
import 'quark_message_list/chat_message_row.dart';
import 'quark_message_list/chat_selection_area.dart';
import 'quark_message_list/chat_system_line.dart';

/// A channel's messages, newest at the bottom, built lazily so a long history
/// costs only what is on screen.
///
/// [messages] is ordered **newest first**, the order a reversed list builds
/// in, so loading older messages appends to the end. Consecutive messages
/// from one author within [groupWindow] share one avatar and name, a rule
/// across the list marks each new day, and system lines, messages waiting for
/// their key, and deleted messages each draw their own way (see
/// [ChatMessageKind]).
///
/// Loading is the caller's: [isLoading], [error] and [hasMore] come in and
/// [onLoadOlder] goes out. With no messages, loading shows a spinner, an
/// error shows the caller's sentence with a retry that fires [onLoadOlder],
/// and otherwise the list says the channel
/// is empty. With messages, the same states show in a row at the top, and
/// [onLoadOlder] also fires when the list is scrolled within
/// [loadOlderExtent] of the top. It can fire more than once before the caller
/// sets [isLoading], so the caller ignores a request while one is out.
///
/// [onAtBottomChanged] says whether the newest message is in view, which is
/// what a caller needs to know to count a channel as read. It is not
/// deduplicated, so it fires again with the same value as the list scrolls
/// or its content changes, and the caller ignores the repeats.
///
/// Nothing here animates: new messages appear at the bottom in place. A
/// caller that scrolls to the newest message with [controller] checks
/// reduced motion itself and jumps rather than animates when it is on.
///
/// Each text message has actions: "Copy text" fires [onCopy], "Reply" fires
/// [onReply] where [permissions] holds [ChatPermission.sendMessages] (or is
/// null), "Add
/// reaction" offers the quick emoji and "More emoji", which opens a
/// searchable picker of every emoji (or [pickMoreEmoji], when set) and fires
/// [onReact], "Edit" fires [onEdit], and "Delete" fires [onDelete]; the
/// caller asks for
/// confirmation if it wants one. "Delete" is on each message the user may
/// delete: their own, which authorship allows, or anyone's when [permissions]
/// holds [ChatPermission.deleteMessages]. "Edit" is on the user's own text
/// messages alone, since editing is authorship and no permission grants it
/// (#2426), and never on one that didn't open. An edited message says
/// "(edited)" under its body. A sticker message ([ChatMessageItem.sticker],
/// #4410) has no text to copy or edit and is not forwarded, so it offers
/// neither "Copy text", "Edit" nor "Forward"; reply, react, save and delete
/// work as on any message.
///
/// A message with a side conversation (#3561), [ChatMessageItem.branch],
/// draws a chip under its body reading its reply count and last reply, and a
/// text message's menu offers "Start side conversation" where [permissions]
/// holds [ChatPermission.sendMessages] (or is null). Both fire
/// [onOpenBranch]; the first reply is what starts one, and that is the
/// caller's. A side conversation is one level deep, so a list with
/// [isBranch] set, one showing a side conversation's replies, draws neither.
///
/// "Forward" fires [onForward] on a text message that opened (#4638); where
/// the copy goes is the caller's to ask, and which channels it may go to is
/// the caller's to decide, so [permissions] here does not gate it. A
/// forwarded copy, [ChatMessageItem.isForwarded], says "Forwarded" above its
/// body.
///
/// A reply quotes its [ChatMessageItem.quote] above its body (#2426). A tap
/// on the quote scrolls to the quoted message, without animating, and tints
/// it for [highlightDuration]. One older than what is loaded is asked for
/// with [onLoadOlder], page by page while [hasMore], and gone to once it
/// arrives.
///
/// [jumpToId] goes to a message from outside the list the same way, such as
/// one picked from the reader's saved list (#3562): once [messages] is not
/// empty, the list scrolls to it, asking for older pages while it isn't
/// loaded, and tints it. [onJumped] fires when it is there, or when it
/// can't be found, so the caller can clear [jumpToId]. A text message's
/// menu offers "Save message", or "Remove from saved" once
/// [ChatMessageItem.isSaved], with [onToggleSaved], and "Pin message", or
/// "Unpin message" once [ChatMessageItem.isPinned], with [onTogglePinned]
/// where [permissions] holds [ChatPermission.sendMessages],
/// [ChatPermission.deleteMessages] or [ChatPermission.manageChannel] (or is
/// null).
///
/// On macOS, Windows and Linux, in a browser or not, the list is a
/// `SelectionArea`: dragging selects message text, across messages, and the
/// platform's copy shortcut copies it. A double-click selects the word under
/// it, and on blank space selects nothing. There a long press is the selection's,
/// and the actions are a menu, opened by a right-click or by the three-dot
/// button at a message's end, which the keyboard reaches.
///
/// On Android and iOS nothing is selectable, and "Copy text" is how text is
/// copied. A long press lifts the message over a blurred page, with the
/// emoji as a bar above it and the other actions in full under it, all kept
/// clear of the keyboard and the composer; under reduced motion it appears
/// in place with no lift. There is no three-dot button: a screen reader
/// finds the actions on the message as custom actions. A right-click still
/// opens the menu. `ChatMessageRow` has the details.
///
/// The messages of [currentUserId] stand at the end side on a tint, with their
/// picture at that side too (#5985); everyone else's stand at the start.
///
/// A text message's reactions show under it as chips, one per emoji with its
/// count, highlighted where the user reacted. When [onReact] is set and
/// [permissions] holds [ChatPermission.addReactions] (or is null), each text
/// message gets an add-reaction button offering a short list of emoji and
/// "More emoji" for any other, or on a touch screen, where there is no button
/// (#5985), the same emoji when it is held, and tapping a chip fires [onReact] too; the caller decides from its own state
/// whether that adds the user's reaction or takes it back. Waiting, deleted
/// and system lines draw no reactions.
///
/// A poll message draws a `QuarkPollCard`. Its answer fires [onAnswerPoll],
/// which, like reacting, needs [ChatPermission.addReactions] in
/// [permissions] (or null permissions). "Close poll" fires [onClosePoll] and
/// is offered only on the user's own polls, and "Export" fires [onExportPoll]
/// wherever the results are visible. A poll about a calendar event offers
/// "Open in Calendar", which fires [onOpenPlan].
///
/// A text message's attachments are drawn under its body. A photo or a video
/// is the picture [thumbnailBuilder] builds, whole and with nothing around
/// it (#5836); any other file, and a photo it returns null for, is a
/// `ChatAttachmentTile`. An empty body with attachments shows only those. A
/// tap fires [onOpenAttachment], or [onPlayAttachment] for a video.
/// [onSaveAttachmentsToDevice] and [onSaveAttachmentsToFiles] are buttons on
/// a file's card. For a photo or a video they are in the message's menu,
/// which holding the picture down opens too, for that one picture. A voice
/// message's menu has them as well, and "Save voice messages from here…" with
/// [onSaveVoicesFrom].
///
/// With [onOpenLink] set, each `http://`, `https://` or `www.` address in a
/// text message is drawn as a link, and a tap fires [onOpenLink] with its
/// [Uri]; the caller opens it. Tapping the same link again within
/// [linkRepeatWindow] fires nothing, so a double-click opens it once. An
/// unverified sender's message, and every
/// system line, stays plain text.
///
/// A text message's Markdown is drawn formatted (#4408; see `ChatMessageBody`
/// and `ChatMarkdown`). With [onCopyCode] set, each code block in one has a
/// copy button that hands [onCopyCode] its code.
///
/// Each `@name` in a text message that names one of [mentionNames] is drawn
/// as a mention, and a message that mentions [currentUserName] is highlighted
/// (#2623). Chat is end-to-end encrypted, so a mention is only that text
/// inside the message: the list finds it, and nothing else says who was
/// mentioned. `@everyone` mentions every reader, but only in a message whose
/// author is in [mentionEveryoneAuthorIds] (#4293); from anyone else it is
/// plain text.
///
/// Each `:name:` in a text message that names one of [householdEmoji] is drawn
/// as that picture (#5366). The caller holds every picture before it is
/// needed, so the list never says which one a message uses. A reaction can be
/// one too: the full picker offers them, and [onReact] gets `:name:`.
///
/// With [onEncryptionHelp] set, each system line about encryption
/// ([ChatMessageItem.isEncryptionEvent]) and each unverified system line ends
/// in a "(?)" button with [encryptionHelpTooltip]; a tap fires
/// [onEncryptionHelp], and the caller explains, usually with a
/// `QuarkEncryptionHelpDialog`.
///
/// [permissions] without [ChatPermission.readMessages] is someone who manages
/// the channel without being in the conversation. They get [notMemberText]
/// in place of the list: no messages, no spinner and no waiting for a key,
/// because no key is coming.
///
/// Key prefixes: `message_<id>` on each message, `message_mention_<id>` on
/// the highlight of one that mentions the user, `message_body_<id>` on a
/// text message's body (a link is reached by its text inside it),
/// `message_menu_<id>` on its menu button, `message_copy_<id>`,
/// `message_reply_<id>`, `message_forward_<id>`, `message_save_<id>`,
/// `message_save_voices_<id>`,
/// `message_pin_<id>`, `message_pinned_<id>` on a pinned message's mark,
/// `message_remind_<id>`, `message_start_branch_<id>`,
/// `message_menu_react_<id>`, `message_edit_<id>` and
/// `message_delete_<id>` on the menu's entries, `message_forwarded_<id>` on
/// a forwarded copy's mark, `message_edited_<id>` on the "(edited)" marker, `message_quote_<id>` on a reply's quote,
/// `message_branch_<id>` on a side conversation's chip,
/// `message_menu_open_<id>` on a row's tint
/// (on a touch platform there is no `message_menu_react_<id>`; the bar takes
/// its place), `message_menu_react_<id>_<emoji>` on each emoji the menu or
/// the touch bar offers, `message_context_copy_<id>` on the touch menu's
/// lifted copy of the message and `message_context_lift_<id>` on its lift,
/// `message_react_<id>` on its add-reaction button,
/// `message_react_<id>_<emoji>` on each emoji that button offers,
/// `message_react_<id>_more` on its "More emoji",
/// `message_menu_react_<id>_more` on the menu's or the bar's "More emoji",
/// `message_emoji_search_<id>` and `message_emoji_close_<id>` on the full
/// picker,
/// `message_reaction_<id>_<emoji>` on each reaction chip,
/// `message_help_<id>` on a system line's "(?)", those of `QuarkPollCard`
/// on a poll, those of `ChatAttachmentTile` on an attachment,
/// `message_list_load_older` on the load button,
/// `message_list_retry` on the retry button, and `message_list_not_member`
/// on the not-a-member pane.
///
/// ```dart
/// QuarkMessageList(
///   messages: controller.messages,
///   isLoading: controller.isLoadingOlder,
///   error: olderError,
///   hasMore: controller.hasOlder,
///   onLoadOlder: controller.loadOlder,
///   permissions: controller.selectedPermissions,
///   currentUserId: controller.userId,
///   mentionNames: controller.mentionNames,
///   currentUserName: controller.userName,
///   onCopy: (id) => copy(controller.textOf(id)),
///   onReply: controller.startReply,
///   onEdit: controller.startEdit,
///   onDelete: controller.deleteMessage,
///   onReact: controller.toggleReaction,
///   onOpenLink: (uri) => launchUrl(uri),
///   onOpenAttachment: controller.openAttachment,
///   onPlayAttachment: controller.playAttachment,
///   onSaveAttachmentsToDevice: (id, items) => saveToDevice(items),
///   onSaveAttachmentsToFiles: (id, items) => saveToFiles(items),
///   thumbnailBuilder: (context, item) => thumbnailOf(item),
///   onAtBottomChanged: controller.setAtBottom,
///   avatarBuilder: (context, userId) => AppAvatar(userId: userId),
/// );
/// ```
class QuarkMessageList extends StatefulWidget {
  /// Creates the list of [messages], newest first.
  const QuarkMessageList({
    required this.messages,
    this.isLoading = false,
    this.error,
    this.hasMore = false,
    this.onLoadOlder,
    this.permissions,
    this.currentUserId,
    this.mentionNames = const [],
    this.mentionLabels = const {},
    this.currentUserName,
    this.mentionEveryoneAuthorIds = const {},
    this.householdEmoji = const {},
    this.onCopy,
    this.onReply,
    this.onForward,
    this.onToggleSaved,
    this.onTogglePinned,
    this.onRemind,
    this.jumpToId,
    this.onJumped,
    this.onOpenBranch,
    this.isBranch = false,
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
    this.onEncryptionHelp,
    this.onAtBottomChanged,
    this.avatarBuilder,
    this.controller,
    super.key,
  });

  /// The tooltip on an encryption line's "(?)".
  static const String encryptionHelpTooltip = 'What does this mean?';

  /// How long a message gone to from a quote stays tinted.
  static const Duration highlightDuration = Duration(seconds: 2);

  /// How soon after a link is opened another tap on it counts as part of the
  /// same double-click. The usual double-click time of a desktop system.
  static const Duration linkRepeatWindow = Duration(milliseconds: 500);

  /// How close together one author's messages have to be to share a header.
  static const Duration groupWindow = Duration(minutes: 5);

  /// How near the top, in pixels, scrolling asks for older messages.
  static const double loadOlderExtent = 400;

  /// How far from the bottom, in pixels, still counts as at the bottom for
  /// [onAtBottomChanged].
  static const double atBottomTolerance = 1;

  /// The diameter of each group's avatar.
  static const double avatarSize = 32;

  /// The messages, newest first.
  final List<ChatMessageItem> messages;

  /// Whether messages are loading: the first page when [messages] is empty,
  /// older ones otherwise.
  final bool isLoading;

  /// A sentence saying why messages could not be loaded, composed by the
  /// caller.
  final String? error;

  /// Whether there are messages older than the oldest in [messages].
  final bool hasMore;

  /// Asks for the page of messages older than the oldest shown, or for the
  /// first page when [messages] is empty. Fires from the load button, the
  /// retry button, and scrolling near the top while [hasMore]. Null never
  /// asks, and shows no retry.
  final VoidCallback? onLoadOlder;

  /// What the signed-in account may do in the channel.
  /// [ChatPermission.deleteMessages] puts "Delete" in the menu of everyone's
  /// messages, and a set without [ChatPermission.readMessages] shows
  /// [notMemberText] instead of the list. Null checks nothing and offers
  /// delete on the user's own messages only.
  final Set<ChatPermission>? permissions;

  /// The signed-in account's id, whose own messages always offer "Delete".
  /// Null matches no author.
  final String? currentUserId;

  /// The names an `@mention` can resolve to, usually the channel's members.
  /// Empty draws no mentions.
  final List<String> mentionNames;

  /// The nickname to draw for each of [mentionNames] that has one (#5386). A
  /// mention is still found by the name in [mentionNames].
  final Map<String, String> mentionLabels;

  /// The signed-in account's name as it is in [mentionNames]. A message that
  /// mentions it is highlighted. Null highlights nothing.
  final String? currentUserName;

  /// The [ChatMessageItem.authorId]s whose `@everyone` mentions every
  /// member: the members holding [ChatPermission.mentionEveryone]. Empty
  /// leaves `@everyone` plain text in every message.
  final Set<String> mentionEveryoneAuthorIds;

  /// The household's own emoji by name, each with a picture already on this
  /// device. A `:name:` not in it, in a message or as a reaction, is drawn as
  /// text.
  final Map<String, ImageProvider> householdEmoji;

  /// Called with a text message's id to copy its text; the clipboard is the
  /// caller's. Null leaves "Copy text" out of every menu.
  final ValueChanged<String>? onCopy;

  /// Called with a text message's id to reply quoting it; the composing is
  /// the caller's. Null, or [permissions] without
  /// [ChatPermission.sendMessages], leaves "Reply" out of every menu.
  final ValueChanged<String>? onReply;

  /// Called with a text message's id to forward a copy of it (#4638); the
  /// picking and the sending are the caller's. Null leaves "Forward" out of
  /// every menu.
  final ValueChanged<String>? onForward;

  /// Called with a text message's id to put it on the reader's own saved
  /// list, or take it off when [ChatMessageItem.isSaved] (#3562). Null
  /// leaves "Save message" out of every menu.
  final ValueChanged<String>? onToggleSaved;

  /// Called with a text message's id to pin it in the channel, or unpin it
  /// when [ChatMessageItem.isPinned] (#5498). Null, or a read-only
  /// [permissions] set, leaves "Pin message" out of every menu.
  final ValueChanged<String>? onTogglePinned;

  /// Called with a text message's id to set an on-device reminder for it, or
  /// cancel the reminder when [ChatMessageItem.hasReminder] (#5500). Null
  /// leaves "Remind me…" out of every menu.
  final ValueChanged<String>? onRemind;

  /// A message to go to and tint, as a tap on a quote does. Null goes
  /// nowhere. A new id goes again; the same one is gone to once.
  final String? jumpToId;

  /// Called once the list has gone to [jumpToId], or found it is not there.
  final VoidCallback? onJumped;

  /// Called with a message's id to open the side conversation branched from
  /// it (#3561), from its chip or from "Start side conversation". Null, or
  /// [isBranch], leaves both out; [permissions] without
  /// [ChatPermission.sendMessages] leaves only the menu entry out.
  final ValueChanged<String>? onOpenBranch;

  /// Whether this list is a side conversation's replies, which can't branch
  /// again: no chip and no "Start side conversation".
  final bool isBranch;

  /// Called with the id of one of the user's own text messages to edit it;
  /// the editing is the caller's. Null leaves "Edit" out of every menu.
  final ValueChanged<String>? onEdit;

  /// Called with a message's id to delete it. Null leaves "Delete" out of
  /// every menu.
  final ValueChanged<String>? onDelete;

  /// Called with a message's id and an emoji when the user picks that emoji
  /// or taps its chip. Null, or [permissions] without
  /// [ChatPermission.addReactions], only shows reactions.
  final void Function(String messageId, String emoji)? onReact;

  /// Asks for an emoji beyond the quick six. Null opens the built-in
  /// searchable picker. A null result fires no [onReact].
  final Future<String?> Function(BuildContext context, String messageId)?
  pickMoreEmoji;

  /// Called with a web address in a text message when it is tapped, for the
  /// caller to open. Null draws every message as plain text.
  final ValueChanged<Uri>? onOpenLink;

  /// Called with a code block's code when its copy button is pressed, for
  /// the caller to put on the clipboard. Null leaves code blocks without one.
  final Future<void> Function(String code)? onCopyCode;

  /// Called with a poll message's id and the user's answer to it. Null, or
  /// [permissions] without [ChatPermission.addReactions], draws every poll's
  /// inputs disabled.
  final void Function(String messageId, ChatPollAnswer answer)? onAnswerPoll;

  /// Called with the id of a poll the user posted, to close it.
  final ValueChanged<String>? onClosePoll;

  /// Called with a poll message's id to export its results.
  final ValueChanged<String>? onExportPoll;

  /// Called with the calendar event a poll message asks about, to open it.
  /// Null leaves "Open in Calendar" out.
  final ValueChanged<ChatPlanItem>? onOpenPlan;

  /// Called with a message's id and an image or a file attached to it when
  /// the tile is tapped. Null leaves those tiles inert.
  final void Function(String messageId, ChatAttachmentItem attachment)?
  onOpenAttachment;

  /// Called with a message's id and a video attached to it when its play
  /// control is tapped. Null leaves the control disabled.
  final void Function(String messageId, ChatAttachmentItem attachment)?
  onPlayAttachment;

  /// Called with a message's id and the attachments "Save to device" was
  /// chosen for: one from a file's card or a picture held down, all of them
  /// from the message's menu. Null leaves that action out.
  final void Function(String messageId, List<ChatAttachmentItem> attachments)?
  onSaveAttachmentsToDevice;

  /// Called with a message's id and the attachments "Save to my files" was
  /// chosen for, as [onSaveAttachmentsToDevice] is. Null leaves that action
  /// out.
  final void Function(String messageId, List<ChatAttachmentItem> attachments)?
  onSaveAttachmentsToFiles;

  /// Builds the picture of a photo or a video, which fills the box it is
  /// given. A photo it returns null for keeps its card, and with no builder
  /// so does a video.
  final Widget? Function(BuildContext context, ChatAttachmentItem attachment)?
  thumbnailBuilder;

  /// Builds the player of a voice message (#5837), usually a
  /// `QuarkVoiceMessage` the caller rebuilds as it plays. Null draws a card
  /// with its length.
  final Widget Function(BuildContext context, ChatAttachmentItem item)?
  voiceBuilder;

  /// Called with a voice message's id to pick a range of them from there on,
  /// to save as one file (#5839); the picking and the saving are the
  /// Builds the button that joins the voice room, on each message with
  /// [ChatMessageItem.isInVoice] (#5944), from the message's id. Null draws
  /// those messages without one.
  final Widget Function(BuildContext context, String messageId)?
  roomButtonBuilder;

  /// caller's. Null leaves "Save voice messages from here…" out of its menu.
  final ValueChanged<String>? onSaveVoicesFrom;

  /// Called when an encryption or unverified system line's "(?)" is tapped,
  /// for the caller to explain. Null draws no "(?)".
  final VoidCallback? onEncryptionHelp;

  /// Called with whether the newest message is in view: the list sits within
  /// [atBottomTolerance] of its bottom, which a list too short to scroll
  /// always does. Fires after the first layout, on every scroll, and when
  /// the content or the viewport changes size, so it repeats the same value
  /// and the caller ignores repeats. Never fires while there is no list:
  /// loading, the error, the empty channel and [notMemberText].
  final ValueChanged<bool>? onAtBottomChanged;

  /// Builds the avatar for an author's id, [avatarSize] across. Null draws
  /// a [QuarkAvatar] with the author's initials.
  final Widget Function(BuildContext context, String userId)? avatarBuilder;

  /// The list's scroll controller, for a caller that jumps to the newest
  /// message. Offset zero is the bottom.
  final ScrollController? controller;

  /// Shown in place of the list to someone who manages the channel but can't
  /// read it.
  static const String notMemberText =
      'You are not a member of this conversation';

  /// Whether [newer] starts a new header group after [older], the message
  /// before it in time.
  static bool startsGroup(ChatMessageItem newer, ChatMessageItem? older) =>
      older == null ||
      !isSameDay(newer.sentAt, older.sentAt) ||
      newer.kind == ChatMessageKind.system ||
      older.kind == ChatMessageKind.system ||
      newer.isInVoice ||
      older.isInVoice ||
      newer.authorId != older.authorId ||
      newer.sentAt.difference(older.sentAt) > groupWindow;

  /// Whether [a] and [b] fall on the same calendar day.
  static bool isSameDay(DateTime a, DateTime b) =>
      a.year == b.year && a.month == b.month && a.day == b.day;

  @override
  State<QuarkMessageList> createState() => _QuarkMessageListState();
}

/// Scroll position and the count of messages that arrived while it was away
/// from the newest one. Both are view state the list has to keep itself.
class _QuarkMessageListState extends State<QuarkMessageList> {
  ScrollController? _owned;
  final Set<String> _ids = {};
  bool _atBottom = true;
  int _newCount = 0;

  /// Each built row's context by message id, so a quote can scroll to it.
  final Map<String, BuildContext> _rows = {};

  /// The message gone to from a quote, tinted until [_highlightTimer] fires.
  String? _highlighted;
  Timer? _highlightTimer;

  /// The link last tapped, until [_linkTimer] fires.
  Uri? _openedLink;
  Timer? _linkTimer;

  /// A quoted message older than what is loaded, gone to once it arrives.
  String? _seeking;

  /// The [QuarkMessageList.jumpToId] last acted on.
  String? _jumped;

  ScrollController get _scroll =>
      widget.controller ?? (_owned ??= ScrollController());

  @override
  void initState() {
    super.initState();
    _remember(widget.messages);
    _jumpIfAsked();
  }

  @override
  void didUpdateWidget(QuarkMessageList oldWidget) {
    super.didUpdateWidget(oldWidget);
    _countArrivals(widget.messages);
    final seeking = _seeking;
    if (seeking != null && !widget.isLoading) {
      // After the frame: going there may ask the caller for another page.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _seeking == seeking) _goTo(seeking);
      });
    }
    _jumpIfAsked();
  }

  /// Goes to [QuarkMessageList.jumpToId] once there are messages to look
  /// through, unless it already went there.
  void _jumpIfAsked() {
    final id = widget.jumpToId;
    if (id == null || id == _jumped || widget.messages.isEmpty) return;
    _jumped = id;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _goTo(id);
    });
  }

  /// Tells the caller the jump to [id] is over, if it was [jumpToId]'s.
  void _jumpDone(String id) {
    if (id == widget.jumpToId) widget.onJumped?.call();
  }

  @override
  void dispose() {
    _highlightTimer?.cancel();
    _linkTimer?.cancel();
    _owned?.dispose();
    super.dispose();
  }

  /// Opens [uri], unless this tap is a repeat of the last one on it. Opening
  /// on the first tap keeps a single click immediate.
  void _openLink(Uri uri) {
    final isRepeat = uri == _openedLink;
    _openedLink = uri;
    _linkTimer?.cancel();
    _linkTimer = Timer(
      QuarkMessageList.linkRepeatWindow,
      () => _openedLink = null,
    );
    if (!isRepeat) widget.onOpenLink?.call(uri);
  }

  /// Scrolls to message [id] and tints it, asking for older pages first
  /// while it isn't loaded and more exist.
  Future<void> _goTo(String id) async {
    final messages = widget.messages;
    final index = messages.indexWhere((m) => m.id == id);
    if (index < 0) {
      final onLoadOlder = widget.onLoadOlder;
      _seeking = widget.hasMore && onLoadOlder != null ? id : null;
      if (_seeking == null) _jumpDone(id);
      if (_seeking != null && !widget.isLoading) onLoadOlder!();
      return;
    }
    _seeking = null;
    final scroll = _scroll;
    // The list builds only the rows near the viewport, so it steps a
    // viewport at a time toward the row until it is built. Reversed: older
    // rows lie further along.
    // ponytail: steps a screen at a time; jump by estimated height if a
    // quote far back in a long history feels slow.
    for (var step = 0; step < 200 && scroll.hasClients; step++) {
      final row = _rows[id];
      if (row != null && row.mounted) {
        await Scrollable.ensureVisible(row, alignment: 0.5);
        break;
      }
      final built = [
        for (final MapEntry(key: builtId, value: context) in _rows.entries)
          if (context.mounted) messages.indexWhere((m) => m.id == builtId),
      ];
      if (built.isEmpty) break;
      final position = scroll.position;
      final forward = index > built.reduce((a, b) => a > b ? a : b);
      final target =
          (position.pixels + (forward ? 1 : -1) * position.viewportDimension)
              .clamp(position.minScrollExtent, position.maxScrollExtent);
      if (target == position.pixels) break;
      scroll.jumpTo(target);
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted) return;
    }
    if (!mounted) return;
    _jumpDone(id);
    _highlightTimer?.cancel();
    setState(() => _highlighted = id);
    _highlightTimer = Timer(QuarkMessageList.highlightDuration, () {
      if (mounted) setState(() => _highlighted = null);
    });
  }

  void _remember(List<ChatMessageItem> messages) {
    _ids
      ..clear()
      ..addAll(messages.map((message) => message.id));
  }

  /// Counts messages inserted at the newest end while the viewport is away
  /// from it. Older pages sit at the other end and do not count, and a list
  /// that shares no id with the one before it is a different channel.
  void _countArrivals(List<ChatMessageItem> incoming) {
    if (incoming.isEmpty ||
        (_ids.isNotEmpty &&
            incoming.every((message) => !_ids.contains(message.id)))) {
      _remember(incoming);
      _newCount = 0;
      return;
    }
    var added = 0;
    if (_isAwayFromBottom) {
      for (final message in incoming) {
        if (_ids.contains(message.id)) break;
        added++;
      }
    }
    _remember(incoming);
    if (!_isAwayFromBottom) {
      _newCount = 0;
    } else if (added > 0) {
      _newCount += added;
    }
  }

  bool get _isAwayFromBottom {
    final scroll = widget.controller ?? _owned;
    if (scroll == null || !scroll.hasClients) return false;
    return scroll.position.extentBefore > QuarkMessageList.atBottomTolerance;
  }

  void _reportAtBottom(bool atBottom) {
    widget.onAtBottomChanged?.call(atBottom);
    if (atBottom == _atBottom && (!atBottom || _newCount == 0)) return;
    setState(() {
      _atBottom = atBottom;
      if (atBottom) _newCount = 0;
    });
  }

  void _jumpToLatest() {
    final scroll = _scroll;
    if (scroll.hasClients) scroll.jumpTo(0);
    if (_newCount == 0 && _atBottom) return;
    setState(() {
      _newCount = 0;
      _atBottom = true;
    });
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final messages = widget.messages;
    final isLoading = widget.isLoading;
    final hasMore = widget.hasMore;
    final error = widget.error;
    final onLoadOlder = widget.onLoadOlder;
    final avatarBuilder = widget.avatarBuilder;
    final onCopy = widget.onCopy;
    final onEdit = widget.onEdit;
    final onDelete = widget.onDelete;
    final permissions = widget.permissions;
    final sends =
        permissions == null ||
        permissions.contains(ChatPermission.sendMessages);
    final canPin =
        sends ||
        permissions.contains(ChatPermission.deleteMessages) ||
        permissions.contains(ChatPermission.manageChannel);
    final onTogglePinned = canPin ? widget.onTogglePinned : null;
    final onReply = sends ? widget.onReply : null;
    final onOpenBranch = widget.isBranch ? null : widget.onOpenBranch;
    final deletesAny =
        permissions?.contains(ChatPermission.deleteMessages) ?? false;
    final reacts =
        permissions == null ||
        permissions.contains(ChatPermission.addReactions);
    final onReact = reacts ? widget.onReact : null;
    final onAnswerPoll = reacts ? widget.onAnswerPoll : null;
    final onClosePoll = widget.onClosePoll;
    final onExportPoll = widget.onExportPoll;
    final onOpenPlan = widget.onOpenPlan;

    if (permissions != null &&
        !permissions.contains(ChatPermission.readMessages)) {
      return const EmptyStateWidget(
        key: ValueKey('message_list_not_member'),
        icon: QuarkIcons.lock_outline,
        headline: QuarkMessageList.notMemberText,
        subtext: 'You can manage it, but its messages are not shared with you.',
      );
    }

    if (messages.isEmpty) {
      if (isLoading) return const Center(child: QuarkLoader());
      if (error != null) {
        // The first page failed: the same error and retry as the top row.
        return Center(
          child: ChatLoadOlderRow(
            isLoading: false,
            hasMore: false,
            error: error,
            onLoadOlder: onLoadOlder,
          ),
        );
      }
      return const EmptyStateWidget(
        icon: QuarkIcons.forum_outlined,
        headline: 'No messages yet',
        subtext: 'Say hello.',
      );
    }

    final selectable = switch (Theme.of(context).platform) {
      TargetPlatform.macOS ||
      TargetPlatform.windows ||
      TargetPlatform.linux => true,
      TargetPlatform.android ||
      TargetPlatform.iOS ||
      TargetPlatform.fuchsia => false,
    };

    // Reversed, so the bottom is the start: nothing before it means the
    // newest message is in view. Depth zero is the list itself, not a
    // scrollable inside a message.
    void reportAtBottom(int depth, ScrollMetrics metrics) {
      if (depth == 0) {
        _reportAtBottom(
          metrics.extentBefore <= QuarkMessageList.atBottomTolerance,
        );
      }
    }

    final list = NotificationListener<ScrollNotification>(
      onNotification: (notification) {
        reportAtBottom(notification.depth, notification.metrics);
        if (hasMore &&
            !isLoading &&
            error == null &&
            onLoadOlder != null &&
            notification.metrics.extentAfter <
                QuarkMessageList.loadOlderExtent) {
          onLoadOlder();
        }
        return false;
      },
      // Scroll metrics change without a scroll on the first layout, when
      // the list is too short to scroll, and when a message arrives.
      child: NotificationListener<ScrollMetricsNotification>(
        onNotification: (notification) {
          reportAtBottom(notification.depth, notification.metrics);
          return false;
        },
        child: ListView.builder(
          controller: _scroll,
          reverse: true,
          // A phone keyboard stays up until something closes it (#4051).
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          padding: EdgeInsets.symmetric(vertical: tokens.spacingSm),
          itemCount: messages.length + 1,
          itemBuilder: (context, index) {
            if (index == messages.length) {
              return ChatLoadOlderRow(
                isLoading: isLoading,
                hasMore: hasMore,
                error: error,
                onLoadOlder: onLoadOlder,
              );
            }
            final message = messages[index];
            final older = index + 1 < messages.length
                ? messages[index + 1]
                : null;
            final startsDay =
                older == null ||
                !QuarkMessageList.isSameDay(message.sentAt, older.sentAt);

            // The row's context, so a quote can scroll to it once built.
            final row = Builder(
              builder: (context) {
                _rows[message.id] = context;
                return const SizedBox.shrink();
              },
            );
            final quote = message.quote;
            return Column(
              key: ValueKey('message_${message.id}'),
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                row,
                if (startsDay) ChatDaySeparator(date: message.sentAt),
                if (message.kind == ChatMessageKind.system)
                  ChatSystemLine(
                    message: message,
                    onHelp: widget.onEncryptionHelp,
                  )
                else
                  ChatMessageRow(
                    message: message,
                    isOwn: message.authorId == widget.currentUserId,
                    avatarSize: QuarkMessageList.avatarSize,
                    touchMenu: !selectable,
                    onCopy:
                        onCopy == null ||
                            message.kind != ChatMessageKind.text ||
                            message.sticker != null
                        ? null
                        : () => onCopy(message.id),
                    onReply:
                        onReply == null ||
                            message.kind != ChatMessageKind.text ||
                            message.isUnverified
                        ? null
                        : () => onReply(message.id),
                    onForward:
                        widget.onForward == null ||
                            message.kind != ChatMessageKind.text ||
                            message.isUnverified ||
                            message.sticker != null
                        ? null
                        : () => widget.onForward!(message.id),
                    onToggleSaved:
                        widget.onToggleSaved == null ||
                            message.kind != ChatMessageKind.text ||
                            message.isUnverified
                        ? null
                        : () => widget.onToggleSaved!(message.id),
                    onTogglePinned:
                        onTogglePinned == null ||
                            message.kind != ChatMessageKind.text ||
                            message.isUnverified
                        ? null
                        : () => onTogglePinned(message.id),
                    onRemind:
                        widget.onRemind == null ||
                            message.kind != ChatMessageKind.text ||
                            message.isUnverified
                        ? null
                        : () => widget.onRemind!(message.id),
                    onStartBranch:
                        onOpenBranch == null ||
                            !sends ||
                            message.kind != ChatMessageKind.text ||
                            message.isUnverified
                        ? null
                        : () => onOpenBranch(message.id),
                    onOpenBranch: onOpenBranch == null
                        ? null
                        : () => onOpenBranch(message.id),
                    onOpenQuote: quote == null
                        ? null
                        : () => _goTo(quote.messageId),
                    highlighted: _highlighted == message.id,
                    onEdit:
                        onEdit == null ||
                            message.kind != ChatMessageKind.text ||
                            message.isUnverified ||
                            message.sticker != null ||
                            message.isInVoice ||
                            message.authorId != widget.currentUserId
                        ? null
                        : () => onEdit(message.id),
                    onDelete:
                        onDelete == null ||
                            message.kind != ChatMessageKind.text ||
                            !(deletesAny ||
                                message.authorId == widget.currentUserId)
                        ? null
                        : () => onDelete(message.id),
                    onReact: onReact == null
                        ? null
                        : (emoji) => onReact(message.id, emoji),
                    pickMoreEmoji: onReact == null
                        ? null
                        : widget.pickMoreEmoji,
                    onOpenLink: widget.onOpenLink == null ? null : _openLink,
                    onCopyCode: widget.onCopyCode,
                    onAnswerPoll: onAnswerPoll == null
                        ? null
                        : (answer) => onAnswerPoll(message.id, answer),
                    onClosePoll:
                        onClosePoll == null ||
                            message.authorId != widget.currentUserId
                        ? null
                        : () => onClosePoll(message.id),
                    onExportPoll: onExportPoll == null
                        ? null
                        : () => onExportPoll(message.id),
                    onOpenPlan: switch (message.poll?.plan) {
                      final plan? when onOpenPlan != null => () => onOpenPlan(
                        plan,
                      ),
                      _ => null,
                    },
                    onOpenAttachment: widget.onOpenAttachment == null
                        ? null
                        : (attachment) =>
                              widget.onOpenAttachment!(message.id, attachment),
                    onPlayAttachment: widget.onPlayAttachment == null
                        ? null
                        : (attachment) =>
                              widget.onPlayAttachment!(message.id, attachment),
                    onSaveAttachmentsToDevice:
                        widget.onSaveAttachmentsToDevice == null
                        ? null
                        : (attachments) => widget.onSaveAttachmentsToDevice!(
                            message.id,
                            attachments,
                          ),
                    onSaveAttachmentsToFiles:
                        widget.onSaveAttachmentsToFiles == null
                        ? null
                        : (attachments) => widget.onSaveAttachmentsToFiles!(
                            message.id,
                            attachments,
                          ),
                    thumbnailBuilder: widget.thumbnailBuilder,
                    voiceBuilder: widget.voiceBuilder,
                    roomButtonBuilder: widget.roomButtonBuilder,
                    onSaveVoicesFrom: widget.onSaveVoicesFrom == null
                        ? null
                        : () => widget.onSaveVoicesFrom!(message.id),
                    mentionNames: ChatMentions.withEveryone(
                      widget.mentionNames,
                      allowed: widget.mentionEveryoneAuthorIds.contains(
                        message.authorId,
                      ),
                    ),
                    mentionLabels: widget.mentionLabels,
                    selfName: widget.currentUserName,
                    householdEmoji: widget.householdEmoji,
                    avatar:
                        message.isInVoice ||
                            !QuarkMessageList.startsGroup(message, older)
                        ? null
                        : avatarBuilder != null
                        ? SizedBox.square(
                            dimension: QuarkMessageList.avatarSize,
                            child: avatarBuilder(context, message.authorId),
                          )
                        : QuarkAvatar(
                            id: message.authorId,
                            name: message.authorName,
                            size: QuarkMessageList.avatarSize,
                          ),
                  ),
              ],
            );
          },
        ),
      ),
    );
    final body = selectable ? ChatSelectionArea(child: list) : list;
    // The list stays the stack's first child whether or not the pill is
    // showing. Swapping it in only when a message arrives rebuilds the
    // scrollable and drops a reversed list back at the newest message.
    final label = _newCount == 1 ? '1 new message' : '$_newCount new messages';
    return Stack(
      fit: StackFit.expand,
      children: [
        body,
        if (_newCount > 0)
          Positioned(
            left: 0,
            right: 0,
            bottom: tokens.spacingMd,
            child: Center(
              child: TextButton(
                key: const ValueKey('message_list_jump'),
                style: TextButton.styleFrom(
                  foregroundColor: tokens.primaryForeground,
                  backgroundColor: tokens.primary,
                  padding: EdgeInsets.symmetric(
                    horizontal: tokens.spacingMd,
                    vertical: tokens.spacingSm,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(tokens.radiusLg),
                  ),
                  minimumSize: const Size(0, kMinInteractiveDimension),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                onPressed: _jumpToLatest,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(QuarkIcons.arrow_downward_rounded, size: 18),
                    SizedBox(width: tokens.spacingXs),
                    Text(label),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }
}
