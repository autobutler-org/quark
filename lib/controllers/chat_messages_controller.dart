import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:quark/controllers/chat_channel_keys_controller.dart';
import 'package:quark/controllers/chat_keys_controller.dart';
import 'package:quark/controllers/chat_read_cache_controller.dart';
import 'package:quark/controllers/chat_plans_controller.dart';
import 'package:quark/models/chat_cached_window.dart';
import 'package:quark/models/chat_channel.dart';
import 'package:quark/models/chat_channel_keys.dart';
import 'package:quark/models/chat_link_preview.dart';
import 'package:quark/models/chat_message.dart';
import 'package:quark/models/chat_plan.dart';
import 'package:quark/models/chat_poll.dart';
import 'package:quark/services/chat_attachment_download.dart';
import 'package:quark/services/chat_attachment_message.dart';
import 'package:quark/services/chat_attachment_save.dart';
import 'package:quark/services/chat_video_thumbnail.dart';
import 'package:quark/services/chat_channel_keys_service.dart';
import 'package:quark/services/chat_crypto.dart';
import 'package:quark/services/chat_messages_service.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/utils/chat_config.dart';
import 'package:quark/utils/connection_error.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/picture_size.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:sodium/sodium_sumo.dart';

/// Writes a decrypted attachment through the platform save.
typedef SaveChatAttachmentFn =
    Future<String?> Function({
      required Stream<List<int>> plaintext,
      required String fileName,
    });

/// Uploads a decrypted attachment into a Quark folder under its file name.
typedef UploadChatAttachmentFn =
    Future<void> Function({
      required Stream<List<int>> plaintext,
      required String folder,
      required String fileName,
    });

/// One open channel's timeline (#2418): its messages, decrypted in memory,
/// merged with its membership and key events.
///
/// - [open] loads the newest page and the channel's events, and follows the
///   events socket: `chat_message_created` and `chat_message_deleted` for
///   messages, `chat_channel_changed` for events (a new one, or one its actor
///   just signed). A `chat_message_created` carrying a `rootId` is a side
///   conversation's reply (#4345) and stays out of the channel's timeline.
/// - The socket drops events when a client falls behind and has no replay.
///   [open] fetches `?after=` the newest id held, and [catchUp], on every
///   reconnect and refresh, reads the newest
///   `ChatConfig.readCacheMessagesPerChannel` messages held again, so
///   reactions and deletions it missed land too. Older ones held are dropped
///   and load again on scrolling back, and a gap of more new messages than
///   that starts the window over at the newest page (#5430).
/// - On native the channel's window is kept on the device, as the Quark
///   served it, through [ChatReadCacheController] (#5430). When [open] can't
///   reach the Quark it shows that window and sets [isFromCache]; the next
///   [open] or [catchUp] that gets through brings it up to date. A side
///   conversation is not kept.
/// - [send] encrypts under the channel's current key version, binding the
///   channel id and version as additional data, and posts. [edit] encrypts
///   new text for one of this account's messages afresh and replaces it
///   (#2426), keeping its files, and `chat_message_edited` brings everyone
///   else's edits. [delete] tombstones.
/// - [toggleReaction] adds or takes back this account's reaction (#2426),
///   encrypted like a message and bound to the message and account too, and
///   `chat_reaction_changed` keeps everyone's reactions current. A
///   tombstone has none.
/// - Each message carries the summary of its side conversation, if it has
///   one (#4346), and `chat_branch_changed` replaces a loaded message's as a
///   reply is posted or deleted, whether or not that conversation is open.
///   Its unread count is this account's (#4349): a reply someone else posts
///   raises it, one this account posts involves it, and a branch's
///   `chat_read_marker_changed` sets it.
/// - [sendPoll] posts a poll (#3894): its question in the encrypted text,
///   its settings beside it for the Quark to enforce. [answerPoll] encrypts
///   this account's answer, padded so every answer is one size, and
///   [closePoll] closes one of this account's own. `chat_poll_answer_changed`
///   keeps a poll that names respondents current. An anonymous poll sends
///   `chat_poll_answers_changed` with no answer, and the answers are read
///   again. `chat_poll_closed` closes it here, and [pollItemFor] tallies one
///   on this device.
/// - [sendPlan] posts the poll that asks who is coming to a calendar event
///   (#5639).
/// - A message under a key version this account has no grant of yet is
///   [ChatMessageState.waiting], and opens by itself once the grant lands
///   (the keys controller notifies).
/// - [toggleSaved] puts a message on this account's own saved list or
///   takes it off (#3562). [isSaved] reads what the pages said, and
///   `chat_saved_changed`, which only this account's sessions hear, keeps
///   it current; a message deleted for everyone is on no list.
/// - [notifyTyping] tells the channel this account is typing, at most every
///   `ChatConfig.typingInterval`, and `chat_typing` fills [typingUserIds]
///   with the others who are (#2426). Each lapses after
///   `ChatConfig.typingTimeout` without another, at once when their message
///   arrives, and all of them when chat locks. None of it is kept.
/// - [entries] is the merged timeline, oldest first.
/// - In an anonymous channel (#2949) "this account" is its pseudonym, the
///   keys controller's `selfIdIn`: what its reactions and named answers are
///   bound to, and what marks a message, reaction or answer as its own.
/// - With a [rootId], the controller is that message's side conversation
///   (#4348) rather than the channel: it pages
///   `GET /chat/messages/:id/replies`, posts and seals each reply with the
///   root, follows only the live replies that name it, and has no system
///   lines. [open] reads the root itself first, through the channel's own
///   list, and sets [isRootMissing] when it isn't a channel message there.
///
/// Plaintext stays in memory, and [dispose] drops it, except when an
/// attachment is saved. That writes the file to a temporary file and deletes
/// it afterward. Saving into Quark files uploads that plaintext through the
/// files upload; the Quark does not decrypt it. The chat page makes one per
/// open channel and disposes it on leaving.
class ChatMessagesController extends ChangeNotifier with SafeNotifier {
  /// Builds a controller for [channelId]. Every collaborator has a real
  /// default; tests pass fakes.
  ChatMessagesController({
    required this.channelId,
    this.rootId,
    ChatChannelKeysController? keys,
    ChatCrypto? Function()? crypto,
    Future<List<ChatMessage>> Function(
      int channelId, {
      int? before,
      int? after,
      int? limit,
    })?
    fetchMessages,
    Future<List<ChatMessage>> Function(
      int rootId, {
      int? before,
      int? after,
      int? limit,
    })?
    fetchReplies,
    Future<({List<ChatMessage> messages, int? nextBefore})> Function(
      int channelId, {
      int? before,
    })?
    fetchBranches,
    Future<ChatMessage> Function(
      int channelId,
      int keyVersion,
      Uint8List ciphertext, {
      String? clientMessageId,
      List<String>? attachmentIds,
      ChatPoll? poll,
      int? rootId,
    })?
    postMessage,
    Future<ChatMessage> Function(
      int messageId,
      int keyVersion,
      Uint8List ciphertext,
    )?
    editMessage,
    Future<ChatMessage> Function(int messageId)? deleteMessage,
    Future<void> Function(int messageId, {required bool saved})? setSaved,
    Future<void> Function(int channelId)? sendTyping,
    Future<ChatReaction> Function(
      int messageId,
      int keyVersion,
      Uint8List ciphertext,
    )?
    addReaction,
    Future<void> Function(int reactionId)? deleteReaction,
    Future<ChatPollResponse> Function(
      int messageId,
      int keyVersion,
      Uint8List ciphertext,
    )?
    answerPoll,
    Future<List<ChatPollResponse>> Function(int messageId)? fetchPollAnswers,
    Future<ChatPoll> Function(int messageId)? closePoll,
    Future<int> Function(int channelId, String id, Object body)? putAttachment,
    Future<Stream<List<int>>> Function(
      int channelId,
      String id, {
      StreamSink<List<int>>? sink,
    })?
    getAttachment,
    int? Function()? currentUserId,
    Future<List<ChatChannelEvent>> Function(int channelId, {int after})?
    fetchEvents,
    Stream<FileEvent>? events,
    Stream<void>? reconnects,
    SaveChatAttachmentFn? saveAttachmentFile,
    UploadChatAttachmentFn? uploadAttachmentFile,
    Future<Uint8List?> Function(String name, Uint8List bytes)?
    renderVideoThumbnail,
    ChatReadCacheController? readCache,
  }) : _keys = keys ?? ChatChannelKeysController.instance,
       _cache = readCache ?? ChatReadCacheController.instance,
       _crypto = crypto ?? (() => ChatKeysController.instance.crypto),
       _fetchMessages = fetchMessages ?? ChatMessagesService.fetchMessages,
       _fetchReplies = fetchReplies ?? ChatMessagesService.fetchReplies,
       _fetchBranches = fetchBranches ?? ChatMessagesService.fetchBranches,
       _postMessage = postMessage ?? ChatMessagesService.postMessage,
       _editMessage = editMessage ?? ChatMessagesService.editMessage,
       _deleteMessage = deleteMessage ?? ChatMessagesService.deleteMessage,
       _setSaved = setSaved ?? ChatMessagesService.setSaved,
       _sendTyping = sendTyping ?? ChatMessagesService.sendTyping,
       _addReaction = addReaction ?? ChatMessagesService.addReaction,
       _deleteReaction = deleteReaction ?? ChatMessagesService.deleteReaction,
       _answerPoll = answerPoll ?? ChatMessagesService.answerPoll,
       _fetchPollAnswers =
           fetchPollAnswers ?? ChatMessagesService.fetchPollAnswers,
       _closePoll = closePoll ?? ChatMessagesService.closePoll,
       _putAttachment = putAttachment ?? ChatMessagesService.putAttachment,
       _getAttachment = getAttachment ?? ChatMessagesService.getAttachment,
       _currentUserId =
           currentUserId ??
           (() => (keys ?? ChatChannelKeysController.instance).selfIdIn(
             channelId,
           )),
       _fetchEvents = fetchEvents ?? ChatChannelKeysService.fetchEvents,
       _eventStream = events ?? EventsService.instance.events,
       _reconnectStream = reconnects ?? EventsService.instance.reconnects,
       _saveAttachmentFile = saveAttachmentFile ?? saveChatAttachmentToDevice,
       _uploadAttachmentFile =
           uploadAttachmentFile ?? uploadChatAttachmentToFolder,
       _renderVideoThumbnail = renderVideoThumbnail ?? chatVideoThumbnail;

  /// The channel this timeline is for.
  final int channelId;

  /// The channel message whose side conversation this is (#4348), or null
  /// for the channel itself.
  final int? rootId;

  /// Messages per page of history.
  static const pageSize = 50;

  /// Events per page, the Quark's cap.
  static const _eventsPage = 200;

  final ChatChannelKeysController _keys;
  final ChatReadCacheController _cache;
  final ChatCrypto? Function() _crypto;
  final Future<List<ChatMessage>> Function(
    int channelId, {
    int? before,
    int? after,
    int? limit,
  })
  _fetchMessages;
  final Future<({List<ChatMessage> messages, int? nextBefore})> Function(
    int channelId, {
    int? before,
  })
  _fetchBranches;
  final Future<List<ChatMessage>> Function(
    int rootId, {
    int? before,
    int? after,
    int? limit,
  })
  _fetchReplies;
  final Future<ChatMessage> Function(
    int channelId,
    int keyVersion,
    Uint8List ciphertext, {
    String? clientMessageId,
    List<String>? attachmentIds,
    ChatPoll? poll,
    int? rootId,
  })
  _postMessage;
  final Future<ChatMessage> Function(
    int messageId,
    int keyVersion,
    Uint8List ciphertext,
  )
  _editMessage;
  final Future<ChatMessage> Function(int messageId) _deleteMessage;
  final Future<void> Function(int messageId, {required bool saved}) _setSaved;
  final Future<void> Function(int channelId) _sendTyping;

  /// The loaded messages on this account's saved list (#3562).
  final Set<int> _saved = {};

  /// Whether message [messageId] is on this account's saved list, as far as
  /// the loaded pages and events say.
  bool isSaved(int messageId) => _saved.contains(messageId);

  /// Puts message [messageId] on this account's saved list, or takes it off
  /// when it is there (#3562). It shows at once and goes back if the Quark
  /// refuses; the failure is rethrown.
  Future<void> toggleSaved(int messageId) async {
    final saved = !_saved.contains(messageId);
    _markSaved(messageId, saved);
    try {
      await _setSaved(messageId, saved: saved);
    } catch (_) {
      _markSaved(messageId, !saved);
      rethrow;
    }
  }

  /// Marks message [messageId] saved or not, and tells listeners on a change.
  void _markSaved(int messageId, bool saved) {
    final changed = saved ? _saved.add(messageId) : _saved.remove(messageId);
    if (changed) notifyListeners();
  }

  /// Who else is typing here, each with the timer that lets them lapse.
  final Map<int, Timer> _typing = {};

  /// Runs for `ChatConfig.typingInterval` after this account says it is
  /// typing; another word of it waits until it has.
  Timer? _typedRecently;

  /// The accounts typing in this channel now, never this one (#2426).
  Set<int> get typingUserIds => Set.unmodifiable(_typing.keys);

  /// Tells the channel's other readers this account is typing, unless it
  /// already did within `ChatConfig.typingInterval`. A failure is dropped:
  /// typing is a hint, and the next keystroke tries again.
  void notifyTyping() {
    if (_typedRecently?.isActive ?? false) return;
    _typedRecently = Timer(ChatConfig.typingInterval, () {});
    _sendTyping(channelId).catchError((Object e) {
      debugPrint('[chat_messages_controller.dart] typing in $channelId: $e');
    });
  }

  /// Shows [userId] as typing for `ChatConfig.typingTimeout`, or stops at
  /// once with [stop].
  void _setTyping(int userId, {bool stop = false}) {
    final had = _typing.remove(userId)?..cancel();
    if (!stop) {
      _typing[userId] = Timer(
        ChatConfig.typingTimeout,
        () => _setTyping(userId, stop: true),
      );
    }
    if (had == null && stop) return;
    notifyListeners();
  }

  void _clearTyping() {
    if (_typing.isEmpty) return;
    for (final timer in _typing.values) {
      timer.cancel();
    }
    _typing.clear();
    notifyListeners();
  }

  final Future<ChatReaction> Function(
    int messageId,
    int keyVersion,
    Uint8List ciphertext,
  )
  _addReaction;
  final Future<void> Function(int reactionId) _deleteReaction;
  final Future<ChatPollResponse> Function(
    int messageId,
    int keyVersion,
    Uint8List ciphertext,
  )
  _answerPoll;
  final Future<List<ChatPollResponse>> Function(int messageId)
  _fetchPollAnswers;
  final Future<ChatPoll> Function(int messageId) _closePoll;
  final Future<int> Function(int channelId, String id, Object body)
  _putAttachment;
  final Future<Stream<List<int>>> Function(
    int channelId,
    String id, {
    StreamSink<List<int>>? sink,
  })
  _getAttachment;

  /// The most bytes of an image this client decodes into memory. A larger
  /// image is refused before the download starts.
  static const maxInlineImageBytes = 20 << 20;

  /// The most bytes of a video this client downloads to paint a preview.
  /// A larger one keeps the empty frame.
  static const maxVideoPreviewBytes = 64 << 20;
  final int? Function() _currentUserId;
  final Future<List<ChatChannelEvent>> Function(int channelId, {int after})
  _fetchEvents;
  final Stream<FileEvent> _eventStream;
  final Stream<void> _reconnectStream;
  final SaveChatAttachmentFn _saveAttachmentFile;
  final UploadChatAttachmentFn _uploadAttachmentFile;

  /// Renders one JPEG frame from a plaintext video. Null when it cannot.
  final Future<Uint8List?> Function(String name, Uint8List bytes)
  _renderVideoThumbnail;

  /// Frames already rendered for videos whose message carried none.
  final Map<String, Uint8List> _videoPreviews = {};

  /// In-flight renders, so two bubbles do not decode the same video twice.
  final Map<String, Future<Uint8List?>> _videoPreviewLoads = {};

  final SplayTreeMap<int, ChatTimelineMessage> _messages = SplayTreeMap();
  List<ChatTimelineSystem> _system = const [];
  final List<StreamSubscription<Object?>> _subs = [];
  Future<void>? _catchingUp;

  /// Whether older messages may exist before the oldest one loaded.
  bool hasOlder = true;

  /// True while [open] runs, before anything is shown.
  bool isLoading = false;

  /// What went wrong in the last [open], [catchUp] or [loadOlder], for
  /// `Errors.message`; null when it worked.
  Object? error;

  /// Whether the messages shown are the ones kept on this device, because
  /// the last [open] couldn't reach the Quark (#5430). False again once an
  /// [open] or [catchUp] gets through.
  bool isFromCache = false;

  /// Whether the window was read from the Quark since this controller was
  /// made, so it is worth keeping.
  bool _synced = false;

  /// Whether a message was deleted since the window was last kept, so the
  /// next save is written at once.
  bool _deletedSinceKept = false;

  /// The id of the newest message loaded, deleted ones included; null with
  /// none. What a read marker moves to (#2424).
  int? get newestMessageId => _messages.lastKey();

  /// The id of the oldest message loaded, or null with none.
  int? get oldestMessageId => _messages.firstKey();

  /// Reads the page of history before message [before], opened and oldest
  /// first, without adding it to the timeline: what saves older messages for
  /// search (#2429). A page shorter than `ChatMessagesService.maxPage` is the
  /// last. Failures propagate.
  Future<List<ChatTimelineMessage>> readHistory({required int before}) async {
    final page = await _page(
      before: before,
      limit: ChatMessagesService.maxPage,
    );
    return isDisposed ? const [] : page.map(_open).toList();
  }

  /// Whether message [messageId] is in this timeline.
  bool holds(int messageId) => _messages.containsKey(messageId);

  /// A side conversation's root, decrypted, once [open] has read it; null
  /// for the channel, and before then.
  // ponytail: read once; an edit of a root the channel hasn't loaded shows
  // after the panel opens again.
  ChatTimelineMessage? root;

  /// The channel's side conversations once [loadBranches] has read them
  /// (#4351): each root, decrypted, with its branch, newest last reply first.
  /// A `chat_branch_changed` moves a listed one to where its new last reply
  /// puts it, or drops it at no replies.
  // ponytail: a root opened while its key was missing stays waiting until
  // the list loads again.
  List<ChatTimelineMessage> branches = const [];

  /// Whether [loadBranches] is out.
  bool isLoadingBranches = false;

  /// Why [loadBranches] last failed, or null.
  Object? branchesError;

  /// The `before` of the next page of [branches], null once the last page
  /// is in.
  int? _branchesBefore;

  /// Whether a page of [branches] has been read, so events keep it current.
  bool _branchesRead = false;

  /// Whether [branches] has a page after it to load.
  bool get hasMoreBranches => _branchesBefore != null;

  /// Reads the first page of the channel's side conversations, or with
  /// [more] the page after [branches]. Failures land in [branchesError].
  Future<void> loadBranches({bool more = false}) async {
    if (isLoadingBranches || (more && !hasMoreBranches)) return;
    isLoadingBranches = true;
    notifyListeners();
    try {
      await _keys.ensureKeys(channelId);
      final page = await _fetchBranches(
        channelId,
        before: more ? _branchesBefore : null,
      );
      branches = [if (more) ...branches, ...page.messages.map(_open)];
      _branchesBefore = page.nextBefore;
      _branchesRead = true;
      branchesError = null;
    } catch (e) {
      branchesError = e;
    } finally {
      isLoadingBranches = false;
      notifyListeners();
    }
  }

  /// Puts [rootId]'s listed side conversation where [update] leaves it, once
  /// [branches] has been read. One not listed that now has replies brings
  /// the first page again.
  // ponytail: that reread drops the pages after the first; keep them if
  // long branch lists make it noticeable.
  void _updateListedBranch(
    int? rootId,
    ChatBranch Function(ChatBranch) update,
  ) {
    if (!_branchesRead) return;
    final held = branches.where((b) => b.message.id == rootId).firstOrNull;
    final branch = update(
      held?.message.branch ?? const ChatBranch(replyCount: 0),
    );
    if (held == null) {
      if (branch.replyCount > 0) unawaited(loadBranches());
      return;
    }
    final epoch = DateTime.fromMillisecondsSinceEpoch(0);
    branches =
        [
          for (final b in branches)
            if (b != held) b,
          if (branch.replyCount > 0)
            _reentry(held, held.message.copyWith(branch: branch)),
        ]..sort(
          (a, b) => (b.message.branch?.lastReplyAt ?? epoch).compareTo(
            a.message.branch?.lastReplyAt ?? epoch,
          ),
        );
    notifyListeners();
  }

  /// Whether [open] found [rootId] is no channel message in [channelId]:
  /// not there, a reply itself, or another channel's.
  bool isRootMissing = false;

  /// A page of this timeline: the channel's messages, or the replies to
  /// [rootId].
  Future<List<ChatMessage>> _page({int? before, int? after, int? limit}) {
    final rootId = this.rootId;
    return rootId == null
        ? _fetchMessages(channelId, before: before, after: after, limit: limit)
        : _fetchReplies(rootId, before: before, after: after, limit: limit);
  }

  /// The timeline, oldest first: messages and system events merged by time,
  /// a system event first when both share a second. Events older than the
  /// loaded history are left out until [loadOlder] reaches them.
  List<ChatTimelineEntry> get entries {
    final oldest = hasOlder && _messages.isNotEmpty
        ? _messages[_messages.firstKey()]!.createdAt
        : null;
    final merged = <ChatTimelineEntry>[
      for (final s in _system)
        if (oldest == null || !s.createdAt.isBefore(oldest)) s,
      ..._messages.values,
    ];
    // ponytail: re-sorted per read; cache it if a long channel stutters.
    merged.sort((a, b) {
      final byTime = a.createdAt.compareTo(b.createdAt);
      if (byTime != 0) return byTime;
      if (a is ChatTimelineSystem && b is ChatTimelineMessage) return -1;
      if (a is ChatTimelineMessage && b is ChatTimelineSystem) return 1;
      return _idOf(a).compareTo(_idOf(b));
    });
    return merged;
  }

  /// Loads the newest page and the channel's events, and starts following the
  /// socket. Failures land in [error].
  Future<void> open() async {
    if (_subs.isEmpty) {
      _subs
        ..add(_eventStream.listen(_onEvent))
        ..add(_reconnectStream.listen((_) => catchUp()));
      _keys.addListener(_onKeysChanged);
    }
    isLoading = true;
    notifyListeners();
    try {
      await _keys.ensureKeys(channelId);
      final rootId = this.rootId;
      if (rootId != null) {
        // The channel's list holds only channel messages, deleted ones too:
        // the one just before rootId + 1 is the root, when it is one here.
        final found = await _fetchMessages(
          channelId,
          before: rootId + 1,
          limit: 1,
        );
        final held = found.firstOrNull;
        isRootMissing = held?.id != rootId;
        if (isRootMissing) return;
        root = _open(held!);
      }
      if (isFromCache && _messages.isNotEmpty) {
        // The kept window may be far behind: read it again from its start,
        // which starts over at the newest page past a long gap.
        await _sync(_rereadFrom, trim: true);
      } else {
        final page = await _page(limit: pageSize);
        hasOlder = page.length == pageSize;
        page.forEach(_putPaged);
        await _sync(() => _messages.isEmpty ? 0 : _messages.lastKey()!);
        error = null;
        _markSynced();
      }
    } catch (e) {
      error = await _showKept(e) ? null : e;
    } finally {
      isLoading = false;
      notifyListeners();
    }
  }

  /// Fetches the newest `ChatConfig.readCacheMessagesPerChannel` messages
  /// held again and everything after them, so newer messages and any
  /// deletions and reactions the socket dropped land, and the channel's
  /// events. Messages held before those are dropped, since nothing checked
  /// them, and [loadOlder] reads them again. Concurrent calls share one run.
  Future<void> catchUp() => _sync(_rereadFrom, trim: true);

  /// The id just before the oldest message [catchUp] reads again.
  int _rereadFrom() {
    if (_messages.isEmpty) return 0;
    final skip = _messages.length - ChatConfig.readCacheMessagesPerChannel;
    return (skip > 0 ? _messages.keys.elementAt(skip) : _messages.firstKey()!) -
        1;
  }

  /// Shows the window kept on this device when [failure] is the Quark being
  /// out of reach and nothing is loaded. Returns whether it did.
  Future<bool> _showKept(Object failure) async {
    if (rootId != null ||
        _messages.isNotEmpty ||
        !isQuarkUnreachableError(failure)) {
      return false;
    }
    final window = await _cache.readWindow(channelId);
    if (isDisposed || window == null || _messages.isNotEmpty) return false;
    window.messages.forEach(_putPaged);
    _system = [
      for (final e in window.events)
        ChatTimelineSystem(event: e, isVerified: _keys.verifyEvent(e)),
    ];
    hasOlder = window.hasOlder;
    isFromCache = true;
    _deletedSinceKept = false;
    return true;
  }

  /// Records that the window now matches the Quark's, and keeps it.
  void _markSynced() {
    isFromCache = false;
    _synced = true;
    _keepWindow();
  }

  /// Hands the newest messages held to the read cache (#5430), once they
  /// have been read from the Quark. A side conversation is not kept.
  void _keepWindow() {
    if (rootId != null || !_synced || !_cache.isOpen) return;
    final skip = _messages.length - ChatConfig.readCacheMessagesPerChannel;
    _cache.saveWindow(
      channelId,
      ChatCachedWindow(
        messages: [
          for (final entry in _messages.values.skip(skip > 0 ? skip : 0))
            entry.message.copyWith(saved: _saved.contains(entry.message.id)),
        ],
        events: [for (final s in _system) s.event],
        hasOlder: hasOlder || skip > 0,
      ),
      immediate: _deletedSinceKept,
    );
    _deletedSinceKept = false;
  }

  /// Loads the page before the oldest message held.
  Future<void> loadOlder() async {
    if (!hasOlder || _messages.isEmpty) return;
    try {
      final page = await _page(before: _messages.firstKey(), limit: pageSize);
      hasOlder = page.length == pageSize;
      page.forEach(_putPaged);
      error = null;
      _keepWindow();
    } catch (e) {
      error = e;
    }
    notifyListeners();
  }

  /// Inserts [stored], a message stored by the durable outbox (#3702), into
  /// this timeline immediately if it belongs here. Deduplicates cleanly by
  /// message id if `chat_message_created` also arrives on the events socket.
  void ingestStored(ChatMessage stored) {
    if (stored.channelId != channelId || stored.rootId != rootId) return;
    _put(stored);
    _keepWindow();
    notifyListeners();
  }

  /// Encrypts [text] under the channel's current key and posts it. Throws a
  /// [MessageException] while waiting for the key or when the message is over
  /// the Quark's cap; network failures propagate as the service throws them.
  ///
  /// A retry encrypts again under a fresh nonce, so it passes the
  /// [clientMessageId] its first attempt did: that is how the Quark knows a
  /// send whose response was lost and answers with the stored message.
  ///
  /// With [replyTo], the message quotes that one (#2426): its id travels
  /// inside the ciphertext, and each reader quotes it from their own copy.
  /// [preview], made on this device for the first web address in [text]
  /// (#4637), travels inside it the same way, and gives way, its picture
  /// first, when the message would pass the cap. With [sticker] the message
  /// is that bundled sticker (#4410): its pack, id and name travel inside the
  /// ciphertext beside [text], the caption an older app shows instead.
  Future<void> send(
    String text, {
    String? clientMessageId,
    int? replyTo,
    ChatLinkPreview? preview,
    ChatStickerItem? sticker,
  }) => _post(
    _plaintext(text, replyTo: replyTo, preview: preview, sticker: sticker),
    clientMessageId: clientMessageId,
    tooLong: Errors.chatMessageTooLong,
  );

  /// Posts [draft] as a poll: its question encrypted like a message, its
  /// settings in the clear for the Quark to enforce. Throws like [send].
  Future<void> sendPoll(ChatPollDraft draft) => _post(
    _plaintext(ChatPollQuestion.fromDraft(draft).toPayload()),
    poll: ChatPoll(
      closesAt: draft.closesAt,
      allowChange: draft.allowChange,
      anonymous: draft.anonymous,
      resultsAfterClose: draft.resultsAfterClose,
    ),
    tooLong: Errors.chatPollTooLong,
  );

  /// Posts a poll that asks who is coming to [plan]'s event (#5639). It names
  /// who answered, and an answer can be changed. Throws like [send].
  Future<void> sendPlan(ChatPlan plan) => _post(
    _plaintext(ChatPollQuestion.forPlan(plan).toPayload()),
    poll: const ChatPoll(allowChange: true),
    tooLong: Errors.chatPollTooLong,
  );

  Future<void> _post(
    Uint8List plaintext, {
    required String tooLong,
    String? clientMessageId,
    ChatPoll? poll,
  }) async {
    final (ciphertext, version) = await _encrypt(
      plaintext,
      tooLong,
      rootId: rootId,
    );
    final stored = await _postMessage(
      channelId,
      version,
      ciphertext,
      clientMessageId: clientMessageId,
      poll: poll,
      rootId: rootId,
    );
    _put(stored);
    notifyListeners();
  }

  /// Seals [bytes] as one attachment, uploads it, and posts the message.
  ///
  /// [caption] may be empty: a file with no caption is still a message.
  /// [voice] makes it a voice message (#5837). The
  /// stored row is opened again so the timeline carries the file's name and
  /// key, the same way a message loaded later does. Throws like [send] when
  /// the channel key is missing, and whatever the upload or the post throws.
  Future<void> sendAttachment({
    required String name,
    required String mime,
    required Uint8List bytes,
    String caption = '',
    String? clientMessageId,
    ChatVoiceItem? voice,
  }) async {
    final (crypto, version, key) = await _currentKey();
    final thumbnail = await _thumbnailForSend(name, mime, bytes);
    final size = await sizeForSend(mime, bytes, thumbnail);
    final prepared = await prepareAttachmentMessage(
      crypto: crypto,
      channelId: channelId,
      keyVersion: version,
      channelKey: key,
      text: caption,
      files: [
        AttachmentPlaintext(
          name: name,
          mime: mime,
          bytes: bytes,
          thumbnail: thumbnail,
          width: size?.width,
          height: size?.height,
          voice: voice,
        ),
      ],
    );
    for (var i = 0; i < prepared.attachmentIds.length; i++) {
      await _putAttachment(
        channelId,
        prepared.attachmentIds[i],
        prepared.sealedBytes[i],
      );
    }
    final stored = await _postMessage(
      channelId,
      version,
      prepared.ciphertext,
      clientMessageId: clientMessageId,
      attachmentIds: prepared.attachmentIds,
    );
    // Decrypt the post we just made so the row has the caption and the
    // file key. Passing the caption alone would drop the attachment.
    _put(stored);
    notifyListeners();
  }

  /// Posts here a copy of a message another timeline holds (#4638), from
  /// this account and marked forwarded: [text], its link [preview], and
  /// each of [files], whose plaintext [plaintextOf] streams from where the
  /// file is now. Nothing names the original's author or channel.
  ///
  /// A file's ciphertext is bound to nothing but its own key, but the Quark
  /// serves it only to readers of the channel it was uploaded to. So each is
  /// sealed again here under a fresh key and id and uploaded to this
  /// channel as it decrypts, one chunk at a time: a member here who can't
  /// read the source still opens it, the Quark sees no ciphertext it saw
  /// before, and no whole file is held in memory. The copy is its own
  /// message: editing or deleting the original leaves it alone.
  ///
  /// Throws like [send], and whatever the download, the upload or the post
  /// throws. Slow mode is the Quark's to enforce.
  Future<void> forward({
    required String text,
    List<ChatOpenAttachment> files = const [],
    ChatLinkPreview? preview,
    required Stream<List<int>> Function(ChatOpenAttachment file) plaintextOf,
  }) async {
    final (crypto, _, _) = await _currentKey();
    final copies = <AttachmentDescriptor>[];
    try {
      for (final file in files) {
        final fileKey = crypto.newAttachmentKey();
        try {
          final copy = AttachmentDescriptor(
            id: newChatAttachmentId(crypto),
            key: fileKey.extractBytes(),
            nonce: crypto.newAttachmentNoncePrefix(),
            name: file.name,
            mime: file.mime,
            size: file.size,
            thumbnail: file.thumbnail,
            width: file.width,
            height: file.height,
            voice: file.voice,
          );
          await _putAttachment(
            channelId,
            copy.id,
            crypto.sealAttachment(
              key: fileKey,
              noncePrefix: copy.nonce,
              input: plaintextOf(file),
              totalBytes: file.size,
            ),
          );
          copies.add(copy);
        } finally {
          fileKey.dispose();
        }
      }
      final plaintext = encodeAttachmentMessage(
        text,
        copies,
        preview: previewFor(text, preview),
        forwarded: true,
      );
      final (ciphertext, version) = await _encrypt(
        plaintext,
        Errors.chatMessageTooLong,
        rootId: rootId,
      ).whenComplete(() => plaintext.fillRange(0, plaintext.length, 0));
      final stored = await _postMessage(
        channelId,
        version,
        ciphertext,
        attachmentIds: copies.isEmpty ? null : [for (final c in copies) c.id],
        rootId: rootId,
      );
      _put(stored);
      notifyListeners();
    } finally {
      for (final copy in copies) {
        copy.key.fillRange(0, copy.key.length, 0);
      }
    }
  }

  /// The thumbnail bytes for [attachmentId], or null when that file has none.
  Uint8List? thumbnailFor(String attachmentId) {
    final thumb = _described(attachmentId)?.thumbnail;
    if (thumb == null || thumb.isEmpty) return null;
    return thumb;
  }

  /// The size of each picture whose message carried none, by attachment id,
  /// as [notePictureSize] was told it. Kept so its row has its shape when it
  /// is scrolled back to.
  final Map<String, ({int width, int height})> _pictureSizes = {};

  /// The photos [noteDecodeFailed] was told of.
  final Set<String> _decodeFailures = {};

  /// The size [notePictureSize] was told for [attachmentId], or null.
  ({int width, int height})? pictureSizeOf(String attachmentId) =>
      _pictureSizes[attachmentId];

  /// Remembers that the picture of [attachmentId] decoded at [size] (#5836),
  /// for a message sent before attachments carried one.
  void notePictureSize(String attachmentId, ({int width, int height}) size) {
    if (_pictureSizes[attachmentId] == size) return;
    _pictureSizes[attachmentId] = size;
    notifyListeners();
  }

  /// Whether photo [attachmentId] turned out to be in a format this device
  /// can't decode, so it is shown as a file.
  bool decodeFailed(String attachmentId) =>
      _decodeFailures.contains(attachmentId);

  /// Remembers that this device can't decode photo [attachmentId].
  void noteDecodeFailed(String attachmentId) {
    if (_decodeFailures.add(attachmentId)) notifyListeners();
  }

  /// The size to send with a photo or a video of type [mime] (#5836): the
  /// photo's as displayed, or that of a video's frame, [thumbnail]. Null for
  /// any other file, a photo too large to be drawn in the thread, and one
  /// this device can't decode.
  static Future<({int width, int height})?> sizeForSend(
    String mime,
    Uint8List bytes,
    Uint8List? thumbnail,
  ) async {
    final type = mime.trim().toLowerCase();
    if (type.startsWith('video/')) {
      return thumbnail == null ? null : pictureSize(thumbnail);
    }
    if (!type.startsWith('image/') || bytes.length > maxInlineImageBytes) {
      return null;
    }
    return pictureSize(bytes);
  }

  /// A JPEG frame for video [attachmentId].
  ///
  /// Uses the frame the sender stored when the message still has it.
  /// Otherwise decrypts the file, up to [maxVideoPreviewBytes], and renders
  /// one. The result is kept for this timeline so a rebuild does not decode
  /// the video again. Null when the file is missing, too large, or this
  /// device cannot decode it.
  Future<Uint8List?> videoPreview(String attachmentId) {
    final stored = thumbnailFor(attachmentId);
    if (stored != null) return Future<Uint8List?>.value(stored);
    final cached = _videoPreviews[attachmentId];
    if (cached != null) return Future<Uint8List?>.value(cached);
    return _videoPreviewLoads.putIfAbsent(attachmentId, () async {
      final rendered = await _renderMissingVideoPreview(attachmentId);
      if (rendered != null && rendered.isNotEmpty) {
        _videoPreviews[attachmentId] = rendered;
      }
      return rendered;
    });
  }

  /// Decrypts image [attachmentId] into memory.
  ///
  /// Refuses a file larger than [maxInlineImageBytes] before downloading it.
  /// Throws [StateError] when the file is missing, too large, or chat is
  /// locked, and whatever the download or the decrypt throws.
  Future<Uint8List> readImageAttachment(String attachmentId) =>
      _readAttachment(attachmentId, maxInlineImageBytes);

  /// One frame to store with a video, or null for anything else or a decoder
  /// that produced nothing. A failure here still sends the file.
  Future<Uint8List?> _thumbnailForSend(
    String name,
    String mime,
    Uint8List bytes,
  ) async {
    final type = mime.split(';').first.trim().toLowerCase();
    if (!type.startsWith('video/')) return null;
    try {
      final thumb = await _renderVideoThumbnail(name, bytes);
      if (thumb == null || thumb.isEmpty) return null;
      return thumb;
    } on Object {
      return null;
    }
  }

  Future<Uint8List?> _renderMissingVideoPreview(String attachmentId) async {
    final described = _described(attachmentId);
    if (described == null || described.size > maxVideoPreviewBytes) {
      return null;
    }
    try {
      final bytes = await _readAttachment(attachmentId, maxVideoPreviewBytes);
      return await _renderVideoThumbnail(described.name, bytes);
    } on Object {
      return null;
    }
  }

  Future<Uint8List> _readAttachment(String attachmentId, int maxBytes) async {
    final described = _described(attachmentId);
    if (described == null) {
      throw StateError('no attachment $attachmentId');
    }
    if (described.size > maxBytes) {
      throw StateError('attachment $attachmentId is ${described.size} bytes');
    }
    final crypto = _crypto();
    if (crypto == null) throw StateError('chat is locked');
    final sealed = await _getAttachment(channelId, described.id);
    final key = crypto.sodium.secureCopy(described.key);
    final builder = BytesBuilder(copy: false);
    try {
      await for (final part in crypto.openAttachment(
        key: key,
        noncePrefix: described.nonce,
        input: sealed,
        totalBytes: described.size,
      )) {
        if (builder.length + part.length > maxBytes) {
          throw StateError(
            'attachment $attachmentId is larger than $maxBytes bytes',
          );
        }
        builder.add(part);
      }
    } finally {
      key.dispose();
    }
    return builder.takeBytes();
  }

  /// Saves [attachmentId] through the platform save, under the file's own name.
  ///
  /// Returns where it landed, or null when the person canceled. A picture or
  /// video on a phone goes to the photo library. This does not apply
  /// [maxInlineImageBytes]: that cap is only for opening an image in memory.
  Future<String?> saveAttachmentToDevice(String attachmentId) {
    final name = _attachmentSaveName(attachmentId);
    return _saveAttachmentFile(
      plaintext: openAttachmentPlaintext(attachmentId),
      fileName: name,
    );
  }

  /// Uploads [attachmentId] into [folder] under the file's own name.
  ///
  /// [folder] is the folder the person picked, `/` for the top of their
  /// files. A name already there is kept beside the new file. The plaintext
  /// is streamed; it is not collected here.
  Future<void> saveAttachmentToFolder(
    String attachmentId, {
    required String folder,
  }) {
    final name = _attachmentSaveName(attachmentId);
    return _uploadAttachmentFile(
      plaintext: openAttachmentPlaintext(attachmentId),
      folder: folder,
      fileName: name,
    );
  }

  String _attachmentSaveName(String attachmentId) {
    final described = _described(attachmentId);
    if (described == null) {
      throw StateError('no attachment $attachmentId');
    }
    final base = described.name.trim().split(RegExp(r'[/\\]')).last.trim();
    if (base.isEmpty || base == '.' || base == '..') return 'file';
    return base;
  }

  /// Decrypts [attachmentId] one chunk at a time; see [openFilePlaintext].
  Stream<List<int>> openAttachmentPlaintext(String attachmentId) {
    final described = _described(attachmentId);
    if (described == null) {
      return Stream.error(StateError('no attachment $attachmentId'));
    }
    return openFilePlaintext(described);
  }

  /// Decrypts [file], from a message here that may have been let go of since,
  /// one chunk at a time; see [openChatAttachment].
  Stream<List<int>> openFilePlaintext(ChatOpenAttachment file) =>
      openChatAttachment(
        file,
        channelId: channelId,
        crypto: _crypto(),
        getAttachment: _getAttachment,
      );

  /// Voice message [attachmentId] and the ones that follow it with no other
  /// message in between, whoever sent them, in the order they play (#5838).
  /// Empty when it isn't loaded.
  ///
  /// Messages after the newest one loaded are read first, without adding them
  /// to the timeline. When that fails the run ends where the timeline does. A
  /// deleted message, or one that doesn't open, ends it like any other that is
  /// no voice message; a system line is no message and doesn't.
  Future<List<({int messageId, int authorId, ChatOpenAttachment file})>>
  voiceRunFrom(String attachmentId) async {
    final run = <({int messageId, int authorId, ChatOpenAttachment file})>[];
    // Whether the run may go on past [messages].
    bool add(Iterable<ChatTimelineMessage> messages) {
      for (final entry in messages) {
        if (run.isNotEmpty && entry.attachments.isEmpty) return false;
        for (final file in entry.attachments) {
          if (run.isEmpty && file.id != attachmentId) continue;
          if (file.voice == null) return false;
          run.add((
            messageId: entry.message.id,
            authorId: entry.message.authorId,
            file: file,
          ));
        }
      }
      return run.isNotEmpty;
    }

    var after = newestMessageId;
    var goesOn = add(entries.whereType<ChatTimelineMessage>());
    try {
      while (goesOn && after != null) {
        final page = await _page(
          after: after,
          limit: ChatMessagesService.maxPage,
        );
        goesOn = add(page.map(_open));
        after = page.length < ChatMessagesService.maxPage ? null : page.last.id;
      }
    } catch (e) {
      debugPrint('[chat_messages_controller.dart] voice run cut short: $e');
    }
    return run;
  }

  ChatOpenAttachment? _described(String attachmentId) {
    for (final entry in _messages.values) {
      for (final file in entry.attachments) {
        if (file.id == attachmentId) return file;
      }
    }
    return null;
  }

  /// Answers poll [messageId] with [answer], padded to one size and
  /// encrypted under the channel's current key, bound to the poll and,
  /// unless it is anonymous, this account. Throws like [send]; the Quark's
  /// refusals of a closed poll or a second answer come back as it words them.
  Future<void> answerPoll(int messageId, ChatPollAnswer answer) async {
    final held = _messages[messageId];
    final poll = held?.message.poll;
    final question = held?.question;
    final me = _currentUserId();
    if (poll == null || question == null || me == null) return;
    final (crypto, version, key) = await _currentKey();
    final ciphertext = crypto.encrypt(
      ChatCrypto.padPollAnswer(question.encodeAnswer(answer)),
      key,
      additionalData: crypto.pollAnswerAad(
        channelId: channelId,
        keyVersion: version,
        messageId: messageId,
        userId: poll.anonymous ? null : me,
      ),
    );
    _putAnswer(
      messageId,
      (await _answerPoll(messageId, version, ciphertext)).asMine(),
    );
  }

  /// Closes poll [messageId], one this account posted.
  Future<void> closePoll(int messageId) async {
    final closed = await _closePoll(messageId);
    _changePoll(messageId, (poll) => poll.copyWith(closed: closed.closed));
  }

  /// [entry]'s poll as `QuarkPollCard` draws it, tallied here from the
  /// answers that opened: a count per option, the written answers, the
  /// ratings, and account [me]'s own. Its results are visible unless it
  /// shows them after it closes, is still open at [now], and [me] isn't its
  /// author. Call it only for an entry with a [ChatTimelineMessage.question].
  ///
  /// A poll about a calendar event (#5639) carries the event as [planItemOf]
  /// says it stands, or as it was planned without one, and who picked what by
  /// [nameOf].
  static ChatPollItem pollItemFor(
    ChatTimelineMessage entry, {
    int? me,
    DateTime? now,
    ChatPlanItem Function(ChatPlan plan)? planItemOf,
    String Function(int userId)? nameOf,
  }) {
    final root = entry.question!;
    final plan = root.plan;
    final poll = entry.message.poll!;
    final isClosed = poll.isClosedAt(now ?? DateTime.now());
    final questions = root.questions;
    final tallies = [
      for (final question in questions) _QuestionTally(question),
    ];
    ChatPollAnswer? mine;
    var responses = 0;
    for (final ChatOpenPollAnswer(:response, :answer) in entry.pollAnswers) {
      if (answer == null) continue;
      responses++;
      final parts = questions.length == 1 ? [answer] : answer.parts;
      for (final (index, tally) in tallies.indexed) {
        if (index >= parts.length) continue;
        tally.add(parts[index]);
        if (response.mine || (me != null && response.userId == me)) {
          tally.mine = parts[index];
        }
      }
      if (response.mine || (me != null && response.userId == me)) {
        mine = answer;
      }
    }
    final items = [for (final tally in tallies) tally.item];
    final first = items.first;
    return ChatPollItem(
      prompt: plan == null ? first.prompt : ChatPlan.prompt,
      type: first.type,
      options: first.options,
      counts: first.counts,
      textAnswers: first.textAnswers,
      scale: first.scale,
      ratingCounts: first.ratingCounts,
      questions: plan == null ? items : const [],
      responseCount: responses,
      myAnswer: mine,
      isClosed: isClosed,
      closesAt: poll.closesAt?.toLocal(),
      allowChange: poll.allowChange,
      anonymous: poll.anonymous,
      resultsAfterClose: poll.resultsAfterClose,
      resultsVisible:
          !poll.resultsAfterClose ||
          isClosed ||
          (me != null && entry.message.authorId == me),
      plan: plan == null
          ? null
          : _planItem(
              (planItemOf ?? ChatPlansController.plannedItem)(plan),
              entry,
              nameOf,
            ),
    );
  }

  /// [item] with who picked each of [entry]'s options.
  static ChatPlanItem _planItem(
    ChatPlanItem item,
    ChatTimelineMessage entry,
    String Function(int userId)? nameOf,
  ) => ChatPlanItem(
    title: item.title,
    time: item.time,
    location: item.location,
    movedFrom: item.movedFrom,
    isCanceled: item.isCanceled,
    names: [
      if (nameOf != null)
        for (var option = 0; option < entry.question!.options.length; option++)
          [
            for (final ChatOpenPollAnswer(:response, :answer)
                in entry.pollAnswers)
              if (response.userId case final userId?
                  when answer?.choices.contains(option) ?? false)
                nameOf(userId),
          ],
    ],
  );

  /// Replaces the text of this account's message [messageId] with [text],
  /// encrypted afresh under the channel's current key (#2426). The files it
  /// carries stay with it, and so do its quote and its reactions. Its link
  /// preview stays while [text]'s first web address is still the one it is
  /// for, and is dropped when that address changes (#4637): an edit makes no
  /// new one. A forwarded copy stays marked as one (#4638). Throws like [send]; the Quark refuses someone else's message,
  /// a poll and a deleted one.
  Future<void> edit(int messageId, String text) async {
    final held = _messages[messageId];
    if (held == null || held.state != ChatMessageState.ready) return;
    final (ciphertext, version) = await _encrypt(
      _plaintext(
        text,
        attachments: held.attachments,
        replyTo: held.replyTo,
        preview: previewFor(text, held.linkPreview),
        forwarded: held.forwarded,
        sticker: held.sticker,
      ),
      Errors.chatMessageTooLong,
      rootId: held.message.rootId,
    );
    _putEdited(await _editMessage(messageId, version, ciphertext));
    notifyListeners();
  }

  /// [preview] when it is for the first web address in [text], the only
  /// address a message's card may be for (#4637); null otherwise. A reader
  /// applies it too, so a card can't name an address the text doesn't.
  static ChatLinkPreview? previewFor(String? text, ChatLinkPreview? preview) {
    if (preview == null || text == null) return null;
    return ChatLinks.firstIn(text)?.toString() == preview.url ? preview : null;
  }

  /// [text] as a message's plaintext: the text alone, or, with
  /// [attachments], [replyTo], a link [preview], the [forwarded] mark or a
  /// [sticker], the JSON of an attachment message, which a client that knows
  /// nothing of replies, previews, forwards or stickers still shows as its
  /// text (#2426, #4637, #4638, #4410).
  static Uint8List _plaintext(
    String text, {
    List<ChatOpenAttachment> attachments = const [],
    int? replyTo,
    ChatLinkPreview? preview,
    bool forwarded = false,
    ChatStickerItem? sticker,
  }) =>
      attachments.isEmpty &&
          replyTo == null &&
          preview == null &&
          !forwarded &&
          sticker == null
      ? Uint8List.fromList(utf8.encode(text))
      : encodeAttachmentMessage(
          text,
          [
            for (final f in attachments)
              AttachmentDescriptor(
                id: f.id,
                key: f.key,
                nonce: f.nonce,
                name: f.name,
                mime: f.mime,
                size: f.size,
                thumbnail: f.thumbnail,
                width: f.width,
                height: f.height,
                voice: f.voice,
              ),
          ],
          replyTo: replyTo,
          preview: preview,
          forwarded: forwarded,
          sticker: sticker,
        );

  /// [plaintext] encrypted under the channel's current key, with that key's
  /// version, and bound to [rootId] when it is a side conversation's reply
  /// (#4345). Throws [tooLong] past the Quark's cap, and like [send].
  Future<(Uint8List, int)> _encrypt(
    Uint8List plaintext,
    String tooLong, {
    int? rootId,
  }) async {
    final (crypto, version, key) = await _currentKey();
    final ciphertext = crypto.encrypt(
      plaintext,
      key,
      additionalData: crypto.messageAad(
        channelId: channelId,
        keyVersion: version,
        rootId: rootId,
      ),
    );
    if (ciphertext.length > ChatMessagesService.maxCiphertextBytes) {
      throw MessageException(tooLong);
    }
    return (ciphertext, version);
  }

  /// Replaces loaded message [rootId]'s side-conversation summary, or an
  /// empty one, with what [update] makes of it. A message not loaded is left
  /// for paging to bring.
  void _updateBranch(int? rootId, ChatBranch Function(ChatBranch) update) {
    final held = _messages[rootId];
    if (held == null) return;
    final branch = held.message.branch ?? const ChatBranch(replyCount: 0);
    _messages[held.message.id] = _reentry(
      held,
      held.message.copyWith(branch: update(branch)),
    );
    notifyListeners();
  }

  /// Puts [edited] over the message it replaces, opened again, keeping the
  /// reactions, poll and branch held for it: an edit carries none of them. A
  /// message not loaded here is left for paging to bring.
  void _putEdited(ChatMessage edited) {
    final held = _messages[edited.id]?.message;
    if (held == null) return;
    _put(
      edited.copyWith(
        reactions: held.reactions,
        poll: held.poll,
        branch: held.branch,
      ),
    );
  }

  /// Deletes message [messageId]: this account's own, or anyone's in a
  /// channel it owns.
  Future<void> delete(int messageId) async {
    _put(await _deleteMessage(messageId));
    notifyListeners();
  }

  /// Adds this account's [emoji] reaction to message [messageId], or takes
  /// it back when this account already reacted with it. Throws like [send].
  Future<void> toggleReaction(int messageId, String emoji) async {
    final held = _messages[messageId];
    final me = _currentUserId();
    if (held == null || held.message.isDeleted || me == null) return;
    final mine = {
      for (final r in held.reactions)
        if (r.reaction.userId == me && r.emoji == emoji) r.reaction.id,
    };
    if (mine.isNotEmpty) {
      for (final id in mine) {
        await _deleteReaction(id);
      }
      _changeReactions(messageId, remove: mine);
      return;
    }
    final (crypto, version, key) = await _currentKey();
    final ciphertext = crypto.encrypt(
      ChatCrypto.padReaction(emoji),
      key,
      additionalData: crypto.reactionAad(
        channelId: channelId,
        keyVersion: version,
        messageId: messageId,
        userId: me,
      ),
    );
    _changeReactions(
      messageId,
      add: await _addReaction(messageId, version, ciphertext),
    );
  }

  @override
  void dispose() {
    for (final sub in _subs) {
      sub.cancel();
    }
    _keys.removeListener(_onKeysChanged);
    _typedRecently?.cancel();
    for (final timer in _typing.values) {
      timer.cancel();
    }
    _typing.clear();
    _messages.clear();
    _system = const [];
    super.dispose();
  }

  /// The channel's current key and its version, fetching the keys once when
  /// this account holds none. Throws a [MessageException] while waiting for
  /// a member to share it, and a [StateError] while chat is locked.
  Future<(ChatCrypto, int, SecureKey)> _currentKey() async {
    final crypto = _crypto();
    if (crypto == null) throw StateError('chat is locked');
    var version = _keys.currentVersion(channelId);
    var key = _keys.keyFor(channelId, version);
    if (key == null) {
      await _keys.ensureKeys(channelId);
      version = _keys.currentVersion(channelId);
      key = _keys.keyFor(channelId, version);
    }
    if (key == null) throw const MessageException(Errors.chatWaitingForKey);
    return (crypto, version, key);
  }

  /// Fetches every message after [from]'s id, and the channel's events.
  /// With [trim], messages held up to [from] are dropped once that worked.
  /// Concurrent calls share one run.
  Future<void> _sync(int Function() from, {bool trim = false}) =>
      _catchingUp ??= _catchUp(from(), trim: trim).whenComplete(() {
        _catchingUp = null;
      });

  Future<void> _catchUp(int from, {required bool trim}) async {
    try {
      final newestHeld = _messages.lastKey() ?? 0;
      final heldBefore = _messages.keys.toSet();
      final seen = <int>{};
      var after = from;
      var fresh = 0;
      var startOver = false;
      while (true) {
        final page = await _page(
          after: after,
          limit: ChatMessagesService.maxPage,
        );
        if (isDisposed) return;
        page.forEach(_putPaged);
        for (final message in page) {
          seen.add(message.id);
          if (message.id > newestHeld) fresh++;
        }
        if (page.isNotEmpty) after = page.last.id;
        if (page.length < ChatMessagesService.maxPage) break;
        // Too far behind to page through: the newest page is the window.
        if (fresh > ChatConfig.readCacheMessagesPerChannel) {
          startOver = true;
          break;
        }
      }
      if (startOver) {
        final page = await _page(limit: pageSize);
        if (isDisposed) return;
        _messages.clear();
        _saved.clear();
        hasOlder = page.length == pageSize;
        page.forEach(_putPaged);
      } else {
        // A message read again and not there is gone from the Quark, as one
        // past the channel's auto-delete period is. [after] is the last id
        // the pages reached; one that arrived while they were read is kept.
        final gone = [
          for (final id in heldBefore)
            if (id > from && id <= after && !seen.contains(id)) id,
        ];
        final unchecked = [
          if (trim)
            for (final id in _messages.keys)
              if (id <= from) id,
        ];
        if (gone.isNotEmpty) _deletedSinceKept = true;
        if (unchecked.isNotEmpty) hasOlder = true;
        for (final id in [...gone, ...unchecked]) {
          _messages.remove(id);
          _saved.remove(id);
        }
      }
      await _reloadEvents();
      error = null;
      _markSynced();
    } catch (e) {
      error = e;
    }
    notifyListeners();
  }

  /// Fetches every event again, since a signature can land on an old one.
  // ponytail: whole list each time; page after the newest verified event if
  // a channel's history of joins and rotations grows long.
  Future<void> _reloadEvents() async {
    // A side conversation has no system lines: they are the channel's.
    if (rootId != null) return;
    final events = <ChatChannelEvent>[];
    while (true) {
      final page = await _fetchEvents(
        channelId,
        after: events.isEmpty ? 0 : events.last.id,
      );
      events.addAll(page);
      if (page.length < _eventsPage) break;
    }
    if (isDisposed) return;
    _system = [
      for (final e in events)
        ChatTimelineSystem(event: e, isVerified: _keys.verifyEvent(e)),
    ];
  }

  /// Stores [message], decrypted. A tombstone is on no saved list.
  void _put(ChatMessage message) {
    if (message.channelId != channelId) return;
    if (message.isDeleted && _messages[message.id]?.message.isDeleted != true) {
      _deletedSinceKept = true;
    }
    _messages[message.id] = _open(message);
    if (message.isDeleted) _saved.remove(message.id);
  }

  /// Stores [message] from a page, which says whether it is saved; an
  /// event never does.
  void _putPaged(ChatMessage message) {
    if (message.channelId != channelId) return;
    if (message.saved) {
      _saved.add(message.id);
    } else {
      _saved.remove(message.id);
    }
    _put(message);
  }

  /// [held] again with [message], a new state of the same row, reusing
  /// what was decrypted from it.
  ChatTimelineMessage _reentry(ChatTimelineMessage held, ChatMessage message) =>
      _entry(
        message,
        held.state,
        text: held.text,
        attachments: held.attachments,
        replyTo: held.replyTo,
        linkPreview: held.linkPreview,
        forwarded: held.forwarded,
        sticker: held.sticker,
        inVoice: held.inVoice,
        scheduledFor: held.scheduledFor,
      );

  /// [message] in the timeline as [state], with [text], its [attachments],
  /// the message it quotes, [replyTo], and its [linkPreview] when it opened,
  /// and its reactions
  /// and, for a poll whose text carries a question, its answers opened.
  ChatTimelineMessage _entry(
    ChatMessage message,
    ChatMessageState state, {
    String? text,
    List<ChatOpenAttachment> attachments = const [],
    int? replyTo,
    ChatLinkPreview? linkPreview,
    bool forwarded = false,
    ChatStickerItem? sticker,
    bool inVoice = false,
    DateTime? scheduledFor,
  }) {
    final poll = message.poll;
    final question = poll == null || text == null
        ? null
        : ChatPollQuestion.parse(text);
    return ChatTimelineMessage(
      message: message,
      state: state,
      text: text,
      reactions: _openReactions(message),
      attachments: attachments,
      replyTo: replyTo,
      linkPreview: linkPreview,
      forwarded: forwarded,
      sticker: sticker,
      inVoice: inVoice,
      scheduledFor: scheduledFor,
      question: question,
      pollAnswers: poll == null || question == null
          ? const []
          : _openPollAnswers(message.id, poll, question),
    );
  }

  /// Puts [answer] among poll [messageId]'s answers, over the one with its
  /// id, which an answer keeps when it changes. An event never says the
  /// answer is this account's, so one already marked so stays marked.
  void _putAnswer(int messageId, ChatPollResponse answer) =>
      _changePoll(messageId, (poll) {
        final held = poll.answers.where((a) => a.id == answer.id).firstOrNull;
        final next = held != null && held.mine ? answer.asMine() : answer;
        return poll.copyWith(
          answers: [
            for (final a in poll.answers) a.id == answer.id ? next : a,
            if (held == null) next,
          ],
        );
      });

  /// Replaces poll [messageId]'s state with [change] of it, reusing the
  /// message's decrypted text.
  void _changePoll(int messageId, ChatPoll Function(ChatPoll poll) change) {
    final held = _messages[messageId];
    final poll = held?.message.poll;
    if (held == null || poll == null) return;
    _messages[messageId] = _reentry(
      held,
      held.message.copyWith(poll: change(poll)),
    );
    _keepWindow();
    notifyListeners();
  }

  /// Fetches poll [messageId]'s answers again, as a results-after-close poll
  /// closing makes everyone's visible.
  Future<void> _reloadAnswers(int messageId) async {
    final answers = await _fetchPollAnswers(messageId);
    if (isDisposed) return;
    _changePoll(messageId, (poll) => poll.copyWith(answers: answers));
  }

  /// Decrypts [poll]'s answers to [question]; one without its key, that
  /// won't open, or that doesn't fit the question has no answer.
  List<ChatOpenPollAnswer> _openPollAnswers(
    int messageId,
    ChatPoll poll,
    ChatPollQuestion question,
  ) {
    final crypto = _crypto();
    return List.unmodifiable([
      for (final response in poll.answers)
        ChatOpenPollAnswer(
          response: response,
          answer: crypto == null
              ? null
              : _openPollAnswer(crypto, messageId, poll, question, response),
        ),
    ]);
  }

  ChatPollAnswer? _openPollAnswer(
    ChatCrypto crypto,
    int messageId,
    ChatPoll poll,
    ChatPollQuestion question,
    ChatPollResponse response,
  ) {
    final key = _keys.keyFor(channelId, response.keyVersion);
    final userId = response.userId;
    if (key == null || (!poll.anonymous && userId == null)) return null;
    try {
      return question.decodeAnswer(
        ChatCrypto.stripPadding(
          crypto.decrypt(
            response.ciphertext,
            key,
            additionalData: crypto.pollAnswerAad(
              channelId: channelId,
              keyVersion: response.keyVersion,
              messageId: messageId,
              userId: poll.anonymous ? null : userId,
            ),
          ),
        ),
      );
    } on Object catch (e) {
      debugPrint(
        '[chat_messages_controller.dart] poll answer ${response.id} in '
        'channel $channelId won\'t open: $e',
      );
      return null;
    }
  }

  /// Adds [add] to, or drops the ids in [remove] from, message [messageId]'s
  /// reactions, reusing its decrypted text.
  void _changeReactions(
    int messageId, {
    ChatReaction? add,
    Set<int> remove = const {},
  }) {
    final held = _messages[messageId];
    if (held == null || held.message.isDeleted) return;
    final message = held.message.withReactions([
      for (final r in held.message.reactions)
        if (!remove.contains(r.id) && r.id != add?.id) r,
      ?add,
    ]);
    _messages[messageId] = _reentry(held, message);
    notifyListeners();
  }

  /// Decrypts [message]'s reactions; one without its key, or that won't
  /// open, has no emoji.
  List<ChatOpenReaction> _openReactions(ChatMessage message) {
    if (message.isDeleted) return const [];
    final crypto = _crypto();
    return List.unmodifiable([
      for (final reaction in message.reactions)
        ChatOpenReaction(
          reaction: reaction,
          emoji: crypto == null ? null : _openReaction(crypto, reaction),
        ),
    ]);
  }

  String? _openReaction(ChatCrypto crypto, ChatReaction reaction) {
    final key = _keys.keyFor(channelId, reaction.keyVersion);
    if (key == null) return null;
    try {
      return ChatCrypto.stripPadding(
        crypto.decrypt(
          reaction.ciphertext,
          key,
          additionalData: crypto.reactionAad(
            channelId: channelId,
            keyVersion: reaction.keyVersion,
            messageId: reaction.messageId,
            userId: reaction.userId,
          ),
        ),
      );
    } on Object catch (e) {
      debugPrint(
        '[chat_messages_controller.dart] reaction ${reaction.id} in channel '
        '$channelId won\'t open: $e',
      );
      return null;
    }
  }

  ChatTimelineMessage _open(ChatMessage message) {
    final ciphertext = message.ciphertext;
    if (message.isDeleted || ciphertext == null) {
      return _entry(message, ChatMessageState.deleted);
    }
    final key = _keys.keyFor(channelId, message.keyVersion);
    final crypto = _crypto();
    if (key == null || crypto == null) {
      return _entry(message, ChatMessageState.waiting);
    }
    try {
      final plain = crypto.decrypt(
        ciphertext,
        key,
        additionalData: crypto.messageAad(
          channelId: channelId,
          keyVersion: message.keyVersion,
          rootId: message.rootId,
        ),
      );
      final decoded = decodeAttachmentMessage(plain);
      if (decoded != null) {
        return _entry(
          message,
          ChatMessageState.ready,
          text: decoded.text,
          replyTo: decoded.replyTo,
          forwarded: decoded.forwarded,
          sticker: decoded.sticker,
          inVoice: decoded.inVoice,
          scheduledFor: decoded.scheduledFor,
          linkPreview: previewFor(decoded.text, decoded.preview),
          attachments: [
            for (final file in decoded.attachments)
              ChatOpenAttachment(
                id: file.id,
                name: file.name,
                mime: file.mime,
                size: file.size,
                key: file.key,
                nonce: file.nonce,
                thumbnail: file.thumbnail,
                width: file.width,
                height: file.height,
                voice: file.voice,
              ),
          ],
        );
      }
      return _entry(message, ChatMessageState.ready, text: utf8.decode(plain));
    } on Object catch (e) {
      debugPrint(
        '[chat_messages_controller.dart] message ${message.id} in channel '
        '$channelId won\'t open: $e',
      );
      return _entry(message, ChatMessageState.unreadable);
    }
  }

  /// Opens waiting messages and reactions whose key just landed, and drops
  /// the text of any whose key is gone, as when chat locks and the keys are
  /// forgotten.
  void _onKeysChanged() {
    if (_crypto() == null) _clearTyping();
    var changed = false;
    bool keyless(int version) =>
        _crypto() == null || _keys.keyFor(channelId, version) == null;
    for (final entry in _messages.values.toList()) {
      final stale =
          switch (entry.state) {
            ChatMessageState.waiting => !keyless(entry.message.keyVersion),
            ChatMessageState.ready => keyless(entry.message.keyVersion),
            _ => false,
          } ||
          entry.reactions.any(
            (r) => (r.emoji == null) != keyless(r.reaction.keyVersion),
          ) ||
          entry.pollAnswers.any(
            (a) => (a.answer == null) != keyless(a.response.keyVersion),
          );
      if (!stale) continue;
      _messages[entry.message.id] = _open(entry.message);
      changed = true;
    }
    if (changed) notifyListeners();
  }

  /// Applies [event], and keeps the window it left when it is this
  /// channel's. Typing changes nothing kept.
  void _onEvent(FileEvent event) {
    _applyEvent(event);
    final data = event.data;
    if (event.kind == 'chat_typing' || data is! Map) return;
    if (event.kind == 'chat_saved_changed' ||
        (data['channelId'] as num?)?.toInt() == channelId) {
      _keepWindow();
    }
  }

  void _applyEvent(FileEvent event) {
    final data = event.data;
    if (data is! Map) return;
    if (event.kind == 'chat_saved_changed') {
      // Only this account's sessions hear it, and taking a message off
      // carries no channel: it is ours if we hold the message.
      final id = (data['messageId'] as num?)?.toInt();
      if (id != null && _messages.containsKey(id)) {
        _markSaved(id, data['saved'] == true);
      }
      return;
    }
    if ((data['channelId'] as num?)?.toInt() != channelId) return;
    switch (event.kind) {
      case 'chat_message_created':
        // A side conversation's reply lands only in its own (#4345), and
        // the channel's own messages in no side conversation.
        final message = data['message'];
        if (message is! Map<String, dynamic>) return;
        final created = ChatMessage.fromJson(message);
        final replyTo = (data['rootId'] as num?)?.toInt();
        if (replyTo != rootId) {
          // A reply to a loaded root is unread to this account unless it
          // wrote it, which involves it in the branch (#4349).
          final mine = created.authorId == _currentUserId();
          ChatBranch apply(ChatBranch b) => mine
              ? b.copyWith(involved: true)
              : b.copyWith(unreadCount: b.unreadCount + 1);
          _updateBranch(replyTo, apply);
          _updateListedBranch(replyTo, apply);
          return;
        }
        _put(created);
        _typing.remove(created.authorId)?.cancel();
        notifyListeners();
      case 'chat_typing':
        final userId = (data['userId'] as num?)?.toInt();
        if (_crypto() == null || userId == null || userId == _currentUserId()) {
          return;
        }
        _setTyping(userId);
      case 'chat_message_edited':
        final message = data['message'];
        if (message is! Map<String, dynamic>) return;
        _putEdited(ChatMessage.fromJson(message));
        notifyListeners();
      case 'chat_message_deleted':
        final id = (data['messageId'] as num?)?.toInt();
        final held = _messages[id];
        if (held == null) return;
        _put(held.message.tombstone(DateTime.now().toUtc()));
        notifyListeners();
      case 'chat_reaction_changed':
        final messageId = (data['messageId'] as num?)?.toInt();
        final reactionId = (data['reactionId'] as num?)?.toInt();
        final reaction = data['reaction'];
        if (messageId == null || reactionId == null) return;
        _changeReactions(
          messageId,
          add: reaction is Map<String, dynamic>
              ? ChatReaction.fromJson(reaction)
              : null,
          remove: {reactionId},
        );
      case 'chat_branch_changed':
        // A reply was posted or deleted in a loaded message's side
        // conversation (#4346). The event is everyone's, so what this
        // account has read there is kept.
        final changed = ChatBranch.fromJson(data);
        ChatBranch apply(ChatBranch b) => b.copyWith(
          replyCount: changed.replyCount,
          lastReplyAt: changed.lastReplyAt,
        );
        final messageId = (data['messageId'] as num?)?.toInt();
        _updateBranch(messageId, apply);
        _updateListedBranch(messageId, apply);
      case 'chat_read_marker_changed':
        // This account read a loaded message's side conversation (#4349).
        final marker = ChatReadMarker.fromJson(data.cast<String, dynamic>());
        if (marker.rootId == null) return;
        ChatBranch apply(ChatBranch b) =>
            b.copyWith(unreadCount: marker.unreadCount);
        _updateBranch(marker.rootId, apply);
        _updateListedBranch(marker.rootId, apply);
      case 'chat_poll_answer_changed':
        final messageId = (data['messageId'] as num?)?.toInt();
        final answer = data['answer'];
        if (messageId == null || answer is! Map<String, dynamic>) return;
        _putAnswer(messageId, ChatPollResponse.fromJson(answer));
      case 'chat_poll_answers_changed':
        final messageId = (data['messageId'] as num?)?.toInt();
        if (messageId == null) return;
        _reloadAnswers(messageId).catchError((Object e) {
          debugPrint('[chat_messages_controller.dart] poll $messageId: $e');
        });
      case 'chat_poll_closed':
        final messageId = (data['messageId'] as num?)?.toInt();
        final poll = _messages[messageId]?.message.poll;
        if (messageId == null || poll == null) return;
        _changePoll(messageId, (poll) => poll.copyWith(closed: true));
        if (!poll.resultsAfterClose) return;
        _reloadAnswers(messageId).catchError((Object e) {
          debugPrint('[chat_messages_controller.dart] poll $messageId: $e');
        });
      case 'chat_channel_changed':
        _reloadEvents()
            .then((_) {
              _keepWindow();
              notifyListeners();
            })
            .catchError((Object e) {
              debugPrint(
                '[chat_messages_controller.dart] channel $channelId: $e',
              );
            });
    }
  }

  static int _idOf(ChatTimelineEntry entry) => switch (entry) {
    ChatTimelineMessage(:final message) => message.id,
    ChatTimelineSystem(:final event) => event.id,
  };
}

/// One question's tally while [ChatMessagesController.pollItemFor] walks the
/// answers.
class _QuestionTally {
  _QuestionTally(this.question)
    : counts = List.filled(question.options.length, 0),
      ratings = List.filled(question.scale, 0);

  final ChatPollQuestion question;
  final List<int> counts;
  final List<String> texts = [];
  final List<int> ratings;
  ChatPollAnswer? mine;

  void add(ChatPollAnswer answer) {
    switch (question.type) {
      case ChatPollType.single || ChatPollType.multiple:
        for (final choice in answer.choices) {
          if (choice >= 0 && choice < counts.length) counts[choice]++;
        }
      case ChatPollType.text:
        texts.add(answer.text);
      case ChatPollType.number:
        final number = answer.number;
        if (number != null) texts.add(number);
      case ChatPollType.date:
        final date = answer.date;
        if (date != null) texts.add(date);
      case ChatPollType.rating:
        final rating = answer.rating;
        if (rating != null && rating >= 1 && rating <= ratings.length) {
          ratings[rating - 1]++;
        }
    }
  }

  ChatPollQuestionItem get item => ChatPollQuestionItem(
    prompt: question.prompt,
    type: question.type,
    options: question.options,
    counts: counts,
    textAnswers: List.unmodifiable(texts),
    scale: question.scale,
    ratingCounts: ratings,
    myAnswer: mine,
  );
}
