// @dart=3.11
import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:quark/controllers/chat_channel_keys_controller.dart';
import 'package:quark/controllers/chat_channel_share_target.dart';
import 'package:quark/controllers/chat_keys_controller.dart';
import 'package:quark/controllers/chat_messages_controller.dart';
import 'package:quark/controllers/chat_nicknames_controller.dart';
import 'package:quark/controllers/chat_outbox_controller.dart';
import 'package:quark/controllers/chat_pins_controller.dart';
import 'package:quark/controllers/chat_plans_controller.dart';
import 'package:quark/controllers/chat_read_cache_controller.dart';
import 'package:quark/controllers/chat_reminders_controller.dart';
import 'package:quark/controllers/chat_resources_controller.dart';
import 'package:quark/controllers/chat_search_index_controller.dart';
import 'package:quark/controllers/chat_system_notices_controller.dart';
import 'package:quark/controllers/chat_unread_controller.dart';
import 'package:quark/controllers/chat_channel_previews_controller.dart';
import 'package:quark/controllers/chat_unread_mentions_controller.dart';
import 'package:quark/controllers/connection_controller.dart';
import 'package:quark/controllers/chat_voice_range_controller.dart';
import 'package:quark/controllers/chat_voice_recorder_controller.dart';
import 'package:quark/models/calendar_event.dart';
import 'package:quark/models/chat_channel.dart';
import 'package:quark/models/chat_channel_keys.dart';
import 'package:quark/models/chat_nicknames.dart';
import 'package:quark/models/chat_keys.dart';
import 'package:quark/models/chat_link_preview.dart';
import 'package:quark/models/chat_message.dart';
import 'package:quark/models/chat_outbox_entry.dart';
import 'package:quark/models/chat_plan.dart';
import 'package:quark/models/chat_search_entry.dart';
import 'package:quark/models/chat_voice_track.dart';
import 'package:quark/models/path_grant.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/auth_service.dart';
import 'package:quark/services/chat_channels_service.dart';
import 'package:quark/services/chat_collapsed_areas_store.dart';
import 'package:quark/services/chat_crypto.dart';
import 'package:quark/services/chat_identity_trust_store.dart';
import 'package:quark/services/chat_key_service.dart';
import 'package:quark/services/chat_messages_service.dart';
import 'package:quark/services/chat_names_service.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/services/link_preview_fetch.dart' as link_preview;
import 'package:quark/services/sharing_service.dart';
import 'package:quark/utils/chat_branch_suggestion.dart';
import 'package:quark/utils/chat_config.dart';
import 'package:quark/utils/chat_poll_export.dart';
import 'package:quark/utils/connection_error.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/file_browser_path_utils.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:quark/utils/search_fold.dart';
import 'package:quark/utils/voice_rooms.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// A file waiting in a composer. [voice] is what makes it a voice message.
typedef StagedChatFile = ({
  String name,
  String mime,
  Uint8List bytes,
  ChatVoiceItem? voice,
});

/// Lists the channels the signed-in account belongs to.
typedef ListChatChannelsFn = Future<List<ChatChannel>> Function();

/// Lists one channel's members.
typedef ListChatMembersFn = Future<List<ChatMember>> Function(int channelId);

/// Creates a channel with a name and a topic, anonymous or not (#2949), and an
/// optional household area (#3560).
typedef CreateChatChannelFn =
    Future<ChatChannel> Function(
      String name,
      String topic, {
      bool anonymous,
      int? areaId,
    });

/// Lists the household's chat channel areas (#3560).
typedef ListChatAreasFn =
    Future<({List<ChatChannelArea> areas, bool canManage})> Function();

/// Creates a household chat channel area (#3560).
typedef CreateChatAreaFn = Future<ChatChannelArea> Function(String name);

/// Renames a household chat channel area (#3560).
typedef RenameChatAreaFn =
    Future<ChatChannelArea> Function(int areaId, String name);

/// Reorders the household's chat channel areas (#3560).
typedef ReorderChatAreasFn =
    Future<List<ChatChannelArea>> Function(List<int> areaIds);

/// Deletes a household chat channel area (#3560).
typedef DeleteChatAreaFn = Future<void> Function(int areaId);

/// Renames the alias an account goes by in an anonymous channel, returning
/// the members as they now stand.
typedef SetChatAliasFn =
    Future<List<ChatMember>> Function(
      int channelId, {
      required int userId,
      required String alias,
    });

/// Lists the ids of the online accounts the signed-in account shares a
/// channel or direct message with (#4636).
typedef ListChatPresenceFn = Future<Set<int>> Function();

/// Opens the direct message with a set of accounts.
typedef OpenChatDirectMessageFn =
    Future<ChatChannel> Function(List<int> userIds, {int? fromChannelId});

/// Renames a channel and sets its topic, settings, or household area (#3560).
typedef UpdateChatChannelFn =
    Future<ChatChannel> Function(
      int channelId, {
      required String name,
      required String topic,
      int? slowModeSeconds,
      bool? hideHistory,
      int? areaId,
      bool clearArea,
      int? areaPosition,
    });

/// Sets how many days a channel keeps its messages, 0 for forever (#4361),
/// returning the channel and the event to sign, if the change recorded one.
typedef SetChatRetentionFn =
    Future<(ChatChannel, ChatChannelEvent?)> Function(int channelId, int days);

/// A message sent from this client that the Quark has not stored yet.
///
/// [error] is null while the send is still going out, and set when the last
/// attempt failed so [ChatController.retry] can send this one again. It is
/// not part of [ChatController.messageItems].
@immutable
class ChatPendingSend {
  /// Builds a pending send.
  const ChatPendingSend({
    required this.id,
    required this.channelId,
    required this.text,
    required this.sentAt,
    required this.clientMessageId,
    this.replyTo,
    this.rootId,
    this.alsoToChannel = false,
    this.preview,
    this.sticker,
    this.error,
  });

  /// `pending_<n>`, unique within the controller.
  final String id;

  /// The Quark's name for this send, random and the same on every attempt,
  /// so a retry after a lost response is answered with the message already
  /// stored rather than stored twice (#3531).
  final String clientMessageId;

  /// The channel it is going to.
  final int channelId;

  /// What was written.
  final String text;

  /// When it was written.
  final DateTime sentAt;

  /// The id of the message it quotes (#2426), or null.
  final int? replyTo;

  /// The message whose side conversation it is a reply in (#4348), or null
  /// for the channel.
  final int? rootId;

  /// Whether a reply in a side conversation is also posted to the channel
  /// once it is stored (#4350), as its own send quoting [rootId].
  final bool alsoToChannel;

  /// The link preview made for its first web address before it was sent
  /// (#4637), or null. A retry sends the same one.
  final ChatLinkPreview? preview;

  /// The bundled sticker it is (#4410), with [text] its fallback caption;
  /// null for a message that was written.
  final ChatStickerItem? sticker;

  /// Why the last attempt failed, for `Errors.message`; null while sending.
  final Object? error;

  /// Whether the last attempt failed.
  bool get failed => error != null;

  /// This send with [error] as its outcome.
  ChatPendingSend withError(Object? error) => ChatPendingSend(
    id: id,
    channelId: channelId,
    text: text,
    sentAt: sentAt,
    clientMessageId: clientMessageId,
    replyTo: replyTo,
    rootId: rootId,
    alsoToChannel: alsoToChannel,
    preview: preview,
    sticker: sticker,
    error: error,
  );
}

/// The chat page's state (#2421): the channels, the one open, its timeline,
/// its members, what is being sent, and whether chat is unlocked.
///
/// - [select] takes the channel id from the URL. An id that is not one of
///   [channels], `general`, or none, opens the default channel, so a stale
///   link lands somewhere rather than on an error. The page follows
///   [selectedChannel] back into the URL.
/// - Each open channel gets its own [ChatMessagesController], disposed when
///   another is picked, so plaintext never outlives the channel on screen.
/// - [send] keeps the message until the Quark stores it. While it is going
///   out, and after it fails, it stays out of [messageItems] so the page can
///   show sending or failed instead of a sent row. [retry] delivers that one
///   message again under the same [ChatPendingSend.clientMessageId], so a
///   send the Quark stored before its response was lost is not stored twice;
///   [discard] drops it.
/// - `chat_channel_changed` reloads the channel list, and the members when it
///   names the open channel. `account_changed` — an account deleted, or a
///   profile picture changed — reloads both, so a stale name or picture
///   doesn't outlive it (#2563).
/// - While [isLocked] (in a new browser tab) nothing is decrypted; [unlock]
///   takes the password and opens the channel.
/// - What the account may do comes with the channel list, as the Quark
///   worked it out ([selectedPermissions]); a `chat_channel_changed` reload
///   updates it in place. A channel listed without `read_messages` is one the
///   account only manages: it gets members but no timeline, and no wait for a
///   key that isn't coming. The set is a hint for the UI; a send the Quark
///   refuses fails like any other.
/// - [createChannel], [updateChannel], [deleteChannel] and [leaveChannel]
///   manage channels (#2422). Each reports through [isSaving] and
///   [saveError], for the dialog that asked. An admin also lists the
///   channels they are not in, as [otherChannelItems]; opening one shows its
///   members and settings but never its messages.
/// - [createChannel] makes a private channel, or one everyone reads and
///   posts in (#2501). [startConversation] opens the direct message with
///   one or a few other accounts, the same one every time for the same
///   people (#2497, #2423); [loadPeople] lists who it can be with. Direct
///   messages are listed apart, as [directMessageItems], named for their
///   people, and nothing about them is managed: not by an admin either.
/// - [toggleSearch] and [search] search the open channel on the device
///   (#2429), and [searchMatchCount] counts what matches. On native every
///   message this controller opens is saved in the
///   [ChatSearchIndexController], and [searchResults] are its matches,
///   loaded or not; [openSearchResult] goes to one. [saveOlderMessages] reads
///   the rest of the channel into it. On the web, and where the index can't be
///   kept, [searchResults] is null and [messageItems] is only the loaded
///   messages that match. The query never leaves the device, and nothing
///   requested depends on it. Changing or leaving the channel, and locking,
///   drop the search and its query.
/// - Each of [channelItems] carries its unread count, kept by the
///   [ChatUnreadController] every page shares (#2424). The page reports
///   whether the newest message is in view with [setAtBottom]; while it is,
///   the open channel's read marker follows the newest message loaded. Not
///   while locked or searching, when the newest message isn't what is shown.
/// - Each also carries how many of those unread messages mention the
///   account (#3157), which a [ChatUnreadMentionsController] this controller
///   owns reads on the device, so a channel never opened shows them.
/// - In an anonymous channel (#2949) this account is its pseudonym, the
///   channel's `selfId`: that is what marks a message, reaction or answer
///   as its own and what it is mentioned as. Accounts are named by alias,
///   pictures are never fetched for a pseudonym, and nobody is messaged
///   from the member list. A privileged viewer sees each alias's account and
///   may rename it with [setAlias].
/// - Elsewhere people go by the nickname they chose (#5386), from the
///   [ChatNicknamesController] the app shares: [nameOf], [directNameOf] and
///   [memberItems] all give it, and [mentionLabels] and [nicknamed] put it in
///   place of an `@username` when a message is drawn. The message keeps the
///   username. Whatever warns about an identity key uses [accountNameOf].
/// - A label is somebody's own line in one chat (#5386), which its members'
///   rows carry: [memberItems] and the messages show it, [setLabel] changes
///   this account's, and an admin may [clearLabel]. An anonymous channel has
///   none.
/// - [select] also takes the side conversation the URL names (#4348). The
///   open channel gets at most one more [ChatMessagesController], scoped to
///   that root, disposed when the branch closes or the channel changes.
///   One whose root turns out not to be a channel message there closes, and
///   [branchId] drops it, so the page drops it from the URL. Its replies are
///   [branchItems], [sendInBranch] posts one through the same pending sends
///   as the channel, and editing, deleting and reacting go to whichever
///   timeline holds the message.
/// - In a channel with slow mode (#4434), [slowModeUntil] is when the
///   account may post again: the Quark's word from the channel list, or
///   [ChatChannel.slowModeSeconds] after this device's last post there,
///   whichever is later. The composer counts it down instead of letting a
///   send fail.
/// - Who is online (#4636) comes from [refresh], which a reconnect's
///   `resync` runs too since the socket has no replay, and
///   `chat_presence_changed` keeps it current in between; a
///   `chat_channel_changed` fetches it again, since who shares a channel may
///   have changed. It marks [memberItems] and [directMessageItems], never
///   an anonymous channel's members, whose dot would unmask an alias.
/// - When the composer's first web address settles, [composerLinkChanged]
///   has this device fetch its preview (#4637), which the page shows as
///   [composerLinkPreview] until the user removes it, the address changes,
///   or [send] carries it, encrypted, inside the message. Only the sender's
///   device fetches, and only where [link_preview.canFetchLinkPreviews]:
///   never the web app, and never for a message being read. A fetch still
///   out when the message is sent is dropped; it never holds the send up.
///
/// - [plans] reads the calendar events the open channel's polls ask about
///   (#5639), and [postPlan] posts one, where [canPlanEvent].
///
/// Every collaborator has a real default; tests pass fakes.
class ChatController extends ChangeNotifier with SafeNotifier {
  /// Builds the controller. Call [select] with the URL's channel, then
  /// [refresh].
  ChatController({
    ListChatChannelsFn listChannels = ChatChannelsService.listChannels,
    ListChatMembersFn listMembers = ChatChannelsService.listMembers,
    ListChatChannelsFn listAllChannels = ChatChannelsService.listAllChannels,
    CreateChatChannelFn createChannel = ChatChannelsService.createChannel,
    OpenChatDirectMessageFn openDirectMessage =
        ChatChannelsService.openDirectMessage,
    UpdateChatChannelFn updateChannel = ChatChannelsService.updateChannel,
    Future<void> Function(int channelId) deleteChannel =
        ChatChannelsService.deleteChannel,
    ListChatAreasFn? listAreas,
    CreateChatAreaFn createArea = ChatMessagesService.createArea,
    RenameChatAreaFn renameArea = ChatMessagesService.renameArea,
    ReorderChatAreasFn reorderAreas = ChatMessagesService.reorderAreas,
    DeleteChatAreaFn deleteArea = ChatMessagesService.deleteArea,
    ChatCollapsedAreasStore? collapsedAreasStore,
    RemoveChatMemberFn removeMember = ChatChannelsService.removeMember,
    SetChatMemberFn setMember = ChatChannelsService.setMember,
    SetChatAliasFn setAlias = ChatChannelsService.setAlias,
    Future<void> Function(int channelId, String label) setLabel =
        ChatNamesService.setLabel,
    Future<void> Function(int channelId, int userId) clearLabel =
        ChatNamesService.clearLabel,
    ListChatPresenceFn listPresence = ChatChannelsService.listPresence,
    Future<SharePrincipals> Function() loadPrincipals =
        SharingService.principals,
    Future<bool> Function(int channelId)? ensureKeys,
    Future<void> Function(int channelId)? regenerateKeys,
    SignMemberChangeFn? signMemberChange,
    SetChatRetentionFn setRetention = ChatChannelsService.setRetention,
    Future<void> Function(ChatChannelEvent event)? signEvent,
    void Function(List<ChatChannel> channels)? rememberChannels,
    bool Function()? isAdmin,
    ChatMessagesController Function(int channelId)? messagesFor,
    ChatMessagesController Function(int channelId, int rootId)? branchFor,
    bool Function()? isUnlocked,
    bool Function()? needsRecoveryPhraseWrap,
    Future<void> Function(String password)? unlock,
    bool Function(int channelId)? isWaitingForKey,
    Listenable? keyChanges,
    int? Function()? currentUserId,
    Stream<FileEvent>? events,
    DateTime Function()? now,
    ChatUnreadController? unread,
    ChatUnreadMentionsController? unreadMentions,
    ChatSearchIndexController? searchIndex,
    ChatChannelPreviewsController? previews,
    ChatPinsController? pins,
    ChatPlansController? plans,
    ChatResourcesController? resources,
    ChatSystemNoticesController? systemNotices,
    ChatNicknamesController? nicknames,
    String Function()? deviceKey,
    Future<String?> Function(Uint8List bytes, String fileName) saveBytes =
        FilesService.saveBytesToFile,
    Future<List<String>> Function(
          String folder,
          String name,
          List<int> bytes, {
          bool keepBoth,
        })
        uploadBytes =
        FilesService.uploadBytes,
    Future<ChatLinkPreview?> Function(Uri url)? fetchLinkPreview,
    bool? canFetchLinkPreviews,
    ChatIdentityTrustStore? trustStore,
    Set<int> Function(int channelId)? keyMismatchesIn,
    Future<ChatPublicKeys?> Function(int userId)? fetchUserKeys,
    ChatPublicKeys? Function()? selfPublicKeys,
    ChatCrypto? Function()? crypto,
    ChatOutboxController? outbox,
    ChatRemindersController? reminders,
    ChatReadCacheController? readCache,
    ConnectionMode? Function()? connectionMode,
    Listenable? connectionChanges,
    Future<void> Function()? checkConnection,
  }) : _listChannels = listChannels,
       _listMembers = listMembers,
       _listAllChannels = listAllChannels,
       _createChannel = createChannel,
       _openDirectMessage = openDirectMessage,
       _updateChannel = updateChannel,
       _deleteChannel = deleteChannel,
       _listAreas =
           listAreas ??
           (identical(listChannels, ChatChannelsService.listChannels)
               ? ChatMessagesService.fetchAreas
               : () async =>
                     (areas: const <ChatChannelArea>[], canManage: false)),
       _createArea = createArea,
       _renameArea = renameArea,
       _reorderAreas = reorderAreas,
       _deleteArea = deleteArea,
       _collapsedAreasStore =
           collapsedAreasStore ?? ChatCollapsedAreasStore.instance,
       _removeMember = removeMember,
       _setMember = setMember,
       _setAlias = setAlias,
       _setLabel = setLabel,
       _clearLabel = clearLabel,
       _listPresence = listPresence,
       _loadPrincipals = loadPrincipals,
       _ensureKeys =
           ensureKeys ?? ChatChannelKeysController.instance.ensureKeys,
       _regenerateKeys =
           regenerateKeys ?? ChatChannelKeysController.instance.regenerate,
       _signMemberChange =
           signMemberChange ??
           ChatChannelKeysController.instance.signMemberChange,
       _setRetention = setRetention,
       _signEvent = signEvent ?? ChatChannelKeysController.instance.signEvent,
       _rememberChannels =
           rememberChannels ??
           ChatChannelKeysController.instance.rememberChannels,
       _isAdmin = isAdmin ?? (() => AppSettings.instance.isAdmin.value),
       _messagesFor =
           messagesFor ??
           ((channelId) => ChatMessagesController(channelId: channelId)),
       _branchFor =
           branchFor ??
           ((channelId, rootId) =>
               ChatMessagesController(channelId: channelId, rootId: rootId)),
       _isUnlocked =
           isUnlocked ?? (() => ChatKeysController.instance.isUnlocked),
       _needsRecoveryPhraseWrap =
           needsRecoveryPhraseWrap ??
           (() => ChatKeysController.instance.needsRecoveryPhraseWrap),
       _unlock =
           unlock ??
           (isUnlocked == null
               ? AuthService.unlockSessionKeys
               : ChatKeysController.instance.unlock),
       _isWaitingForKey =
           isWaitingForKey ?? ChatChannelKeysController.instance.isWaiting,
       _keyChanges =
           keyChanges ??
           Listenable.merge([
             ChatKeysController.instance,
             ChatChannelKeysController.instance,
           ]),
       _currentUserId =
           currentUserId ?? (() => AppSettings.instance.userId.value),
       _nicknameSource = nicknames ?? ChatNicknamesController.instance,
       _now = now ?? DateTime.now,
       _unread = unread ?? ChatUnreadController.instance,
       _searchIndex = searchIndex ?? ChatSearchIndexController.instance,
       _deviceKey = deviceKey ?? (() => AppSettings.instance.activeHost ?? ''),
       _saveBytes = saveBytes,
       _uploadBytes = uploadBytes,
       _fetchLinkPreview = fetchLinkPreview ?? link_preview.fetchLinkPreview,
       _canFetchLinkPreviews =
           canFetchLinkPreviews ?? link_preview.canFetchLinkPreviews,
       _trustStore = trustStore ?? ChatIdentityTrustStore.instance,
       _keyMismatchesIn =
           keyMismatchesIn ??
           ChatChannelKeysController.instance.keyMismatchesIn,
       _fetchUserKeys = fetchUserKeys ?? ChatKeyService.fetchForUser,
       _selfPublicKeys =
           selfPublicKeys ??
           (() => ChatKeysController.instance.identity?.publicKeys),
       _crypto = crypto ?? (() => ChatKeysController.instance.crypto),
       _outbox =
           outbox ??
           (messagesFor == null ? ChatOutboxController.instance : null),
       _reminders = reminders ?? ChatRemindersController.instance,
       _readCache = readCache ?? ChatReadCacheController.instance,
       _connectionMode =
           connectionMode ?? (() => ConnectionController.instance.mode),
       _connectionChanges = connectionChanges ?? ConnectionController.instance,
       _checkConnection =
           checkConnection ?? ConnectionController.instance.check {
    _unreadMentions =
        unreadMentions ?? ChatUnreadMentionsController(unread: _unread);
    _previews = previews ?? ChatChannelPreviewsController();
    _pins = pins ?? ChatPinsController();
    this.plans = plans ?? ChatPlansController();
    _resources = resources ?? ChatResourcesController();
    _systemNotices = systemNotices ?? ChatSystemNoticesController(now: _now);
    _wasUnlocked = _isUnlocked();
    _keyChanges.addListener(_onKeysChanged);
    _trustStore.addListener(notifyListeners);
    _unread.addListener(notifyListeners);
    _unreadMentions.addListener(notifyListeners);
    _previews.addListener(notifyListeners);
    _pins.addListener(notifyListeners);
    this.plans.addListener(notifyListeners);
    _resources.addListener(notifyListeners);
    _systemNotices.addListener(notifyListeners);
    _nicknameSource.addListener(notifyListeners);
    _searchIndex.addListener(_onSearchIndexChanged);
    _connectionChanges.addListener(_onConnectionChanged);
    final activeOutbox = _outbox;
    if (activeOutbox != null) {
      activeOutbox.addListener(notifyListeners);
      _outboxStoredSub = activeOutbox.storedMessages.listen(_onOutboxStored);
    }
    _reminders.addListener(notifyListeners);
    _events = (events ?? EventsService.instance.events).listen(_onEvent);
  }

  /// The most characters the Quark takes in a channel's name.
  static const maxNameLength = 64;

  /// The most characters the Quark takes in a channel's topic.
  static const maxTopicLength = 512;

  /// The most characters the Quark takes in an alias (#2949).
  static const maxAliasLength = 32;

  /// The most characters the Quark takes in a label (#5386).
  static const maxLabelLength = 32;

  /// The most characters the Quark takes in a household area's name (#3560).
  static const maxAreaNameLength = 48;

  /// The URL segment that means the default channel, as `/chat` redirects to.
  static const defaultChannelSlug = 'general';

  /// The body of a message whose key is there but whose ciphertext won't open
  /// under it.
  static const unreadableBody =
      "This message couldn't be opened. It may have been changed after it "
      'was sent.';

  final Future<ChatLinkPreview?> Function(Uri url) _fetchLinkPreview;
  final bool _canFetchLinkPreviews;
  final ChatIdentityTrustStore _trustStore;
  final Set<int> Function(int channelId) _keyMismatchesIn;
  final Future<ChatPublicKeys?> Function(int userId) _fetchUserKeys;
  final ChatPublicKeys? Function() _selfPublicKeys;
  final ChatCrypto? Function() _crypto;
  final ChatOutboxController? _outbox;
  final ChatRemindersController _reminders;

  /// What this device keeps of the channels, members and messages it has
  /// read, shown when the Quark is out of reach (#5430).
  final ChatReadCacheController _readCache;
  final ConnectionMode? Function() _connectionMode;
  final Listenable _connectionChanges;
  final Future<void> Function() _checkConnection;
  StreamSubscription<ChatMessage>? _outboxStoredSub;
  bool _isCheckingConnection = false;
  Object? _outboxEnqueueError;

  /// The first web address in the composer, as it last reported it.
  Uri? _composerLink;

  /// The preview of [_composerLink], once fetched.
  ChatLinkPreview? _composerPreview;

  /// Waits for [_composerLink] to settle before fetching.
  Timer? _linkPreviewWait;

  /// Moves on with every change, so a fetch that lost the race is dropped.
  int _linkPreviewGeneration = 0;

  /// Addresses whose card the user removed, which aren't fetched again until
  /// the message goes or the channel changes.
  final Set<String> _removedPreviews = {};

  /// The preview to show above the composer (#4637), or null.
  ChatLinkPreviewItem? get composerLinkPreview => _composerPreview?.toItem();

  /// The composer's first web address became [url], null when it has none.
  /// After [ChatConfig.linkPreviewDebounce] without another change, this
  /// device fetches its preview, where it makes them at all. A failed fetch
  /// shows nothing.
  void composerLinkChanged(Uri? url) {
    if (url == _composerLink) return;
    _composerLink = url;
    final had = _composerPreview != null;
    _stopLinkPreview();
    if (had) notifyListeners();
    if (url == null ||
        !_canFetchLinkPreviews ||
        _removedPreviews.contains(url.toString())) {
      return;
    }
    final generation = _linkPreviewGeneration;
    _linkPreviewWait = Timer(ChatConfig.linkPreviewDebounce, () async {
      ChatLinkPreview? preview;
      try {
        preview = await _fetchLinkPreview(url);
      } on Object catch (e) {
        debugPrint('chat: no link preview: $e');
      }
      if (isDisposed ||
          generation != _linkPreviewGeneration ||
          preview == null) {
        return;
      }
      _composerPreview = preview;
      notifyListeners();
    });
  }

  /// Takes the composer's preview off; the message goes out as plain text.
  void removeComposerLinkPreview() {
    final preview = _composerPreview;
    if (preview == null) return;
    _removedPreviews.add(preview.url);
    _stopLinkPreview();
    notifyListeners();
  }

  /// Drops the composer's preview and any fetch for it.
  void _stopLinkPreview() {
    _linkPreviewWait?.cancel();
    _linkPreviewWait = null;
    _linkPreviewGeneration++;
    _composerPreview = null;
  }

  /// Forgets the composer's address, its preview and the removed ones, as
  /// after a send or on another channel.
  void _resetLinkPreview() {
    _stopLinkPreview();
    _composerLink = null;
    _removedPreviews.clear();
  }

  /// Unsent composer text for this app session, keyed by Quark and channel.
  /// It outlives the page and the controller. Nothing is written to disk.
  static final Map<(String, int), String> _sessionDrafts = {};

  final ListChatChannelsFn _listChannels;
  final ListChatPresenceFn _listPresence;

  /// The online accounts this account may see (#4636).
  Set<int> _online = const {};
  final ListChatMembersFn _listMembers;
  final ListChatChannelsFn _listAllChannels;
  final CreateChatChannelFn _createChannel;
  final OpenChatDirectMessageFn _openDirectMessage;
  final UpdateChatChannelFn _updateChannel;
  final Future<void> Function(int channelId) _deleteChannel;
  final ListChatAreasFn _listAreas;
  final CreateChatAreaFn _createArea;
  final RenameChatAreaFn _renameArea;
  final ReorderChatAreasFn _reorderAreas;
  final DeleteChatAreaFn _deleteArea;
  final ChatCollapsedAreasStore _collapsedAreasStore;
  final RemoveChatMemberFn _removeMember;
  final SetChatMemberFn _setMember;
  final SetChatAliasFn _setAlias;
  final Future<void> Function(int channelId, String label) _setLabel;
  final Future<void> Function(int channelId, int userId) _clearLabel;
  final Future<SharePrincipals> Function() _loadPrincipals;
  final Future<bool> Function(int channelId) _ensureKeys;
  final Future<void> Function(int channelId) _regenerateKeys;
  final SignMemberChangeFn _signMemberChange;
  final SetChatRetentionFn _setRetention;
  final Future<void> Function(ChatChannelEvent event) _signEvent;

  /// Hands each channel list to the keys controller, which publishes this
  /// account's keys for every anonymous channel in it (#2949).
  final void Function(List<ChatChannel> channels) _rememberChannels;
  final bool Function() _isAdmin;
  final ChatMessagesController Function(int channelId) _messagesFor;
  final ChatMessagesController Function(int channelId, int rootId) _branchFor;
  final bool Function() _isUnlocked;
  final bool Function() _needsRecoveryPhraseWrap;
  final Future<void> Function(String password) _unlock;
  final bool Function(int channelId) _isWaitingForKey;
  final Listenable _keyChanges;
  final int? Function() _currentUserId;
  final ChatNicknamesController _nicknameSource;
  final DateTime Function() _now;
  final ChatUnreadController _unread;
  final ChatSearchIndexController _searchIndex;

  /// The Quark these drafts belong to. The active host, unless a test
  /// names one, so two Quarks on this device do not share a channel's text.
  final String Function() _deviceKey;
  final Future<String?> Function(Uint8List bytes, String fileName) _saveBytes;
  final Future<List<String>> Function(
    String folder,
    String name,
    List<int> bytes, {
    bool keepBoth,
  })
  _uploadBytes;

  late final ChatUnreadMentionsController _unreadMentions;

  /// Each channel's newest message, opened on this device, for the channel
  /// list (#4675).
  late final ChatChannelPreviewsController _previews;

  /// The calendar events the open channel's polls ask about (#5639).
  late final ChatPlansController plans;

  /// The open channel's shared pinned messages (#5498).
  late final ChatPinsController _pins;

  /// The open channel's shared pinned messages controller (#5498).
  ChatPinsController get pins => _pins;

  /// The open channel's standing resources (#5538).
  late final ChatResourcesController _resources;

  /// The open channel's standing resources controller (#5538).
  ChatResourcesController get resources => _resources;

  /// The open channel's local system notices and household notice settings (#5551).
  late final ChatSystemNoticesController _systemNotices;

  /// The open channel's local system notices controller (#5551).
  ChatSystemNoticesController get systemNotices => _systemNotices;

  /// Eligible named, non-DM, non-anonymous target channels for household system
  /// notices (`general` first, #5551).
  List<ChatNoticeChannelOption> get noticeTargetChannelOptions => [
    for (final c in _channels)
      if (!c.isDirect && !c.anonymous)
        ChatNoticeChannelOption(
          id: '${c.id}',
          name: c.name,
          isDefault: c.isDefault,
        ),
  ];
  late final StreamSubscription<FileEvent> _events;

  String? _requested = defaultChannelSlug;
  List<ChatChannel> _channels = const [];
  List<ChatChannelArea> _areas = const [];
  bool _canManageAreasFromServer = false;
  bool _isLoadingChannels = false;
  Object? _channelsError;
  ChatChannel? _selected;
  bool _isChannelMissing = false;
  bool _channelsLoaded = false;

  /// Whether [_channels] is the list kept on this device, because the Quark
  /// was out of reach when it was last read (#5430).
  bool _channelsFromCache = false;
  ChatMessagesController? _messages;
  int? _requestedBranch;
  ChatMessagesController? _branch;
  bool _isLoadingOlderInBranch = false;
  bool _isBranchAtBottom = false;
  bool _isLoadingOlder = false;
  bool _isAtBottom = false;
  bool _isOnScreen = true;
  bool _isSearching = false;
  String _searchQuery = '';

  /// The text of each message of the open channel already handed to
  /// [_searchIndex], null for a deleted one, so only a change is saved.
  final Map<int, String?> _savedTexts = {};

  /// Whether [_readHistory] is running, the lowest id it has compared, and
  /// why the last [saveOlderMessages] failed.
  bool _isReadingHistory = false;
  int? _checkedFrom;
  Object? _saveOlderError;

  /// Whether this search already compared the saved messages, or tried to.
  bool _checkTried = false;
  List<ChatMember> _members = const [];
  bool _isLoadingMembers = false;
  Object? _membersError;
  final Set<String> _expandedGroupIds = {};
  bool _isMemberListOpen = false;
  List<ChatPendingSend> _pending = const [];
  int _nextPending = 0;
  bool _wasUnlocked = false;
  bool _isUnlocking = false;
  Object? _unlockError;
  bool _isCheckingKey = false;
  bool _isSaving = false;
  Object? _saveError;
  SharePrincipals _principals = const SharePrincipals();
  bool _isLoadingPeople = false;
  Object? _peopleError;

  /// The channels, `general` first.
  List<ChatChannel> get channels => _channels;

  /// The household's chat channel areas in display order (#3560).
  List<ChatChannelArea> get areas => _areas;

  /// Whether the signed-in account can create, rename, reorder and delete
  /// household areas (#3560): an admin, or a holder of `manage_channel` on any
  /// named channel.
  bool get canManageAreas =>
      _canManageAreasFromServer ||
      _isAdmin() ||
      _channels.any(
        (c) =>
            !c.isDirect && c.permissions.contains(ChatPermission.manageChannel),
      );

  String get _collapsedAreasHost {
    final key = _deviceKey();
    return key.isNotEmpty ? key : apiBaseUrl;
  }

  /// Whether household area [areaId] is collapsed for this reader on this Quark.
  bool isAreaCollapsed(int areaId) {
    final userId = _currentUserId() ?? 0;
    if (userId <= 0) return false;
    return _collapsedAreasStore
        .readSync(_collapsedAreasHost, userId)
        .contains(areaId);
  }

  /// Collapses or expands household area [areaId] locally for this reader (#3560).
  Future<void> toggleAreaCollapsed(String areaId) async {
    final parsed = int.tryParse(areaId);
    final userId = _currentUserId() ?? 0;
    if (parsed == null || parsed <= 0 || userId <= 0) return;
    final host = _collapsedAreasHost;
    final current = {..._collapsedAreasStore.readSync(host, userId)};
    if (!current.remove(parsed)) {
      current.add(parsed);
    }
    await _collapsedAreasStore.write(host, userId, current);
    notifyListeners();
  }

  /// Household areas for `QuarkChannelList` (#3560): non-managers receive only
  /// areas holding at least one channel visible to them.
  List<ChatChannelAreaItem> get areaItems {
    final manager = canManageAreas;
    return [
      for (final a in _areas)
        if (manager ||
            _channels.any((c) => c.isMember && !c.isDirect && c.areaId == a.id))
          ChatChannelAreaItem(
            id: '${a.id}',
            name: a.name,
            isCollapsed: isAreaCollapsed(a.id),
          ),
    ];
  }

  /// Whether the channel list is loading.
  bool get isLoadingChannels => _isLoadingChannels;

  /// Why the channel list didn't load, for `Errors.message`.
  Object? get channelsError => _channelsError;

  /// The open channel, null until the list loads, when there are none, or
  /// when [isChannelMissing].
  ChatChannel? get selectedChannel => _selected;

  /// Whether the channel the URL asked for isn't one this account can open:
  /// no such channel, or one it isn't in (#2499). Nothing opens in its place,
  /// so a shared link never lands on the wrong channel unannounced. False
  /// until the channels load, and for a channel that was open and went away,
  /// such as one just deleted or left, which falls back to the default.
  bool get isChannelMissing => _isChannelMissing;

  /// The open channel's members.
  List<ChatMember> get members => _members;

  /// Whether the members are loading.
  bool get isLoadingMembers => _isLoadingMembers;

  /// Why the members didn't load, for `Errors.message`.
  Object? get membersError => _membersError;

  /// The groups whose accounts the member list shows.
  Set<String> get expandedGroupIds => Set.unmodifiable(_expandedGroupIds);

  /// How many accounts are in the open channel, each counted once whether it
  /// is named or in a group.
  int get memberCount => {
    for (final m in _members)
      if (m.userId case final id?) id else ...m.users.map((u) => u.id),
  }.length;

  /// Whether the member sheet is showing in the collapsed layout.
  bool get isMemberListOpen => _isMemberListOpen;

  /// The open channel's sends the Quark has not stored, oldest first.
  ///
  /// One with [ChatPendingSend.failed] is waiting on the user. The rest are
  /// still going out. None of them are in [messageItems].
  List<ChatPendingSend> get outboundSends => [
    for (final p in _pending)
      if (p.channelId == _selected?.id && p.rootId == null) p,
  ];

  /// The open side conversation's sends the Quark has not stored, as
  /// [outboundSends] is the channel's.
  List<ChatPendingSend> get branchOutboundSends => [
    for (final p in _pending)
      if (p.rootId != null && p.rootId == _branch?.rootId) p,
  ];

  /// The open channel's outbound messages ready for `ChatOutboxRow`, oldest
  /// first (#3702). Backed by the durable [ChatOutboxController] in the app,
  /// and by in-memory [_pending] in tests that inject a fake timeline without
  /// an outbox.
  List<ChatOutboxItem> get outboundItems {
    final channelId = _selected?.id;
    if (channelId == null) return const [];
    final outbox = _outbox;
    if (outbox != null) {
      final mismatchNames = [for (final m in keyMismatches) m.name];
      return [
        for (final entry in outbox.entriesFor(channelId))
          outbox.itemFor(
            entry,
            keyMismatchNames: mismatchNames,
            shown: nicknamed,
          ),
      ];
    }
    return [for (final send in outboundSends) _itemFromPending(send)];
  }

  /// The open side conversation's outbound messages ready for `ChatOutboxRow`,
  /// oldest first (#3702).
  List<ChatOutboxItem> get branchOutboundItems {
    final channelId = _selected?.id;
    final rootId = _branch?.rootId;
    if (channelId == null || rootId == null) return const [];
    final outbox = _outbox;
    if (outbox != null) {
      final mismatchNames = [for (final m in keyMismatches) m.name];
      return [
        for (final entry in outbox.entriesFor(channelId, rootId: rootId))
          outbox.itemFor(
            entry,
            keyMismatchNames: mismatchNames,
            shown: nicknamed,
          ),
      ];
    }
    return [for (final send in branchOutboundSends) _itemFromPending(send)];
  }

  ChatOutboxItem _itemFromPending(ChatPendingSend send) => ChatOutboxItem(
    id: send.id,
    text: nicknamed(send.text),
    state: send.failed
        ? ChatOutboxItemState.failed
        : ChatOutboxItemState.sending,
    statusLabel: Errors.chatOutboxSending,
    error: send.failed ? Errors.message(send.error, 'send the message') : null,
    canCopyToDraft: send.sticker == null,
  );

  /// Whether the Quark is currently out of reach according to
  /// `ConnectionController`.
  bool get isOffline => _connectionMode() == ConnectionMode.offline;

  /// Whether what is on screen is what this device kept the last time it
  /// reached the Quark (#5430): the channel list, the open channel's
  /// messages, or both. Always false on the web, which keeps none.
  bool get isShowingSavedMessages =>
      _channelsFromCache || (_messages?.isFromCache ?? false);

  /// Whether a user-triggered reconnect check is currently running.
  bool get isCheckingConnection => _isCheckingConnection;

  /// Error from the most recent enqueue refusal (for example when the outbox
  /// hits its entry/size cap), cleared on the next send or dismissal.
  Object? get outboxEnqueueError => _outboxEnqueueError;

  /// Clears [outboxEnqueueError].
  void clearOutboxEnqueueError() {
    if (_outboxEnqueueError == null) return;
    _outboxEnqueueError = null;
    notifyListeners();
  }

  /// Primary plain-language sentence for `ChatOutboxOfflineBanner`, or null
  /// when no offline/storage banner should show (#3702).
  ///
  /// Follows the design doc's banner precedence so banners never stack on a
  /// phone: **Chat locked** wins first, then **Identity key mismatch** /
  /// **Waiting for a channel key**, then **Quark out of reach**, then degraded
  /// storage when unsent messages are present.
  String? get offlineBannerMessage {
    if (isLocked ||
        keyMismatches.isNotEmpty ||
        encryptionStatus == ChatEncryptionStatus.waitingForKey) {
      return null;
    }
    if (isShowingSavedMessages) return Errors.chatOfflineShowingSaved;
    if (isOffline) return Errors.chatOfflineBanner;
    final outbox = _outbox;
    if (outbox != null &&
        !outbox.isStorageAvailable &&
        outbox.pendingCount > 0) {
      return Errors.chatOutboxStorageUnavailable;
    }
    return null;
  }

  /// Optional supporting sentence under [offlineBannerMessage] (for example
  /// the web tab-lifetime notice or keystore unavailability).
  String? get offlineBannerDetail {
    if (!isOffline || offlineBannerMessage == null) return null;
    final outbox = _outbox;
    if (outbox == null) return null;
    if (!outbox.isStorageAvailable) return Errors.chatOutboxStorageUnavailable;
    if (outbox.isWebStorage) return Errors.chatOfflineWebNotice;
    return null;
  }

  /// Plain-language waiting-count summary for `ChatOutboxOfflineBanner` when
  /// messages are waiting to send, or null when the outbox is empty (#3702).
  String? get offlineBannerPendingLabel {
    final count = _outbox?.pendingCount ?? 0;
    if (count <= 0) return null;
    return Errors.chatOutboxPendingSummary(count);
  }

  /// Probes the Quark again and flushes the durable outbox if reachable.
  Future<void> tryReconnect() async {
    if (_isCheckingConnection) return;
    _isCheckingConnection = true;
    notifyListeners();
    try {
      await _checkConnection();
      await _outbox?.flush(clearPauses: true);
      if (!isOffline) await refresh();
    } finally {
      _isCheckingConnection = false;
      notifyListeners();
    }
  }

  /// The side conversation the URL names (#4348), as a message id: the one
  /// [select] asked for until it proves not to be a channel message here.
  String? get branchId => _requestedBranch?.toString();

  /// Whether a side conversation is open beside the channel.
  bool get isBranchOpen => _branch != null;

  /// The message the open side conversation branches from, as the channel
  /// draws it: from the channel's loaded timeline, so it follows edits and
  /// deletions, or as the side conversation read it. Null while it loads,
  /// and when none is open.
  ChatMessageItem? get branchParent {
    final branch = _branch;
    final rootId = branch?.rootId;
    if (branch == null || rootId == null) return null;
    final held =
        _messages?.entries
            .whereType<ChatTimelineMessage>()
            .where((e) => e.message.id == rootId)
            .firstOrNull ??
        branch.root;
    return held == null
        ? null
        : itemFor(
            held,
            nameOf,
            me: _selfId,
            now: _now(),
            nicknames: _nicknames,
            namesInBody: true,
            labelOf: labelOf,
            planItemOf: plans.itemFor,
          );
  }

  /// The open side conversation's replies for `QuarkMessageList`, newest
  /// first.
  List<ChatMessageItem> get branchItems {
    final me = _selfId;
    final channelId = _selected?.id;
    final newestOwn = _newestOwnIn(_branch?.entries ?? const []);
    return [
      for (final entry in (_branch?.entries ?? const []).reversed)
        itemFor(
          entry,
          nameOf,
          me: me,
          nicknames: _nicknames,
          labelOf: labelOf,
          isSaved: _branch?.isSaved,
          isPinned: _pins.isPinned,
          hasReminder: channelId == null
              ? null
              : (id) => _reminders.hasReminder(channelId, id),
          deliveryLabel: entry is ChatTimelineMessage
              ? _deliveryLabelOf(entry.message.id, newestOwn)
              : null,
        ),
    ];
  }

  /// Whether the open side conversation's replies are loading, first page
  /// or older.
  bool get isLoadingBranch =>
      (_branch?.isLoading ?? false) || _isLoadingOlderInBranch;

  /// Why the open side conversation's replies didn't load, for
  /// `Errors.message`.
  Object? get branchError => _branch?.error;

  /// Whether replies older than those loaded may exist.
  bool get hasOlderInBranch => _branch?.hasOlder ?? false;

  /// Whether the message being edited is a reply in the side conversation,
  /// whose composer then holds it, rather than the channel's.
  bool get isEditingInBranch => _editingInBranch;
  bool _editingInBranch = false;

  /// Whether chat needs the password before anything can be read: on web
  /// after a reload.
  bool get isLocked => !_isUnlocked();

  /// Whether the signed-in account's chat keys are missing a recovery-phrase
  /// wrap and the page should offer to add one (#3530).
  bool get needsRecoveryPhraseWrap => _needsRecoveryPhraseWrap();

  /// Whether [unlock] is running.
  bool get isUnlocking => _isUnlocking;

  /// Why the last [unlock] failed, for `Errors.message`.
  Object? get unlockError => _unlockError;

  /// Whether a channel is being created, changed, deleted or left.
  bool get isSaving => _isSaving;

  /// Why the last of those failed, for `Errors.chatChannel`; cleared when the
  /// next one starts.
  Object? get saveError => _saveError;

  /// The accounts a conversation can be started with, everyone but this
  /// one, for `QuarkStartConversationDialog`. Empty until [loadPeople].
  List<PrincipalItem> get people => [
    for (final u in _principals.users)
      if (u.id != _currentUserId())
        PrincipalItem(
          kind: PrincipalKind.user,
          id: u.id,
          name: _nicknameSource.nicknames.pickerName(u.id, u.username),
        ),
  ];

  /// Whether [loadPeople] is running.
  bool get isLoadingPeople => _isLoadingPeople;

  /// Why [people] didn't load, for `Errors.message`.
  Object? get peopleError => _peopleError;

  /// Whether the signed-in account is an admin, who may manage any channel.
  bool get isAdmin => _isAdmin();

  /// What this account may do as a manager of the open channel: every
  /// permission for an admin, who may manage any named channel, and
  /// otherwise its own set. The member list and the share sheet offer
  /// changes from it. A direct message has nothing to manage, so its own
  /// set, which manages nothing, is all an admin gets there too.
  Set<ChatPermission> get managingPermissions =>
      isAdmin && !(_selected?.isDirect ?? false)
      ? ChatPermission.values.toSet()
      : selectedPermissions;

  /// Whether the open channel's name, topic and deletion are offered: to a
  /// holder of `manage_channel`, and to admins.
  bool get canManageSelected =>
      _selected != null &&
      managingPermissions.contains(ChatPermission.manageChannel);

  /// Whether the open channel's auto-delete period can be changed (#4361):
  /// by either person in a direct message, and elsewhere by whoever may
  /// rename it.
  bool get canSetRetention => switch (_selected) {
    null => false,
    final c when c.isDirect => c.isMember,
    _ => canManageSelected,
  };

  /// Whether the open channel's members can be changed: by a holder of
  /// `manage_members`, and by admins.
  bool get canManageMembers =>
      _selected != null &&
      managingPermissions.contains(ChatPermission.manageMembers);

  /// Whether the open channel can be left: by a member with a row of their
  /// own, except in `general` and a direct message, whose people never
  /// change. Leaving removes that row, so someone in only
  /// through a group has nothing to remove.
  bool get canLeaveSelected {
    final channel = _selected;
    final me = _selfId;
    return channel != null &&
        channel.isMember &&
        !channel.isDefault &&
        !channel.isDirect &&
        _members.any((m) => m.isAccount(me));
  }

  /// Whether the open channel is anonymous (#2949).
  bool get isSelectedAnonymous => _selected?.anonymous ?? false;

  /// Whether the member list offers to rename aliases: in an anonymous
  /// channel, every member's own, and everyone's to whoever manages its
  /// members. The list picks the rows from `managingPermissions` and
  /// [currentUserKey].
  bool get canEditAliases => isSelectedAnonymous;

  /// Whether the member list offers to message someone: never in an
  /// anonymous channel, whose members a member knows only by pseudonym.
  bool get canMessageMembers => !isSelectedAnonymous;

  /// Whether the member list offers identity key verification (#2748):
  /// non-anonymous channels while chat is unlocked.
  bool get canVerifyMembers => !isSelectedAnonymous && !isLocked;

  /// Current local trust status for account [userId] (#2748).
  ChatMemberTrustStatus trustStatusFor(int userId) =>
      _trustStore.statusFor(userId);

  /// Members in the open channel whose identity key changed unexpectedly
  /// (#2748), by username, sorted by account id. Empty in anonymous channels or while
  /// locked.
  List<({int userId, String name})> get keyMismatches {
    final channel = _selected;
    if (channel == null || channel.anonymous || isLocked) return const [];
    final ids = <int>{..._keyMismatchesIn(channel.id)};
    final selfId = _currentUserId();
    for (final m in _members) {
      final uid = m.userId;
      if (uid != null &&
          uid > 0 &&
          uid != selfId &&
          _trustStore.hasMismatch(uid)) {
        ids.add(uid);
      }
      for (final u in m.users) {
        if (u.id > 0 && u.id != selfId && _trustStore.hasMismatch(u.id)) {
          ids.add(u.id);
        }
      }
    }
    final sorted = ids.toList()..sort();
    return [for (final id in sorted) (userId: id, name: accountNameOf(id))];
  }

  /// Fetches [userId]'s published public keys, checks them against the local
  /// trust store, and computes the shared 60-digit safety number (#2748).
  /// Returns null when [userId] has not published chat keys yet, and throws
  /// a [MessageException] saying they need to update the app when their keys
  /// lack the X-Wing key the safety number covers since #5244.
  Future<
    ({ChatPublicKeys keys, String safetyNumber, ChatMemberTrustStatus status})?
  >
  loadMemberVerification(int userId) async {
    final selfId = _currentUserId();
    final selfKeys = _selfPublicKeys();
    final crypto = _crypto();
    if (selfId == null || selfKeys == null || crypto == null) {
      throw StateError('chat is locked');
    }
    final otherKeys = await _fetchUserKeys(userId);
    if (otherKeys == null) return null;
    if (otherKeys.kemPublicKey == null) {
      throw MessageException(
        Errors.chatMemberAppOutdated(accountNameOf(userId)),
      );
    }
    await _trustStore.observePublicKeys(userId, otherKeys);
    final number = crypto.safetyNumber(
      selfUserId: selfId,
      selfKeys: selfKeys,
      otherUserId: userId,
      otherKeys: otherKeys,
    );
    return (
      keys: otherKeys,
      safetyNumber: number,
      status: _trustStore.statusFor(userId),
    );
  }

  /// Marks [keys] as verified for [userId] on this device, clearing any
  /// mismatch and re-running key sync on affected channels so pending grants
  /// can proceed (#2748).
  Future<void> markMemberVerified(int userId, ChatPublicKeys keys) async {
    final affected = <int>{
      for (final c in _channels)
        if (c.canRead && _keyMismatchesIn(c.id).contains(userId)) c.id,
      if (_selected case final c? when c.canRead) c.id,
    };
    await _trustStore.markVerified(userId, keys);
    for (final channelId in affected) {
      try {
        await _ensureKeys(channelId);
      } catch (e) {
        debugPrint('chat: channel $channelId keys after verify: $e');
      }
    }
  }

  /// Clears the verified flag for [userId] while keeping its local key pin
  /// (#2748).
  Future<void> clearMemberVerification(int userId) =>
      _trustStore.clearVerification(userId);

  /// The signed-in account's id, never a pseudonym.
  int? get accountId => _currentUserId();

  /// The id this account goes by in the open channel: its pseudonym in an
  /// anonymous one, its account id elsewhere.
  int? get _selfId => _selected?.selfId ?? _currentUserId();

  /// Whether the open channel's messages are loading, first page or older.
  bool get isLoadingMessages =>
      (_messages?.isLoading ?? false) || _isLoadingOlder;

  /// Why the open channel's messages didn't load, for `Errors.message`.
  Object? get messagesError => _messages?.error;

  /// Whether older messages may exist.
  bool get hasOlderMessages => _messages?.hasOlder ?? false;

  /// Whether there is anything to search: a channel this account reads is
  /// open and chat is unlocked.
  bool get canSearch => _messages != null && !isLocked;

  /// Whether a poll can be posted in the open channel: it is read and
  /// written in, and its key is here (#3894).
  bool get canPostPoll =>
      canSearch &&
      selectedPermissions.contains(ChatPermission.sendMessages) &&
      !isWaitingForKey;

  /// Whether an event can be planned in the open channel (#5639): a poll can
  /// be posted, this account has Calendar, and every account reads the
  /// channel, because every account sees the event in Calendar. Never in an
  /// anonymous channel, where the event would name who planned it.
  bool get canPlanEvent {
    final channel = _selected;
    return canPostPoll &&
        plans.hasCalendar &&
        channel != null &&
        !channel.isDirect &&
        !channel.anonymous &&
        _members.any(
          (m) =>
              m.builtin && m.permissions.contains(ChatPermission.readMessages),
        );
  }

  /// Whether the signed-in member may pin or unpin messages in the open
  /// channel (#5498): any Member, Moderator, or Owner who reads the channel.
  bool get canPinSelected =>
      canSearch &&
      (selectedPermissions.contains(ChatPermission.sendMessages) ||
          selectedPermissions.contains(ChatPermission.deleteMessages) ||
          selectedPermissions.contains(ChatPermission.manageChannel));

  /// Whether the signed-in member may attach or remove standing resources in
  /// the open channel (#5538): a reader who holds `manage_channel` (or an
  /// admin reading a non-DM channel).
  bool get canManageResourcesSelected => canSearch && canManageSelected;

  /// Whether the open channel's search bar is showing (#2429).
  bool get isSearching => _isSearching;

  /// How many messages match the [search] query: [searchResults], or the
  /// loaded ones without them. Null while not searching or while the query is
  /// blank, when [messageItems] is the whole timeline.
  int? get searchMatchCount => searchResults?.length ?? _searchMatches?.length;

  /// Whether search covers the messages saved on this device, rather than
  /// only the ones loaded.
  bool get searchesSaved => _searchIndex.isOpen;

  /// The open channel's saved messages that match the [search] query, newest
  /// first; null without a query, or without [searchesSaved]. While the saved
  /// messages are being compared with the Quark's ([isReadingHistory]), only
  /// the ones already compared, so a message deleted while this device was
  /// away doesn't show.
  List<ChatSearchEntry>? get searchResults {
    final channel = _selected;
    if (!_isSearching ||
        !searchesSaved ||
        channel == null ||
        _searchQuery.trim().isEmpty) {
      return null;
    }
    final results = _searchIndex.search(
      channel.id,
      _nicknames.toUsernames(_searchQuery),
    );
    final from = _checkedFrom;
    return from == null ? results : results.where((r) => r.id >= from).toList();
  }

  /// Whether the open channel has older messages search doesn't cover yet,
  /// which [saveOlderMessages] would save.
  bool get canSaveOlderMessages {
    final messages = _messages;
    return messages != null &&
        messages.hasOlder &&
        searchesSaved &&
        !_searchIndex.isFull &&
        !_searchIndex.isComplete(messages.channelId);
  }

  /// Whether the open channel's older messages are being read for search.
  bool get isReadingHistory => _isReadingHistory;

  /// Why [saveOlderMessages] stopped, for `Errors.message`.
  Object? get saveOlderError => _saveOlderError;

  /// The loaded messages whose decrypted text contains the [search] query,
  /// whatever the case or accent, oldest first, matched against the text as
  /// a reader sees it, without its Markdown (#4408), so `lunch` finds
  /// `**lunch**`; null when there is no query. A sticker matches by its name
  /// (#4410), so `cat` finds the waving cat. A message
  /// waiting for its key, one that won't open, a deleted one and a system
  /// line have no text to match.
  // ponytail: scans the loaded window on each read; cache it if a long channel
  // stutters.
  List<ChatTimelineMessage>? get _searchMatches {
    final needle = foldForSearch(_nicknames.toUsernames(_searchQuery.trim()));
    if (!_isSearching || needle.isEmpty) return null;
    return [
      for (final entry in _messages?.entries ?? const <ChatTimelineEntry>[])
        if (entry is ChatTimelineMessage &&
            entry.state == ChatMessageState.ready &&
            foldForSearch(_searchTextOf(entry)).contains(needle))
          entry,
    ];
  }

  /// What search matches [entry] against: a sticker's name, a poll's
  /// question, or the text without its Markdown.
  static String _searchTextOf(ChatTimelineMessage entry) {
    final sticker = entry.sticker;
    if (sticker != null) return ChatStickers.fallbackText(sticker);
    return entry.question?.prompt ?? ChatMarkdown.plainText(entry.text ?? '');
  }

  /// Whether this account reads the open channel but has no grant of its
  /// current key, so it can't send yet. Never for a channel it only manages:
  /// no key is coming.
  bool get isWaitingForKey {
    final channel = _selected;
    return channel != null && channel.canRead && _isWaitingForKey(channel.id);
  }

  /// Whether [checkKey] is running.
  bool get isCheckingKey => _isCheckingKey;

  /// Whether [regenerateKey] is running.
  bool get isRegeneratingKey => _isRegeneratingKey;

  bool _isRegeneratingKey = false;

  /// Whether this admin can mint a new key for the open channel (#3455).
  /// A member never can, and a channel that is not waiting has no key to
  /// replace.
  bool get canRegenerateKey => isAdmin && isWaitingForKey;

  /// Creates the next key for the open channel and grants it to every member
  /// with published chat keys. Returns the failure, or null. Does nothing
  /// unless [canRegenerateKey].
  Future<Object?> regenerateKey() async {
    final channel = _selected;
    if (channel == null || !canRegenerateKey || _isRegeneratingKey) {
      return null;
    }
    _isRegeneratingKey = true;
    notifyListeners();
    try {
      await _regenerateKeys(channel.id);
      return null;
    } catch (e) {
      return e;
    } finally {
      if (!isDisposed) {
        _isRegeneratingKey = false;
        notifyListeners();
      }
    }
  }

  /// Where the open channel's encryption stands, for `QuarkEncryptionNotice`
  /// (#2495), most urgent first: [isWaitingForKey]; the newest key event
  /// unverified; or older messages waiting on a key this account was never
  /// given. Null when there is nothing to say, and for a channel it only
  /// manages, which has no timeline.
  ChatEncryptionStatus? get encryptionStatus {
    if (isWaitingForKey) return ChatEncryptionStatus.waitingForKey;
    final entries = _messages?.entries ?? const <ChatTimelineEntry>[];
    final newestKey = entries
        .whereType<ChatTimelineSystem>()
        .where((e) => e.event.kind == ChatChannelEvent.keyCreated)
        .lastOrNull;
    if (newestKey != null && newestKey.isUnverified) {
      return ChatEncryptionStatus.unverifiedKey;
    }
    return entries.any(
          (e) =>
              e is ChatTimelineMessage && e.state == ChatMessageState.waiting,
        )
        ? ChatEncryptionStatus.unreadableHistory
        : null;
  }

  /// Looks for the open channel's key now, rather than waiting for a member
  /// to share it, through [isCheckingKey]. A failure leaves the channel
  /// waiting, as it was.
  Future<void> checkKey() async {
    final channel = _selected;
    if (channel == null || _isCheckingKey) return;
    _isCheckingKey = true;
    notifyListeners();
    try {
      await _ensureKeys(channel.id);
    } catch (e) {
      debugPrint('chat: no key yet for channel ${channel.id}: $e');
    } finally {
      _isCheckingKey = false;
      notifyListeners();
    }
  }

  /// What this account may do in the open channel, empty with none open.
  Set<ChatPermission> get selectedPermissions =>
      _selected?.permissions ?? const {};

  /// The signed-in account's id as the message list carries authors: its
  /// pseudonym in an anonymous channel.
  String? get currentUserKey => _selfId?.toString();

  /// When slow mode next lets this account post in the open channel (#4434),
  /// replies included, or null when it may post now: slow mode is off, the
  /// account is exempt, or its wait is over.
  DateTime? get slowModeUntil => _slowModeUntil(_selected);

  /// When slow mode next lets this account post in [channel], as
  /// [slowModeUntil] is for the open one.
  DateTime? _slowModeUntil(ChatChannel? channel) {
    if (channel == null || !channel.slowModeApplies) return null;
    final posted = _postedAt[channel.id];
    final ours = posted?.add(Duration(seconds: channel.slowModeSeconds));
    final until = switch ((channel.nextPostAt, ours)) {
      (final a?, final b?) => a.isAfter(b) ? a : b,
      (final a, final b) => a ?? b,
    };
    return until != null && until.isAfter(_now()) ? until : null;
  }

  /// When this device last posted in each channel, for [slowModeUntil].
  final Map<int, DateTime> _postedAt = {};

  /// Why the composer is closed beyond what `QuarkMessageComposer` works out
  /// from [selectedPermissions] and [isWaitingForKey]: no channel open.
  String? get composerDisabledReason =>
      _selected == null ? 'Pick a channel to write in it.' : null;

  /// The id of the newest of [entries], oldest first, that this account wrote.
  int? _newestOwnIn(List<ChatTimelineEntry> entries) {
    final me = _selfId;
    for (final entry in entries.reversed) {
      if (entry is ChatTimelineMessage && entry.message.authorId == me) {
        return entry.message.id;
      }
    }
    return null;
  }

  /// The delivery mark of [messageId]. A plain "Sent" shows only on
  /// [newestOwn], since it means everything before it was sent too (#5985); one
  /// that carries times always shows.
  String? _deliveryLabelOf(int messageId, int? newestOwn) {
    final label = _outbox?.deliveryLabelFor(messageId);
    return label == Errors.chatOutboxSent && messageId != newestOwn
        ? null
        : label;
  }

  /// The open channel's stored timeline for `QuarkMessageList`, newest first.
  /// While a search query is set, only the messages that match it
  /// ([searchMatchCount]). A send the Quark has not stored yet is omitted;
  /// see [outboundSends].
  List<ChatMessageItem> get messageItems {
    final channel = _selected;
    final messages = _messages;
    if (channel == null || messages == null) return const [];
    final me = _selfId;
    final entries = messages.entries;
    final byId = {
      for (final e in entries.whereType<ChatTimelineMessage>()) e.message.id: e,
    };
    final matches = _searchMatches;
    final newestOwn = _newestOwnIn(entries);
    return [
      for (final entry in (matches ?? entries).reversed)
        itemFor(
          entry,
          nameOf,
          me: me,
          nicknames: _nicknames,
          labelOf: labelOf,
          planItemOf: plans.itemFor,
          isSaved: messages.isSaved,
          isPinned: _pins.isPinned,
          hasReminder: (id) => _reminders.hasReminder(channel.id, id),
          quoted: (id) => byId[id],
          mentionsMeIn: (rootId) =>
              _unreadMentions.mentionsInBranch(rootId) > 0,
          deliveryLabel: entry is ChatTimelineMessage
              ? _deliveryLabelOf(entry.message.id, newestOwn)
              : null,
          pictureSizeOf: messages.pictureSizeOf,
        ),
      // A fork's line opens its timeline, under the oldest message (#2423).
      // The app draws it from the channel: it is no message, so nothing
      // counts it as unread, and a search never matches it.
      if (matches == null && channel.forked && !messages.hasOlder)
        ChatMessageItem(
          id: forkLineId,
          authorId: '${channel.createdBy}',
          authorName: forkOpener(channel),
          sentAt: (channel.createdAt ?? DateTime.now()).toLocal(),
          body: forkSentence(forkOpener(channel)),
          kind: ChatMessageKind.system,
        ),
    ];
  }

  /// The id of the line that opens a forked direct message's timeline.
  static const forkLineId = 'dm_forked';

  /// What that line says, naming the account that started the
  /// conversation, [opener].
  static String forkSentence(String opener) =>
      '$opener started this conversation by adding people to an earlier '
      'one. Messages from before stay there.';

  /// Who started forked direct message [channel]: `Someone` once their
  /// account is gone.
  String forkOpener(ChatChannel channel) {
    final id = channel.createdBy;
    return id == null ? 'Someone' : nameOf(id);
  }

  /// The named channels this account is in, for `QuarkChannelList`, each
  /// with what it may do there and its newest message (#4675).
  List<ChatChannelItem> get channelItems => [
    for (final c in _channels)
      if (c.isMember && !c.isDirect)
        ChatChannelItem(
          id: '${c.id}',
          name: c.name,
          isPrivate: c.isPrivate,
          permissions: c.permissions,
          unreadCount: _unreadOf(c.id),
          mentionCount: _unreadMentions.countOf(c.id),
          preview: _previewOf(c),
          lastActivity: _previews.lastActivityOf(c.id)?.toLocal(),
          areaId: c.isDefault || c.areaId == null ? null : '${c.areaId}',
        ),
  ];

  /// The direct messages this account is in, for `QuarkChannelList`, each
  /// named for the other people in it, with its newest message (#4675).
  List<ChatChannelItem> get directMessageItems => [
    for (final c in _channels)
      if (c.isDirect)
        ChatChannelItem(
          id: '${c.id}',
          name: directNameOf(c),
          isPrivate: true,
          isDirect: true,
          unreadCount: _unreadOf(c.id),
          mentionCount: _unreadMentions.countOf(c.id),
          preview: _previewOf(c),
          lastActivity: _previews.lastActivityOf(c.id)?.toLocal(),
          isOnline: c.members.any(
            (m) => m.id != _currentUserId() && isOnline(m.id),
          ),
        ),
  ];

  String? _previewOf(ChatChannel channel) {
    final line = _previews.previewOf(channel.id);
    return line == null ? null : _nicknamesIn(channel).inText(line);
  }

  /// Channel [channelId]'s badge: its unread messages, the replies in side
  /// conversations this account is involved in, and those in any other that
  /// mention it (#4349).
  int _unreadOf(int channelId) =>
      _unread.countOf(channelId) + _unreadMentions.extraUnreadOf(channelId);

  /// What direct message [channel] is called here: the other people in it.
  String directNameOf(ChatChannel channel) =>
      channel.directName(_currentUserId(), _nicknamesIn(channel));

  /// The nicknames shown in [channel]: none in an anonymous one, where text
  /// like a username may be an alias.
  ChatNicknames _nicknamesIn(ChatChannel? channel) =>
      channel?.anonymous ?? false
      ? ChatNicknames.none
      : _nicknameSource.nicknames;

  /// The nicknames shown in the open channel.
  ChatNicknames get _nicknames => _nicknamesIn(_selected);

  /// [text], from a message in the open channel, with each member it mentions
  /// named as they are shown.
  String nicknamed(String text) => _nicknames.inText(text);

  /// [nicknamed] for a message in channel [channelId]; unchanged when that
  /// isn't listed, since it might be anonymous.
  String nicknamedIn(int channelId, String text) {
    final channel = _channels.where((c) => c.id == channelId).firstOrNull;
    return channel == null ? text : _nicknamesIn(channel).inText(text);
  }

  /// Reads everyone's nickname again. Never throws.
  Future<void> refreshNicknames() => _nicknameSource.refresh();

  /// The account [memberId] names in [memberItems], under a group or not, or
  /// null when it isn't there.
  ChatMemberItem? memberNamed(String memberId) => memberItems
      .expand((m) => [m, ...m.members])
      .where((m) => m.id == memberId)
      .firstOrNull;

  /// Everyone's nicknames, for the dialog that changes this account's.
  ChatNicknamesController get nicknameSource => _nicknameSource;

  /// Whether the member list offers this account its own nickname (#5422):
  /// where it may label itself, on a Quark that has nicknames.
  bool get canEditNickname => canEditLabel && _nicknameSource.isSupported;

  /// Whether the member list offers to clear nicknames: to an admin, and never
  /// in an anonymous channel, which shows none.
  bool get canClearNicknames => isAdmin && !isSelectedAnonymous;

  /// Clears the nickname of member [memberId], an id from [memberItems] or an
  /// account under a group there. Null when it worked, otherwise why it
  /// didn't, for `Errors.message`.
  Future<Object?> clearNickname(String memberId) async {
    final userId = int.tryParse(memberId);
    if (userId == null) return null;
    try {
      await _nicknameSource.clear(userId);
      return null;
    } catch (e) {
      return e;
    }
  }

  /// What [channel] is called in a sentence: the other people in a direct
  /// message, `#name` for a channel.
  String titleOf(ChatChannel channel) =>
      channel.isDirect ? directNameOf(channel) : '#${channel.name}';

  /// What channel [channelId] is called in a sentence, as [titleOf] says,
  /// or `Chat` when it isn't listed.
  String channelNameOf(int channelId) {
    final channel = _channels.where((c) => c.id == channelId).firstOrNull;
    return channel == null ? 'Chat' : titleOf(channel);
  }

  /// For an admin, the channels they are not in, for `QuarkChannelList`'s
  /// other channels.
  List<ChatChannelItem> get otherChannelItems => [
    for (final c in _channels)
      if (!c.isMember && !c.isDirect)
        ChatChannelItem(id: '${c.id}', name: c.name, isPrivate: c.isPrivate),
  ];

  /// Whether account [userId] is online, as far as this account may see
  /// (#4636). Nobody is while the Quark is out of reach: what was last heard
  /// would be a stale green dot (#5430).
  bool isOnline(int userId) => !isOffline && _online.contains(userId);

  /// The members for `QuarkMemberList`: accounts by their id, groups as
  /// `group_<id>` with their accounts under them, each account marked when
  /// it is online. An account with a nickname is named by it, with the
  /// username beside it. In an anonymous channel accounts are named by alias,
  /// with the username beside it for a viewer who sees it, and none is marked
  /// online.
  List<ChatMemberItem> get memberItems {
    final anonymous = isSelectedAnonymous;
    final selfId = _currentUserId();
    final names = _nicknames;
    bool online(int? userId) =>
        !anonymous && userId != null && isOnline(userId);
    ChatMemberTrustStatus? trustOf(int? userId) =>
        anonymous || userId == null || userId <= 0 || userId == selfId
        ? null
        : _trustStore.statusFor(userId);
    ChatMemberUser? account(ChatMember m) =>
        m.userId == null ? null : m.accounts.first;
    return [
      for (final m in _members)
        ChatMemberItem(
          id: m.userId != null ? '${m.userId}' : 'group_${m.groupId}',
          name: switch (account(m)) {
            null => m.name,
            final a => names.nameOf(a),
          },
          accountName: switch (account(m)) {
            null => null,
            final a => names.accountNameOf(a),
          },
          label: m.label,
          isGroup: m.groupId != null,
          permissions: m.permissions,
          isOnline: online(m.userId),
          trustStatus: trustOf(m.userId),
          members: [
            for (final u in m.users)
              ChatMemberItem(
                id: '${u.id}',
                name: names.nameOf(u),
                accountName: names.accountNameOf(u),
                label: u.label,
                isOnline: online(u.id),
                trustStatus: trustOf(u.id),
              ),
          ],
        ),
    ];
  }

  /// The names an `@mention` in the open channel resolves to (#2623): every
  /// account that reads it, alone or through a group, in alphabetical order.
  /// A mention is only the text `@name` inside the encrypted message, so
  /// this list is all that decides what counts as one.
  List<String> get mentionNames => _members.mentionNames;

  /// The nickname to show for each of [mentionNames] that has one (#5386).
  Map<String, String> get mentionLabels => _nicknames.mentionLabels(_members);

  /// The authors, as `ChatMessageItem.authorId`s, whose `@everyone` mentions
  /// every member of the open channel (#4293): those holding
  /// [ChatPermission.mentionEveryone] in the member list.
  Set<String> get mentionEveryoneAuthorIds => {
    for (final id in _members.userIdsHolding(ChatPermission.mentionEveryone))
      '$id',
  };

  /// The signed-in account's name as it is in [mentionNames], which a
  /// message has to mention to be highlighted. Null when the account is not
  /// among the open channel's members.
  String? get currentUserName => _members.nameOfUser(_selfId);

  /// The name to show for account [userId], an account id or, in an
  /// anonymous channel, a pseudonym: from the members, its alias there or its
  /// nickname elsewhere, or a stand-in for an account no longer in the channel.
  String nameOf(int userId) => _nameOf(userId, _nicknames, _members);

  /// [nameOf] without nicknames: the username, for whatever says whose
  /// identity key it is about.
  String accountNameOf(int userId) =>
      _nameOf(userId, ChatNicknames.none, _members);

  String _nameOf(
    int userId,
    ChatNicknames nicknames,
    List<ChatMember> members,
  ) {
    if (userId == 0) return 'Deleted account';
    if (members.accountOf(userId) case final account?) {
      return nicknames.nameOf(account);
    }
    if (userId == _currentUserId()) {
      return nicknames.of(userId) ?? AppSettings.instance.username ?? 'You';
    }
    return 'Former member';
  }

  /// Account [userId]'s profile picture version, from the members; null when
  /// it has none or isn't listed, and always in an anonymous channel, whose
  /// ids are pseudonyms no picture is fetched for (#2949).
  int? avatarVersionOf(int userId) {
    if (isSelectedAnonymous) return null;
    if (_members.accountOf(userId) case final account?) {
      return account.avatarUpdatedAt;
    }
    return userId == _currentUserId()
        ? AppSettings.instance.avatarUpdatedAt.value
        : null;
  }

  /// Opens channel [channelId] from the URL: an id or [defaultChannelSlug].
  /// Null, a phone's channel list (#4232), opens none. One that isn't listed
  /// opens nothing and sets [isChannelMissing]. [branchId] is the side conversation the URL
  /// names, opened beside it (#4348); null, or one that isn't a message id,
  /// opens none.
  void select(String? channelId, {String? branchId, String? messageId}) {
    _requested = channelId;
    _requestedBranch = int.tryParse(branchId ?? '');
    final targetChannel = int.tryParse(channelId ?? '');
    final targetMessage = int.tryParse(messageId ?? '');
    if (targetChannel != null && targetMessage != null) {
      _jumpTo = (
        channelId: targetChannel,
        messageId: targetMessage,
        rootId: _requestedBranch,
      );
    } else if ('${_jumpTo?.channelId}' != channelId) {
      _jumpTo = null;
    }
    _applySelection();
    notifyListeners();
  }

  /// Reloads the channels, the open channel's members, and anything the
  /// timeline missed.
  Future<void> refresh() async {
    unawaited(_loadPresence());
    await _loadChannels();
    final messages = _messages;
    final branch = _branch;
    await Future.wait([
      _loadMembers(),
      if (messages != null && !isLocked) messages.catchUp(),
      if (branch != null && !isLocked) branch.catchUp(),
    ]);
  }

  /// Records whether the open channel's newest message is in view, as the
  /// message list reports it, and moves the read marker to it when it is.
  /// The list repeats itself; a repeat does nothing.
  // ponytail: a list at the bottom counts as read even while the app is in
  // the background; gate on the app lifecycle if that proves wrong.
  void setAtBottom(bool isAtBottom) {
    if (isAtBottom == _isAtBottom) return;
    _isAtBottom = isAtBottom;
    _markRead();
  }

  /// Records whether the page is on screen, rather than under a file opened
  /// from it. What arrives in between stays unread until it is back (#5728).
  void setOnScreen(bool isOnScreen) {
    _isOnScreen = isOnScreen;
    _markRead();
  }

  /// Opens the open channel's search, or closes it and forgets the query.
  /// Does nothing without [canSearch].
  void toggleSearch() {
    if (!_isSearching && !canSearch) return;
    final opening = !_isSearching;
    _closeSearch();
    _isSearching = opening;
    notifyListeners();
    _checkSaved();
  }

  /// Closes the search and goes to message [messageId], one of
  /// [searchResults], loading back to it when it isn't loaded.
  void openSearchResult(int messageId) {
    final channel = _selected;
    if (channel == null) return;
    _closeSearch();
    jumpTo(channel.id, messageId);
  }

  /// Reads the open channel back to its first message and saves it for
  /// search. It stops when the channel closes or chat locks, and a failure
  /// lands in [saveOlderError]; what was read by then stays saved.
  Future<void> saveOlderMessages() => _readHistory(toStart: true);

  /// Compares the saved messages older than the loaded ones with the Quark's,
  /// once per search and connection, so deletions and edits this device
  /// missed land. It starts when the search opens, never from the query.
  void _checkSaved() {
    final messages = _messages;
    if (!_isSearching ||
        _checkTried ||
        messages == null ||
        messages.isLoading ||
        _searchIndex.isChecked(messages.channelId)) {
      return;
    }
    unawaited(_readHistory(toStart: false));
  }

  /// Reads history back from the oldest loaded message into [_searchIndex]:
  /// to the channel's beginning with [toStart], else to the oldest one saved.
  Future<void> _readHistory({required bool toStart}) async {
    final messages = _messages;
    final index = _searchIndex;
    if (messages == null || _isReadingHistory || !index.isOpen || isLocked) {
      return;
    }
    final channelId = messages.channelId;
    // With none loaded, a channel that has none at all keeps none saved.
    var before =
        messages.oldestMessageId ??
        (messages.hasOlder ? null : (index.newestIn(channelId) ?? 0) + 1);
    if (before == null) return;
    _checkTried = true;
    _isReadingHistory = true;
    _saveOlderError = null;
    _checkedFrom = before;
    notifyListeners();
    try {
      while (toStart
          ? !index.isFull && before! > 0
          : before! > (index.oldestIn(channelId) ?? before)) {
        final page = messages.hasOlder
            ? await messages.readHistory(before: before)
            : const <ChatTimelineMessage>[];
        if (isDisposed || _messages != messages || !index.isOpen || isLocked) {
          return;
        }
        final from = page.length < ChatMessagesService.maxPage
            ? 0
            : page.first.message.id;
        index.replaceRange(
          channelId,
          page.map(_searchEntryOf).nonNulls,
          from: from,
          before: before,
        );
        before = from;
        _checkedFrom = from;
        notifyListeners();
      }
      index.markChecked(channelId);
    } catch (e) {
      debugPrint('chat: history of channel $channelId not read: $e');
      if (toStart && _messages == messages) _saveOlderError = e;
    } finally {
      if (_messages == messages) {
        _isReadingHistory = false;
        _checkedFrom = null;
        notifyListeners();
      }
    }
  }

  /// What the index keeps of [entry], or null when it has no text to match.
  static ChatSearchEntry? _searchEntryOf(ChatTimelineMessage entry) {
    if (entry.state != ChatMessageState.ready) return null;
    final text = _searchTextOf(entry).trim();
    return text.isEmpty
        ? null
        : ChatSearchEntry(
            id: entry.message.id,
            authorId: entry.message.authorId,
            sentAt: entry.message.createdAt,
            text: text,
          );
  }

  /// Hands the open channel's messages that opened, changed or were deleted
  /// since the last call to [_searchIndex].
  void _saveForSearch() {
    final messages = _messages;
    if (messages == null || isLocked || !_searchIndex.isOpen) {
      _savedTexts.clear();
      return;
    }
    final opened = <ChatSearchEntry>[];
    final removed = <int>[];
    for (final entry in messages.entries.whereType<ChatTimelineMessage>()) {
      final id = entry.message.id;
      final isDeleted = entry.state == ChatMessageState.deleted;
      if (!isDeleted && entry.state != ChatMessageState.ready) continue;
      final text = isDeleted ? null : entry.text;
      // The same string, not an equal one: an edit's event drops the message
      // from the index, so even an unchanged text has to be saved again.
      if (_savedTexts.containsKey(id) && identical(_savedTexts[id], text)) {
        continue;
      }
      _savedTexts[id] = text;
      final saved = _searchEntryOf(entry);
      if (saved == null) {
        removed.add(id);
      } else {
        opened.add(saved);
      }
    }
    if (opened.isEmpty && removed.isEmpty) return;
    _searchIndex.putAll(messages.channelId, opened, removed: removed);
  }

  void _onSearchIndexChanged() {
    _saveForSearch();
    _checkSaved();
    notifyListeners();
  }

  /// Searches the open channel for [query], on the device: [searchResults],
  /// or [messageItems] without them, become the matches. A blank one shows
  /// everything again.
  void search(String query) {
    if (!_isSearching) return;
    _searchQuery = query;
    notifyListeners();
  }

  /// Loads the page of messages before the oldest shown, or the first page
  /// again when that failed. Repeats while one is out are ignored, since the
  /// list asks on every scroll near the top.
  Future<void> loadOlder() async {
    final messages = _messages;
    if (messages == null || _isLoadingOlder) return;
    _isLoadingOlder = true;
    notifyListeners();
    try {
      if (messages.error != null && messages.entries.isEmpty) {
        await messages.open();
      } else {
        await messages.loadOlder();
      }
    } finally {
      _isLoadingOlder = false;
      notifyListeners();
    }
  }

  /// The unsent text for [channelId] on this device, or empty when there
  /// is none. Kept for the app session, including after this controller
  /// is disposed.
  String draftFor(int channelId) =>
      _sessionDrafts[(_deviceKey(), channelId)] ?? '';

  /// Remembers [text] as [channelId]'s draft on this device. Empty [text]
  /// discards that draft and leaves every other channel's draft in place.
  void setDraft(int channelId, String text) {
    final key = (_deviceKey(), channelId);
    if (text.isEmpty) {
      _sessionDrafts.remove(key);
    } else {
      _sessionDrafts[key] = text;
    }
  }

  /// The file picked in each channel and not yet sent (#5198), by channel
  /// id. In memory only: it lives as long as this controller.
  final Map<int, StagedChatFile> _stagedAttachments = {};

  /// The voice messages recorded and not yet sent (#5837), by
  /// [_recordingKey]. Kept for the app session like the drafts, since nobody
  /// can pick a recording again.
  static final Map<(String, int?, int), StagedChatFile> _sessionRecordings = {};

  /// The Quark, account and channel a recording in [channelId] belongs to, so
  /// the next account on this device never finds it.
  (String, int?, int) _recordingKey(int channelId) =>
      (_deviceKey(), _currentUserId(), channelId);

  /// The file waiting in [channelId]'s composer, or null when there is none.
  StagedChatFile? stagedAttachmentFor(int channelId) =>
      _stagedAttachments[channelId] ??
      _sessionRecordings[_recordingKey(channelId)];

  /// What puts a finished recording in [channelId]'s composer until
  /// [sendStagedAttachment]. It is for the account signed in now, whenever
  /// it is called, and still works after [dispose].
  void Function(RecordedVoiceMessage recorded) stageRecordingFor(
    int channelId,
  ) {
    final key = _recordingKey(channelId);
    return (recorded) {
      _sessionRecordings[key] = (
        name: recorded.name,
        mime: recorded.mime,
        bytes: recorded.bytes,
        voice: recorded.voice,
      );
      notifyListeners();
    };
  }

  /// [stagedAttachmentFor] as the composer draws it, with id `staged`.
  ChatAttachmentItem? stagedAttachmentItem(int channelId) {
    final staged = stagedAttachmentFor(channelId);
    if (staged == null) return null;
    return ChatAttachmentItem(
      id: 'staged',
      name: staged.name,
      mime: staged.mime,
      size: staged.bytes.length,
      kind: _attachmentKind(staged.mime, staged.voice),
      voice: staged.voice,
    );
  }

  /// Holds a picked file in [channelId]'s composer until
  /// [sendStagedAttachment], replacing any file already there, unless that
  /// one is uploading. Sends nothing.
  void stageAttachment(
    int channelId, {
    required String name,
    required String mime,
    required Uint8List bytes,
  }) {
    if (isSendingAttachment(channelId)) return;
    _sessionRecordings.remove(_recordingKey(channelId));
    _stagedAttachments[channelId] = (
      name: name,
      mime: mime,
      bytes: bytes,
      voice: null,
    );
    notifyListeners();
  }

  /// The channels whose staged file is uploading now.
  final Set<int> _sendingAttachments = {};

  /// Whether [channelId]'s staged file is uploading. It stays in the
  /// composer until the upload ends, and cannot be removed or sent again.
  bool isSendingAttachment(int channelId) =>
      _sendingAttachments.contains(channelId);

  /// Drops the file waiting in [channelId]'s composer, unless it is
  /// uploading. The draft stays.
  void clearStagedAttachment(int channelId) {
    if (isSendingAttachment(channelId)) return;
    _stagedAttachments.remove(channelId);
    _sessionRecordings.remove(_recordingKey(channelId));
    notifyListeners();
  }

  /// Sends the open channel's staged file, or [channelId]'s, with [caption] as
  /// its text, as one message, then drops the file.
  /// The draft is cleared when the upload
  /// starts, so text typed while it runs is the next message's. A failure
  /// keeps the file and puts [caption] back in the draft, ahead of anything
  /// typed since, for a retry. Null on success or when the file is already
  /// uploading, otherwise the failure, for `Errors.message`.
  Future<Object?> sendStagedAttachment(
    String caption, {
    int? channelId,
    DateTime? scheduledFor,
  }) async {
    channelId ??= _selected?.id;
    final recordingKey = channelId == null ? null : _recordingKey(channelId);
    final staged = channelId == null ? null : stagedAttachmentFor(channelId);
    if (channelId == null || staged == null) return StateError('no file');
    if (!_sendingAttachments.add(channelId)) return null;
    setDraft(channelId, '');
    notifyListeners();
    final error = await sendAttachment(
      name: staged.name,
      mime: staged.mime,
      bytes: staged.bytes,
      caption: caption,
      voice: staged.voice,
      channelId: channelId,
      scheduledFor: scheduledFor,
    );
    _sendingAttachments.remove(channelId);
    if (error == null) {
      _stagedAttachments.remove(channelId);
      _sessionRecordings.remove(recordingKey);
    } else {
      final typedSince = draftFor(channelId);
      setDraft(
        channelId,
        [caption, typedSince].where((t) => t.isNotEmpty).join('\n'),
      );
    }
    notifyListeners();
    return error;
  }

  /// The composer's text in channel [channelId] became [text]: kept as its
  /// draft and, while there is any and the account may send there, said as
  /// typing to the open channel (#2426).
  void composerChanged(int channelId, String text) {
    setDraft(channelId, text);
    final messages = _messages;
    if (text.isEmpty ||
        messages == null ||
        messages.channelId != channelId ||
        !selectedPermissions.contains(ChatPermission.sendMessages)) {
      return;
    }
    messages.notifyTyping();
  }

  /// The names of the others typing in the open channel now (#2426).
  List<String> get typingNames => isLocked
      ? const []
      : [
          for (final id in _messages?.typingUserIds ?? const <int>{})
            nameOf(id),
        ];

  /// Forgets every draft, recording and unloaded collapsed-area state between
  /// tests.
  @visibleForTesting
  static void clearSessionDrafts() {
    _sessionDrafts.clear();
    _sessionRecordings.clear();
    ChatCollapsedAreasStore.clearMemoryFallback();
  }

  /// Sends [text] to the open channel, showing it as pending at once. A
  /// failure keeps it in [outboundSends] with its own retry, so the composer
  /// and the channel's draft are cleared at once; every other channel's
  /// draft stays. A failed send still here when the controller is disposed
  /// goes back into its channel's draft, so leaving chat never loses it.
  ///
  /// A reply begun with [startReply] quotes its message and ends here, and
  /// so does the composer's link preview, which goes with it when it is for
  /// [text]'s first web address (#4637).
  Future<void> send(String text, {DateTime? scheduledFor}) async {
    final channel = _selected;
    if (channel == null) return;
    setDraft(channel.id, '');
    final replyTo = int.tryParse(_replyingTo?.id ?? '');
    _replyingTo = null;
    final preview = ChatMessagesController.previewFor(text, _composerPreview);
    _resetLinkPreview();
    await _queue(
      channel.id,
      text,
      replyTo: replyTo,
      preview: preview,
      scheduledFor: scheduledFor,
    );
  }

  /// Sends bundled [sticker] to the open channel as a message of its own
  /// (#4410), through the same pending sends as [send]. Only its pack, id and
  /// name go, inside the ciphertext, with `[Sticker: <name>]` as the text an
  /// older app shows; nothing is uploaded. A reply begun with [startReply]
  /// quotes its message and ends here. The draft and its link preview stay.
  Future<void> sendSticker(ChatStickerItem sticker) async {
    final channel = _selected;
    if (channel == null) return;
    final replyTo = int.tryParse(_replyingTo?.id ?? '');
    _replyingTo = null;
    await _queue(
      channel.id,
      ChatStickers.fallbackText(sticker),
      replyTo: replyTo,
      sticker: sticker,
    );
  }

  /// Whether the open side conversation's next reply also goes to the
  /// channel (#4350). Off by default, and off again after each reply and
  /// whenever the side conversation closes.
  bool get branchAlsoToChannel => _branchAlsoToChannel;
  bool _branchAlsoToChannel = false;

  /// Root ids whose side-conversation suggestion this user dismissed in each
  /// channel for this session (#4435).
  final Map<int, Set<int>> _dismissedBranchSuggestions = {};

  /// Draft text carried over from an active quote-reply when the user accepts
  /// a side-conversation suggestion (#4435), scoped to [_branchDraftRootId].
  String _branchDraft = '';
  int? _branchDraftRootId;

  /// Initial text for the open side conversation's composer, carried over when
  /// moving an in-progress quote-reply into it (#4435); empty otherwise.
  String get branchDraft =>
      _branch?.rootId != null && _branch?.rootId == _branchDraftRootId
      ? _branchDraft
      : '';

  /// A suggestion to continue repeated quote-replies in a side conversation
  /// (#4435), computed on this device from decrypted messages, or null when
  /// none applies.
  ChatBranchSuggestionItem? get branchSuggestion {
    final channel = _selected;
    final messages = _messages;
    if (channel == null ||
        messages == null ||
        isLocked ||
        isWaitingForKey ||
        _isSearching ||
        !selectedPermissions.contains(ChatPermission.sendMessages) ||
        (_editing != null && !_editingInBranch)) {
      return null;
    }
    final match = findBranchSuggestion(
      messages.entries,
      replyingToId: int.tryParse(_replyingTo?.id ?? ''),
      dismissedRootIds: _dismissedBranchSuggestions[channel.id] ?? const {},
      openBranchRootId: _branch?.rootId,
    );
    if (match == null) return null;
    final root = match.root;
    final sticker = root.sticker;
    final preview = sticker != null
        ? 'Sticker: ${sticker.name}'
        : (root.text ?? '').isNotEmpty
        ? root.text!
        : root.attachments.firstOrNull?.label ?? '';
    return ChatBranchSuggestionItem(
      rootMessageId: '${root.message.id}',
      rootAuthorName: nameOf(root.message.authorId),
      replyCount: match.replyCount,
      rootPreview: nicknamed(preview),
      isFromActiveReply: match.isFromActiveReply,
    );
  }

  /// Hides the side-conversation suggestion for [rootMessageId] in the open
  /// channel for this session (#4435).
  void dismissBranchSuggestion(String rootMessageId) {
    final channelId = _selected?.id;
    final rootId = int.tryParse(rootMessageId);
    if (channelId == null || rootId == null) return;
    (_dismissedBranchSuggestions[channelId] ??= {}).add(rootId);
    notifyListeners();
  }

  /// Accepts the current [branchSuggestion] and returns the root message id to
  /// open as a side conversation (#4435), or null when none is showing.
  ///
  /// When the user was composing a quote-reply in that chain, cancels the
  /// quote-reply and carries any unsent channel draft into [branchDraft] so
  /// nothing they typed is lost.
  String? acceptBranchSuggestion() {
    final suggestion = branchSuggestion;
    final channel = _selected;
    if (suggestion == null || channel == null) return null;
    final rootId = int.tryParse(suggestion.rootMessageId);
    if (rootId == null) return null;
    if (suggestion.isFromActiveReply) {
      final draft = draftFor(channel.id);
      if (draft.isNotEmpty) {
        _branchDraft = draft;
        _branchDraftRootId = rootId;
        setDraft(channel.id, '');
      }
      _replyingTo = null;
      notifyListeners();
    }
    return suggestion.rootMessageId;
  }

  /// Ticks or clears [branchAlsoToChannel].
  void setBranchAlsoToChannel(bool value) {
    _branchAlsoToChannel = value;
    notifyListeners();
  }

  /// Sends [text] as a reply in the open side conversation (#4348), the first
  /// of which starts it, through the same pending sends as [send].
  ///
  /// With [branchAlsoToChannel] on, the stored reply is followed by an
  /// ordinary channel message with the same text quoting the root (#4350): a
  /// send of its own, with its own client message id, so a failure there
  /// waits in [outboundSends] for retry or discard and never sends the reply
  /// twice.
  Future<void> sendInBranch(String text, {DateTime? scheduledFor}) async {
    final channel = _selected;
    final rootId = _branch?.rootId;
    if (channel == null || rootId == null) return;
    // Slow mode would refuse the channel copy right after the reply (#4434).
    final alsoToChannel =
        _branchAlsoToChannel && !(_selected?.slowModeApplies ?? false);
    _branchAlsoToChannel = false;
    _branchDraft = '';
    _branchDraftRootId = null;
    await _queue(
      channel.id,
      text,
      rootId: rootId,
      alsoToChannel: alsoToChannel,
      scheduledFor: scheduledFor,
    );
  }

  /// Adds [text] to the durable outbox (or legacy in-memory pending sends in
  /// fake-timeline tests), shows it, and delivers it.
  Future<void> _queue(
    int channelId,
    String text, {
    int? replyTo,
    int? rootId,
    bool alsoToChannel = false,
    ChatLinkPreview? preview,
    ChatStickerItem? sticker,
    DateTime? scheduledFor,
  }) async {
    final outbox = _outbox;
    if (outbox != null) {
      _outboxEnqueueError = null;
      try {
        await outbox.enqueueText(
          channelId: channelId,
          text: text,
          replyTo: replyTo,
          rootId: rootId,
          alsoToChannel: alsoToChannel,
          preview: preview,
          sticker: sticker,
          scheduledFor: scheduledFor,
        );
      } catch (e) {
        _outboxEnqueueError = e;
        // Restore non-sticker text to the channel draft if persistence was
        // refused (for example when the outbox cap is full).
        if (sticker == null && rootId == null) {
          final draft = draftFor(channelId);
          setDraft(channelId, draft.isEmpty ? text : '$text\n$draft');
        }
        notifyListeners();
      }
      return;
    }
    final pending = ChatPendingSend(
      id: 'pending_${_nextPending++}',
      channelId: channelId,
      text: text,
      sentAt: _now(),
      clientMessageId: _newClientMessageId(),
      replyTo: replyTo,
      rootId: rootId,
      alsoToChannel: alsoToChannel,
      preview: preview,
      sticker: sticker,
    );
    _pending = [..._pending, pending];
    notifyListeners();
    await _deliver(pending);
  }

  /// The open channel's side conversations (#4351), newest last reply
  /// first, once [loadBranchList] has read them. Live replies keep them in
  /// order.
  List<ChatMessageItem> get branchListItems {
    final me = _selfId;
    return [
      for (final branch in _messages?.branches ?? const <ChatTimelineMessage>[])
        itemFor(
          branch,
          nameOf,
          me: me,
          nicknames: _nicknames,
          namesInBody: true,
          mentionsMeIn: (rootId) =>
              _unreadMentions.mentionsInBranch(rootId) > 0,
        ),
    ];
  }

  /// Whether a page of [branchListItems] is loading.
  bool get isLoadingBranchList => _messages?.isLoadingBranches ?? false;

  /// Why [branchListItems] last failed to load, or null.
  Object? get branchListError => _messages?.branchesError;

  /// Whether [branchListItems] has older side conversations to load.
  bool get hasMoreBranchList => _messages?.hasMoreBranches ?? false;

  /// Reads the open channel's side conversations again from the newest, or
  /// with [more] the page after those listed.
  Future<void> loadBranchList({bool more = false}) async =>
      _messages?.loadBranches(more: more);

  /// Whether the quiet side conversations are unfolded in the list.
  bool get isQuietBranchesExpanded => _isQuietBranchesExpanded;
  bool _isQuietBranchesExpanded = false;

  /// Folds or unfolds the quiet side conversations.
  void setQuietBranchesExpanded(bool value) {
    _isQuietBranchesExpanded = value;
    notifyListeners();
  }

  /// Loads the replies before the oldest shown in the open side
  /// conversation, or the first page again when that failed. Repeats while
  /// one is out are ignored.
  Future<void> loadOlderInBranch() async {
    final branch = _branch;
    if (branch == null || _isLoadingOlderInBranch) return;
    _isLoadingOlderInBranch = true;
    notifyListeners();
    try {
      if (branch.error != null && branch.entries.isEmpty) {
        await _loadBranch(branch);
      } else {
        await branch.loadOlder();
      }
    } finally {
      _isLoadingOlderInBranch = false;
      notifyListeners();
    }
  }

  /// Sends one file to the open channel, or to [channelId], with [caption] as
  /// its text. [voice] makes it a voice message (#5837).
  ///
  /// [caption] may be empty. A blank text message is still refused by the
  /// composer; this path is the file, not that check.
  ///
  /// It goes through the outbox. A browser's holds only
  /// [ChatConfig.outboxAttachmentMaxBytesWeb], so while connected a file it
  /// has no room for is uploaded straight away instead. Null on success,
  /// otherwise the failure, for `Errors.message`.
  Future<Object?> sendAttachment({
    required String name,
    required String mime,
    required Uint8List bytes,
    String caption = '',
    ChatVoiceItem? voice,
    int? channelId,
    DateTime? scheduledFor,
  }) async {
    final target = channelId ?? _selected?.id;
    if (target == null) return StateError('no channel');
    final outbox = _outbox;
    if (outbox != null) {
      try {
        await outbox.enqueueAttachments(
          channelId: target,
          caption: caption,
          scheduledFor: scheduledFor,
          files: [
            ChatOutboxAttachmentInput(
              name: name,
              mime: mime,
              bytes: bytes,
              voice: voice,
            ),
          ],
        );
        if (scheduledFor == null) {
          _postedAt[target] = _now();
        }
        return null;
      } catch (e) {
        final noRoom =
            e is ChatOutboxAttachmentTooLargeException && e.isWebLimit ||
            e is ChatOutboxLowDiskException;
        if (!noRoom || isOffline || scheduledFor != null) return e;
      }
    }
    final open = _messages;
    final messages = open != null && open.channelId == target
        ? open
        : _messagesFor(target);
    try {
      await messages.sendAttachment(
        name: name,
        mime: mime,
        bytes: bytes,
        caption: caption,
        voice: voice,
      );
      _postedAt[target] = _now();
      return null;
    } catch (e) {
      return e;
    } finally {
      if (!identical(messages, open)) messages.dispose();
    }
  }

  /// Where message [messageId], from [messageItems] or [branchItems], can be
  /// forwarded (#4638): every channel and direct message this account may
  /// post in, and, when the message carries files, attach them in. Channels
  /// first, then direct messages. Empty for a message that can't be
  /// forwarded: a poll, a deleted one, one waiting for its key, and one
  /// that didn't open.
  List<ChatChannelItem> forwardDestinations(String messageId) {
    final held = _toForward(messageId);
    if (held == null) return const [];
    final needs = {
      ChatPermission.sendMessages,
      if (held.$2.attachments.isNotEmpty) ChatPermission.attachFiles,
    };
    final open = [
      for (final c in _channels)
        if (c.permissions.containsAll(needs)) c,
    ];
    return [
      for (final c in open)
        if (!c.isDirect)
          ChatChannelItem(id: '${c.id}', name: c.name, isPrivate: c.isPrivate),
      for (final c in open)
        if (c.isDirect)
          ChatChannelItem(
            id: '${c.id}',
            name: directNameOf(c),
            isPrivate: true,
            isDirect: true,
          ),
    ];
  }

  /// The [forwardDestinations] slow mode holds closed now (#4434), each with
  /// the sentence saying until when.
  Map<String, String> get forwardWaits => {
    for (final c in _channels)
      if (_slowModeUntil(c) case final until?)
        '${c.id}':
            'Slow mode: you can post here again at '
            '${_clock(until.toLocal())}.',
  };

  /// [at] as `HH:mm`.
  static String _clock(DateTime at) =>
      '${at.hour.toString().padLeft(2, '0')}:'
      '${at.minute.toString().padLeft(2, '0')}';

  /// Forwards a copy of message [messageId] to channel [channelId], one of
  /// [forwardDestinations] (#4638): a new message from this account there,
  /// marked forwarded, with the text, link preview and files, and nothing
  /// of who wrote the original or where. The device does it all: the text
  /// is encrypted under the destination's key and each file sealed again
  /// for it ([ChatMessagesController.forward]). Null on success, otherwise
  /// the failure, for `Errors.message`.
  Future<Object?> forward(String messageId, String channelId) async {
    final held = _toForward(messageId);
    final destination = _channels
        .where((c) => '${c.id}' == channelId)
        .firstOrNull;
    if (held == null || destination == null) {
      return StateError('nothing to forward');
    }
    final (from, entry) = held;
    final open = _messages;
    final to = open != null && open.channelId == destination.id
        ? open
        : _messagesFor(destination.id);
    try {
      await to.forward(
        text: entry.text ?? '',
        files: entry.attachments,
        preview: entry.linkPreview,
        plaintextOf: (file) => from.openAttachmentPlaintext(file.id),
      );
      _postedAt[destination.id] = _now();
      return null;
    } catch (e) {
      return e;
    } finally {
      if (!identical(to, open)) to.dispose();
    }
  }

  /// Message [messageId] in the open channel or side conversation, with the
  /// timeline that holds it, when it is one that can be forwarded: a text
  /// message that opened and is not a sticker (#4410).
  (ChatMessagesController, ChatTimelineMessage)? _toForward(String messageId) {
    for (final timeline in [?_messages, ?_branch]) {
      for (final entry in timeline.entries) {
        if (entry is ChatTimelineMessage &&
            '${entry.message.id}' == messageId &&
            entry.state == ChatMessageState.ready &&
            entry.question == null &&
            entry.sticker == null &&
            entry.message.poll == null) {
          return (timeline, entry);
        }
      }
    }
    return null;
  }

  /// Thumbnail bytes for [attachmentId] on the open channel, or null.
  Uint8List? thumbnailFor(String attachmentId) =>
      _messages?.thumbnailFor(attachmentId);

  /// Remembers the size picture [attachmentId] decoded at; see
  /// [ChatMessagesController.notePictureSize].
  void notePictureSize(String attachmentId, ({int width, int height}) size) =>
      _messages?.notePictureSize(attachmentId, size);

  /// Whether this device can't decode photo [attachmentId].
  bool decodeFailed(String attachmentId) =>
      _messages?.decodeFailed(attachmentId) ?? false;

  /// Remembers that this device can't decode photo [attachmentId].
  void noteDecodeFailed(String attachmentId) =>
      _messages?.noteDecodeFailed(attachmentId);

  /// A JPEG frame for video [attachmentId], from the message or rendered
  /// here. Null when there is no open channel or no frame.
  Future<Uint8List?> videoPreview(String attachmentId) {
    final messages = _messages;
    if (messages == null) return Future<Uint8List?>.value();
    return messages.videoPreview(attachmentId);
  }

  /// Decrypts image [attachmentId] into memory, refusing one over
  /// [ChatMessagesController.maxInlineImageBytes] before downloading it.
  Future<Uint8List> readAttachmentImage(String attachmentId) {
    final messages = _messages;
    if (messages == null) throw StateError('no channel');
    return messages.readImageAttachment(attachmentId);
  }

  /// Decrypts [attachmentId] one chunk at a time. The caller writes the
  /// chunks out; this does not collect them.
  Stream<List<int>> openAttachmentPlaintext(String attachmentId) {
    final messages = _messages;
    if (messages == null) {
      return Stream<List<int>>.error(StateError('no channel'));
    }
    return messages.openAttachmentPlaintext(attachmentId);
  }

  /// The voice messages the open channel's timeline holds, oldest first, and
  /// the id of the oldest message of any kind it holds, for
  /// [ChatVoiceRangeController].
  HeldVoiceMessages get heldVoiceMessages {
    final messages = [...?_messages?.entries.whereType<ChatTimelineMessage>()];
    return (
      oldestId: messages.isEmpty
          ? null
          : messages.map((entry) => entry.message.id).reduce(min),
      messages: [
        for (final entry in messages)
          for (final file in entry.attachments)
            if (file.voice != null)
              (
                messageId: entry.message.id,
                sentAt: entry.createdAt,
                file: file,
              ),
      ],
    );
  }

  /// What decrypts a file of the open channel, for as long as chat stays
  /// unlocked, whatever is open by then. Throws when no channel is open.
  Stream<List<int>> Function(ChatOpenAttachment file) get filePlaintextOpener {
    final messages = _messages;
    if (messages == null) throw StateError('no channel');
    return messages.openFilePlaintext;
  }

  /// Voice message [attachmentId] on the open channel and the ones played
  /// after it; see [ChatMessagesController.voiceRunFrom].
  Future<List<ChatVoiceTrack>> voiceRunFrom(String attachmentId) async {
    final messages = _messages;
    if (messages == null) return const [];
    // The channel may be left before the run is known.
    final members = _members;
    final nicknames = _nicknames;
    return [
      for (final (:messageId, :authorId, :file) in await messages.voiceRunFrom(
        attachmentId,
      ))
        ChatVoiceTrack(
          channelId: messages.channelId,
          messageId: messageId,
          author: _nameOf(authorId, nicknames, members),
          file: file,
        ),
    ];
  }

  /// Saves attachment [attachmentId] on the open channel through the platform
  /// save. Where it landed, or null when the save was canceled. Throws when
  /// there is no open channel or the file cannot be saved.
  Future<String?> saveAttachmentToDevice(String attachmentId) {
    final messages = _messages;
    if (messages == null) throw StateError('no channel');
    return messages.saveAttachmentToDevice(attachmentId);
  }

  /// Uploads attachment [attachmentId] on the open channel into [folder].
  ///
  /// [folder] is the folder the person picked. `/` is the top of their files.
  /// The file keeps its name, and a name already there is kept beside it.
  Future<void> saveAttachmentToFolder(String attachmentId, String folder) {
    final messages = _messages;
    if (messages == null) throw StateError('no channel');
    return messages.saveAttachmentToFolder(attachmentId, folder: folder);
  }

  /// Sends failed message [pendingId] again.
  Future<void> retry(String pendingId) async {
    final outbox = _outbox;
    if (outbox != null) {
      await outbox.retry(pendingId);
      return;
    }
    final pending = _pending.where((p) => p.id == pendingId).firstOrNull;
    if (pending == null || !pending.failed) return;
    final again = pending.withError(null);
    _replacePending(pendingId, again);
    notifyListeners();
    await _deliver(again);
  }

  /// Drops queued or failed message [pendingId] without sending it.
  void discard(String pendingId) {
    if (_editingOutboxId == pendingId) {
      _editingOutboxId = null;
      _editingOutboxText = '';
      _editingOutboxInBranch = false;
    }
    final outbox = _outbox;
    if (outbox != null) {
      unawaited(outbox.discard(pendingId));
      return;
    }
    _pending = [
      for (final p in _pending)
        if (p.id != pendingId) p,
    ];
    notifyListeners();
  }

  /// Cancels queued, failed, or attachment-uploading outbox message [pendingId]
  /// and deletes any staged attachment files from app storage (#3702).
  Future<bool> cancelOutbox(String pendingId) async {
    if (_editingOutboxId == pendingId) {
      _editingOutboxId = null;
      _editingOutboxText = '';
      _editingOutboxInBranch = false;
    }
    final outbox = _outbox;
    if (outbox != null) {
      final canceled = await outbox.cancel(pendingId);
      notifyListeners();
      return canceled;
    }
    discard(pendingId);
    return true;
  }

  /// Sends scheduled outbox message [pendingId] right away (#5499).
  Future<bool> sendScheduledOutboxNow(String pendingId) async {
    final outbox = _outbox;
    if (outbox == null) return false;
    final sent = await outbox.sendScheduledNow(pendingId);
    notifyListeners();
    return sent;
  }

  /// Whether [pendingId] can currently be canceled (queued, failed, or still
  /// uploading attachments before `POST /messages`).
  bool canCancelOutbox(String pendingId) {
    final outbox = _outbox;
    if (outbox == null) return false;
    final entry = outbox.entries
        .where((e) => e.clientMessageId == pendingId)
        .firstOrNull;
    if (entry == null) return false;
    if (entry.state != ChatOutboxState.sending) return true;
    return outbox.isUploadingAttachments(pendingId);
  }

  String? _editingOutboxId;
  String _editingOutboxText = '';
  bool _editingOutboxInBranch = false;

  /// The client message id of the waiting outbox entry currently being edited
  /// in the composer, or null (#3702).
  String? get editingOutboxId => _editingOutboxId;

  /// Text of the waiting outbox entry currently being edited (#3702).
  String get editingOutboxText => _editingOutboxText;

  /// Whether the waiting outbox entry being edited belongs to the open side
  /// conversation (#3702).
  bool get isEditingOutboxInBranch => _editingOutboxInBranch;

  /// Opens waiting or failed outbox entry [pendingId] in the composer for
  /// in-place editing without losing its queue slot or attachments (#3702).
  void startEditWaiting(String pendingId) {
    final outbox = _outbox;
    if (outbox == null) return;
    final entry = outbox.entries
        .where((e) => e.clientMessageId == pendingId)
        .firstOrNull;
    if (entry == null || entry.state == ChatOutboxState.sending) return;
    final preview = outbox.previewFor(entry);
    if (preview == null || preview.isSticker) return;
    _editing = null;
    _replyingTo = null;
    _editingOutboxId = pendingId;
    _editingOutboxText = preview.text;
    _editingOutboxInBranch =
        entry.rootId != null && entry.rootId == _branch?.rootId;
    notifyListeners();
  }

  /// Stops editing a waiting outbox entry without modifying it (#3702).
  void cancelEditWaiting() {
    if (_editingOutboxId == null) return;
    _editingOutboxId = null;
    _editingOutboxText = '';
    _editingOutboxInBranch = false;
    notifyListeners();
  }

  /// Saves [text] onto the waiting outbox entry being edited in place (#3702).
  /// Returns null on success, or an error for `Errors.message`.
  Future<Object?> submitEditWaiting(String text) async {
    final id = _editingOutboxId;
    final outbox = _outbox;
    if (id == null || outbox == null) return null;
    try {
      final updated = await outbox.editWaiting(clientMessageId: id, text: text);
      if (!updated) {
        cancelEditWaiting();
        return const MessageException(Errors.chatOutboxEditAlreadySent);
      }
      cancelEditWaiting();
      return null;
    } catch (e) {
      _editingOutboxText = text;
      return e;
    }
  }

  /// Copies queued or failed message [pendingId]'s text back into its
  /// channel's (or open branch's) composer draft and removes it from the
  /// outbox (#3702). Returns whether draft text was restored so the page can
  /// remount the composer.
  Future<bool> copyOutboxToDraft(String pendingId) async {
    final outbox = _outbox;
    if (outbox != null) {
      final entry = outbox.entries
          .where((e) => e.clientMessageId == pendingId)
          .firstOrNull;
      if (entry == null) return false;
      final text = await outbox.copyToDraft(pendingId);
      if (text == null || text.isEmpty) return false;
      if (entry.rootId != null && entry.rootId == _branch?.rootId) {
        _branchDraft = _branchDraft.isEmpty ? text : '$text\n$_branchDraft';
        _branchDraftRootId = entry.rootId;
      } else {
        final draft = draftFor(entry.channelId);
        setDraft(entry.channelId, draft.isEmpty ? text : '$text\n$draft');
      }
      notifyListeners();
      return true;
    }
    final pending = _pending.where((p) => p.id == pendingId).firstOrNull;
    if (pending == null || pending.sticker != null) return false;
    _keepAsDraft(pending);
    discard(pendingId);
    return true;
  }

  void _onOutboxStored(ChatMessage message) {
    if (isDisposed) return;
    _postedAt[message.channelId] = _now();
    _messages?.ingestStored(message);
    _branch?.ingestStored(message);
    notifyListeners();
  }

  /// Unlocks chat with the account [password]. A wrong one lands in
  /// [unlockError].
  Future<void> unlock(String password) async {
    if (_isUnlocking) return;
    _isUnlocking = true;
    _unlockError = null;
    notifyListeners();
    try {
      await _unlock(password);
    } catch (e) {
      _unlockError = e;
    } finally {
      _isUnlocking = false;
      notifyListeners();
    }
  }

  /// The message the next send quotes as a reply (#2426), as its quote
  /// draws, or null. A sticker is quoted by its name (#4410).
  ChatQuoteItem? get replyingTo {
    final replying = _replyingTo;
    if (replying == null) return null;
    final sticker = replying.sticker;
    return ChatQuoteItem(
      messageId: replying.id,
      authorName: nameOf(int.parse(replying.authorId)),
      text: sticker == null
          ? nicknamed(replying.body)
          : 'Sticker: ${sticker.name}',
      sticker: sticker,
    );
  }

  ChatMessageItem? _replyingTo;

  /// Makes the next send a reply quoting message [messageId], an id from
  /// [messageItems], which stops any editing. Anything but a text message
  /// that opened is ignored.
  void startReply(String messageId) {
    _editing = null;
    _editingOutboxId = null;
    _editingOutboxText = '';
    _editingOutboxInBranch = false;
    _replyingTo = _textMessage(messageId);
    notifyListeners();
  }

  /// Makes the next send an ordinary message again.
  void cancelReply() {
    _replyingTo = null;
    notifyListeners();
  }

  /// Text message [messageId] from [messageItems] or [branchItems] that
  /// opened, or null.
  ChatMessageItem? _textMessage(String messageId) =>
      [...messageItems, ...branchItems]
          .where(
            (m) =>
                m.id == messageId &&
                m.kind == ChatMessageKind.text &&
                !m.isUnverified,
          )
          .firstOrNull;

  /// The message being edited in the composer, an id from [messageItems],
  /// or null (#2426).
  String? get editingMessageId => _editing?.id;

  /// The text the composer starts from while editing: the message's own, or
  /// what a failed [submitEdit] tried, so it isn't lost.
  String get editingText => _editText;

  ChatMessageItem? _editing;
  String _editText = '';

  /// Puts this account's message [messageId], an id from [messageItems],
  /// into the composer to edit. Anything else is ignored, and so is one that
  /// says who is in voice (#5944).
  /// Stops any reply.
  void startEdit(String messageId) {
    final message = _textMessage(messageId);
    _replyingTo = null;
    _editingOutboxId = null;
    _editingOutboxText = '';
    _editingOutboxInBranch = false;
    _editing =
        message != null &&
            message.authorId == currentUserKey &&
            !message.isInVoice
        ? message
        : null;
    _editingInBranch =
        _editing != null && (_branch?.holds(int.parse(messageId)) ?? false);
    _editText = _editing?.body ?? '';
    notifyListeners();
  }

  /// Stops editing without changing the message.
  void cancelEdit() {
    _editing = null;
    _editingOutboxId = null;
    _editingOutboxText = '';
    _editingOutboxInBranch = false;
    notifyListeners();
  }

  /// Replaces the text of the message being edited with [text] and stops
  /// editing. Null on success, otherwise the failure, for `Errors.message`;
  /// a failure keeps the editing open so the text isn't lost.
  Future<Object?> submitEdit(String text) async {
    final editing = _editing;
    if (editing == null) return null;
    final error = await _onMessage(
      editing.id,
      (messages, id) => messages.edit(id, text),
    );
    if (_editing != editing) return error;
    if (error == null) {
      cancelEdit();
    } else {
      _editText = text;
    }
    return error;
  }

  /// Deletes message [messageId], an id from [messageItems], in the open
  /// channel. Null on success, otherwise the failure, for `Errors.message`.
  Future<Object?> deleteMessage(String messageId) =>
      _onMessage(messageId, (messages, id) => messages.delete(id));

  /// Puts message [messageId], an id from [messageItems] or [branchItems],
  /// on this account's own saved list, or takes it off (#3562). Null on
  /// success, otherwise the failure, for `Errors.message`.
  Future<Object?> toggleSaved(String messageId) =>
      _onMessage(messageId, (messages, id) => messages.toggleSaved(id));

  /// A message to go to once its channel, and its side conversation when
  /// it is a reply, is open (#3562): one picked from the saved list.
  ({int channelId, int messageId, int? rootId})? _jumpTo;

  /// Asks to go to message [messageId] in channel [channelId] once it
  /// opens, or in side conversation [rootId] there when it is a reply.
  /// Opening the channel is the caller's; opening another one forgets it.
  void jumpTo(int channelId, int messageId, {int? rootId}) {
    _jumpTo = (channelId: channelId, messageId: messageId, rootId: rootId);
    notifyListeners();
  }

  /// The channel message to go to, for `QuarkMessageList.jumpToId`.
  String? get channelJumpId => switch (_jumpTo) {
    (channelId: final channel, messageId: final id, rootId: null)
        when channel == _selected?.id =>
      '$id',
    _ => null,
  };

  /// The reply to go to in the open side conversation, for its
  /// `QuarkMessageList.jumpToId`.
  String? get branchJumpId => switch (_jumpTo) {
    (channelId: final channel, messageId: final id, rootId: final root?)
        when channel == _selected?.id && root == _branch?.rootId =>
      '$id',
    _ => null,
  };

  /// Forgets the message to go to, once a list has gone there.
  void clearJump() {
    if (_jumpTo == null) return;
    _jumpTo = null;
    notifyListeners();
  }

  /// Adds or takes back this account's [emoji] reaction on message
  /// [messageId], an id from [messageItems], in the open channel. Null on
  /// success, otherwise the failure, for `Errors.message`.
  Future<Object?> toggleReaction(String messageId, String emoji) => _onMessage(
    messageId,
    (messages, id) => messages.toggleReaction(id, emoji),
  );

  /// Runs [action] on message [messageId], an id from [messageItems], in the
  /// open channel. Null on success, otherwise the failure.
  Future<Object?> _onMessage(
    String messageId,
    Future<void> Function(ChatMessagesController messages, int id) action,
  ) async {
    final id = int.tryParse(messageId);
    final branch = _branch;
    final messages = id != null && branch != null && branch.holds(id)
        ? branch
        : _messages;
    if (messages == null || id == null) return null;
    try {
      await action(messages, id);
      return null;
    } catch (e) {
      return e;
    }
  }

  /// Answers poll [messageId], an id from [messageItems], in the open channel
  /// with [answer]. Null on success, otherwise the failure, for
  /// `Errors.message`.
  Future<Object?> answerPoll(String messageId, ChatPollAnswer answer) =>
      _onMessage(messageId, (messages, id) => messages.answerPoll(id, answer));

  /// Closes poll [messageId], one of this account's in the open channel.
  /// Null on success, otherwise the failure, for `Errors.message`.
  Future<Object?> closePoll(String messageId) =>
      _onMessage(messageId, (messages, id) => messages.closePoll(id));

  /// Exports poll [messageId]'s results, an id from [messageItems] in the
  /// open channel, as [format] to [destination]: a download that never
  /// touches the Quark, or a copy in this account's home folder kept beside
  /// any file of the same name. A snapshot of the answers this device has
  /// opened. Where it landed, or null when the save dialog was canceled or
  /// the poll isn't loaded. Throws when the save or upload fails.
  Future<String?> exportPoll(
    String messageId,
    ChatPollExportFormat format,
    ChatPollExportDestination destination,
  ) async {
    final id = int.tryParse(messageId);
    final entry = _messages?.entries
        .whereType<ChatTimelineMessage>()
        .where((e) => e.message.id == id && e.question != null)
        .firstOrNull;
    if (entry == null) return null;
    final bytes = utf8.encode(
      chatPollExport(chatPollExportRows(entry, nameOf), format),
    );
    final fileName = format.fileNameFor(entry.question!.prompt);
    final home = homePath(AppSettings.instance.username);
    return switch (destination) {
      ChatPollExportDestination.download => _saveBytes(bytes, fileName),
      ChatPollExportDestination.quark =>
        (await _uploadBytes(
              home,
              fileName,
              bytes,
              keepBoth: true,
            )).firstOrNull ??
            (home.isEmpty ? fileName : '$home/$fileName'),
    };
  }

  /// Posts [draft] as a poll in the open channel through [isSaving] and
  /// [saveError]. True once it is posted and its form can close.
  Future<bool> postPoll(ChatPollDraft draft) async =>
      await _save(() async {
        final messages = _messages;
        await messages?.sendPoll(draft);
        if (messages != null) _postedAt[messages.channelId] = _now();
        return true;
      }) ??
      false;

  /// Posts the poll that asks who is coming to [event] in the open channel,
  /// through [isSaving] and [saveError]. False when it wasn't posted, the
  /// channel no longer being one [canPlanEvent] allows included.
  Future<bool> postPlan(CalendarEvent event) async =>
      await _save(() async {
        final messages = _messages;
        if (messages == null || !canPlanEvent) {
          throw StateError('no channel to plan in');
        }
        await messages.sendPlan(ChatPlan.of(event));
        _postedAt[messages.channelId] = _now();
        return true;
      }) ??
      false;

  /// Creates channel [name] with [topic], owned by this account, sets up its
  /// first key, and lists it. The Quark makes every channel private;
  /// `everyone` then gets the set [audience] gives it, if any, signed like any
  /// member change. The new channel, or null with [saveError] set. A channel that
  /// was made but couldn't be opened to everyone is still returned, with
  /// [saveError] saying why, so the page goes to it rather than offering a
  /// name now taken. The page then goes to it.
  Future<ChatChannel?> createChannel(
    String name,
    String topic, {
    ChatChannelAudience audience = ChatChannelAudience.private,
    bool anonymous = false,
    int? areaId,
  }) async {
    Object? openError;
    final created = await _save(() async {
      final channel = await _withFirstKey(
        _createChannel(name, topic, anonymous: anonymous, areaId: areaId),
      );
      final everyonePreset = audience.everyonePreset;
      if (everyonePreset != null) {
        try {
          final principals = await _loadPrincipals();
          final everyone = principals.groups.firstWhere((g) => g.builtin);
          await _addMember(
            channel.id,
            groupId: everyone.id,
            preset: everyonePreset,
          );
        } catch (e) {
          openError = e;
        }
      }
      await _loadChannels();
      return channel;
    });
    if (openError != null) {
      _saveError = openError;
      notifyListeners();
    }
    return created;
  }

  /// Lists the accounts a conversation can be started with, into [people].
  Future<void> loadPeople() async {
    if (_isLoadingPeople) return;
    _isLoadingPeople = true;
    _peopleError = null;
    notifyListeners();
    try {
      _principals = await _loadPrincipals();
    } catch (e) {
      _peopleError = e;
    } finally {
      _isLoadingPeople = false;
      notifyListeners();
    }
  }

  /// Opens the direct message with accounts [userIds] (#2423): the one
  /// this account and they already have, or a new one, whose first key it
  /// sets up. [fromChannelId] is the direct message people are being added
  /// to, which a new one then says it started from. The channel list is
  /// reloaded so it shows. The channel, or null with [saveError] set.
  Future<ChatChannel?> startConversation(
    Set<int> userIds, {
    int? fromChannelId,
  }) => _save(() async {
    final channel = await _withFirstKey(
      _openDirectMessage(userIds.toList(), fromChannelId: fromChannelId),
    );
    await _loadChannels();
    return channel;
  });

  /// Opens a new direct message with everyone in the open one and [added]:
  /// adding people never lets them read what came before (#2423). As
  /// [startConversation].
  Future<ChatChannel?> addPeople(Set<int> added) async {
    final channel = _selected;
    if (channel == null || !channel.isDirect) return null;
    return startConversation({
      for (final m in channel.members)
        if (m.id != _currentUserId()) m.id,
      ...added,
    }, fromChannelId: channel.id);
  }

  /// The accounts that can be added to the open direct message: [people]
  /// who aren't in it.
  List<PrincipalItem> get peopleToAdd {
    final inIt = {for (final m in _selected?.members ?? const []) m.id};
    return [
      for (final p in people)
        if (!inIt.contains(p.id)) p,
    ];
  }

  /// Opens the direct message with member [memberId], an id from
  /// [memberItems] or the accounts under a group there, for the member
  /// list's Message action. As [startConversation].
  Future<ChatChannel?> messageMember(String memberId) async {
    final userId = int.tryParse(memberId);
    return userId == null ? null : startConversation({userId});
  }

  /// Renames the open channel to [name] and sets its [topic].
  /// [slowModeSeconds], when given, sets its slow mode (#4434).
  /// [hideHistory], when given, sets whether new members see its earlier
  /// messages (#4426). [areaId] moves it into a household area, and
  /// [clearArea] moves it back to ungrouped (#3560). Whether it worked;
  /// otherwise [saveError] says why.
  Future<bool> updateChannel(
    String name,
    String topic, {
    int? slowModeSeconds,
    bool? hideHistory,
    int? areaId,
    bool clearArea = false,
    int? areaPosition,
  }) async {
    final channel = _selected;
    if (channel == null) return false;
    final updated = await _save(() async {
      await _updateChannel(
        channel.id,
        name: name,
        topic: topic,
        slowModeSeconds: slowModeSeconds,
        hideHistory: hideHistory,
        areaId: areaId,
        clearArea: clearArea,
        areaPosition: areaPosition,
      );
      await _loadChannels();
      return true;
    });
    return updated ?? false;
  }

  /// Creates household area [name] (#3560) and refreshes the area list.
  Future<ChatChannelArea?> createArea(String name) => _save(() async {
    final area = await _createArea(name);
    await _loadAreas();
    return area;
  });

  /// Renames household area [areaId] to [name] (#3560).
  Future<bool> renameArea(int areaId, String name) async =>
      await _save(() async {
        await _renameArea(areaId, name);
        await _loadAreas();
        return true;
      }) ??
      false;

  /// Reorders the household's areas to [areaIds] (#3560).
  Future<bool> reorderAreas(List<int> areaIds) async =>
      await _save(() async {
        final reordered = await _reorderAreas(areaIds);
        if (!isDisposed) {
          _areas = reordered;
        }
        await _loadAreas();
        return true;
      }) ??
      false;

  /// Moves household area [areaId] by [delta] (`-1` for up, `+1` for down)
  /// (#3560).
  Future<bool> moveArea(int areaId, int delta) async {
    final index = _areas.indexWhere((a) => a.id == areaId);
    final target = index + delta;
    if (index < 0 || target < 0 || target >= _areas.length) return false;
    final ids = [for (final a in _areas) a.id];
    final moved = ids.removeAt(index);
    ids.insert(target, moved);
    return reorderAreas(ids);
  }

  /// Deletes household area [areaId], leaving its channels ungrouped (#3560).
  Future<bool> deleteArea(int areaId) async =>
      await _save(() async {
        await _deleteArea(areaId);
        final userId = _currentUserId() ?? 0;
        if (userId > 0) {
          final host = _collapsedAreasHost;
          final current = {..._collapsedAreasStore.readSync(host, userId)};
          if (current.remove(areaId)) {
            await _collapsedAreasStore.write(host, userId, current);
          }
        }
        await _loadChannels();
        return true;
      }) ??
      false;

  /// Sets how many [days] the open channel keeps its messages before the
  /// Quark deletes them for everyone, 0 for forever (#4361), and signs the
  /// system line the change recorded when it says what was asked. A failure
  /// to sign is logged and leaves the line unverified; the change itself
  /// stands. Whether it worked; otherwise [saveError] says why.
  Future<bool> setRetention(int days) async {
    final channel = _selected;
    if (channel == null) return false;
    final saved = await _save(() async {
      final (_, event) = await _setRetention(channel.id, days);
      if (event != null && event.describesRetention(days)) {
        try {
          await _signEvent(event);
        } catch (e) {
          debugPrint('chat: could not sign event ${event.id}: $e');
        }
      }
      await _loadChannels();
      return true;
    });
    return saved ?? false;
  }

  /// Deletes the open channel with its messages and keys. The default channel
  /// opens in its place. Whether it worked.
  Future<bool> deleteChannel() async {
    final channel = _selected;
    if (channel == null) return false;
    final deleted = await _save(() async {
      await _deleteChannel(channel.id);
      await _outbox?.clearChannel(channel.id);
      await _readCache.removeChannel(channel.id);
      await _loadChannels();
      return true;
    });
    return deleted ?? false;
  }

  /// Removes member [memberId], an id from [memberItems], from the open
  /// channel and signs the event; removing someone who read it makes the
  /// Quark ask the members who stay to rotate its key. Null on success,
  /// otherwise the failure, for `Errors.message`.
  Future<Object?> removeMember(String memberId) async {
    final channel = _selected;
    if (channel == null) return null;
    final groupId = memberId.startsWith('group_')
        ? int.tryParse(memberId.substring('group_'.length))
        : null;
    final userId = groupId == null ? int.tryParse(memberId) : null;
    if (groupId == null && userId == null) return null;
    try {
      final change = await _removeMember(
        channel.id,
        userId: userId,
        groupId: groupId,
      );
      await _signMemberChange(
        change.event,
        userId: userId == null ? null : _members.boundIdOf(userId),
        groupId: groupId,
      );
      await Future.wait([_loadChannels(), _loadMembers()]);
      return null;
    } catch (e) {
      return e;
    }
  }

  /// Whether removing member [memberId] takes `read_messages` from its row,
  /// so the page warns about the key rotating first.
  bool memberReads(String memberId) {
    for (final item in memberItems) {
      if (item.id == memberId) {
        return item.permissions?.contains(ChatPermission.readMessages) ?? false;
      }
    }
    return false;
  }

  /// Takes this account out of the open channel, which makes the Quark ask
  /// the members who stay to rotate its key. The event is signed from
  /// outside. The default channel opens in its place. Whether it worked.
  Future<bool> leaveChannel() async {
    final channel = _selected;
    final me = _currentUserId();
    if (channel == null || me == null) return false;
    final left = await _save(() async {
      final change = await _removeMember(channel.id, userId: me);
      await _signMemberChange(change.event, userId: channel.selfId ?? me);
      await _outbox?.clearChannel(channel.id);
      await _readCache.removeChannel(channel.id);
      await _loadChannels();
      return true;
    });
    return left ?? false;
  }

  /// The alias member [memberId], an id from [memberItems] or an account
  /// under a group there, goes by in the open anonymous channel; empty when
  /// it has none.
  String aliasOf(String memberId) =>
      _members.accountOf(int.tryParse(memberId))?.alias ?? '';

  /// Renames the alias member [memberId] goes by in the open anonymous
  /// channel to [alias] (#2949), and shows the members as the Quark answers.
  /// Whether it worked; otherwise [saveError] says why, for
  /// `Errors.chatAlias`.
  Future<bool> setAlias(String memberId, String alias) async {
    final channel = _selected;
    final userId = int.tryParse(memberId);
    if (channel == null || userId == null) return false;
    final members = await _save(
      () => _setAlias(channel.id, userId: userId, alias: alias),
    );
    if (members == null || _selected?.id != channel.id) return false;
    _members = members;
    notifyListeners();
    return true;
  }

  /// The label account [userId] chose for the open chat, or null when it has
  /// none or isn't in it.
  String? labelOf(int userId) => _members.accountOf(userId)?.label;

  /// This account's own label in the open chat, or null without one.
  String? get myLabel => labelOf(_selfId ?? 0);

  /// Whether this account may label itself in the open chat: as a member of
  /// one that isn't anonymous, where a label could say who somebody is.
  bool get canEditLabel =>
      !isSelectedAnonymous && (_selected?.isMember ?? false);

  /// Whether the member list offers to clear other people's labels.
  bool get canClearLabels => isAdmin && !isSelectedAnonymous;

  /// Sets this account's label in the open chat to [label], blank for none
  /// (#5386). Whether it worked; otherwise [saveError] says why.
  Future<bool> setLabel(String label) async {
    final channel = _selected;
    if (channel == null) return false;
    final saved = await _save(() async {
      await _setLabel(channel.id, label);
      return true;
    });
    if (saved ?? false) await _loadMembers();
    return saved ?? false;
  }

  /// Clears the label of member [memberId], an id from [memberItems] or an
  /// account under a group there, in the open chat. Null when it worked,
  /// otherwise why it didn't, for `Errors.message`.
  Future<Object?> clearLabel(String memberId) async {
    final channel = _selected;
    final userId = int.tryParse(memberId);
    if (channel == null || userId == null) return null;
    try {
      await _clearLabel(channel.id, userId);
    } catch (e) {
      return e;
    }
    await _loadMembers();
    return null;
  }

  /// Forgets [saveError], as a dialog opening afresh does.
  void clearSaveError() {
    if (_saveError == null) return;
    _saveError = null;
    notifyListeners();
  }

  /// Flips the member sheet of the collapsed layout.
  void toggleMemberList() {
    _isMemberListOpen = !_isMemberListOpen;
    notifyListeners();
  }

  /// Expands or collapses group [id] in the member list.
  void toggleGroup(String id) {
    if (!_expandedGroupIds.remove(id)) _expandedGroupIds.add(id);
    notifyListeners();
  }

  /// [entry] as `QuarkMessageList` draws it, with authors named by [nameOf]
  /// and reactions grouped by emoji, marked where account [me] reacted. A
  /// poll is tallied as of [now] (`ChatMessagesController.pollItemFor`). A
  /// reply quotes the message [quoted] finds in this channel's loaded
  /// timeline (#2426); one it doesn't find, or that didn't open, is a quote
  /// with no text, which reads as unavailable. A side conversation's chip is
  /// unread when it has unread replies and this account is involved in it,
  /// or [mentionsMeIn] says one of them mentions it (#4349). [isSaved] says
  /// which messages are on this account's saved list (#3562). [nicknames] name
  /// people in a system line and in a quote, and with [namesInBody], for a
  /// message shown without its mentions marked, in the text too. [labelOf] is
  /// the author's label in the chat (#5386). [planItemOf] says how the event a
  /// poll asks about stands (#5639). [pictureSizeOf] is the size of a photo
  /// or a video whose message carried none (#5836). A message that says someone
  /// is in voice (#5944) names its author, whatever its text says.
  static ChatMessageItem itemFor(
    ChatTimelineEntry entry,
    String Function(int userId) nameOf, {
    int? me,
    DateTime? now,
    bool Function(int messageId)? isSaved,
    bool Function(int messageId)? isPinned,
    bool Function(int messageId)? hasReminder,
    ChatTimelineMessage? Function(int messageId)? quoted,
    bool Function(int rootId)? mentionsMeIn,
    String? deliveryLabel,
    ChatNicknames nicknames = ChatNicknames.none,
    bool namesInBody = false,
    String? Function(int userId)? labelOf,
    ChatPlanItem Function(ChatPlan plan)? planItemOf,
    ({int width, int height})? Function(String attachmentId)? pictureSizeOf,
  }) => switch (entry) {
    ChatTimelineMessage(
      :final message,
      :final state,
      :final text,
      :final reactions,
      :final question,
      :final attachments,
      :final replyTo,
      :final linkPreview,
      :final sticker,
    ) =>
      ChatMessageItem(
        id: '${message.id}',
        authorId: '${message.authorId}',
        authorName: nameOf(message.authorId),
        authorLabel: labelOf?.call(message.authorId),
        sentAt: message.createdAt.toLocal(),
        body: switch (state) {
          ChatMessageState.ready when entry.inVoice => inVoiceText(
            nameOf(message.authorId),
          ),
          ChatMessageState.ready =>
            question?.prompt ??
                (namesInBody ? nicknames.inText(text ?? '') : text ?? ''),
          ChatMessageState.unreadable => unreadableBody,
          _ => '',
        },
        kind: switch (state) {
          ChatMessageState.ready when question != null => ChatMessageKind.poll,
          ChatMessageState.ready ||
          ChatMessageState.unreadable => ChatMessageKind.text,
          ChatMessageState.waiting => ChatMessageKind.waitingForKey,
          ChatMessageState.deleted => ChatMessageKind.deleted,
        },
        isUnverified: state == ChatMessageState.unreadable,
        isEdited: message.editedAt != null,
        isForwarded: state == ChatMessageState.ready && entry.forwarded,
        quote: replyTo == null || state != ChatMessageState.ready
            ? null
            : quoteFor(replyTo, quoted?.call(replyTo), nameOf, nicknames),
        reactions: reactionItems(reactions, me),
        attachments: state == ChatMessageState.ready
            ? [
                for (final file in attachments)
                  ChatAttachmentItem(
                    id: file.id,
                    name: file.name,
                    mime: file.mime,
                    size: file.size,
                    kind: _attachmentKind(file.mime, file.voice),
                    voice: file.voice,
                    width: file.width ?? pictureSizeOf?.call(file.id)?.width,
                    height: file.height ?? pictureSizeOf?.call(file.id)?.height,
                  ),
              ]
            : const [],
        linkPreview: state == ChatMessageState.ready
            ? linkPreview?.toItem()
            : null,
        poll: question == null
            ? null
            : ChatMessagesController.pollItemFor(
                entry,
                me: me,
                now: now,
                planItemOf: planItemOf,
                nameOf: nameOf,
              ),
        branch: _branchItemFor(
          message.branch,
          mentionsMe: mentionsMeIn?.call(message.id) ?? false,
        ),
        isSaved: isSaved?.call(message.id) ?? false,
        isPinned: isPinned?.call(message.id) ?? message.pinned,
        hasReminder: hasReminder?.call(message.id) ?? false,
        sticker: state == ChatMessageState.ready ? sticker : null,
        isInVoice: state == ChatMessageState.ready && entry.inVoice,
        deliveryLabel: state == ChatMessageState.ready
            ? (_lateScheduledLabel(entry.scheduledFor, message.createdAt) ??
                  deliveryLabel)
            : null,
      ),
    ChatTimelineSystem(:final event, :final isUnverified) => ChatMessageItem(
      id: 'event_${event.id}',
      authorId: '${event.actorId}',
      authorName: nameOf(event.actorId),
      sentAt: event.createdAt.toLocal(),
      body: systemSentence(event, nameOf, nicknames),
      kind: ChatMessageKind.system,
      isUnverified: isUnverified,
      isEncryptionEvent: event.kind == ChatChannelEvent.keyCreated,
    ),
  };

  static String? _lateScheduledLabel(DateTime? scheduledFor, DateTime sentAt) {
    if (scheduledFor == null) return null;
    if (sentAt.toUtc().difference(scheduledFor.toUtc()) <
        ChatConfig.scheduledLateThreshold) {
      return null;
    }
    return Errors.chatScheduledSentLate(
      _clock(scheduledFor.toLocal()),
      _clock(sentAt.toLocal()),
    );
  }

  /// The chip of a message's side conversation [branch], or null when it has
  /// no live reply (#4346). It is unread when unread replies there concern
  /// this account: it is involved, or one [mentionsMe] (#4349).
  static ChatBranchItem? _branchItemFor(
    ChatBranch? branch, {
    required bool mentionsMe,
  }) {
    final at = branch?.lastReplyAt;
    if (branch == null || branch.replyCount == 0 || at == null) return null;
    return ChatBranchItem(
      replyCount: branch.replyCount,
      lastReplyAt: at.toLocal(),
      hasUnread: branch.unreadCount > 0 && (branch.involved || mentionsMe),
    );
  }

  /// The quote of message [id], [found] in the timeline or not: its author
  /// and its text, a poll's question, a caption-less file's
  /// name ("Voice message" for one), or a
  /// sticker with its name (#4410). A
  /// message that is deleted or didn't open has no text, and one not found
  /// has no author either.
  static ChatQuoteItem quoteFor(
    int id,
    ChatTimelineMessage? found,
    String Function(int userId) nameOf, [
    ChatNicknames nicknames = ChatNicknames.none,
  ]) {
    if (found == null) return ChatQuoteItem(messageId: '$id');
    final ready = found.state == ChatMessageState.ready;
    final sticker = ready ? found.sticker : null;
    final text =
        sticker?.name ??
        found.question?.prompt ??
        nicknames.inText(found.text ?? '');
    return ChatQuoteItem(
      messageId: '$id',
      authorName: nameOf(found.message.authorId),
      text: !ready
          ? null
          : text.isNotEmpty
          ? text
          : found.attachments.firstOrNull?.label,
      sticker: sticker,
    );
  }

  /// [reactions] grouped by emoji in the order each emoji first appeared,
  /// with how many carry it and whether account [me] is among them. One
  /// that didn't open is left out.
  static List<ChatReactionItem> reactionItems(
    List<ChatOpenReaction> reactions,
    int? me,
  ) {
    final counts = <String, int>{};
    final mine = <String>{};
    for (final r in reactions) {
      final emoji = r.emoji;
      if (emoji == null) continue;
      counts[emoji] = (counts[emoji] ?? 0) + 1;
      if (r.reaction.userId == me) mine.add(emoji);
    }
    return [
      for (final MapEntry(key: emoji, value: count) in counts.entries)
        ChatReactionItem(
          emoji: emoji,
          count: count,
          reactedByMe: mine.contains(emoji),
        ),
    ];
  }

  static ChatAttachmentKind _attachmentKind(String mime, ChatVoiceItem? voice) {
    if (voice != null) return ChatAttachmentKind.voice;
    final type = mime.split(';').first.trim().toLowerCase();
    if (type.startsWith('image/')) return ChatAttachmentKind.image;
    if (type.startsWith('video/')) return ChatAttachmentKind.video;
    return ChatAttachmentKind.file;
  }

  /// The sentence a system line reads for [event]: who was given what, who
  /// left or was removed, who made a new channel key, or who changed how
  /// long messages are kept. A set of permissions
  /// reads as its preset's name, such as "ada gave bob Moderator". The event
  /// records the username of whoever it is about; [nicknames] has what they go
  /// by now.
  static String systemSentence(
    ChatChannelEvent event,
    String Function(int userId) nameOf, [
    ChatNicknames nicknames = ChatNicknames.none,
  ]) {
    final actor = nameOf(event.actorId);
    Map<String, dynamic> data;
    try {
      data = event.data;
    } on Object {
      data = const {};
    }
    final userId = (data['userId'] as num?)?.toInt();
    final name = nicknames.of(userId) ?? data['name'] as String? ?? 'someone';
    switch (event.kind) {
      case ChatChannelEvent.memberSet:
        final preset = ChatPermissionPreset.of(
          chatPermissionsFromJson(data['permissions']),
        );
        return preset == null
            ? '$actor changed what $name can do'
            : '$actor gave $name ${preset.label}';
      case ChatChannelEvent.memberRemoved:
        return userId != null && userId == event.actorId
            ? '$name left the channel'
            : '$actor removed $name';
      case ChatChannelEvent.keyCreated:
        final version = (data['version'] as num?)?.toInt() ?? 0;
        return version <= 1
            ? '$actor set up encryption for this channel'
            : '$actor made a new key for this channel';
      case ChatChannelEvent.retentionSet:
        final days = (data['days'] as num?)?.toInt() ?? 0;
        return days <= 0
            ? '$actor turned off auto-delete, so messages are kept'
            : '$actor set messages to delete after '
                  '${QuarkRetentionDialog.periodLabel(days)}';
      default:
        return 'The channel changed';
    }
  }

  @override
  void dispose() {
    // ponytail: a failed side conversation reply is dropped here; it has no
    // draft to go back into until branches keep one.
    _pending.where((p) => p.failed && p.rootId == null).forEach(_keepAsDraft);
    _events.cancel();
    _keyChanges.removeListener(_onKeysChanged);
    _trustStore.removeListener(notifyListeners);
    _unread.removeListener(notifyListeners);
    _unreadMentions.dispose();
    _previews.dispose();
    _pins.dispose();
    plans.dispose();
    _resources.dispose();
    _systemNotices.dispose();
    _nicknameSource.removeListener(notifyListeners);
    _searchIndex.removeListener(_onSearchIndexChanged);
    _connectionChanges.removeListener(_onConnectionChanged);
    _outbox?.removeListener(notifyListeners);
    _outboxStoredSub?.cancel();
    _reminders.removeListener(notifyListeners);
    _closeMessages();
    _resetLinkPreview();
    super.dispose();
  }

  /// The channel [made] gives, with its first key set up when it has none.
  Future<ChatChannel> _withFirstKey(Future<ChatChannel> made) async {
    final channel = await made;
    try {
      await _ensureKeys(channel.id);
    } catch (e) {
      // The channel stands; the next member to open it makes version 1.
      debugPrint('chat: no first key for channel ${channel.id}: $e');
    }
    return channel;
  }

  /// Gives account [userId] or group [groupId] the [preset] set on channel
  /// [channelId] and signs the change, as the share sheet does.
  Future<void> _addMember(
    int channelId, {
    int? userId,
    int? groupId,
    ChatPermissionPreset preset = ChatPermissionPreset.member,
  }) async {
    final permissions = preset.permissions;
    final change = await _setMember(
      channelId,
      userId: userId,
      groupId: groupId,
      permissions: permissions,
    );
    await _signMemberChange(
      change.event,
      userId: userId == null ? null : change.members.boundIdOf(userId),
      groupId: groupId,
      permissions: permissions,
    );
  }

  /// Runs one channel change, one at a time, through [isSaving] and
  /// [saveError]. Its result, or null when it failed or another was running.
  Future<T?> _save<T>(Future<T> Function() change) async {
    if (_isSaving) return null;
    _isSaving = true;
    _saveError = null;
    notifyListeners();
    try {
      return await change();
    } catch (e) {
      _saveError = e;
      return null;
    } finally {
      _isSaving = false;
      notifyListeners();
    }
  }

  Future<void> _loadChannels() async {
    _isLoadingChannels = true;
    notifyListeners();
    try {
      final channelsFuture = (_isAdmin() ? _listAllChannels : _listChannels)();
      final areasFuture = _fetchAreasSafely();
      final channels = await channelsFuture;
      final areasState = await areasFuture;
      if (isDisposed) return;
      _channels = channels;
      if (areasState != null) {
        _areas = areasState.areas;
        _canManageAreasFromServer = areasState.canManage;
      }
      _rememberChannels(channels);
      _unread.setChannels(channels);
      _previews.setChannels(channels);
      _searchIndex.keepChannels(channels);
      _readCache.saveChannels(channels);
      _channelsLoaded = true;
      _channelsFromCache = false;
      _channelsError = null;
      _applySelection();
    } catch (e) {
      // Out of reach with nothing listed yet: the list this device kept.
      final kept = !_channelsLoaded && isQuarkUnreachableError(e)
          ? await _readCache.readChannels()
          : null;
      if (isDisposed) return;
      if (kept == null || _channelsLoaded) {
        _channelsError = e;
      } else {
        _channels = kept;
        _rememberChannels(kept);
        _unread.setChannels(kept);
        _previews.setChannels(kept);
        _channelsLoaded = true;
        _channelsFromCache = true;
        _channelsError = null;
        _applySelection();
      }
    } finally {
      _isLoadingChannels = false;
      notifyListeners();
    }
  }

  Future<({List<ChatChannelArea> areas, bool canManage})?>
  _fetchAreasSafely() async {
    try {
      return await _listAreas();
    } catch (e) {
      debugPrint('chat: areas not loaded: $e');
      return null;
    }
  }

  Future<void> _loadAreas() async {
    final loaded = await _fetchAreasSafely();
    if (isDisposed || loaded == null) return;
    _areas = loaded.areas;
    _canManageAreasFromServer = loaded.canManage;
    notifyListeners();
  }

  /// Fetches who is online. A failure keeps what was known: presence is a
  /// hint, and the next refresh or event corrects it.
  Future<void> _loadPresence() async {
    try {
      final online = await _listPresence();
      if (isDisposed) return;
      _online = online;
      notifyListeners();
    } catch (e) {
      debugPrint('chat: presence not loaded: $e');
    }
  }

  Future<void> _loadMembers() async {
    final channel = _selected;
    if (channel == null) return;
    _isLoadingMembers = true;
    notifyListeners();
    try {
      final members = await _listMembers(channel.id);
      if (isDisposed || _selected?.id != channel.id) return;
      _members = members;
      _membersError = null;
      _readCache.saveMembers(channel.id, members);
    } catch (e) {
      final kept = isQuarkUnreachableError(e)
          ? await _readCache.readMembers(channel.id)
          : null;
      if (isDisposed || _selected?.id != channel.id) return;
      if (kept == null) {
        _membersError = e;
      } else {
        _members = kept;
        _membersError = null;
      }
    } finally {
      _isLoadingMembers = false;
      notifyListeners();
    }
  }

  /// Points [_selected] at the channel [_requested] names, or at none when
  /// it is null, and swaps the timeline when that is a different channel. A name that matches no listed channel opens nothing, unless it
  /// was the one open, which falls back to the default.
  void _applySelection() {
    _applyChannel();
    // A side conversation opens beside a channel whose timeline is open.
    final channel = _selected;
    final wanted = channel != null && _messages != null
        ? _requestedBranch
        : null;
    if (wanted == _branch?.rootId) return;
    _closeBranch();
    if (channel == null || wanted == null) return;
    final branch = _branchFor(channel.id, wanted)
      ..addListener(_onBranchChanged);
    _branch = branch;
    if (!isLocked) unawaited(_loadBranch(branch));
  }

  /// Opens [branch], and closes it, dropping it from [branchId], when its
  /// root is no channel message here.
  Future<void> _loadBranch(ChatMessagesController branch) async {
    await branch.open();
    if (_branch != branch || !branch.isRootMissing) return;
    _requestedBranch = null;
    _closeBranch();
    notifyListeners();
  }

  void _closeBranch() {
    _branch
      ?..removeListener(_onBranchChanged)
      ..dispose();
    _branch = null;
    _isLoadingOlderInBranch = false;
    _isBranchAtBottom = false;
    _branchAlsoToChannel = false;
    if (_branchDraftRootId != _requestedBranch) {
      _branchDraft = '';
      _branchDraftRootId = null;
    }
    if (_editingInBranch) _editing = null;
    _editingInBranch = false;
    if (_editingOutboxInBranch) {
      _editingOutboxId = null;
      _editingOutboxText = '';
      _editingOutboxInBranch = false;
    }
  }

  void _onBranchChanged() {
    _markBranchRead();
    notifyListeners();
  }

  /// Records whether the open side conversation's newest reply is in view,
  /// as its list reports it, and moves the branch's read marker to it when
  /// it is (#4349), as [setAtBottom] does for the channel.
  void setBranchAtBottom(bool isAtBottom) {
    if (isAtBottom == _isBranchAtBottom) return;
    _isBranchAtBottom = isAtBottom;
    _markBranchRead();
  }

  /// Moves the open side conversation's read marker to its newest loaded
  /// reply while that reply is the one in view.
  void _markBranchRead() {
    final branch = _branch;
    final rootId = branch?.rootId;
    final newest = branch?.newestMessageId;
    if (!_isBranchAtBottom || rootId == null || newest == null || isLocked) {
      return;
    }
    unawaited(_unread.markBranchRead(rootId, newest));
  }

  /// Points [_selected] at the channel [_requested] names; see
  /// [_applySelection].
  void _applyChannel() {
    final requested = _requested;
    final named = requested != null && requested != defaultChannelSlug;
    final id = int.tryParse(requested ?? '');
    final match = _channels.where((c) => c.id == id).firstOrNull;
    _isChannelMissing =
        named &&
        match == null &&
        _channelsLoaded &&
        (id == null || _selected?.id != id);
    final next = requested == null || _isChannelMissing
        ? null
        : match ??
              _channels.where((c) => c.isDefault).firstOrNull ??
              _channels.firstOrNull;
    final changed = next?.id != _selected?.id;
    _selected = next;
    if (!changed) {
      // Gaining or losing read_messages on the open channel opens or closes
      // its timeline in place.
      if (next != null && next.canRead != (_messages != null)) {
        _openMessages(next);
      }
      return;
    }
    _closeMessages();
    _members = const [];
    _membersError = null;
    _expandedGroupIds.clear();
    if (next == null) return;
    _openMessages(next);
    unawaited(_loadMembers());
  }

  /// Opens [channel]'s timeline when the account reads it; a channel it only
  /// manages has none.
  void _openMessages(ChatChannel channel) {
    _closeMessages();
    if (!channel.canRead) return;
    final messages = _messagesFor(channel.id)..addListener(_onMessagesChanged);
    _messages = messages;
    _pins.setChannel(channel.id, loadNow: !isLocked);
    _resources.setChannel(
      channel.isDirect ? null : channel.id,
      loadNow: !isLocked,
    );
    _systemNotices.setChannel(
      channel.isDirect || channel.anonymous ? null : channel.id,
      loadNow: !isLocked,
    );
    if (!isLocked) unawaited(messages.open());
  }

  void _closeMessages() {
    _closeBranch();
    _pins.setChannel(null);
    _resources.setChannel(null);
    _systemNotices.setChannel(null);
    _messages
      ?..removeListener(_onMessagesChanged)
      ..dispose();
    _messages = null;
    _isLoadingOlder = false;
    // The next channel's list says where it sits once it is laid out.
    _isAtBottom = false;
    _editing = null;
    _editingOutboxId = null;
    _editingOutboxText = '';
    _editingOutboxInBranch = false;
    _replyingTo = null;
    _branchDraft = '';
    _branchDraftRootId = null;
    _resetLinkPreview();
    _closeSearch();
    _savedTexts.clear();
    _isReadingHistory = false;
    _checkedFrom = null;
  }

  void _closeSearch() {
    _isSearching = false;
    _searchQuery = '';
    _saveOlderError = null;
    _checkTried = false;
  }

  void _onMessagesChanged() {
    _showPlans();
    _saveForSearch();
    _checkSaved();
    _markRead();
    notifyListeners();
  }

  /// Reads the calendar events the loaded polls ask about (#5639).
  void _showPlans() => plans.show({
    for (final entry
        in _messages?.entries.whereType<ChatTimelineMessage>() ??
            const <ChatTimelineMessage>[])
      ?entry.question?.plan?.eventId,
  });

  /// Moves the open channel's read marker to its newest loaded message while
  /// that message is the one in view. [ChatUnreadController] sends each
  /// marker once.
  void _markRead() {
    final messages = _messages;
    final newest = messages?.newestMessageId;
    if (!_isAtBottom ||
        !_isOnScreen ||
        messages == null ||
        newest == null ||
        isLocked ||
        _searchMatches != null) {
      return;
    }
    unawaited(_unread.markRead(messages.channelId, newest));
  }

  Future<void> _deliver(ChatPendingSend pending) async {
    final messages = pending.rootId == null ? _messages : _branch;
    if (messages == null ||
        messages.channelId != pending.channelId ||
        messages.rootId != pending.rootId) {
      // ponytail: a send only goes to the channel on screen; one left behind
      // by switching fails and waits for retry there.
      _replacePending(pending.id, pending.withError(StateError('left')));
      notifyListeners();
      return;
    }
    try {
      await messages.send(
        pending.text,
        clientMessageId: pending.clientMessageId,
        replyTo: pending.replyTo,
        preview: pending.preview,
        sticker: pending.sticker,
      );
    } catch (e) {
      if (isDisposed) {
        _keepAsDraft(pending);
        return;
      }
      _replacePending(pending.id, pending.withError(e));
      notifyListeners();
      return;
    }
    _postedAt[pending.channelId] = _now();
    discard(pending.id);
    if (pending.alsoToChannel && !isDisposed) {
      await _queue(pending.channelId, pending.text, replyTo: pending.rootId);
    }
  }

  /// Puts unsent [pending] back at the front of its channel's draft, for
  /// when nothing is left on screen to retry it from. A sticker is not
  /// something typed, so one is let go rather than put in the draft as its
  /// caption.
  void _keepAsDraft(ChatPendingSend pending) {
    if (pending.sticker != null) return;
    final draft = draftFor(pending.channelId);
    setDraft(
      pending.channelId,
      draft.isEmpty ? pending.text : '${pending.text}\n$draft',
    );
  }

  /// 128 random bits as hex: unique across devices and restarts, where
  /// [ChatPendingSend.id] is only unique within this controller.
  static String _newClientMessageId() {
    final random = Random.secure();
    return [
      for (var i = 0; i < 16; i++)
        random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ].join();
  }

  void _replacePending(String id, ChatPendingSend replacement) {
    _pending = [for (final p in _pending) p.id == id ? replacement : p];
  }

  /// Opens the channel when chat just unlocked, and repaints for key and
  /// waiting changes.
  /// Reads everything again when the Quark comes back into reach while what
  /// is on screen is what this device kept (#5430): a first connection since
  /// the app started is no reconnect, so nothing else would.
  void _onConnectionChanged() {
    final mode = _connectionMode();
    if (isShowingSavedMessages &&
        mode != null &&
        mode != ConnectionMode.offline &&
        !_isLoadingChannels) {
      unawaited(refresh());
    }
    notifyListeners();
  }

  void _onKeysChanged() {
    final unlocked = _isUnlocked();
    if (unlocked && !_wasUnlocked) {
      _unlockError = null;
      // The list this device kept opens with chat: read it if the Quark was
      // out of reach while chat was still locked (#5430).
      if (!_channelsLoaded && !_isLoadingChannels) unawaited(_loadChannels());
      final messages = _messages;
      if (messages != null) {
        unawaited(messages.open());
        unawaited(_pins.load());
        unawaited(_resources.load());
        unawaited(_systemNotices.load());
      }
      final branch = _branch;
      if (branch != null) unawaited(_loadBranch(branch));
    }
    if (!unlocked) _closeSearch();
    _wasUnlocked = unlocked;
    notifyListeners();
  }

  void _onEvent(FileEvent event) {
    final int? channelId;
    switch (event.kind) {
      case 'chat_presence_changed':
        if (event.data case {'userId': final num id, 'online': final bool on}) {
          final userId = id.toInt();
          _online = on ? {..._online, userId} : ({..._online}..remove(userId));
          notifyListeners();
        }
        return;
      case 'calendar_changed':
        unawaited(plans.refresh());
        return;
      case 'chat_areas_changed':
        unawaited(_loadChannels());
        return;
      case 'chat_channel_changed':
        final data = event.data;
        channelId = data is Map ? (data['channelId'] as num?)?.toInt() : null;
        // Who shares a channel with this account may have changed.
        unawaited(_loadPresence());
      case 'account_changed':
        // A deleted account drops out of channels and members, and a changed
        // picture comes with the members' avatarUpdatedAt (#2563).
        channelId = null;
      case 'resync':
        // The socket dropped events, so anything may have changed: the
        // channels, the members, and messages the open timeline missed
        // (#2763), and saved ones (#2429).
        _checkTried = false;
        unawaited(refresh());
        unawaited(plans.refresh());
        return;
      default:
        return;
    }
    unawaited(
      _loadChannels().then((_) {
        if (channelId == null || channelId == _selected?.id) {
          return _loadMembers();
        }
      }),
    );
  }
}
