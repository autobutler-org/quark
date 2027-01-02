import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:go_router/go_router.dart';
import 'package:quark/controllers/chat_admin_controller.dart';
import 'package:quark/controllers/chat_alerts_controller.dart';
import 'package:quark/controllers/chat_channel_share_target.dart';
import 'package:quark/controllers/chat_controller.dart';
import 'package:quark/controllers/chat_emoji_controller.dart';
import 'package:quark/controllers/chat_reminders_controller.dart';
import 'package:quark/controllers/chat_saved_controller.dart';
import 'package:quark/models/calendar_view.dart';
import 'package:quark/models/chat_alert_choices.dart';
import 'package:quark/models/chat_channel.dart';
import 'package:quark/models/chat_channel_resource.dart';
import 'package:quark/models/chat_keys.dart';
import 'package:quark/models/chat_message_reminder.dart';
import 'package:quark/models/file_node.dart';
import 'package:quark/models/photo_album.dart';
import 'package:quark/controllers/chat_messages_controller.dart';
import 'package:quark/controllers/chat_room_controller.dart';
import 'package:quark/controllers/chat_unread_controller.dart';
import 'package:quark/controllers/chat_voice_player_controller.dart';
import 'package:quark/controllers/chat_voice_range_controller.dart';
import 'package:quark/controllers/chat_voice_recorder_controller.dart';
import 'package:quark/controllers/sidebar_controller.dart';
import 'package:quark/models/chat_voice_track.dart';
import 'package:quark/pages/image_viewer_page.dart';
import 'package:quark/router.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/auth_service.dart';
import 'package:quark/services/chat_attachment_playback.dart';
import 'package:quark/utils/auto_refresh_mixin.dart';
import 'package:quark/utils/chat_config.dart';
import 'package:quark/utils/chat_poll_export.dart';
import 'package:quark/utils/clipboard_utils.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/file_browser_dialog_utils.dart';
import 'package:quark/utils/file_kind.dart';
import 'package:quark/utils/file_page_navigation.dart';
import 'package:quark/utils/folder_picker.dart';
import 'package:quark/widgets/add_recovery_phrase_wrap_dialog.dart';
import 'package:quark/widgets/chat/ask_for_chat_alerts.dart';
import 'package:quark/widgets/chat/chat_attachment_preview.dart';
import 'package:quark/widgets/chat/chat_branch_list_sheet.dart';
import 'package:quark/widgets/chat/chat_channel_resources_sheet.dart';
import 'package:quark/widgets/chat/chat_pinned_list_sheet.dart';
import 'package:quark/widgets/chat/chat_saved_list_sheet.dart';
import 'package:quark/widgets/chat/chat_branch_pane.dart';
import 'package:quark/widgets/chat/chat_channel_header.dart';
import 'package:quark/widgets/chat/chat_channel_not_found.dart';
import 'package:quark/widgets/chat/chat_create_sheet.dart';
import 'package:quark/widgets/chat/chat_due_reminder_banner.dart';
import 'package:quark/widgets/chat/chat_household_admin_sheet.dart';
import 'package:quark/widgets/chat/chat_manage_areas_sheet.dart';
import 'package:quark/widgets/chat/chat_search_bar.dart';
import 'package:quark/widgets/chat/chat_search_results.dart';
import 'package:quark/widgets/chat/chat_system_notice_banner.dart';
import 'package:quark/widgets/chat/chat_system_notices_sheet.dart';
import 'package:quark/widgets/chat/show_add_household_emoji.dart';
import 'package:quark/widgets/chat/chat_in_voice_join_button.dart';
import 'package:quark/widgets/chat/chat_room_avatar.dart';
import 'package:quark/widgets/chat/chat_room_button.dart';
import 'package:quark/widgets/chat/chat_room_pictures.dart';
import 'package:quark/widgets/chat/show_chat_room_people_sheet.dart';
import 'package:quark/widgets/chat/show_chat_deliver_later_sheet.dart';
import 'package:quark/widgets/chat/show_chat_nickname_dialog.dart';
import 'package:quark/widgets/chat/show_chat_plan_editor.dart';
import 'package:quark/widgets/chat/show_chat_poll_editor.dart';
import 'package:quark/widgets/chat/show_chat_poll_export.dart';
import 'package:quark/widgets/chat/show_chat_remind_me_sheet.dart';
import 'package:quark/widgets/chat/show_chat_save_folder.dart';
import 'package:quark/widgets/chat/show_reaction_emoji_picker.dart';
import 'package:quark/widgets/layout/app_drawer.dart';
import 'package:quark/widgets/login/session_reauth_prompt.dart';
import 'package:quark/widgets/recovery_phrase_wrap_banner.dart';
import 'package:quark/widgets/sharing/show_share_sheet.dart';
import 'package:quark/widgets/users/user_avatar.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:url_launcher/url_launcher.dart';

/// Chat, a beta (#2421): the channels the account belongs to, the open
/// channel's messages and composer, and its members.
///
/// [channelId] comes from `/chat/:channelId`. `general` opens the default
/// channel, and the URL follows the channel actually open, so a reload or a
/// shared link lands on it. An id the account can't open says so in place of
/// the messages and keeps its URL (#2499). Picking a channel moves with
/// `context.go`.
///
/// On a narrow window (#4232), bare `/chat` is a null [channelId]: the
/// channel list full screen, with unread counts, and a channel opens full
/// screen over it with a back button that, like system back, goes to `/chat`
/// again. Both URLs are one page, so the list does not reload. On a phone
/// "New channel" and "Message someone" leave the bar for a `+` button that
/// offers both in a sheet.
///
/// The composer counts down near [ChatConfig.maxMessageLength] and won't
/// send past it (#2503).
///
/// While chat is locked, in a new browser tab, the page asks for the
/// password before it shows anything else, saying why (#2494).
///
/// Above the composer, a notice says where the open channel's encryption
/// stands when it needs saying — waiting for the key, an unverified key, or
/// older messages that stay hidden — and what to do next (#2495). It, and
/// the "(?)" on each encryption line, explain encryption in a dialog
/// (#2496).
///
/// "New channel" creates a channel and goes to it, asking whether it is
/// private or open to every account and saying what each means (#2501).
/// "Message someone" picks one account or a few and goes to their direct
/// message, the same one every time for the same people (#2497, #2423), as
/// does Message on an account in the member list. Direct messages are listed
/// under their own heading, named for their people, and offer no settings,
/// leaving or deleting: only Add people, which starts a new one with everyone
/// and opens with a line saying so. A private channel's header carries a
/// lock that says the same. The channel header's settings (#2422), with
/// leave and delete set apart below a divider (#2498), edit the name and
/// topic and delete, for holders of
/// `manage_channel` and admins, and open the members in the share sheet, for
/// holders of `manage_members` and admins, who also get add and remove in
/// the member list. Any member with a row of their own may leave, except in
/// `general`. An admin's channels they are not in are listed apart and open
/// without their messages. The author of a message, or a holder of
/// `delete_messages`, deletes it after confirming. A holder of `add_reactions`
/// reacts to a message, and taps a reaction of their own to take it back.
///
/// The attach button on the composer sends one file from this device. The
/// caption is whatever is in the field, and it may be empty. A photo opens
/// in the image viewer. A video is decrypted to a temporary file and played.
/// Both save from the message's menu, from a hold on the picture and from
/// full screen (#5836); any other file saves from its card.
///
/// While the field is empty its send button is a microphone (#5837). A
/// recording is sent like a file, and one that ends any other way (another
/// channel, a reply, a page opened on top, the app in the background, a phone
/// call) waits in that channel's composer. [ChatVoicePlayerController] plays
/// voice messages one after another, and goes on when the page is left.
///
/// Saving an attachment decrypts it on this device. A picture or video on a
/// phone goes to the photo library, and anything else through the save
/// dialog. Saving to my files asks for a folder and uploads the plaintext
/// there under the file's name, beside a file that already has that name.
/// "Save voice messages from here…" picks a range of them and saves it as one
/// audio file (#5839), with a [ChatVoiceRangeController]; leaving the channel
/// stops it.
///
/// The poll button beside the composer opens a form for a poll (#3894). A
/// holder of `add_reactions` answers one, and its author closes it. Each
/// card is tallied on this device from the answers it can open. Anyone who
/// can see a poll's results exports them as CSV, JSON or a sheet, downloaded
/// or saved to their home folder on the Quark.
///
/// Typing `@` in the composer suggests the open channel's members, and a
/// message that mentions the signed-in account is highlighted (#2623). A
/// mention is the text `@name` inside the encrypted message, found on this
/// device; the Quark is never told who was mentioned.
///
/// The header's search (#2429) opens a bar above the messages. Chat is
/// end-to-end encrypted, so it runs on this device, and nothing typed there
/// goes to the Quark. On native it lists the matches among the messages saved
/// on the device in place of the channel's, and choosing one goes to it; the
/// bar's button saves the older ones. On the web it narrows the channel to the
/// loaded messages that match, and the button loads older ones.
///
/// A side conversation (#4348) opens beside the channel, or over it as a
/// sheet on a phone, from "Start side conversation" on a message or the
/// chip under one that has replies. It is [branchId] in the URL, moved with
/// `context.go`, so a reload or a shared link reopens it; one that is no
/// message of this channel opens the channel alone. Opening one and closing
/// it again leaves nothing behind: the first reply is what starts it.
///
/// The household's own emoji (#5366) are the first group in the composer's
/// emoji picker, where anyone adds one and an admin removes one after
/// confirming. A message carries only `:our-dog:`, drawn from the copy
/// [ChatEmojiController] keeps on this device; the page never asks the Quark
/// for an emoji because it shows one.
class ChatPage extends StatefulWidget {
  /// Creates the page on channel [channelId].
  const ChatPage({
    required this.channelId,
    this.branchId,
    this.messageId,
    this.controller,
    this.alerts,
    this.emoji,
    this.reminders,
    this.listFilesForResources,
    this.listAlbumsForResources,
    this.createAdminController,
    this.voiceRecorder,
    this.voiceRange,
    this.voicePlayer,
    this.rooms,
    super.key,
  });

  /// The route page key `/chat` and `/chat/:channelId` share, so the page
  /// keeps its state from one to the other.
  static const pageKey = ValueKey<String>('chat');

  /// The channel in the URL: an id, or `general`. Null is bare `/chat`, the
  /// channel list on a narrow window.
  final String? channelId;

  /// The side conversation in the URL, by its parent's message id; null
  /// for none.
  final String? branchId;

  /// Target message id in the URL (`?message=<id>`) to scroll to and highlight
  /// (#5500); null for none.
  final String? messageId;

  /// The voice rooms to use instead of the app's own.
  @visibleForTesting
  final ChatRoomController? rooms;

  /// A controller to use instead of the real one; the page disposes it.
  @visibleForTesting
  final ChatController? controller;

  /// The chat alerts to use instead of the app's own.
  @visibleForTesting
  final ChatAlertsController? alerts;

  /// The household emoji to use instead of the app's own.
  @visibleForTesting
  final ChatEmojiController? emoji;

  /// On-device message reminders controller override for tests (#5500).
  @visibleForTesting
  final ChatRemindersController? reminders;

  /// Optional Files listing callback for the Attach resource picker in tests.
  @visibleForTesting
  final Future<List<FileNode>> Function(String path)? listFilesForResources;

  /// Optional Photo albums listing callback for the Attach resource picker in
  /// tests.
  @visibleForTesting
  final Future<List<PhotoAlbum>> Function()? listAlbumsForResources;

  /// Optional household chat admin controller factory for tests (#5553).
  @visibleForTesting
  final ChatAdminController Function()? createAdminController;

  /// The voice message recorder to use instead of one with the real
  /// microphone; the page disposes it.
  @visibleForTesting
  final ChatVoiceRecorderController? voiceRecorder;

  /// The range of voice messages to save (#5839) to use instead of one that
  /// saves for real. The page disposes it.
  final ChatVoiceRangeController? voiceRange;

  /// The voice message player to use instead of
  /// [ChatVoicePlayerController.instance]; tests pass their own.
  final ChatVoicePlayerController? voicePlayer;

  @override
  State<ChatPage> createState() => _ChatPageState();
}

class _ChatPageState extends State<ChatPage>
    with WidgetsBindingObserver, AutoRefreshMixin {
  late final ChatController _controller =
      (widget.controller ?? ChatController(reminders: widget.reminders))
        ..select(
          widget.channelId,
          branchId: widget.branchId,
          messageId: widget.messageId,
        );

  /// The wide layout's channel and member panes, kept per device (#4294).
  final _channelPane = SidebarController(
    'chat_channels',
    defaultWidth: QuarkChatLayout.channelListWidth,
  );
  final _memberPane = SidebarController(
    'chat_members',
    defaultWidth: QuarkChatLayout.memberListWidth,
  );
  final _branchPane = SidebarController(
    'chat_branch',
    defaultWidth: QuarkChatLayout.branchWidth,
  );

  /// Alerts for new messages, and which channels are muted (#2427).
  late final ChatAlertsController _alerts =
      widget.alerts ?? ChatAlertsController.instance;

  /// The household's own emoji (#5366).
  late final ChatEmojiController _emoji =
      widget.emoji ?? ChatEmojiController.instance;

  /// Private on-device message reminders (#5500).
  late final ChatRemindersController _reminders =
      widget.reminders ?? ChatRemindersController.instance;

  /// Records voice messages (#5837).
  late final ChatVoiceRecorderController _recorder =
      widget.voiceRecorder ??
      ChatVoiceRecorderController(isInRoom: () => _rooms.isIn);

  /// The voice rooms, for the whole app (#5939).
  late final ChatRoomController _rooms =
      widget.rooms ?? ChatRoomController.instance;

  /// Plays voice messages, for the whole app (#5838).
  late final _voicePlayer =
      widget.voicePlayer ?? ChatVoicePlayerController.instance;
  late final StreamSubscription<ChatVoiceTrack> _voiceOpened;

  /// The voice messages being picked and saved as one file (#5839), and the
  /// channel they are in.
  late final ChatVoiceRangeController _voiceRange =
      widget.voiceRange ?? ChatVoiceRangeController();
  int? _voiceRangeChannelId;

  /// This account's saved messages (#3562), made when the list first opens
  /// and read afresh each time.
  ChatSavedController? _saved;

  /// Whether a URL change is waiting to reach the controller, which the
  /// URL is not followed back to meanwhile.
  bool _selecting = false;

  /// Whether this window is focused on the page. An unfocused window keeps
  /// the open channel's unread badge; a focused one does not (#3255).
  bool _windowFocused = true;

  /// Bumped after an attachment send so the composer remounts empty. The
  /// field does not follow [ChatController.draftFor] after it is created.
  int _composerEpoch = 0;

  /// Whether a file pick and upload is already running.
  bool _attaching = false;

  /// Whether an attachment save is already running.
  bool _savingAttachment = false;

  @override
  void initState() {
    super.initState();
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    _windowFocused =
        lifecycle == null || lifecycle == AppLifecycleState.resumed;
    _controller.addListener(_followController);
    _voiceOpened = _voicePlayer.opened.listen(
      (track) => _controller.jumpTo(track.channelId, track.messageId),
    );
    _syncViewing();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(askForChatAlerts(context, _alerts));
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    // Not `inactive`, which asking for the microphone causes.
    if (state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused) {
      unawaited(_recorder.finish());
    }
    final focused = state == AppLifecycleState.resumed;
    if (focused == _windowFocused) return;
    setState(() => _windowFocused = focused);
    _syncViewing();
  }

  /// A channel under a file opened from it is not on screen: its badge
  /// counts, and the URL waits to follow the controller (#5728).
  @override
  void didChangeCovered() {
    _controller.setOnScreen(!isCovered);
    _followController();
    // The voice room's pictures stop under another page (#5845).
    setState(() {});
  }

  @override
  void didUpdateWidget(covariant ChatPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.channelId != oldWidget.channelId ||
        widget.branchId != oldWidget.branchId ||
        widget.messageId != oldWidget.messageId) {
      // After the frame: selecting notifies, and a listener outside this
      // page, such as a closing dialog, can't be marked dirty mid-build.
      _selecting = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _selecting = false;
        if (mounted) {
          _controller.select(
            widget.channelId,
            branchId: widget.branchId,
            messageId: widget.messageId,
          );
          // Back on the list, which leaves the channel selected.
          if (widget.channelId == null) {
            unawaited(_recorder.finish());
            _voiceRange.close();
          }
        }
      });
    }
  }

  @override
  void dispose() {
    // Keeps what is being recorded, so before the controller goes.
    _recorder.dispose();
    unawaited(_voiceOpened.cancel());
    _voiceRange.dispose();
    _controller
      ..removeListener(_followController)
      ..dispose();
    ChatUnreadController.instance.setViewing(null, focused: false);
    _channelPane.dispose();
    _memberPane.dispose();
    _branchPane.dispose();
    _saved?.dispose();
    super.dispose();
  }

  @override
  Future<void> refresh() {
    // Not waited for: messages show their emoji as text until it lands.
    unawaited(_emoji.refresh());
    // Nor for nicknames: people go by their username until those do.
    unawaited(_controller.refreshNicknames());
    return _controller.refresh();
  }

  /// Puts the URL on the channel actually open, when the one asked for fell
  /// back to the default, and on the side conversation actually open, when
  /// the one asked for wasn't one. After the frame: this can run from
  /// [didUpdateWidget], mid-build.
  void _followController() {
    _syncViewing();
    _keepRecording();
    _followVoiceRange();
    // Moving the URL would close the file open over the page (#5728).
    if (isCovered) return;
    bool behind() {
      final id = _controller.selectedChannel?.id;
      return !_selecting &&
          id != null &&
          ('$id' != widget.channelId ||
              _controller.branchId != widget.branchId);
    }

    if (!behind()) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || isCovered || !behind()) return;
      context.go(
        AppRoutes.chatChannel(
          '${_controller.selectedChannel!.id}',
          branch: _controller.branchId,
        ),
      );
    });
  }

  /// Whether the composer takes a file: a channel is open, and nothing is
  /// being edited or replied to.
  // ponytail: a reply is text; attaching while replying waits until the
  // attachment format carries the quote too.
  bool get _canAttach {
    final c = _controller;
    return c.selectedChannel != null &&
        (c.editingMessageId == null || c.isEditingInBranch) &&
        (c.editingOutboxId == null || c.isEditingOutboxInBranch) &&
        c.replyingTo == null;
  }

  /// Keeps the range of voice messages current, and lets go of it when its
  /// channel is left or chat locks.
  void _followVoiceRange() {
    if (!_voiceRange.isOpen) return;
    if (_controller.isLocked ||
        _controller.selectedChannel?.id != _voiceRangeChannelId) {
      _voiceRange.close();
    } else {
      _voiceRange.follow(_controller.heldVoiceMessages);
    }
  }

  /// Keeps a recording the composer has no place for any more.
  void _keepRecording() {
    final channelId = _controller.selectedChannel?.id;
    if (_recorder.channelId != null &&
        (_recorder.channelId != channelId ||
            !_canAttach ||
            _controller.isLocked ||
            isCovered)) {
      unawaited(_recorder.finish());
    }
  }

  /// Opens the side conversation of message [id] beside the open channel.
  void _openBranch(String id) {
    final channel = _controller.selectedChannel;
    if (channel == null) return;
    context.go(AppRoutes.chatChannel('${channel.id}', branch: id));
  }

  /// Closes the open side conversation.
  void _closeBranch() {
    final channel = _controller.selectedChannel;
    if (channel == null) return;
    context.go(AppRoutes.chatChannel('${channel.id}'));
  }

  /// Copies an unsent outbox entry back into the channel composer draft and
  /// remounts the composer so the restored text shows immediately (#3702).
  Future<void> _copyOutboxToDraft(String id) async {
    final restored = await _controller.copyOutboxToDraft(id);
    if (restored && mounted) {
      setState(() => _composerEpoch++);
    }
  }

  /// Sends [text] and surfaces an outbox cap error when one occurs.
  Future<void> _sendMessage(String text) async {
    await _controller.send(text);
    final error = _controller.outboxEnqueueError;
    if (error == null || !mounted) return;
    _controller.clearOutboxEnqueueError();
    showMessage(context, Errors.message(error, 'send the message'));
    setState(() => _composerEpoch++);
  }

  /// Asks when to deliver [text] (or the staged file with [text] as its
  /// caption) on this device (#5499). Returns whether it was scheduled so the
  /// composer clears only after durable queuing succeeds.
  Future<bool> _scheduleMessage(String text, {required bool hasStaged}) async {
    final scheduledFor = await showChatDeliverLaterSheet(context);
    if (scheduledFor == null || !mounted) return false;
    if (hasStaged) {
      final error = await _controller.sendStagedAttachment(
        text,
        scheduledFor: scheduledFor,
      );
      if (error != null) {
        if (mounted) {
          showMessage(context, Errors.message(error, 'schedule the file'));
        }
        return false;
      }
      return true;
    }
    await _controller.send(text, scheduledFor: scheduledFor);
    final error = _controller.outboxEnqueueError;
    if (error != null) {
      _controller.clearOutboxEnqueueError();
      if (mounted) {
        showMessage(context, Errors.message(error, 'schedule the message'));
      }
      return false;
    }
    return true;
  }

  /// Opens the side conversation suggested for repeated quote-replies (#4435),
  /// remounting the channel composer when an active quote-reply draft moved
  /// over to the side conversation.
  void _acceptBranchSuggestion() {
    final movedReply = _controller.branchSuggestion?.isFromActiveReply ?? false;
    final rootId = _controller.acceptBranchSuggestion();
    if (rootId == null) return;
    if (movedReply) setState(() => _composerEpoch++);
    _openBranch(rootId);
  }

  /// Puts message [id] on this account's saved list, or takes it off.
  Future<void> _toggleSaved(String id) async {
    final error = await _controller.toggleSaved(id);
    if (error == null || !mounted) return;
    showMessage(context, Errors.message(error, 'save the message'));
  }

  /// Sets or cancels a private on-device reminder for message [id] (#5500).
  Future<void> _toggleReminder(String id, {int? rootId}) async {
    final channel = _controller.selectedChannel;
    final messageInt = int.tryParse(id);
    if (channel == null || messageInt == null) return;
    if (_reminders.hasReminder(channel.id, messageInt)) {
      await _reminders.cancelForMessage(channel.id, messageInt);
      if (mounted) showMessage(context, 'Reminder canceled');
      return;
    }
    final remindAt = await showChatRemindMeSheet(context);
    if (remindAt == null || !mounted) return;
    try {
      await _reminders.setReminder(
        channelId: channel.id,
        messageId: messageInt,
        rootId: rootId,
        remindAt: remindAt,
      );
      if (!mounted) return;
      final label = QuarkChatScheduleSheet.formatTarget(
        remindAt.toLocal(),
        now: DateTime.now(),
      );
      showMessage(context, 'Reminder set for $label');
    } catch (e) {
      if (!mounted) return;
      showMessage(context, Errors.message(e, 'set the reminder'));
    }
  }

  /// Jumps directly to [reminder]'s channel and message and dismisses it
  /// (#5500).
  Future<void> _openDueReminder(ChatMessageReminder reminder) async {
    await _reminders.dismiss(reminder.id);
    if (!mounted) return;
    _controller.jumpTo(
      reminder.channelId,
      reminder.messageId,
      rootId: reminder.rootId,
    );
    context.go(
      AppRoutes.chatMessageReminder(
        reminder.channelId,
        reminder.messageId,
        rootId: reminder.rootId,
      ),
    );
  }

  /// Lists this account's saved messages in a sheet (#3562), read afresh
  /// each time it opens. Choosing one closes the sheet, opens its channel,
  /// and its side conversation when it is a reply, and goes to it there.
  Future<void> _openSavedList() async {
    final saved = _saved ??= ChatSavedController();
    unawaited(saved.load());
    await showQuarkSheet<void>(
      context,
      title: 'Saved messages',
      scrollable: false,
      builder: (sheetContext) => ChatSavedListSheet(
        saved: saved,
        emoji: _emoji,
        channelName: _controller.channelNameOf,
        shownLine: _controller.nicknamedIn,
        onOpen: (item) {
          Navigator.of(sheetContext).pop();
          final message = saved.find(int.parse(item.messageId))?.message;
          if (message == null) return;
          _controller.jumpTo(
            message.channelId,
            message.id,
            rootId: message.rootId,
          );
          context.go(
            AppRoutes.chatChannel(
              '${message.channelId}',
              branch: message.rootId?.toString(),
            ),
          );
        },
        onRemove: (id) => unawaited(_removeSaved(id)),
      ),
    );
  }

  /// Takes message [id] off this account's saved list.
  Future<void> _removeSaved(String id) async {
    try {
      await _saved?.remove(int.parse(id));
    } catch (e) {
      if (!mounted) return;
      showMessage(context, Errors.message(e, 'remove the saved message'));
    }
  }

  /// Pins message [id] in the open channel, or unpins it (#5498).
  Future<void> _togglePinned(String id) async {
    final messageId = int.parse(id);
    final wasPinned = _controller.pins.isPinned(messageId);
    try {
      await _controller.pins.toggle(messageId);
    } catch (e) {
      if (!mounted) return;
      showMessage(
        context,
        Errors.chatPin(e, wasPinned ? 'unpin the message' : 'pin the message'),
      );
    }
  }

  /// Unpins message [id] from the open channel's pinned sheet (#5498).
  Future<void> _unpinFromSheet(String id) async {
    try {
      await _controller.pins.unpin(int.parse(id));
    } catch (e) {
      if (!mounted) return;
      showMessage(context, Errors.chatPin(e, 'unpin the message'));
    }
  }

  /// Lists the open channel's pinned messages in a sheet (#5498). Choosing one
  /// closes the sheet and jumps to the original message in the channel (or its
  /// side conversation when it is a reply).
  Future<void> _openPinnedList() async {
    final pins = _controller.pins;
    unawaited(pins.load());
    await showQuarkSheet<void>(
      context,
      title: 'Pinned messages',
      scrollable: false,
      builder: (sheetContext) => ListenableBuilder(
        listenable: _controller,
        builder: (sheetContext, _) => ChatPinnedListSheet(
          pins: pins,
          emoji: _emoji,
          authorName: _controller.nameOf,
          pinnerName: (id, fallback) {
            final known = _controller.nameOf(id);
            return known == 'Former member' && fallback.isNotEmpty
                ? fallback
                : known;
          },
          shownLine: _controller.nicknamed,
          canPin: _controller.canPinSelected,
          onOpen: (item) {
            Navigator.of(sheetContext).pop();
            final message = pins.find(int.parse(item.messageId))?.message;
            if (message == null) return;
            _controller.jumpTo(
              message.channelId,
              message.id,
              rootId: message.rootId,
            );
            context.go(
              AppRoutes.chatChannel(
                '${message.channelId}',
                branch: message.rootId?.toString(),
              ),
            );
          },
          onUnpin: (id) => unawaited(_unpinFromSheet(id)),
        ),
      ),
    );
  }

  Future<void> _removeResourceFromSheet(String id) async {
    try {
      await _controller.resources.remove(int.parse(id));
    } catch (e) {
      if (!mounted) return;
      showMessage(context, Errors.chatResource(e, 'remove the resource'));
    }
  }

  Future<void> _attachResourceFromSheet(BuildContext sheetContext) async {
    final picked = await showChatAttachResourceSheet(
      sheetContext,
      listFiles: widget.listFilesForResources,
      listAlbums: widget.listAlbumsForResources,
    );
    if (picked == null || !mounted) return;
    try {
      await _controller.resources.attach(picked);
    } catch (e) {
      if (!mounted) return;
      showMessage(context, Errors.chatResource(e, 'attach the resource'));
    }
  }

  Future<void> _openResourceFromSheet(
    BuildContext sheetContext,
    ChatChannelResourceItem item,
  ) async {
    final resourceId = int.tryParse(item.id);
    if (resourceId == null) return;
    try {
      final route = await _controller.resources.resolveOpenRoute(
        resourceId,
        from: GoRouterState.of(context).uri.toString(),
      );
      if (route == null || !mounted) return;
      if (sheetContext.mounted) Navigator.of(sheetContext).pop();
      final path = Uri.parse(route).path;
      if (path == AppRoutes.photos || path.startsWith(AppRoutes.files)) {
        // An album or a folder is a page of its own, not a file's.
        context.go(route);
      } else {
        unawaited(openFilePage(GoRouter.of(context), route));
      }
    } catch (e) {
      if (!mounted) return;
      showMessage(context, Errors.chatResource(e, 'open the resource'));
    }
  }

  /// Lists the open channel's standing resources in a sheet (#5538).
  Future<void> _openResourcesList() async {
    final resources = _controller.resources;
    unawaited(resources.load());
    await showQuarkSheet<void>(
      context,
      title: 'Channel resources',
      scrollable: false,
      builder: (sheetContext) => ListenableBuilder(
        listenable: _controller,
        builder: (sheetContext, _) => ChatChannelResourcesSheet(
          resources: resources,
          addedByName: (id, fallback) {
            final known = _controller.nameOf(id);
            return known == 'Former member' && fallback.isNotEmpty
                ? fallback
                : known;
          },
          canManage: _controller.canManageResourcesSelected,
          onAttach: () => unawaited(_attachResourceFromSheet(sheetContext)),
          onSelect: (item) =>
              unawaited(_openResourceFromSheet(sheetContext, item)),
          onRemove: (id) => unawaited(_removeResourceFromSheet(id)),
        ),
      ),
    );
  }

  Future<void> _attachExportedPoll(String savedPath) async {
    try {
      await _controller.resources.attach(
        ChatChannelResourcePayload.fromFilePath(savedPath),
      );
      if (!mounted) return;
      showMessage(context, 'Added to channel resources');
    } catch (e) {
      if (!mounted) return;
      showMessage(context, Errors.chatResource(e, 'attach the resource'));
    }
  }

  /// Opens the active channel's local Quark system notices in a sheet (#5551).
  Future<void> _openSystemNotices() async {
    final notices = _controller.systemNotices;
    unawaited(notices.load());
    unawaited(notices.loadSettings());
    await showQuarkSheet<void>(
      context,
      title: 'System notices',
      scrollable: false,
      builder: (sheetContext) => ListenableBuilder(
        listenable: _controller,
        builder: (sheetContext, _) => ChatSystemNoticesSheet(
          notices: notices,
          channels: _controller.noticeTargetChannelOptions,
          canManage: _controller.isAdmin,
          onSettingsSaved: () {
            if (mounted) {
              showMessage(context, 'System notice settings saved');
            }
          },
        ),
      ),
    );
  }

  Future<void> _deleteMessage(String id) async {
    final confirmed = await confirmDestructive(
      context,
      title: 'Delete this message?',
      body:
          "It's removed for everyone in this channel. Deleting can't "
          'reach a copy someone already saved.',
      keyPrefix: 'delete_message',
    );
    if (!confirmed) return;
    final error = await _controller.deleteMessage(id);
    if (error == null || !mounted) return;
    showMessage(context, Errors.message(error, 'delete the message'));
  }

  void _addEmoji() => unawaited(showAddHouseholdEmoji(context, emoji: _emoji));

  Future<String?> _pickReaction(BuildContext context, String messageId) =>
      showReactionEmojiPicker(
        context,
        messageId: messageId,
        emoji: _emoji,
        onAddEmoji: _emoji.isSupported ? _addEmoji : null,
      );

  Future<void> _removeEmoji(String name) async {
    final confirmed = await confirmDestructive(
      context,
      title: 'Remove :$name:?',
      body:
          'Messages and reactions that use it will show :$name: as text. If '
          'someone later adds another picture with this name, those old '
          'messages and reactions will show the new picture.',
      keyPrefix: 'remove_emoji',
      confirmLabel: 'Remove',
    );
    if (!confirmed) return;
    try {
      await _emoji.remove(name);
    } catch (e) {
      if (!mounted) return;
      showMessage(context, Errors.message(e, 'remove the emoji'));
    }
  }

  Future<void> _regenerateKey() async {
    final confirmed = await confirmDestructive(
      context,
      title: "Regenerate this channel's keys?",
      body:
          'Members who have set up chat get a new key now, so this channel '
          'can be used again. ${QuarkEncryptionNotice.regenerateHint}',
      keyPrefix: 'regenerate_keys',
      confirmLabel: 'Regenerate',
      destructive: false,
    );
    if (!confirmed || !mounted) return;
    final error = await _controller.regenerateKey();
    if (error == null || !mounted) return;
    showMessage(context, Errors.message(error, 'regenerate the channel keys'));
  }

  Future<void> _explainEncryption() => showDialog<void>(
    context: context,
    builder: (dialogContext) => QuarkEncryptionHelpDialog(
      onClose: () => Navigator.of(dialogContext).pop(),
    ),
  );

  /// Whether attach offers Photo or video beside File (#4296): native
  /// Android, and wherever the file picker cannot see the photo library
  /// (iOS, its Safari, and the installed PWA).
  static bool get _offersMediaPicker =>
      isPhotoLibraryPickerNeeded ||
      (!kIsWeb && defaultTargetPlatform == TargetPlatform.android);

  /// Picks one file of [type] and stages it in the selected channel's
  /// composer until send (#5198), replacing any file already there.
  /// [FileType.media] is the phone's photo picker. Canceling changes nothing.
  Future<void> _attachFile({FileType type = FileType.any}) async {
    if (_attaching) return;
    final channel = _controller.selectedChannel;
    if (channel == null) return;
    _attaching = true;
    try {
      final file = await FilePicker.pickFile(type: type);
      if (!mounted || file == null) return;
      final bytes = await file.readAsBytes();
      final name = file.name.trim().isEmpty ? 'file' : file.name.trim();
      if (!mounted) return;
      _controller.stageAttachment(
        channel.id,
        name: name,
        mime: _chatFileMime(name),
        bytes: bytes,
      );
    } finally {
      _attaching = false;
    }
  }

  /// Sends the staged file with [caption] as one message. A failure keeps
  /// the file and puts [caption] back in the field for a retry.
  Future<void> _sendStaged(String caption) async {
    final error = await _controller.sendStagedAttachment(caption);
    if (error == null || !mounted) return;
    showMessage(context, Errors.message(error, 'send the file'));
    setState(() => _composerEpoch++);
  }

  /// Records a voice message for [channelId], which waits in its composer
  /// once it ends.
  void _startRecording(int channelId) => unawaited(
    _recorder.start(
      channelId,
      onRecorded: _controller.stageRecordingFor(channelId),
      onFailed: (message) {
        if (mounted) showMessage(context, message);
      },
    ),
  );

  /// Stops recording and sends it. A failure leaves it in the composer.
  Future<void> _sendRecording() async {
    final channelId = _recorder.channelId;
    if (channelId == null || !await _recorder.finish() || !mounted) return;
    final error = await _controller.sendStagedAttachment(
      '',
      channelId: channelId,
    );
    if (error == null || !mounted) return;
    showMessage(context, Errors.message(error, 'send the voice message'));
  }

  /// Joins [channel]'s voice room. The room needs the microphone, so a voice
  /// message being recorded is stopped first, once the user agrees, and waits in
  /// its composer (#5943).
  Future<void> _joinRoom(ChatChannel channel) async {
    if (_recorder.channelId != null) {
      final confirmed = await confirmDestructive(
        context,
        title: 'Stop recording and join voice?',
        body:
            "A voice room needs the microphone. What you've recorded is kept, "
            'ready to send.',
        confirmLabel: 'Stop and join',
        keyPrefix: 'join_room_recording',
        destructive: false,
      );
      if (!confirmed || !mounted) return;
      await _recorder.finish();
    }
    await _rooms.join(channel, title: _controller.titleOf(channel));
  }

  /// The player of voice message [item] in the thread, or what picks it while
  /// a range is picked.
  Widget _voiceMessage(BuildContext context, ChatAttachmentItem item) =>
      ListenableBuilder(
        listenable: Listenable.merge([_voicePlayer, _voiceRange]),
        builder: (context, _) => QuarkVoiceMessage(
          id: item.id,
          voice: item.voice!,
          position: _voicePlayer.positionOf(item.id),
          isPlaying: _voicePlayer.isPlaying(item.id),
          isLoading: _voicePlayer.isLoading(item.id),
          onTogglePlay: () => unawaited(_toggleVoice(item)),
          onSeek: (position) => _voicePlayer.seek(item.id, position),
          onPick: _voiceRange.isOpen && !_voiceRange.isSaving
              ? () => _voiceRange.pick(item.id)
              : null,
          isPicked: _voiceRange.contains(item.id),
        ),
      );

  /// Picks the voice messages from message [id] to the latest.
  void _pickVoicesFrom(String id) {
    final messageId = int.tryParse(id);
    if (messageId == null) return;
    _voiceRangeChannelId = _controller.selectedChannel?.id;
    _voiceRange.start(messageId, _controller.heldVoiceMessages);
  }

  /// Runs [save] on the range picked, and says what came of it. The range
  /// stays picked after a cancel or a failure.
  Future<void> _saveVoices(Future<SavedVoiceRange?> Function() save) async {
    try {
      final result = await save();
      if (result == null || !mounted) return;
      _voiceRange.close();
      showMessage(
        context,
        result.saved == result.total
            ? 'Saved'
            : Errors.voiceMessagesLeftOut(
                saved: result.saved,
                total: result.total,
              ),
      );
    } catch (error) {
      if (!mounted) return;
      showMessage(context, Errors.message(error, 'save the voice messages'));
    }
  }

  Future<void> _saveVoicesToFiles() async {
    final open = _controller.filePlaintextOpener;
    final folder = await showChatSaveFolderPicker(context);
    // The channel may have been left under the picker.
    if (folder == null || !mounted || !_voiceRange.isOpen) return;
    await _saveVoices(() => _voiceRange.saveToFolder(open, folder));
  }

  /// Plays or pauses voice message [item]. What is being recorded would pick
  /// it up, so that ends, and waits in the composer.
  Future<void> _toggleVoice(ChatAttachmentItem item) async {
    await _recorder.finish();
    if (!mounted) return;
    final error = await _voicePlayer.play(
      item.id,
      () => _controller.voiceRunFrom(item.id),
    );
    if (error == null || !mounted) return;
    showMessage(context, Errors.message(error, 'play the voice message'));
  }

  Future<void> _openAttachment(ChatAttachmentItem item) async {
    if (item.kind != ChatAttachmentKind.image) return;
    try {
      final bytes = await _controller.readAttachmentImage(item.id);
      if (!mounted) return;
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => ImageViewerPage(
            bytes: bytes,
            name: item.name,
            onSaveToDevice: () => unawaited(_saveAttachmentsToDevice([item])),
            onSaveToFiles: _savingToFiles(item),
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      showMessage(context, Errors.message(e, 'open the image'));
    }
  }

  Future<void> _saveAttachmentsToDevice(List<ChatAttachmentItem> items) async {
    if (_savingAttachment) return;
    _savingAttachment = true;
    try {
      for (final item in items) {
        // Canceling one save dialog cancels the rest.
        final saved = await _controller.saveAttachmentToDevice(item.id);
        if (saved == null || !mounted) return;
      }
      showMessage(context, 'Saved');
    } catch (error) {
      if (!mounted) return;
      showMessage(context, Errors.message(error, 'save the file'));
    } finally {
      _savingAttachment = false;
    }
  }

  Future<void> _saveAttachmentsToFiles(List<ChatAttachmentItem> items) async {
    if (_savingAttachment || !AppSettings.instance.hasApp(AppId.files)) return;
    _savingAttachment = true;
    try {
      final folder = await showChatSaveFolderPicker(context);
      if (folder == null) return;
      for (final item in items) {
        if (!mounted) return;
        await _controller.saveAttachmentToFolder(item.id, folder);
      }
      if (!mounted) return;
      showMessage(context, 'Saved to my files');
    } catch (error) {
      if (!mounted) return;
      showMessage(context, Errors.message(error, 'save the file'));
    } finally {
      _savingAttachment = false;
    }
  }

  /// Saves [item] to the reader's files from its full screen, or null for an
  /// account without them.
  VoidCallback? _savingToFiles(ChatAttachmentItem item) =>
      AppSettings.instance.hasApp(AppId.files)
      ? () => unawaited(_saveAttachmentsToFiles([item]))
      : null;

  /// The picture of [item] for the thread, or null for one that keeps its
  /// card: a photo too large to open here, or that this device can't decode.
  /// A video with no frame is an empty one under its play mark.
  Widget? _attachmentPicture(BuildContext context, ChatAttachmentItem item) {
    final c = _controller;
    final thumbnail = c.thumbnailFor(item.id);
    final isImage = item.kind == ChatAttachmentKind.image;
    final Future<Uint8List?> Function() load;
    if (isImage && c.decodeFailed(item.id)) {
      return null;
    } else if (thumbnail != null) {
      load = () async => thumbnail;
    } else if (isImage &&
        item.size <= ChatMessagesController.maxInlineImageBytes) {
      load = () => c.readAttachmentImage(item.id);
    } else if (item.kind == ChatAttachmentKind.video &&
        item.size <= ChatMessagesController.maxVideoPreviewBytes) {
      load = () => c.videoPreview(item.id);
    } else {
      return null;
    }
    final width = item.width;
    final height = item.height;
    return ChatAttachmentPreview(
      key: ValueKey('chat_attachment_preview_${item.id}'),
      load: load,
      size: width == null || height == null
          ? null
          : (width: width, height: height),
      onSize: (size) => c.notePictureSize(item.id, size),
      onDecodeFailed: isImage ? () => c.noteDecodeFailed(item.id) : null,
      reportFailure: isImage,
    );
  }

  Future<void> _playAttachment(ChatAttachmentItem item) async {
    if (!chatVideoPlaybackSupported) {
      showMessage(
        context,
        Errors.message(UnsupportedError('no local file'), 'play the video'),
      );
      return;
    }
    _voicePlayer.pause();
    final channel = _controller.selectedChannel?.id;
    try {
      await playChatAttachmentVideo(
        context: context,
        id: item.id,
        name: item.name,
        mime: item.mime,
        plaintext: _controller.openAttachmentPlaintext(item.id),
        onSaveToDevice: () => unawaited(_saveAttachmentsToDevice([item])),
        onSaveToFiles: _savingToFiles(item),
        // Saving reads the attachment from the channel that is open.
        canSave: () => mounted && _controller.selectedChannel?.id == channel,
      );
    } catch (e) {
      if (!mounted) return;
      showMessage(context, Errors.message(e, 'play the video'));
    }
  }

  void _copyMessage(String id) {
    for (final message in [
      ..._controller.messageItems,
      ..._controller.branchItems,
    ]) {
      if (message.id == id) copyToClipboard(context, message.body);
    }
  }

  /// Copies the code of a code block in a message (#4408), and only that.
  Future<void> _copyCode(String code) => copyToClipboard(context, code);

  /// Asks where to forward message [id] (#4638) and sends the copy there,
  /// saying where it went.
  Future<void> _forwardMessage(String id) async {
    // Not disposed, for the same reason as in _createChannel.
    final sending = ValueNotifier<String?>(null);
    final error = ValueNotifier<String?>(null);
    final destinations = _controller.forwardDestinations(id);
    final waits = _controller.forwardWaits;
    final sent = await showDialog<ChatChannelItem>(
      context: context,
      builder: (dialogContext) => ListenableBuilder(
        listenable: Listenable.merge([sending, error]),
        builder: (dialogContext, _) => QuarkForwardDialog(
          destinations: destinations,
          unavailable: waits,
          sendingId: sending.value,
          error: error.value,
          onSelected: (item) async {
            sending.value = item.id;
            error.value = null;
            final failed = await _controller.forward(id, item.id);
            sending.value = null;
            if (!dialogContext.mounted) return;
            if (failed != null) {
              error.value = Errors.message(failed, 'forward the message');
              return;
            }
            Navigator.of(dialogContext).pop(item);
          },
          onCancel: () => Navigator.of(dialogContext).pop(),
        ),
      ),
    );
    if (sent == null || !mounted) return;
    showMessage(
      context,
      'Forwarded to ${sent.isDirect ? sent.name : '#${sent.name}'}',
    );
  }

  /// Saves the message being edited as [text]. A failure keeps the editing
  /// open with [text] back in the composer.
  Future<void> _submitEdit(String text) async {
    final error = await _controller.submitEdit(text);
    if (error == null || !mounted) return;
    setState(() => _composerEpoch++);
    showMessage(context, Errors.message(error, 'edit the message'));
  }

  Future<void> _submitEditWaiting(String text) async {
    final error = await _controller.submitEditWaiting(text);
    if (error == null || !mounted) return;
    setState(() => _composerEpoch++);
    showMessage(context, Errors.message(error, 'edit the waiting message'));
  }

  Future<void> _react(String id, String emoji) async {
    final error = await _controller.toggleReaction(id, emoji);
    if (error == null || !mounted) return;
    showMessage(context, Errors.message(error, 'react to the message'));
  }

  Future<void> _answerPoll(String id, ChatPollAnswer answer) async {
    final error = await _controller.answerPoll(id, answer);
    if (error == null || !mounted) return;
    showMessage(context, Errors.message(error, 'answer the poll'));
  }

  Future<void> _closePoll(String id) async {
    final error = await _controller.closePoll(id);
    if (error == null || !mounted) return;
    showMessage(context, Errors.message(error, 'close the poll'));
  }

  void _openPlan(ChatPlanItem plan) => context.go(
    AppRoutes.calendarView(CalendarView.day, date: plan.time.start),
  );

  Future<void> _exportPoll(String id) async {
    final choice = await showChatPollExport(context);
    if (choice == null || !mounted) return;
    final (format, destination) = choice;
    if (destination == ChatPollExportDestination.quark &&
        !AppSettings.instance.hasApp(AppId.files)) {
      return;
    }
    try {
      final saved = await _controller.exportPoll(id, format, destination);
      if (saved == null || !mounted) return;
      final canAttachExport =
          destination == ChatPollExportDestination.quark &&
          _controller.canManageResourcesSelected &&
          !_controller.resources.isAtCapacity;
      showMessage(
        context,
        'Exported to $saved',
        action: canAttachExport
            ? SnackBarAction(
                label: 'Add to resources',
                onPressed: () => unawaited(_attachExportedPoll(saved)),
              )
            : null,
      );
      if (destination == ChatPollExportDestination.quark &&
          format == ChatPollExportFormat.qsheet &&
          AppSettings.instance.hasApp(AppId.sheets)) {
        openFilePage(
          GoRouter.of(context),
          AppRoutes.sheetFile(
            saved,
            from: GoRouterState.of(context).uri.toString(),
          ),
        );
      }
    } catch (e) {
      if (!mounted) return;
      showMessage(context, Errors.message(e, 'export the results'));
    }
  }

  void _openLink(Uri uri) =>
      unawaited(launchUrl(uri, mode: LaunchMode.externalApplication));

  /// An author's avatar in a message list, by account id.
  Widget _messageAvatar(BuildContext context, String userId) {
    final id = int.tryParse(userId) ?? 0;
    return UserAvatar(
      userId: id,
      name: _controller.nameOf(id),
      version: _controller.avatarVersionOf(id),
      size: QuarkMessageList.avatarSize,
    );
  }

  Future<void> _addRecoveryPhrase() async {
    final added = await AddRecoveryPhraseWrapDialog.show(context);
    if (added && mounted) {
      showMessage(context, 'Recovery phrase backup added');
    }
  }

  /// Sets which of channel [id]'s messages alert the account (#2427, #5629).
  Future<void> _setAlertLevel(int id, ChatAlertLevel level) async {
    if (level == _alerts.levelOf(id)) return;
    try {
      await _alerts.setLevel(id, level);
      if (!mounted) return;
      showMessage(context, switch (level) {
        ChatAlertLevel.all => 'Alerts on for all messages',
        ChatAlertLevel.mentions =>
          'While Quark is open, you get an alert when someone mentions you',
        ChatAlertLevel.muted => 'Alerts muted',
      });
    } catch (e) {
      if (!mounted) return;
      showMessage(context, Errors.message(e, 'change these alerts'));
    }
  }

  void _openChannel(String id) => context.go(AppRoutes.chatChannel(id));

  /// Tells the shared unread counts which channel is on screen, so its badge
  /// stays at zero while this window is focused on it.
  void _syncViewing() {
    final id = _windowFocused && !isCovered
        ? _controller.selectedChannel?.id
        : null;
    ChatUnreadController.instance.setViewing(id, focused: id != null);
  }

  /// The channel list with the open channel's own badges removed while this
  /// window is focused on it. [openId] is null when the badge should show.
  List<ChatChannelItem> _channelsWithoutOwnBadge(
    List<ChatChannelItem> items,
    String? openId,
  ) {
    if (openId == null) return items;
    return [
      for (final item in items)
        if (item.id == openId)
          ChatChannelItem(
            id: item.id,
            name: item.name,
            isPrivate: item.isPrivate,
            isDirect: item.isDirect,
            isOnline: item.isOnline,
            permissions: item.permissions,
            preview: item.preview,
            lastActivity: item.lastActivity,
            areaId: item.areaId,
          )
        else
          item,
    ];
  }

  /// [items] with who is in each one's voice room (#5939).
  List<ChatChannelItem> _withRooms(List<ChatChannelItem> items) {
    if (_rooms.rooms.isEmpty) return items;
    return [
      for (final item in items)
        ChatChannelItem(
          id: item.id,
          name: item.name,
          isPrivate: item.isPrivate,
          isDirect: item.isDirect,
          isOnline: item.isOnline,
          permissions: item.permissions,
          unreadCount: item.unreadCount,
          mentionCount: item.mentionCount,
          preview: item.preview,
          lastActivity: item.lastActivity,
          areaId: item.areaId,
          roomPeople: _rooms.personItems(int.parse(item.id)),
        ),
    ];
  }

  Widget _roomAvatar(BuildContext context, String userId, double size) =>
      ChatRoomAvatar(rooms: _rooms, userId: userId, size: size);

  bool _isChannelMuted(String id) {
    final parsed = int.tryParse(id);
    return parsed != null && _alerts.isMuted(parsed);
  }

  /// Sums unread and mention badges across non-muted channels in each area so
  /// a collapsed area still signals new activity (#3560).
  List<ChatChannelAreaItem> _areasForList(
    List<ChatChannelAreaItem> areas,
    List<ChatChannelItem> shownChannels,
  ) => [
    for (final area in areas)
      ChatChannelAreaItem(
        id: area.id,
        name: area.name,
        isCollapsed: area.isCollapsed,
        unreadCount: shownChannels
            .where((ch) => ch.areaId == area.id && !_isChannelMuted(ch.id))
            .fold<int>(0, (sum, ch) => sum + ch.unreadCount),
        mentionCount: shownChannels
            .where((ch) => ch.areaId == area.id && !_isChannelMuted(ch.id))
            .fold<int>(0, (sum, ch) => sum + ch.mentionCount),
      ),
  ];

  Future<void> _manageAreas() =>
      showChatManageAreasSheet(context, controller: _controller);

  Future<void> _manageHouseholdChat() => showChatHouseholdAdminSheet(
    context,
    onChannelsChanged: () => unawaited(_controller.refresh()),
    createController: widget.createAdminController,
  );

  String? _saveError(String action) {
    final error = _controller.saveError;
    return error == null ? null : Errors.chatChannel(error, action);
  }

  Future<void> _createChannel() async {
    _controller.clearSaveError();
    // Not disposed: the dialog still rebuilds from it while it animates out
    // after showDialog returns, and once it's gone nothing listens.
    final audience = ValueNotifier(ChatChannelAudience.private);
    final anonymous = ValueNotifier(false);
    final selectedAreaId = ValueNotifier<String?>(null);
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => ListenableBuilder(
        listenable: Listenable.merge([
          _controller,
          audience,
          anonymous,
          selectedAreaId,
        ]),
        builder: (dialogContext, _) => QuarkChannelDialog(
          title: 'New channel',
          submitLabel: 'Create',
          nameMaxLength: ChatController.maxNameLength,
          topicMaxLength: ChatController.maxTopicLength,
          isSubmitting: _controller.isSaving,
          error: _saveError('create the channel'),
          audience: audience.value,
          onAudienceChanged: (value) => audience.value = value,
          isAnonymous: anonymous.value,
          onAnonymousChanged: (value) => anonymous.value = value,
          areas: _controller.areaItems,
          selectedAreaId: selectedAreaId.value,
          onAreaChanged: _controller.areaItems.isEmpty
              ? null
              : (value) => selectedAreaId.value = value,
          onSubmit: (name, topic) async {
            final channel = await _controller.createChannel(
              name,
              topic,
              audience: audience.value,
              anonymous: anonymous.value,
              areaId: int.tryParse(selectedAreaId.value ?? ''),
            );
            if (channel == null || !dialogContext.mounted) return;
            Navigator.of(dialogContext).pop();
            _goToCreated(channel.id, 'open the channel to everyone');
          },
          onCancel: () => Navigator.of(dialogContext).pop(),
        ),
      ),
    );
  }

  Future<void> _messageSomeone() => _pickPeople(
    people: () => _controller.people,
    start: (ids) => _controller.startConversation(ids),
  );

  /// Adds people to the open direct message by starting a new one with
  /// everyone (#2423), which opens with a line saying so.
  Future<void> _addPeople() => _pickPeople(
    people: () => _controller.peopleToAdd,
    start: (ids) => _controller.addPeople(ids),
  );

  /// Asks who to message from [people] and goes to the conversation [start]
  /// opens with their ids.
  Future<void> _pickPeople({
    required List<PrincipalItem> Function() people,
    required Future<ChatChannel?> Function(Set<int> ids) start,
  }) async {
    _controller.clearSaveError();
    unawaited(_controller.loadPeople());
    // Not disposed, for the same reason as in _createChannel.
    final picked = ValueNotifier<Set<PrincipalItem>>({});
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => ListenableBuilder(
        listenable: Listenable.merge([_controller, picked]),
        builder: (dialogContext, _) => QuarkStartConversationDialog(
          people: people(),
          selected: picked.value,
          isLoading: _controller.isLoadingPeople,
          loadError: _controller.peopleError == null
              ? null
              : Errors.message(_controller.peopleError, 'load the people'),
          isSubmitting: _controller.isSaving,
          error: _saveError('start the conversation'),
          onSelected: (person) => picked.value = picked.value.contains(person)
              ? ({...picked.value}..remove(person))
              : {...picked.value, person},
          onStart: () async {
            final channel = await start({
              for (final person in picked.value) person.id,
            });
            if (channel == null || !dialogContext.mounted) return;
            Navigator.of(dialogContext).pop();
            _goToCreated(channel.id, 'start the conversation');
          },
          onCancel: () => Navigator.of(dialogContext).pop(),
        ),
      ),
    );
  }

  Future<void> _messageMember(String id) async {
    final channel = await _controller.messageMember(id);
    if (!mounted) return;
    if (channel == null) {
      showMessage(
        context,
        Errors.message(_controller.saveError, 'start the conversation'),
      );
      return;
    }
    context.go(AppRoutes.chatChannel('${channel.id}'));
  }

  /// Opens [QuarkIdentityVerifyDialog] for member [id], fetching their
  /// published public keys and deriving the shared safety number (#2748).
  Future<void> _verifyMember(String id) async {
    final userId = int.tryParse(id);
    if (userId == null) return;
    // The username, never the nickname: this checks whose key it is.
    final name = _controller.accountNameOf(userId);
    // Not disposed, for the same reason as in _createChannel.
    final loading = ValueNotifier(true);
    final submitting = ValueNotifier(false);
    final error = ValueNotifier<String?>(null);
    final safetyNumber = ValueNotifier<String?>(null);
    final keys = ValueNotifier<ChatPublicKeys?>(null);

    Future<void> load() async {
      try {
        final result = await _controller.loadMemberVerification(userId);
        if (result != null) {
          keys.value = result.keys;
          safetyNumber.value = result.safetyNumber;
        }
      } catch (e) {
        error.value = Errors.message(e, 'load the safety number');
      } finally {
        loading.value = false;
      }
    }

    unawaited(load());

    await showDialog<void>(
      context: context,
      builder: (dialogContext) => ListenableBuilder(
        listenable: Listenable.merge([
          _controller,
          loading,
          submitting,
          error,
          safetyNumber,
        ]),
        builder: (dialogContext, _) => QuarkIdentityVerifyDialog(
          memberName: name,
          status: _controller.trustStatusFor(userId),
          safetyNumber: safetyNumber.value,
          isLoading: loading.value,
          error: error.value,
          isSubmitting: submitting.value,
          onCopy: (text) => copyToClipboard(dialogContext, text),
          onMarkVerified: () async {
            final targetKeys = keys.value;
            if (targetKeys == null) return;
            submitting.value = true;
            error.value = null;
            try {
              await _controller.markMemberVerified(userId, targetKeys);
              if (dialogContext.mounted) {
                Navigator.of(dialogContext).pop();
              }
            } catch (e) {
              error.value = Errors.message(e, 'verify the identity key');
            } finally {
              submitting.value = false;
            }
          },
          onClearVerification: () async {
            submitting.value = true;
            error.value = null;
            try {
              await _controller.clearMemberVerification(userId);
            } catch (e) {
              error.value = Errors.message(e, 'remove the verification');
            } finally {
              submitting.value = false;
            }
          },
          onCancel: () => Navigator.of(dialogContext).pop(),
        ),
      ),
    );
  }

  /// Goes to channel [id] just made, saying so when the step after making it,
  /// [action], failed.
  void _goToCreated(int id, String action) {
    if (!mounted) return;
    final error = _controller.saveError;
    if (error != null) {
      showMessage(context, Errors.message(error, action));
    }
    context.go(AppRoutes.chatChannel('$id'));
  }

  Future<void> _editChannel() async {
    final channel = _controller.selectedChannel;
    if (channel == null) return;
    _controller.clearSaveError();
    final canPickArea = !channel.isDefault && !channel.isDirect;
    // Not disposed, for the same reason as in _createChannel.
    final slowMode = ValueNotifier(channel.slowModeSeconds);
    final showHistory = ValueNotifier(!channel.hideHistory);
    final selectedAreaId = ValueNotifier<String?>(channel.areaId?.toString());
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => ListenableBuilder(
        listenable: Listenable.merge([
          _controller,
          slowMode,
          showHistory,
          selectedAreaId,
        ]),
        builder: (dialogContext, _) => QuarkChannelDialog(
          title: 'Edit #${channel.name}',
          submitLabel: 'Save',
          initialName: channel.name,
          initialTopic: channel.topic,
          nameMaxLength: ChatController.maxNameLength,
          topicMaxLength: ChatController.maxTopicLength,
          isSubmitting: _controller.isSaving,
          error: _saveError('save the channel'),
          slowModeSeconds: slowMode.value,
          onSlowModeChanged: (value) => slowMode.value = value,
          showHistory: showHistory.value,
          onShowHistoryChanged: (value) => showHistory.value = value,
          areas: _controller.areaItems,
          selectedAreaId: selectedAreaId.value,
          onAreaChanged: canPickArea && _controller.areaItems.isNotEmpty
              ? (value) => selectedAreaId.value = value
              : null,
          onSubmit: (name, topic) async {
            // Only a change is sent, so saving the name never undoes a slow
            // mode or a history setting someone else set meanwhile.
            final hide = !showHistory.value;
            final nextAreaId = int.tryParse(selectedAreaId.value ?? '');
            final areaChanged = canPickArea && nextAreaId != channel.areaId;
            final saved = await _controller.updateChannel(
              name,
              topic,
              slowModeSeconds: slowMode.value == channel.slowModeSeconds
                  ? null
                  : slowMode.value,
              hideHistory: hide == channel.hideHistory ? null : hide,
              areaId: areaChanged ? nextAreaId : null,
              clearArea: areaChanged && nextAreaId == null,
            );
            if (saved && dialogContext.mounted) {
              Navigator.of(dialogContext).pop();
            }
          },
          onCancel: () => Navigator.of(dialogContext).pop(),
        ),
      ),
    );
  }

  /// Picks how long the open conversation keeps its messages (#4361). A
  /// choice that deletes more than before, turning it on or shortening it,
  /// is warned about first; the picker closes once the change is saved.
  Future<void> _setRetention() async {
    final channel = _controller.selectedChannel;
    if (channel == null) return;
    _controller.clearSaveError();
    final current = channel.retentionDays;
    // Not disposed, for the same reason as in _createChannel.
    final days = ValueNotifier(current);
    final custom = ValueNotifier(
      current > 0 && !QuarkRetentionDialog.presets.contains(current),
    );
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => ListenableBuilder(
        listenable: Listenable.merge([_controller, days, custom]),
        builder: (dialogContext, _) => QuarkRetentionDialog(
          currentDays: current,
          selectedDays: days.value,
          isCustom: custom.value,
          isSubmitting: _controller.isSaving,
          error: _saveError('change auto-delete'),
          onChanged: (value, {required isCustom}) {
            days.value = value;
            custom.value = isCustom;
          },
          onSave: () async {
            final chosen = days.value;
            final saved = QuarkRetentionDialog.needsWarning(current, chosen)
                ? await _confirmRetention(chosen)
                : await _controller.setRetention(chosen);
            if (saved && dialogContext.mounted) {
              Navigator.of(dialogContext).pop();
            }
          },
          onCancel: () => Navigator.of(dialogContext).pop(),
        ),
      ),
    );
  }

  /// Warns that deleting messages after [days] is permanent and can't reach
  /// copies kept elsewhere, and sets it only once confirmed. Whether it was
  /// set; canceling changes nothing.
  Future<bool> _confirmRetention(int days) async {
    _controller.clearSaveError();
    var saved = false;
    await showDialog<void>(
      context: context,
      builder: (warningContext) => ListenableBuilder(
        listenable: _controller,
        builder: (warningContext, _) => QuarkRetentionWarningDialog(
          days: days,
          isSubmitting: _controller.isSaving,
          error: _saveError('change auto-delete'),
          onConfirm: () async {
            saved = await _controller.setRetention(days);
            if (saved && warningContext.mounted) {
              Navigator.of(warningContext).pop();
            }
          },
          onCancel: () => Navigator.of(warningContext).pop(),
        ),
      ),
    );
    return saved;
  }

  /// Lists the open channel's side conversations in a sheet (#4351), read
  /// afresh each time it opens. Choosing one closes the sheet and opens it.
  Future<void> _openBranchList() async {
    unawaited(_controller.loadBranchList());
    await showQuarkSheet<void>(
      context,
      title: 'Side conversations',
      scrollable: false,
      builder: (sheetContext) => ChatBranchListSheet(
        chat: _controller,
        emoji: _emoji,
        onOpen: (id) {
          Navigator.of(sheetContext).pop();
          _openBranch(id);
        },
      ),
    );
  }

  Future<void> _openMembers() async {
    final channel = _controller.selectedChannel;
    if (channel == null) return;
    await showShareSheetFor(
      context,
      target: ChatChannelShareTarget(
        channel: channel,
        isAdmin: _controller.isAdmin,
        selfUserId: _controller.accountId,
      ),
      name: _controller.titleOf(channel),
    );
  }

  /// Asks for member [id]'s new alias in the open anonymous channel and
  /// saves it; the dialog stays open with the reason when the Quark refuses.
  Future<void> _editAlias(String id) async {
    _controller.clearSaveError();
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => ListenableBuilder(
        listenable: _controller,
        builder: (dialogContext, _) => QuarkNameDialog(
          title: 'Change alias',
          label: 'Alias',
          submitLabel: 'Save',
          initialName: _controller.aliasOf(id),
          maxLength: ChatController.maxAliasLength,
          isSubmitting: _controller.isSaving,
          error: _controller.saveError == null
              ? null
              : Errors.chatAlias(_controller.saveError, 'change the alias'),
          onSubmit: (alias) async {
            final saved = await _controller.setAlias(id, alias);
            if (saved && dialogContext.mounted) {
              Navigator.of(dialogContext).pop();
            }
          },
          onCancel: () => Navigator.of(dialogContext).pop(),
        ),
      ),
    );
  }

  /// Asks for this account's label in the open chat and saves it; empty takes
  /// it away.
  Future<void> _editLabel() async {
    _controller.clearSaveError();
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => ListenableBuilder(
        listenable: _controller,
        builder: (dialogContext, _) => QuarkNameDialog(
          title: 'Your label in this chat',
          label: 'Label',
          submitLabel: 'Save',
          initialName: _controller.myLabel ?? '',
          maxLength: ChatController.maxLabelLength,
          allowEmpty: true,
          notice: (_) =>
              'Everyone in this chat sees it beside your name. It is stored '
              'on your Quark unencrypted.',
          isSubmitting: _controller.isSaving,
          error: _controller.saveError == null
              ? null
              : Errors.message(_controller.saveError, 'save the label'),
          onSubmit: (label) async {
            final saved = await _controller.setLabel(label);
            if (saved && dialogContext.mounted) {
              Navigator.of(dialogContext).pop();
            }
          },
          onCancel: () => Navigator.of(dialogContext).pop(),
        ),
      ),
    );
  }

  /// Clears member [id]'s label in the open chat for them, as an admin may.
  Future<void> _clearLabel(String id) async {
    final member = _controller.memberNamed(id);
    if (member == null) return;
    final confirmed = await confirmDestructive(
      context,
      title: "Clear ${member.name}'s label?",
      body:
          '${member.name} has no label in this chat until they choose '
          'another.',
      keyPrefix: 'clear_label',
      confirmLabel: 'Clear',
    );
    if (!confirmed) return;
    final error = await _controller.clearLabel(id);
    if (error == null || !mounted) return;
    showMessage(context, Errors.message(error, 'clear the label'));
  }

  /// Clears member [id]'s nickname for them, as an admin may. They can choose
  /// another.
  Future<void> _clearNickname(String id) async {
    final member = _controller.memberNamed(id);
    if (member == null) return;
    final confirmed = await confirmDestructive(
      context,
      title: 'Clear the nickname ${member.name}?',
      body:
          '${member.accountName} goes by their username in every chat until '
          'they choose another nickname.',
      keyPrefix: 'clear_nickname',
      confirmLabel: 'Clear',
    );
    if (!confirmed) return;
    final error = await _controller.clearNickname(id);
    if (error == null || !mounted) return;
    showMessage(context, Errors.message(error, 'clear the nickname'));
  }

  Future<void> _removeMember(String id) async {
    final member = _controller.memberItems.where((m) => m.id == id).firstOrNull;
    if (member == null) return;
    final confirmed = await confirmDestructive(
      context,
      title: 'Remove ${member.name}?',
      body: _controller.memberReads(id)
          ? "The channel's key will change, so ${member.name} can't read "
                'anything posted from now on. They keep whatever they '
                'already downloaded.'
          : '${member.name} will no longer be able to manage this channel.',
      keyPrefix: 'remove_member',
      confirmLabel: 'Remove',
    );
    if (!confirmed) return;
    final error = await _controller.removeMember(id);
    if (error == null || !mounted) return;
    showMessage(context, Errors.message(error, 'remove them'));
  }

  Future<void> _deleteChannel() async {
    final channel = _controller.selectedChannel;
    if (channel == null) return;
    _controller.clearSaveError();
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => ListenableBuilder(
        listenable: _controller,
        builder: (dialogContext, _) => QuarkDeleteChannelDialog(
          channelName: channel.name,
          isSubmitting: _controller.isSaving,
          error: _saveError('delete the channel'),
          onConfirm: () async {
            final deleted = await _controller.deleteChannel();
            if (deleted && dialogContext.mounted) {
              Navigator.of(dialogContext).pop();
            }
          },
          onCancel: () => Navigator.of(dialogContext).pop(),
        ),
      ),
    );
  }

  Future<void> _leaveChannel() async {
    final channel = _controller.selectedChannel;
    if (channel == null) return;
    final confirmed = await confirmDestructive(
      context,
      title: 'Leave ${_controller.titleOf(channel)}?',
      body:
          "You'll stop seeing its messages. To come back, someone who "
          'manages its members has to add you again.',
      keyPrefix: 'leave_channel',
      confirmLabel: 'Leave',
    );
    if (!confirmed || await _controller.leaveChannel() || !mounted) {
      return;
    }
    showMessage(
      context,
      Errors.message(_controller.saveError, 'leave the channel'),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([
        _controller,
        _alerts,
        _emoji,
        _reminders,
        _channelPane,
        _memberPane,
        _branchPane,
        AppSettings.instance.apps,
      ]),
      builder: (context, _) {
        final c = _controller;
        final channel = c.selectedChannel;
        final onAddEmoji = _emoji.isSupported ? _addEmoji : null;
        final onRemoveEmoji = c.isAdmin ? _removeEmoji : null;
        final settings = AppSettings.instance;
        final canSaveToFiles = settings.hasApp(AppId.files);
        final hostIndex = settings.activeIndex;
        final serverName = hostIndex >= 0 && hostIndex < settings.hosts.length
            ? settings.hosts[hostIndex].name
            : 'Quark';
        final messagesError = channel == null
            ? c.channelsError
            : c.messagesError;
        final encryption = c.encryptionStatus;
        final saved = c.searchResults;
        final matches = saved?.length ?? c.searchMatchCount;
        final openId = _windowFocused && !isCovered && channel != null
            ? '${channel.id}'
            : null;
        final shownChannels = _channelsWithoutOwnBadge(c.channelItems, openId);
        // A reply being edited is in the side conversation's composer.
        final editing = c.isEditingInBranch ? null : c.editingMessageId;
        final editingWaiting = c.isEditingOutboxInBranch
            ? null
            : c.editingOutboxId;
        final isEditingAny = editing != null || editingWaiting != null;
        final replying = c.replyingTo;
        final branchSuggestion = c.branchSuggestion;
        final canAttach = _canAttach;
        // A picked file waits in the composer for send (#5198). Like attach,
        // it sits out an edit or a reply and comes back after.
        final staged = canAttach && channel != null
            ? c.stagedAttachmentItem(channel.id)
            : null;
        final stagedBytes = canAttach && channel != null
            ? c.stagedAttachmentFor(channel.id)?.bytes
            : null;
        // A phone's bar has no room for the create chips: a + button over
        // the channel list offers them instead (#4232).
        final phone = QuarkAppBar.isCompact(context);
        return QuarkPageScaffold(
          title: 'Chat',
          icon: QuarkIcons.forum_outlined,
          floatingActionButton: phone && !c.isLocked && widget.channelId == null
              ? QuarkCreateFab(
                  key: const ValueKey('chat_create_fab'),
                  tooltip: 'Start a conversation',
                  visible: true,
                  onPressed: () => ChatCreateSheet.show(
                    context,
                    onNewChannel: _createChannel,
                    onMessageSomeone: _messageSomeone,
                  ),
                )
              : null,
          actions: [
            QuarkBarIconButton(
              key: const ValueKey('chat_saved'),
              icon: QuarkIcons.saved_message,
              tooltip: 'Saved messages',
              onPressed: c.isLocked ? null : _openSavedList,
            ),
            if (!phone) ...[
              QuarkBarChip(
                key: const ValueKey('chat_message_someone'),
                icon: QuarkIcons.person_add_outlined,
                label: 'Message someone',
                tooltip: 'Message one person, or a few',
                onPressed: c.isLocked ? null : _messageSomeone,
              ),
              QuarkBarChip(
                key: const ValueKey('chat_new_channel'),
                icon: QuarkIcons.add,
                label: 'New channel',
                tooltip: 'Create a channel, private or for everyone',
                onPressed: c.isLocked ? null : _createChannel,
              ),
            ],
          ],
          onRefresh: manualRefresh,
          isRefreshing: isRefreshing,
          drawer: const AppDrawer(activeSection: QuarkDrawerSection.chat),
          body: c.isLocked
              ? SessionReauthPrompt(
                  onUnlock: c.unlock,
                  onSignOut: widget.controller == null
                      ? AuthService.logout
                      : null,
                  isBusy: c.isUnlocking,
                  error: c.unlockError == null
                      ? null
                      : Errors.message(c.unlockError, 'unlock your messages'),
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (c.needsRecoveryPhraseWrap)
                      RecoveryPhraseWrapBanner(onAdd: _addRecoveryPhrase),
                    if (_reminders.dueReminders case [
                      final firstDue,
                      ...final moreDue,
                    ])
                      ChatDueReminderBanner(
                        channelLabel:
                            c.channels.any((ch) => ch.id == firstDue.channelId)
                            ? c.channelNameOf(firstDue.channelId)
                            : null,
                        extraDueCount: moreDue.length,
                        onOpenMessage: () =>
                            unawaited(_openDueReminder(firstDue)),
                        onDismiss: () =>
                            unawaited(_reminders.dismiss(firstDue.id)),
                      ),
                    if (c.offlineBannerMessage case final offlineMessage?)
                      ChatOutboxOfflineBanner(
                        message: offlineMessage,
                        detail: c.offlineBannerDetail,
                        pendingLabel: c.offlineBannerPendingLabel,
                        isOffline: c.isOffline || c.isShowingSavedMessages,
                        isBusy: c.isCheckingConnection,
                        onTryAgain: c.isOffline || c.isShowingSavedMessages
                            ? c.tryReconnect
                            : null,
                      ),
                    Expanded(
                      child: QuarkChatLayout(
                        header: channel == null
                            ? null
                            : ListenableBuilder(
                                listenable: _rooms,
                                builder: (context, _) {
                                  final hasRoom = ChatRoomButton.isFor(
                                    _rooms,
                                    channel,
                                  );
                                  final roomNotice = hasRoom
                                      ? _rooms.unavailableReason
                                      : null;
                                  return ChatChannelHeader(
                                    roomNotice: roomNotice,
                                    roomButton: hasRoom && roomNotice == null
                                        ? ChatRoomButton(
                                            rooms: _rooms,
                                            channel: channel,
                                            isWaitingForKey: c.isWaitingForKey,
                                            onJoin: () =>
                                                unawaited(_joinRoom(channel)),
                                          )
                                        : null,
                                    roomPeople: hasRoom
                                        ? _rooms.personItems(channel.id)
                                        : const [],
                                    roomAvatarBuilder: _roomAvatar,
                                    onRoomPeople: () => unawaited(
                                      showChatRoomPeopleSheet(
                                        context,
                                        rooms: _rooms,
                                        channelId: channel.id,
                                        canRemove: channel.permissions.contains(
                                          ChatPermission.sendMessages,
                                        ),
                                      ),
                                    ),
                                    name: channel.isDirect
                                        ? c.directNameOf(channel)
                                        : channel.name,
                                    isDirect: channel.isDirect,
                                    topic: channel.topic,
                                    isPrivate: channel.isPrivate,
                                    isAnonymous: channel.anonymous,
                                    memberCount: channel.isDirect
                                        ? null
                                        : c.memberCount,
                                    pinCount: c.pins.count,
                                    onPins: c.canSearch
                                        ? _openPinnedList
                                        : null,
                                    resourceCount: c.resources.count,
                                    onResources:
                                        c.canSearch && !channel.isDirect
                                        ? _openResourcesList
                                        : null,
                                    noticeCount: c.systemNotices.count,
                                    onNotices:
                                        c.canSearch &&
                                            !channel.isDirect &&
                                            !channel.anonymous
                                        ? _openSystemNotices
                                        : null,
                                    onBranches: _openBranchList,
                                    onSearch: c.canSearch
                                        ? c.toggleSearch
                                        : null,
                                    retentionDays: channel.retentionDays,
                                    onEdit: c.canManageSelected
                                        ? _editChannel
                                        : null,
                                    onRetention: c.canSetRetention
                                        ? _setRetention
                                        : null,
                                    onMembers: c.canManageMembers
                                        ? _openMembers
                                        : null,
                                    onMemberList:
                                        QuarkSplitView.isCollapsed(context)
                                        ? c.toggleMemberList
                                        : null,
                                    onAddPeople: channel.isDirect
                                        ? _addPeople
                                        : null,
                                    alertLevel: _alerts.levelOf(channel.id),
                                    onAlertLevel:
                                        _alerts.hasLoaded && channel.isMember
                                        ? (level) =>
                                              _setAlertLevel(channel.id, level)
                                        : null,
                                    onDelete:
                                        c.canManageSelected &&
                                            !channel.isDefault
                                        ? _deleteChannel
                                        : null,
                                    onLeave: c.canLeaveSelected
                                        ? _leaveChannel
                                        : null,
                                  );
                                },
                              ),
                        channelList: ListenableBuilder(
                          listenable: _rooms,
                          builder: (context, _) => QuarkChannelList(
                            avatarBuilder: _roomAvatar,
                            householdEmoji: _emoji.emoji,
                            serverName: serverName,
                            channels: _withRooms(shownChannels),
                            areas: _areasForList(c.areaItems, shownChannels),
                            canManageAreas: c.canManageAreas,
                            onToggleAreaCollapsed: c.toggleAreaCollapsed,
                            onManageAreas: c.canManageAreas
                                ? _manageAreas
                                : null,
                            onManageHouseholdChat: c.isAdmin
                                ? _manageHouseholdChat
                                : null,
                            directMessages: _withRooms(
                              _channelsWithoutOwnBadge(
                                c.directMessageItems,
                                openId,
                              ),
                            ),
                            otherChannels: _channelsWithoutOwnBadge(
                              c.otherChannelItems,
                              openId,
                            ),
                            selectedChannelId: channel == null
                                ? null
                                : '${channel.id}',
                            isLoading:
                                c.isLoadingChannels && c.channels.isEmpty,
                            error: c.channelsError == null
                                ? null
                                : Errors.message(
                                    c.channelsError,
                                    'load the channels',
                                  ),
                            onSelect: _openChannel,
                          ),
                        ),
                        messages: ChatRoomPictures(
                          rooms: _rooms,
                          channelId: channel?.id,
                          isCovered: isCovered,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              if (!c.isSearching)
                                if (c.systemNotices.bannerItem
                                    case final latestNotice?)
                                  ChatSystemNoticeBanner(
                                    notice: latestNotice,
                                    onOpen: () =>
                                        unawaited(_openSystemNotices()),
                                    onDismiss: c.systemNotices.dismissBanner,
                                  ),
                              if (c.isSearching)
                                ChatSearchBar(
                                  matchCount: matches,
                                  searchesSaved: c.searchesSaved,
                                  hasOlder: c.searchesSaved
                                      ? c.canSaveOlderMessages
                                      : c.hasOlderMessages,
                                  isLoadingOlder: c.searchesSaved
                                      ? c.isReadingHistory
                                      : c.isLoadingMessages,
                                  isChecking: c.isReadingHistory,
                                  error: c.saveOlderError == null
                                      ? null
                                      : Errors.message(
                                          c.saveOlderError,
                                          'save the older messages',
                                        ),
                                  onChanged: c.search,
                                  onLoadOlder: c.searchesSaved
                                      ? c.saveOlderMessages
                                      : c.loadOlder,
                                  onClose: c.toggleSearch,
                                ),
                              Expanded(
                                child: c.isChannelMissing
                                    ? ChatChannelNotFound(
                                        onOpenGeneral: () => _openChannel(
                                          ChatController.defaultChannelSlug,
                                        ),
                                      )
                                    : matches == 0
                                    ? EmptyStateWidget(
                                        icon: QuarkIcons.search,
                                        headline: c.searchesSaved
                                            ? 'No saved message matches'
                                            : 'No loaded message matches',
                                        subtext:
                                            'Only the messages '
                                            '${c.searchesSaved ? 'saved' : 'loaded'} '
                                            'on this device are searched.',
                                      )
                                    : saved != null
                                    ? ChatSearchResults(
                                        results: saved,
                                        householdEmoji: _emoji.emoji,
                                        nameOf: c.nameOf,
                                        shownText: c.nicknamed,
                                        onOpen: c.openSearchResult,
                                      )
                                    : QuarkMessageList(
                                        key: ValueKey(
                                          'chat_messages_${channel?.id ?? 'none'}',
                                        ),
                                        messages: c.messageItems,
                                        householdEmoji: _emoji.emoji,
                                        pickMoreEmoji: _pickReaction,
                                        isLoading:
                                            c.isLoadingMessages ||
                                            (channel == null &&
                                                c.isLoadingChannels),
                                        error: messagesError == null
                                            ? null
                                            : Errors.message(
                                                messagesError,
                                                'load the channel',
                                              ),
                                        // While searching, the search bar offers
                                        // older messages instead.
                                        hasMore:
                                            matches == null &&
                                            c.hasOlderMessages,
                                        onLoadOlder: c.loadOlder,
                                        onAtBottomChanged: c.setAtBottom,
                                        permissions: channel == null
                                            ? null
                                            : c.selectedPermissions,
                                        currentUserId: c.currentUserKey,
                                        mentionNames: c.mentionNames,
                                        mentionLabels: c.mentionLabels,
                                        mentionEveryoneAuthorIds:
                                            c.mentionEveryoneAuthorIds,
                                        currentUserName: c.currentUserName,
                                        onCopy: _copyMessage,
                                        onReply: c.startReply,
                                        onForward: _forwardMessage,
                                        onToggleSaved: _toggleSaved,
                                        onTogglePinned: _togglePinned,
                                        onRemind: (id) =>
                                            unawaited(_toggleReminder(id)),
                                        jumpToId: c.channelJumpId,
                                        onJumped: c.clearJump,
                                        onOpenBranch: _openBranch,
                                        onEdit: c.startEdit,
                                        onDelete: _deleteMessage,
                                        onReact: _react,
                                        onAnswerPoll: _answerPoll,
                                        onClosePoll: _closePoll,
                                        onExportPoll: _exportPoll,
                                        onOpenPlan:
                                            AppSettings.instance.hasApp(
                                              AppId.calendar,
                                            )
                                            ? _openPlan
                                            : null,
                                        onEncryptionHelp: _explainEncryption,
                                        onOpenLink: _openLink,
                                        onCopyCode: _copyCode,
                                        onOpenAttachment: (_, item) =>
                                            unawaited(_openAttachment(item)),
                                        onPlayAttachment: (_, item) =>
                                            unawaited(_playAttachment(item)),
                                        onSaveAttachmentsToDevice: (_, items) =>
                                            unawaited(
                                              _saveAttachmentsToDevice(items),
                                            ),
                                        onSaveAttachmentsToFiles: canSaveToFiles
                                            ? (_, items) => unawaited(
                                                _saveAttachmentsToFiles(items),
                                              )
                                            : null,
                                        thumbnailBuilder: _attachmentPicture,
                                        voiceBuilder: _voiceMessage,
                                        roomButtonBuilder:
                                            channel != null &&
                                                ChatInVoiceJoinButton.isFor(
                                                  _rooms,
                                                  channel,
                                                )
                                            ? (_, id) => ChatInVoiceJoinButton(
                                                rooms: _rooms,
                                                channel: channel,
                                                isWaitingForKey:
                                                    c.isWaitingForKey,
                                                messageId: id,
                                                onJoin: () => unawaited(
                                                  _joinRoom(channel),
                                                ),
                                              )
                                            : null,
                                        onSaveVoicesFrom: _pickVoicesFrom,
                                        avatarBuilder: _messageAvatar,
                                      ),
                              ),
                              if (c.keyMismatches.isNotEmpty)
                                QuarkIdentityWarningBanner(
                                  memberNames: [
                                    for (final m in c.keyMismatches) m.name,
                                  ],
                                  onReview: () => _verifyMember(
                                    '${c.keyMismatches.first.userId}',
                                  ),
                                ),
                              if (encryption != null)
                                QuarkEncryptionNotice(
                                  status: encryption,
                                  isChecking: c.isCheckingKey,
                                  isRegenerating: c.isRegeneratingKey,
                                  onCheckAgain: c.checkKey,
                                  onRegenerate: c.canRegenerateKey
                                      ? () => _regenerateKey()
                                      : null,
                                  onLearnMore: _explainEncryption,
                                ),
                              for (final item in c.outboundItems)
                                ChatOutboxRow(
                                  householdEmoji: _emoji.emoji,
                                  item: item,
                                  onSendNow: item.canSendNow
                                      ? () => unawaited(
                                          c.sendScheduledOutboxNow(item.id),
                                        )
                                      : null,
                                  onRetry: item.canRetry
                                      ? () => unawaited(c.retry(item.id))
                                      : null,
                                  onEdit: item.canEdit
                                      ? () => c.startEditWaiting(item.id)
                                      : null,
                                  onCopyToDraft: item.canCopyToDraft
                                      ? () => unawaited(
                                          _copyOutboxToDraft(item.id),
                                        )
                                      : null,
                                  onCancel: c.canCancelOutbox(item.id)
                                      ? () => unawaited(c.cancelOutbox(item.id))
                                      : null,
                                  onDiscard: () => c.discard(item.id),
                                ),
                              QuarkTypingIndicator(names: c.typingNames),
                              ListenableBuilder(
                                listenable: _voiceRange,
                                builder: (context, _) => !_voiceRange.isOpen
                                    ? const SizedBox.shrink()
                                    : QuarkVoiceRangeBar(
                                        count: _voiceRange.range.length,
                                        duration: _voiceRange.duration,
                                        isSaving: _voiceRange.isSaving,
                                        progress: _voiceRange.progress,
                                        onSaveToDevice: () => unawaited(
                                          _saveVoices(
                                            () => _voiceRange.saveToDevice(
                                              c.filePlaintextOpener,
                                            ),
                                          ),
                                        ),
                                        onSaveToFiles: canSaveToFiles
                                            ? () => unawaited(
                                                _saveVoicesToFiles(),
                                              )
                                            : null,
                                        onCancel: !_voiceRange.isSaving
                                            ? _voiceRange.close
                                            : _voiceRange.canCancel
                                            ? _voiceRange.cancel
                                            : null,
                                      ),
                              ),
                              if (branchSuggestion != null)
                                QuarkBranchSuggestionBar(
                                  householdEmoji: _emoji.emoji,
                                  suggestion: branchSuggestion,
                                  onAccept: _acceptBranchSuggestion,
                                  onDismiss: () => c.dismissBranchSuggestion(
                                    branchSuggestion.rootMessageId,
                                  ),
                                ),
                              if (editing != null)
                                QuarkComposerContextBar(
                                  householdEmoji: _emoji.emoji,
                                  icon: QuarkIcons.edit_outlined,
                                  title: 'Editing message',
                                  text: c.nicknamed(c.editingText),
                                  cancelTooltip: 'Stop editing',
                                  onCancel: c.cancelEdit,
                                ),
                              if (editingWaiting != null)
                                QuarkComposerContextBar(
                                  householdEmoji: _emoji.emoji,
                                  icon: QuarkIcons.edit_outlined,
                                  title: 'Editing waiting message',
                                  text: c.nicknamed(c.editingOutboxText),
                                  cancelTooltip: 'Stop editing',
                                  onCancel: c.cancelEditWaiting,
                                ),
                              if (replying != null)
                                QuarkComposerContextBar(
                                  householdEmoji: _emoji.emoji,
                                  icon: QuarkIcons.reply,
                                  title: replying.authorName == null
                                      ? 'Replying'
                                      : 'Replying to ${replying.authorName}',
                                  text: replying.text,
                                  cancelTooltip: 'Stop replying',
                                  onCancel: c.cancelReply,
                                ),
                              // Chrome pinned to the bottom edge keeps clear of the
                              // rounded display corners and the home indicator
                              // (#2788).
                              QuarkEdgeInset(
                                child: ListenableBuilder(
                                  listenable: _recorder,
                                  builder: (context, _) => QuarkMessageComposer(
                                    // A new state per channel. The text is that
                                    // channel's draft, kept for this app session.
                                    // While editing, the field holds the
                                    // message, not the draft, which waits.
                                    key: ValueKey(
                                      'chat_composer_${channel?.id}_'
                                      '${editing ?? editingWaiting ?? ''}'
                                      '_$_composerEpoch',
                                    ),
                                    initialText: editing != null
                                        ? c.editingText
                                        : editingWaiting != null
                                        ? c.editingOutboxText
                                        : channel == null
                                        ? ''
                                        : c.draftFor(channel.id),
                                    onChanged: channel == null || isEditingAny
                                        ? null
                                        : (text) => c.composerChanged(
                                            channel.id,
                                            text,
                                          ),
                                    hintText: editingWaiting != null
                                        ? 'Edit waiting message'
                                        : editing != null
                                        ? 'Edit message'
                                        : channel == null
                                        ? 'Message'
                                        : 'Message ${c.titleOf(channel)}',
                                    // Editing is authorship, not send_messages
                                    // (#2426): a read-only author still edits.
                                    permissions: channel == null
                                        ? null
                                        : isEditingAny
                                        ? {
                                            ...c.selectedPermissions,
                                            ChatPermission.sendMessages,
                                          }
                                        : c.selectedPermissions,
                                    isWaitingForKey: c.isWaitingForKey,
                                    disabledReason: c.composerDisabledReason,
                                    maxLength: ChatConfig.maxMessageLength,
                                    mentionNames: c.mentionNames,
                                    mentionLabels: c.mentionLabels,
                                    householdEmoji: _emoji.emoji,
                                    onAddEmoji: onAddEmoji,
                                    onRemoveEmoji: onRemoveEmoji,
                                    onSend: editing != null
                                        ? _submitEdit
                                        : editingWaiting != null
                                        ? _submitEditWaiting
                                        : staged != null
                                        ? _sendStaged
                                        : _sendMessage,
                                    onNewPoll: c.canPostPoll
                                        ? () => showChatPollEditor(
                                            context,
                                            chat: c,
                                          )
                                        : null,
                                    onPlanEvent: c.canPlanEvent
                                        ? () => showChatPlanEditor(
                                            context,
                                            chat: c,
                                          )
                                        : null,
                                    onScheduleSend:
                                        channel == null || isEditingAny
                                        ? null
                                        : (text) => _scheduleMessage(
                                            text,
                                            hasStaged: staged != null,
                                          ),
                                    attachment: staged,
                                    isSendingAttachment:
                                        channel != null &&
                                        c.isSendingAttachment(channel.id),
                                    attachmentThumbnailBuilder: (context, item) =>
                                        item.kind == ChatAttachmentKind.image &&
                                            stagedBytes != null
                                        ? Image.memory(
                                            stagedBytes,
                                            fit: BoxFit.cover,
                                            // Decoded at the size drawn,
                                            // not the photo's own.
                                            cacheHeight:
                                                (ChatAttachmentTile
                                                            .previewHeight *
                                                        MediaQuery.devicePixelRatioOf(
                                                          context,
                                                        ))
                                                    .round(),
                                            // A photo this platform can't
                                            // decode, such as HEIC on the
                                            // web, shows the glyph.
                                            errorBuilder: (_, _, _) =>
                                                const Center(
                                                  child: Icon(
                                                    QuarkIcons.image_outlined,
                                                  ),
                                                ),
                                          )
                                        : null,
                                    onRemoveAttachment: channel == null
                                        ? null
                                        : () => c.clearStagedAttachment(
                                            channel.id,
                                          ),
                                    // The sender's device makes the preview
                                    // (#4637); an edit keeps or drops the one the
                                    // message has, and makes none.
                                    onLinkChanged:
                                        channel == null || isEditingAny
                                        ? null
                                        : c.composerLinkChanged,
                                    linkPreview: isEditingAny
                                        ? null
                                        : c.composerLinkPreview,
                                    onRemoveLinkPreview:
                                        c.removeComposerLinkPreview,
                                    // A sticker is a post of its own (#4410),
                                    // never an edit.
                                    onSendSticker:
                                        channel == null || isEditingAny
                                        ? null
                                        : c.sendSticker,
                                    // An edit is not a post (#4434).
                                    slowModeUntil: isEditingAny
                                        ? null
                                        : c.slowModeUntil,
                                    onAttach: !canAttach
                                        ? null
                                        : () => unawaited(_attachFile()),
                                    onAttachMedia:
                                        !canAttach || !_offersMediaPicker
                                        ? null
                                        : () => unawaited(
                                            _attachFile(type: FileType.media),
                                          ),
                                    recording: channel == null
                                        ? null
                                        : _recorder.itemFor(channel.id),
                                    onStartRecording:
                                        channel == null ||
                                            !canAttach ||
                                            !_recorder.isSupported
                                        ? null
                                        : () => _startRecording(channel.id),
                                    onSendRecording: () =>
                                        unawaited(_sendRecording()),
                                    onDiscardRecording: () =>
                                        unawaited(_recorder.discard()),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                        memberList: QuarkMemberList(
                          members: c.memberItems,
                          permissions: c.managingPermissions,
                          onAddMembers: _openMembers,
                          onRemove: _removeMember,
                          onMessage: c.isLocked || !c.canMessageMembers
                              ? null
                              : _messageMember,
                          onEditAlias: c.canEditAliases ? _editAlias : null,
                          onEditNickname: c.canEditNickname
                              ? () => showChatNicknameDialog(
                                  context,
                                  c.nicknameSource,
                                )
                              : null,
                          onEditLabel: c.canEditLabel ? _editLabel : null,
                          onClearLabel: c.canClearLabels ? _clearLabel : null,
                          onClearNickname: c.canClearNicknames
                              ? _clearNickname
                              : null,
                          onVerifyMember: c.canVerifyMembers
                              ? _verifyMember
                              : null,
                          selfId: c.currentUserKey,
                          expandedIds: c.expandedGroupIds,
                          onToggleExpanded: c.toggleGroup,
                          isLoading: c.isLoadingMembers && c.members.isEmpty,
                          error: c.membersError == null
                              ? null
                              : Errors.message(
                                  c.membersError,
                                  'load the members',
                                ),
                          avatarBuilder: (context, userId) {
                            final id = int.tryParse(userId) ?? 0;
                            return UserAvatar(
                              userId: id,
                              name: c.nameOf(id),
                              version: c.avatarVersionOf(id),
                              size: QuarkMemberList.avatarSize,
                            );
                          },
                        ),
                        branch: !c.isBranchOpen
                            ? null
                            : ChatBranchPane(
                                chat: c,
                                onClose: _closeBranch,
                                onCopy: _copyMessage,
                                onForward: _forwardMessage,
                                onToggleSaved: _toggleSaved,
                                onTogglePinned: _togglePinned,
                                onRemind: (id) => unawaited(
                                  _toggleReminder(
                                    id,
                                    rootId: int.tryParse(c.branchId ?? ''),
                                  ),
                                ),
                                onDelete: _deleteMessage,
                                onReact: _react,
                                onSubmitEdit: _submitEdit,
                                onSubmitEditWaiting: _submitEditWaiting,
                                onOpenLink: _openLink,
                                onCopyCode: _copyCode,
                                avatarBuilder: _messageAvatar,
                                householdEmoji: _emoji.emoji,
                                pickMoreEmoji: _pickReaction,
                                onAddEmoji: onAddEmoji,
                                onRemoveEmoji: onRemoveEmoji,
                                composerEpoch: _composerEpoch,
                              ),
                        branchTitle: QuarkBranchPanel.titleFor(c.branchParent),
                        onCloseBranch: _closeBranch,
                        branchPaneWidth: _branchPane.width,
                        onBranchPaneWidthChanged: _branchPane.setWidth,
                        isChannelOpen: widget.channelId != null,
                        onCloseChannel: () => context.go(AppRoutes.chat),
                        isMemberListOpen: c.isMemberListOpen,
                        showsMemberButton: channel == null,
                        onToggleMemberList: c.toggleMemberList,
                        channelPaneWidth: _channelPane.width,
                        isChannelPaneCollapsed: _channelPane.isCollapsed,
                        onChannelPaneWidthChanged: _channelPane.setWidth,
                        onChannelPaneCollapsedChanged:
                            _channelPane.setCollapsed,
                        memberPaneWidth: _memberPane.width,
                        isMemberPaneCollapsed: _memberPane.isCollapsed,
                        onMemberPaneWidthChanged: _memberPane.setWidth,
                        onMemberPaneCollapsedChanged: _memberPane.setCollapsed,
                      ),
                    ),
                  ],
                ),
        );
      },
    );
  }
}

/// A media type for [name], enough for the receiver to draw the tile.
///
/// Known image and video extensions keep a specific type. Anything else
/// follows [fileKindForName], so a photo the table knows is still an image.
String _chatFileMime(String name) {
  return switch (fileExtension(name)) {
    '.jpg' || '.jpeg' => 'image/jpeg',
    '.png' => 'image/png',
    '.gif' => 'image/gif',
    '.webp' => 'image/webp',
    '.heic' || '.heif' => 'image/heic',
    '.mp4' || '.m4v' => 'video/mp4',
    '.mov' => 'video/quicktime',
    '.webm' => 'video/webm',
    '.pdf' => 'application/pdf',
    '.txt' => 'text/plain',
    _ => switch (fileKindForName(name)) {
      FileKind.image => 'image/jpeg',
      FileKind.video => 'video/mp4',
      _ => 'application/octet-stream',
    },
  };
}
