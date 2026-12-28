import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:quark/controllers/chat_channel_keys_controller.dart';
import 'package:quark/controllers/chat_channel_previews_controller.dart';
import 'package:quark/controllers/chat_controller.dart';
import 'package:quark/controllers/chat_read_cache_controller.dart';
import 'package:quark/controllers/chat_messages_controller.dart';
import 'package:quark/controllers/chat_outbox_controller.dart';
import 'package:quark/controllers/chat_pins_controller.dart';
import 'package:quark/controllers/chat_plans_controller.dart';
import 'package:quark/controllers/chat_reminders_controller.dart';
import 'package:quark/controllers/chat_resources_controller.dart';
import 'package:quark/controllers/chat_search_index_controller.dart';
import 'package:quark/controllers/chat_system_notices_controller.dart';
import 'package:quark/controllers/chat_unread_controller.dart';
import 'package:quark/controllers/chat_unread_mentions_controller.dart';
import 'package:quark/models/chat_channel.dart';
import 'package:quark/models/chat_channel_keys.dart';
import 'package:quark/models/chat_channel_resource.dart';
import 'package:quark/models/chat_keys.dart';
import 'package:quark/models/chat_link_preview.dart';
import 'package:quark/models/chat_message.dart';
import 'package:quark/models/chat_plan.dart';
import 'package:quark/models/chat_poll.dart';
import 'package:quark/models/chat_system_notice.dart';
import 'package:quark/models/path_grant.dart';
import 'package:quark/models/photo_album.dart';
import 'package:quark/services/chat_crypto.dart';
import 'package:quark/services/chat_collapsed_areas_store.dart';
import 'package:quark/services/chat_identity_trust_store.dart';
import 'package:quark/services/chat_messages_service.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:sodium/sodium_sumo.dart';

import 'fake_chat_nicknames.dart';

/// A [ChatMessagesController] that never touches the network or crypto: its
/// timeline is [fakeEntries], and [send] records what it was given.
class FakeChatMessages extends ChatMessagesController {
  /// A fake timeline for [channelId], or for the side conversation of
  /// message [rootId] in it.
  FakeChatMessages(int channelId, {super.rootId})
    : super(
        channelId: channelId,
        keys: ChatChannelKeysController(),
        crypto: () => null,
        events: const Stream.empty(),
        reconnects: const Stream.empty(),
      );

  /// What [entries] returns.
  List<ChatTimelineEntry> fakeEntries = const [];

  /// The messages this account has saved (#3562), which [toggleSaved]
  /// changes.
  final Set<int> fakeSaved = {};

  @override
  bool isSaved(int messageId) => fakeSaved.contains(messageId);

  @override
  Future<void> toggleSaved(int messageId) async {
    if (!fakeSaved.remove(messageId)) fakeSaved.add(messageId);
  }

  /// Runs on every [send]; throw from it to fail the send.
  Future<void> Function(String text)? onSend;

  /// Every text [send] was called with.
  final List<String> sent = [];

  /// Every `name|caption` [sendAttachment] was called with.
  final List<String> sentAttachments = [];

  /// The voice messages among them.
  final List<ChatVoiceItem> sentVoices = [];

  /// Runs on every [sendAttachment]; throw from it to fail the upload.
  Future<void> Function()? onSendAttachment;

  /// What [readImageAttachment] returns.
  Future<Uint8List> Function(String attachmentId) onReadImage = (_) async =>
      Uint8List(0);

  /// Every attachment id [saveAttachmentToDevice] was called with.
  final List<String> savedToDevice = [];

  /// Every `id folder` [saveAttachmentToFolder] was called with.
  final List<String> savedToFolder = [];

  @override
  Future<Uint8List> readImageAttachment(String attachmentId) =>
      onReadImage(attachmentId);

  @override
  Stream<List<int>> openAttachmentPlaintext(String attachmentId) =>
      Stream.value(const [1, 2, 3]);

  /// What [openFilePlaintext] reads, by attachment id.
  final Map<String, Uint8List> files = {};

  @override
  Stream<List<int>> openFilePlaintext(ChatOpenAttachment described) =>
      Stream.value(files[described.id]!);

  @override
  Future<String?> saveAttachmentToDevice(String attachmentId) async {
    savedToDevice.add(attachmentId);
    return attachmentId;
  }

  @override
  Future<void> saveAttachmentToFolder(
    String attachmentId, {
    required String folder,
  }) async => savedToFolder.add('$attachmentId $folder');

  /// The client message id of each [send], in step with [sent].
  final List<String?> sentClientIds = [];

  /// The message each [send] quoted, in step with [sent].
  final List<int?> sentReplyTo = [];

  /// The link preview each [send] carried, in step with [sent].
  final List<ChatLinkPreview?> sentPreviews = [];

  /// The sticker each [send] was, in step with [sent].
  final List<ChatStickerItem?> sentStickers = [];

  /// Every `messageId text` [edit] was called with.
  final List<String> edited = [];

  /// Every message id [delete] was called with.
  final List<int> deleted = [];

  /// Every `messageId emoji` [toggleReaction] was called with.
  final List<String> reacted = [];

  /// How many times [notifyTyping] ran.
  int typed = 0;

  /// What [typingUserIds] returns.
  Set<int> fakeTyping = const {};

  @override
  void notifyTyping() => typed++;

  @override
  Set<int> get typingUserIds => fakeTyping;

  /// How many times [open] ran.
  int opens = 0;

  /// Whether [dispose] ran.
  bool disposed = false;

  @override
  List<ChatTimelineEntry> get entries => fakeEntries;

  @override
  int? get newestMessageId => fakeEntries
      .whereType<ChatTimelineMessage>()
      .map((m) => m.message.id)
      .fold<int?>(null, (max, id) => max == null || id > max ? id : max);

  @override
  int? get oldestMessageId => fakeEntries
      .whereType<ChatTimelineMessage>()
      .map((m) => m.message.id)
      .fold<int?>(null, (min, id) => min == null || id < min ? id : min);

  /// The channel's messages before the loaded ones, oldest first, which
  /// [readHistory] pages.
  List<ChatTimelineMessage> fakeHistory = const [];

  /// The `before` of every [readHistory].
  final List<int> historyReads = [];

  /// Runs on every [readHistory]; throw from it to fail the read.
  Future<void> Function()? onReadHistory;

  @override
  Future<List<ChatTimelineMessage>> readHistory({required int before}) async {
    historyReads.add(before);
    await onReadHistory?.call();
    final older = fakeHistory.where((m) => m.message.id < before).toList();
    final skip = older.length - ChatMessagesService.maxPage;
    return older.sublist(skip < 0 ? 0 : skip);
  }

  /// Replaces [fakeEntries] and notifies, as a message arriving does.
  void setEntries(List<ChatTimelineEntry> entries) {
    fakeEntries = entries;
    notifyListeners();
  }

  /// What [open] leaves in [root] for a side conversation; null makes its
  /// root missing.
  ChatTimelineMessage? fakeRoot;

  @override
  bool holds(int messageId) => fakeEntries.any(
    (e) => e is ChatTimelineMessage && e.message.id == messageId,
  );

  /// What [loadBranches] lists, as the Quark would page them.
  List<ChatTimelineMessage> fakeBranches = const [];

  /// How many times [loadBranches] ran.
  int branchLoads = 0;

  @override
  Future<void> loadBranches({bool more = false}) async {
    branchLoads++;
    branches = fakeBranches;
    notifyListeners();
  }

  @override
  Future<void> open() async {
    opens++;
    if (rootId == null) return;
    root = fakeRoot;
    isRootMissing = fakeRoot == null;
  }

  /// How many times [catchUp] ran.
  int catchUps = 0;

  @override
  Future<void> catchUp() async => catchUps++;

  @override
  Future<void> loadOlder() async {}

  @override
  Future<void> send(
    String text, {
    String? clientMessageId,
    int? replyTo,
    ChatLinkPreview? preview,
    ChatStickerItem? sticker,
  }) async {
    sent.add(text);
    sentClientIds.add(clientMessageId);
    sentReplyTo.add(replyTo);
    sentPreviews.add(preview);
    sentStickers.add(sticker);
    await onSend?.call(text);
  }

  /// Every plan [sendPlan] posted.
  final List<ChatPlan> sentPlans = [];

  /// Thrown by the next [sendPlan], once.
  Object? failPlanWith;

  @override
  Future<void> sendPlan(ChatPlan plan) async {
    if (failPlanWith case final error?) {
      failPlanWith = null;
      throw error;
    }
    sentPlans.add(plan);
  }

  @override
  Future<void> sendAttachment({
    required String name,
    required String mime,
    required Uint8List bytes,
    String caption = '',
    String? clientMessageId,
    ChatVoiceItem? voice,
  }) async {
    sentAttachments.add('$name|$caption');
    if (voice != null) sentVoices.add(voice);
    await onSendAttachment?.call();
  }

  /// Every copy [forward] posted here: its text and the names of its files.
  final List<String> forwarded = [];

  /// Runs on every [forward]; throw from it to fail the forward.
  Future<void> Function()? onForward;

  @override
  Future<void> forward({
    required String text,
    List<ChatOpenAttachment> files = const [],
    ChatLinkPreview? preview,
    required Stream<List<int>> Function(ChatOpenAttachment file) plaintextOf,
  }) async {
    forwarded.add([text, for (final f in files) f.name].join(' '));
    await onForward?.call();
  }

  @override
  Future<void> edit(int messageId, String text) async =>
      edited.add('$messageId $text');

  @override
  Future<void> delete(int messageId) async => deleted.add(messageId);

  @override
  Future<void> toggleReaction(int messageId, String emoji) async =>
      reacted.add('$messageId $emoji');

  @override
  void dispose() {
    disposed = true;
    super.dispose();
  }
}

/// A Member's set, what everyone gets on `general`.
const memberSet = {
  ChatPermission.readMessages,
  ChatPermission.sendMessages,
  ChatPermission.addReactions,
  ChatPermission.attachFiles,
};

/// Every permission, what a channel's creator gets.
final ownerSet = ChatPermission.values.toSet();

/// Channels: `general` (1, the default, as a Member) and `random` (2, owned).
final fakeChannels = [
  const ChatChannel(
    id: 1,
    name: 'general',
    isDefault: true,
    permissions: memberSet,
  ),
  ChatChannel(id: 2, name: 'random', isPrivate: true, permissions: ownerSet),
];

/// A [ChatController] wired to fakes, with every fake reachable.
///
/// Channel changes act on [channels] as the Quark would, and each records
/// itself in [calls]. [failWith], when set, is what the next change throws.
class FakeChat {
  /// Builds the fakes and the controller.
  FakeChat({
    List<ChatChannel>? channels,
    List<ChatChannelArea>? areas,
    List<ChatMember>? members,
    this.otherChannels = const [],
    this.isAdmin = false,
    this.unlocked = true,
    this.needsPhraseWrap = false,
    Future<ChatLinkPreview?> Function(Uri url)? fetchLinkPreview,
    ChatIdentityTrustStore? trustStore,
    ChatSearchIndexController? searchIndex,
    Future<ChatPublicKeys?> Function(int userId)? fetchUserKeys,
    ChatPublicKeys? Function()? selfPublicKeys,
    ChatCrypto? Function()? crypto,
    FakeChatNicknames? nicknames,
    ChatReadCacheController? readCache,
    ConnectionMode? Function()? connectionMode,
    Listenable? connectionChanges,
    ChatOutboxController? outbox,
    ChatRemindersController? reminders,
    ChatCollapsedAreasStore? collapsedAreasStore,
    ChatPlansController? plans,
  }) : nicknames = nicknames ?? FakeChatNicknames(),
       channels = [...(channels ?? fakeChannels)],
       areas = [...(areas ?? const <ChatChannelArea>[])],
       members =
           members ??
           [ChatMember(userId: 7, name: 'ada', permissions: ownerSet)],
       trustStore =
           trustStore ??
           ChatIdentityTrustStore(
             persist: false,
             activeHost: () => 'fake.local',
             selfUserId: () => 7,
           ) {
    controller = ChatController(
      listChannels: () async {
        if (unreachable case final e?) throw e;
        return this.channels;
      },
      readCache: readCache,
      plans: plans,
      outbox: outbox,
      reminders: reminders,
      collapsedAreasStore: collapsedAreasStore,
      connectionMode: connectionMode,
      connectionChanges: connectionChanges,
      listAllChannels: () async {
        calls.add('list all');
        return [...this.channels, ...otherChannels];
      },
      isAdmin: () => isAdmin,
      listAreas: () async {
        if (unreachable case final e?) throw e;
        final manager =
            isAdmin ||
            this.channels.any(
              (c) =>
                  !c.isDirect &&
                  c.permissions.contains(ChatPermission.manageChannel),
            );
        final sorted = [...this.areas]
          ..sort((a, b) {
            final cmp = a.position.compareTo(b.position);
            return cmp != 0 ? cmp : a.id.compareTo(b.id);
          });
        return (
          areas: [
            for (final area in sorted)
              if (manager ||
                  this.channels.any(
                    (c) => c.isMember && !c.isDirect && c.areaId == area.id,
                  ))
                area,
          ],
          canManage: manager,
        );
      },
      createArea: (name) async {
        calls.add('create area "$name"');
        _fail();
        final trimmed = name.trim();
        if (this.areas.any(
          (a) => a.name.toLowerCase() == trimmed.toLowerCase(),
        )) {
          throw const ApiException(409, 'create area');
        }
        final nextPos = this.areas.isEmpty
            ? 0
            : this.areas
                      .map((a) => a.position)
                      .reduce((a, b) => a > b ? a : b) +
                  1;
        final nextId = this.areas.isEmpty
            ? 1
            : this.areas.map((a) => a.id).reduce((a, b) => a > b ? a : b) + 1;
        final created = ChatChannelArea(
          id: nextId,
          name: trimmed,
          position: nextPos,
        );
        this.areas.add(created);
        return created;
      },
      renameArea: (areaId, name) async {
        calls.add('rename area $areaId "$name"');
        _fail();
        final trimmed = name.trim();
        if (this.areas.any(
          (a) =>
              a.id != areaId && a.name.toLowerCase() == trimmed.toLowerCase(),
        )) {
          throw const ApiException(409, 'rename area');
        }
        final idx = this.areas.indexWhere((a) => a.id == areaId);
        if (idx < 0) throw const ApiException(404, 'rename area');
        final updated = ChatChannelArea(
          id: areaId,
          name: trimmed,
          position: this.areas[idx].position,
        );
        this.areas[idx] = updated;
        return updated;
      },
      reorderAreas: (areaIds) async {
        calls.add('reorder areas ${areaIds.join(',')}');
        _fail();
        final reordered = <ChatChannelArea>[
          for (var i = 0; i < areaIds.length; i++)
            ChatChannelArea(
              id: areaIds[i],
              name: this.areas.firstWhere((a) => a.id == areaIds[i]).name,
              position: i,
            ),
        ];
        this.areas
          ..clear()
          ..addAll(reordered);
        return reordered;
      },
      deleteArea: (areaId) async {
        calls.add('delete area $areaId');
        _fail();
        this.areas.removeWhere((a) => a.id == areaId);
        for (var i = 0; i < this.channels.length; i++) {
          final old = this.channels[i];
          if (old.areaId == areaId) {
            this.channels[i] = ChatChannel(
              id: old.id,
              name: old.name,
              topic: old.topic,
              isDefault: old.isDefault,
              isPrivate: old.isPrivate,
              permissions: old.permissions,
              createdBy: old.createdBy,
              unreadCount: old.unreadCount,
              branchUnreadCount: old.branchUnreadCount,
              otherBranchUnreadCount: old.otherBranchUnreadCount,
              lastReadMessageId: old.lastReadMessageId,
              kind: old.kind,
              members: old.members,
              forked: old.forked,
              createdAt: old.createdAt,
              anonymous: old.anonymous,
              hideHistory: old.hideHistory,
              selfId: old.selfId,
              slowModeSeconds: old.slowModeSeconds,
              slowModeExempt: old.slowModeExempt,
              nextPostAt: old.nextPostAt,
              retentionDays: old.retentionDays,
              lastMessageId: old.lastMessageId,
              lastMessageAt: old.lastMessageAt,
            );
          }
        }
      },
      listPresence: () async {
        presenceFetches++;
        return {...online};
      },
      createChannel: (name, topic, {anonymous = false, areaId}) async {
        calls.add(
          'create $name "$topic"'
          '${anonymous ? ' anonymous' : ''}'
          '${areaId == null ? '' : ' area=$areaId'}',
        );
        _fail();
        final channel = ChatChannel(
          id: 10 + this.channels.length,
          name: name,
          topic: topic,
          isPrivate: true,
          permissions: ownerSet,
          anonymous: anonymous,
          selfId: anonymous ? -700 : null,
          areaId: areaId,
        );
        this.channels.add(channel);
        return channel;
      },
      openDirectMessage: (userIds, {fromChannelId}) async {
        calls.add(
          'open dm ${userIds.join(',')}'
          '${fromChannelId == null ? '' : ' from $fromChannelId'}',
        );
        _fail();
        final people = {7, ...userIds};
        final existing = this.channels
            .where(
              (c) =>
                  c.isDirect &&
                  c.members.length == people.length &&
                  c.members.every((m) => people.contains(m.id)),
            )
            .firstOrNull;
        if (existing != null) return existing;
        final channel = ChatChannel(
          id: 10 + this.channels.length,
          name: '',
          kind: ChatChannel.directKind,
          forked: fromChannelId != null,
          createdBy: 7,
          createdAt: DateTime.utc(2026, 9, 25, 9),
          isPrivate: true,
          permissions: ChatPermissionPreset.member.permissions,
          members: [
            for (final u in principals.users)
              if (people.contains(u.id))
                ChatMemberUser(id: u.id, username: u.username),
          ],
        );
        this.channels.add(channel);
        return channel;
      },
      updateChannel:
          (
            id, {
            required name,
            required topic,
            slowModeSeconds,
            hideHistory,
            areaId,
            clearArea = false,
            areaPosition,
          }) async {
            calls.add(
              'update $id $name "$topic"'
              '${slowModeSeconds == null ? '' : ' slow $slowModeSeconds'}'
              '${hideHistory == null ? '' : ' hideHistory=$hideHistory'}'
              '${areaId == null ? '' : ' area=$areaId'}'
              '${clearArea ? ' clearArea' : ''}',
            );
            _fail();
            final i = this.channels.indexWhere((c) => c.id == id);
            final old = this.channels[i];
            final nextAreaId = clearArea ? null : (areaId ?? old.areaId);
            return this.channels[i] = ChatChannel(
              id: id,
              name: name,
              topic: topic,
              isDefault: old.isDefault,
              isPrivate: old.isPrivate,
              permissions: old.permissions,
              unreadCount: old.unreadCount,
              slowModeSeconds: slowModeSeconds ?? old.slowModeSeconds,
              hideHistory: hideHistory ?? old.hideHistory,
              areaId: nextAreaId,
              areaPosition: nextAreaId == null
                  ? 0
                  : (areaPosition ?? old.areaPosition),
            );
          },
      deleteChannel: (id) async {
        calls.add('delete $id');
        _fail();
        this.channels.removeWhere((c) => c.id == id);
      },
      removeMember: (id, {userId, groupId}) async {
        calls.add('remove $id user=$userId group=$groupId');
        _fail();
        // Leaving takes the channel off this account's list.
        if (userId == 7) this.channels.removeWhere((c) => c.id == id);
        return (members: const <ChatMember>[], event: leaveEvent);
      },
      ensureKeys: (id) async {
        calls.add('ensure keys $id');
        return false;
      },
      regenerateKeys: (id) async {
        calls.add('regenerate keys $id');
        _fail();
        waiting.remove(id);
        keys.notifyListeners();
      },
      signMemberChange: (event, {userId, groupId, permissions}) async =>
          calls.add('sign ${event?.id} user=$userId $permissions'),
      setRetention: (id, days) async {
        calls.add('retention $id $days');
        _fail();
        final i = this.channels.indexWhere((c) => c.id == id);
        final old = this.channels[i];
        this.channels[i] = ChatChannel(
          id: id,
          name: old.name,
          topic: old.topic,
          kind: old.kind,
          members: old.members,
          isDefault: old.isDefault,
          isPrivate: old.isPrivate,
          permissions: old.permissions,
          retentionDays: days,
        );
        return (
          this.channels[i],
          retentionEvent ??
              ChatChannelEvent(
                id: 44,
                channelId: id,
                kind: ChatChannelEvent.retentionSet,
                actorId: 7,
                payload: '{"days":$days}',
                createdAt: DateTime.utc(2026, 9, 25),
              ),
        );
      },
      signEvent: (event) async => calls.add('sign event ${event.id}'),
      rememberChannels: (channels) => remembered = channels,
      listMembers: (_) async {
        memberLoads++;
        if (unreachable case final e?) throw e;
        return this.members;
      },
      setMember: (id, {userId, groupId, required permissions}) async {
        calls.add(
          'set $id user=$userId group=$groupId '
          '${ChatPermissionPreset.labelOf(permissions)}',
        );
        final error = setFailWith;
        if (error != null) throw error;
        return (members: this.members, event: setEvent);
      },
      setAlias: (id, {required userId, required alias}) async {
        calls.add('alias $id user=$userId "$alias"');
        _fail();
        return this.members;
      },
      setLabel: (id, label) async {
        calls.add('label $id "$label"');
        _fail();
      },
      clearLabel: (id, userId) async {
        calls.add('clear label $id user=$userId');
        _fail();
      },
      loadPrincipals: () async {
        calls.add('principals');
        _fail();
        return principals;
      },
      messagesFor: (id) => opened[id] = FakeChatMessages(id)
        ..onReadImage = readImage
        ..fakeEntries = entries[id] ?? const []
        ..fakeBranches = branchLists[id] ?? const [],
      branchFor: (id, rootId) =>
          branches[rootId] = FakeChatMessages(id, rootId: rootId)
            ..fakeRoot = roots[rootId]
            ..fakeEntries = replies[rootId] ?? const [],
      isUnlocked: () => unlocked,
      needsRecoveryPhraseWrap: () => needsPhraseWrap,
      unlock: (password) async {
        if (password != 'right') throw Exception('wrong');
        unlocked = true;
        keys.notifyListeners();
      },
      isWaitingForKey: waiting.contains,
      keyChanges: keys,
      currentUserId: () => 7,
      events: events.stream,
      now: () => DateTime(2026, 9, 25, 12),
      // No test reaches a real page: without a fake, no previews are made.
      fetchLinkPreview: fetchLinkPreview,
      canFetchLinkPreviews: fetchLinkPreview != null,
      trustStore: this.trustStore,
      searchIndex: searchIndex,
      keyMismatchesIn: (channelId) =>
          Set.unmodifiable(channelKeyMismatches[channelId] ?? const <int>{}),
      fetchUserKeys: fetchUserKeys ?? ((id) async => userKeys[id]),
      selfPublicKeys: selfPublicKeys ?? (() => myPublicKeys),
      crypto: crypto ?? (() => chatCrypto),
      saveBytes: (bytes, name) async {
        calls.add('download $name');
        exported = utf8.decode(bytes);
        return name;
      },
      uploadBytes: (folder, name, bytes, {keepBoth = false}) async {
        calls.add('upload "$folder" $name keepBoth=$keepBoth');
        exported = utf8.decode(bytes);
        return ['$folder/$name'];
      },
      nicknames: this.nicknames.controller,
      unread: unread,
      unreadMentions: ChatUnreadMentionsController(
        unread: unread,
        ensureKeys: (_) async => false,
        listMembers: (_) async => this.members,
        fetchMessages: (channelId, {limit}) async =>
            unreadMessages[channelId] ?? const [],
        fetchReplies: (rootId, {limit}) async =>
            unreadReplies[rootId] ?? const [],
        openMessage: (message) => utf8.decode(message.ciphertext ?? const []),
        isUnlocked: () => unlocked,
        keyChanges: keys,
        selfIdIn: (_) => 7,
      ),
      previews: ChatChannelPreviewsController(
        fetchMessages: (channelId, {before, limit}) async => [
          for (final m in unreadMessages[channelId] ?? const <ChatMessage>[])
            if (before == null || m.id < before) m,
        ],
        ensureKeys: (_) async => false,
        openMessage: (message) => message.ciphertext,
        isUnlocked: () => unlocked,
        keyChanges: keys,
        events: events.stream,
      ),
      pins: ChatPinsController(
        fetchPins: (channelId) async => (
          pins: List<ChatPinnedMessage>.of(
            pinnedMessages[channelId] ?? const [],
          ),
          maxPins: ChatPinsController.defaultMaxPins,
        ),
        pinMessage: (channelId, messageId) async {
          _fail();
          final current = pinnedMessages[channelId] ?? <ChatPinnedMessage>[];
          final existing = current
              .where((p) => p.message.id == messageId)
              .firstOrNull;
          if (existing != null) return existing;
          if (current.length >= ChatPinsController.defaultMaxPins) {
            throw const ApiException(409, 'pin');
          }
          final entry = (opened[channelId]?.fakeEntries ?? entries[channelId])
              ?.whereType<ChatTimelineMessage>()
              .where((m) => m.message.id == messageId)
              .firstOrNull;
          final msg =
              entry?.message ??
              ChatMessage(
                id: messageId,
                channelId: channelId,
                authorId: 7,
                keyVersion: 1,
                ciphertext: Uint8List.fromList(utf8.encode(entry?.text ?? '')),
                createdAt: DateTime.utc(2026, 9, 25),
              );
          final created = ChatPinnedMessage(
            pinnedAt: DateTime.utc(2026, 9, 25, 12),
            pinnedBy: 7,
            pinnedByName: 'ada',
            message: msg.ciphertext == null && entry?.text != null
                ? ChatMessage(
                    id: msg.id,
                    channelId: msg.channelId,
                    authorId: msg.authorId,
                    keyVersion: msg.keyVersion,
                    ciphertext: Uint8List.fromList(utf8.encode(entry!.text!)),
                    createdAt: msg.createdAt,
                    rootId: msg.rootId,
                  )
                : msg,
          );
          pinnedMessages[channelId] = [created, ...current];
          return created;
        },
        unpinMessage: (channelId, messageId) async {
          _fail();
          pinnedMessages[channelId] = [
            for (final p in pinnedMessages[channelId] ?? const [])
              if (p.message.id != messageId) p,
          ];
        },
        ensureKeys: (_) async => false,
        openMessage: (message) =>
            waiting.contains(message.channelId) ? null : message.ciphertext,
        isUnlocked: () => unlocked,
        keyChanges: keys,
        events: events.stream,
      ),
      resources: ChatResourcesController(
        listResources: (channelId) async => (
          resources: List<ChatChannelResource>.of(
            channelResources[channelId] ?? const [],
          ),
          maxResources: ChatResourcesController.defaultMaxResources,
        ),
        addResource:
            (
              channelId, {
              required keyVersion,
              required ciphertext,
              required nonce,
              signature,
              signingPubKey,
            }) async {
              _fail();
              final current =
                  channelResources[channelId] ?? <ChatChannelResource>[];
              if (current.length >=
                  ChatResourcesController.defaultMaxResources) {
                throw const ApiException(409, 'addResource');
              }
              final created = ChatChannelResource(
                id: ++_nextResourceId,
                channelId: channelId,
                addedBy: 7,
                addedByName: 'ada',
                keyVersion: keyVersion,
                ciphertext: ciphertext,
                nonce: nonce,
                signature: signature,
                signingPubKey: signingPubKey,
                createdAt: DateTime.utc(2026, 9, 25, 12),
              );
              channelResources[channelId] = [created, ...current];
              return created;
            },
        removeResource: (channelId, resourceId) async {
          _fail();
          channelResources[channelId] = [
            for (final r in channelResources[channelId] ?? const [])
              if (r.id != resourceId) r,
          ];
        },
        ensureKeys: (_) async => false,
        sealPayload: (_, plaintext) async => (
          keyVersion: 1,
          nonce: Uint8List(24),
          ciphertext: plaintext,
          signature: Uint8List(64),
          signingPubKey: Uint8List(32),
        ),
        openPayload: (resource) => waiting.contains(resource.channelId)
            ? (plain: null, verified: false)
            : (
                plain: resource.ciphertext,
                verified: resource.signature != null,
              ),
        checkFileAccess: (path, {serial}) async {
          if (onCheckResourceFile case final check?) {
            return check(path, serial: serial);
          }
          return (
            isDir: !path.contains('.'),
            fileType: 'generic',
            name: path.split('/').last,
          );
        },
        listAlbums: ({tree = false}) async => resourceAlbums,
        isUnlocked: () => unlocked,
        keyChanges: keys,
        events: events.stream,
      ),
      systemNotices: ChatSystemNoticesController(
        listNotices: (channelId, {before, limit}) async {
          final all = [
            for (final n
                in channelNotices[channelId] ?? const <ChatSystemNotice>[])
              if (before == null || n.id < before) n,
          ];
          final cap = limit ?? 50;
          final hasMore = all.length > cap;
          final page = hasMore ? all.sublist(0, cap) : all;
          return (
            notices: page,
            nextBefore: hasMore ? page.last.id : null,
            encrypted: false,
          );
        },
        fetchSettings: () async =>
            noticeSettings ??
            ChatSystemNoticeSettings(
              enabled: false,
              channelId: 1,
              channelName: 'general',
              categories: const ChatNoticeCategoriesData(),
              canManage: isAdmin,
            ),
        updateSettings:
            ({
              required enabled,
              required channelId,
              required categories,
            }) async {
              _fail();
              if (!isAdmin) throw const ApiException(403, 'updateSettings');
              final target = [...this.channels, ...otherChannels]
                  .where(
                    (c) => c.id == channelId && !c.isDirect && !c.anonymous,
                  )
                  .firstOrNull;
              if (target == null) {
                throw const ApiException(400, 'updateSettings');
              }
              calls.add(
                'notice settings enabled=$enabled channel=$channelId '
                'backup=${categories.backup} updates=${categories.updates} '
                'sharing=${categories.sharing} calendar=${categories.calendar}',
              );
              return noticeSettings = ChatSystemNoticeSettings(
                enabled: enabled,
                channelId: channelId,
                channelName: target.name,
                categories: categories,
                canManage: true,
              );
            },
        events: events.stream,
        now: () => DateTime.utc(2026, 9, 25, 12),
      ),
    );
  }

  /// The local system notices each channel's fake starts with (#5551).
  final Map<int, List<ChatSystemNotice>> channelNotices = {};

  /// Household system notice settings in this fake (#5551).
  ChatSystemNoticeSettings? noticeSettings;

  /// The pinned messages each channel's fake starts with (#5498).
  final Map<int, List<ChatPinnedMessage>> pinnedMessages = {};

  /// The standing resources each channel's fake starts with (#5538).
  final Map<int, List<ChatChannelResource>> channelResources = {};

  int _nextResourceId = 100;

  /// Optional open-time file stat callback for standing channel resources.
  Future<({bool isDir, String fileType, String name})> Function(
    String path, {
    String? serial,
  })?
  onCheckResourceFile;

  /// Accessible photo albums returned during open-time resource checks.
  List<PhotoAlbum> resourceAlbums = const [];

  /// The newest messages of each channel never opened, their text as their
  /// ciphertext, which the unread mentions are counted from.
  final Map<int, List<ChatMessage>> unreadMessages = {};

  /// The newest replies of each side conversation, by root, as
  /// [unreadMessages] (#4349).
  final Map<int, List<ChatMessage>> unreadReplies = {};

  /// The nicknames people chose (#5386); none unless a test gives some.
  final FakeChatNicknames nicknames;

  /// The text of the last poll export, downloaded or uploaded.
  String? exported;

  /// When set, what listing the channels or a channel's members throws, as
  /// a Quark out of reach does (#5430).
  Object? unreachable;

  /// Every `channelId messageId` the read marker was moved to, and every
  /// `branch rootId messageId` a side conversation's was (#4349).
  final List<String> marked = [];

  /// The unread counts the controller reads, fed by the same [events].
  late final ChatUnreadController unread = ChatUnreadController(
    listChannels: () async => channels,
    markRead: (channelId, messageId) async {
      marked.add('$channelId $messageId');
      return ChatReadMarker(
        channelId: channelId,
        lastReadMessageId: messageId,
        unreadCount: 0,
      );
    },
    markBranchRead: (rootId, messageId) async {
      marked.add('branch $rootId $messageId');
      return ChatReadMarker(
        channelId: 1,
        rootId: rootId,
        lastReadMessageId: messageId,
        unreadCount: 0,
      );
    },
    currentUserId: () => 7,
    events: events.stream,
  );

  /// The timeline each channel's fake starts with.
  final Map<int, List<ChatTimelineEntry>> entries = {};

  /// The channels the account can see, as the Quark holds them; replace
  /// them to change what the account may do, then fire
  /// `chat_channel_changed`.
  List<ChatChannel> channels;

  /// The household areas on the Quark (#3560); replace them and fire
  /// `chat_areas_changed` to simulate a live area update.
  List<ChatChannelArea> areas;

  /// The open channel's members, as the Quark holds them.
  List<ChatMember> members;

  /// How many times the members were listed.
  int memberLoads = 0;

  /// The channel list last handed to the keys controller, which publishes
  /// keys for its anonymous channels (#2949).
  List<ChatChannel>? remembered;

  /// Who the Quark offers to share with: `everyone` and ada (7), bob (8) and
  /// cy (9).
  SharePrincipals principals = const SharePrincipals(
    users: [
      (id: 7, username: 'ada'),
      (id: 8, username: 'bob'),
      (id: 9, username: 'cy'),
    ],
    groups: [(id: 1, name: 'everyone', builtin: true)],
  );

  /// What every member change throws while set.
  Object? setFailWith;

  /// The event a member change answers with.
  ChatChannelEvent? setEvent = ChatChannelEvent(
    id: 43,
    channelId: 12,
    kind: ChatChannelEvent.memberSet,
    actorId: 7,
    payload: '{}',
    createdAt: DateTime.utc(2026, 9, 25),
  );

  /// The event an auto-delete change answers with; null answers with one
  /// that records the days asked for.
  ChatChannelEvent? retentionEvent;

  /// The controller under test.
  late final ChatController controller;

  /// For an admin, the channels they are not in.
  final List<ChatChannel> otherChannels;

  /// Whether the account is an admin.
  bool isAdmin;

  /// Every channel change and key call, in order.
  final List<String> calls = [];

  /// What the next channel change throws, then forgets.
  Object? failWith;

  /// The event a leave answers with.
  ChatChannelEvent? leaveEvent = ChatChannelEvent(
    id: 42,
    channelId: 2,
    kind: ChatChannelEvent.memberRemoved,
    actorId: 7,
    payload: '{"userId":7,"name":"ada"}',
    createdAt: DateTime.utc(2026, 9, 25),
  );

  void _fail() {
    final error = failWith;
    failWith = null;
    if (error != null) throw error;
  }

  /// Whether chat is unlocked.
  bool unlocked;

  /// Whether chat keys lack a recovery-phrase wrap (#3530).
  bool needsPhraseWrap;

  /// Channels waiting for a key.
  final Set<int> waiting = {};

  /// Local identity trust store for this fake chat (#2748).
  final ChatIdentityTrustStore trustStore;

  /// Per-channel blocked member ids due to identity key mismatch (#2748).
  final Map<int, Set<int>> channelKeyMismatches = {};

  /// Published public keys returned by `fetchUserKeys` in tests (#2748).
  final Map<int, ChatPublicKeys> userKeys = {};

  /// Caller's own public keys for safety-number derivation in tests (#2748).
  ChatPublicKeys? myPublicKeys;

  /// Crypto instance for safety-number derivation in tests (#2748).
  ChatCrypto? chatCrypto;

  /// Fires as the key controllers would.
  final ChangeNotifier keys = ChangeNotifier();

  /// The events socket.
  final StreamController<FileEvent> events = StreamController.broadcast();

  /// The accounts the Quark says are online (#4636).
  Set<int> online = {};

  /// How many times the controller asked who is online.
  int presenceFetches = 0;

  /// What each timeline's `readImageAttachment` returns.
  Future<Uint8List> Function(String attachmentId) readImage = (_) async =>
      Uint8List(0);

  /// The newest timeline made for each channel.
  final Map<int, FakeChatMessages> opened = {};

  /// The root each side conversation's fake reads, by root id; one not
  /// here is missing.
  final Map<int, ChatTimelineMessage> roots = {};

  /// The replies each side conversation's fake starts with, by root id.
  final Map<int, List<ChatTimelineEntry>> replies = {};

  /// The side conversations each channel's fake lists (#4351), by channel id.
  final Map<int, List<ChatTimelineMessage>> branchLists = {};

  /// The newest side conversation made for each root.
  final Map<int, FakeChatMessages> branches = {};

  /// Seeds [channelId] with a timeline message and returns `this` for chaining.
  FakeChat withMessage(int channelId, ChatTimelineMessage entry) {
    (entries[channelId] ??= []).add(entry);
    return this;
  }

  /// Creates and appends a [ChatTimelineMessage] in [channelId].
  ChatTimelineMessage addMessage(
    int channelId, {
    required int id,
    int authorId = 7,
    int keyVersion = 1,
    ChatMessageState state = ChatMessageState.ready,
    String? text,
    Uint8List? ciphertext,
    DateTime? createdAt,
  }) {
    final entry = ChatTimelineMessage(
      message: ChatMessage(
        id: id,
        channelId: channelId,
        authorId: authorId,
        keyVersion: keyVersion,
        ciphertext: ciphertext,
        createdAt: createdAt ?? DateTime.utc(2026, 9, 25, 10, id),
      ),
      state: state,
      text: text,
    );
    (entries[channelId] ??= []).add(entry);
    return entry;
  }
}

/// Copies a channel [key]'s raw bytes into a fresh [SecureKey] for a second
/// simulated device or member.
SecureKey cloneChannelKey(ChatCrypto crypto, SecureKey key) =>
    crypto.channelKeyFromBytes(key.extractBytes());

/// An in-memory [ChatChannelKeysController] holding explicit channel/version
/// keys for tests.
class FakeChatChannelKeysController extends ChatChannelKeysController {
  /// Creates an empty key holder scoped to [defaultChannelId].
  FakeChatChannelKeysController({
    this.defaultChannelId = 7,
    this.onVerifyEvent,
    this.current = 1,
  });

  /// Creates a key holder holding version 1 [key] for [channelId] (or all
  /// channels when [channelId] is null).
  FakeChatChannelKeysController.single(
    SecureKey key, {
    int? channelId,
    bool verifyEvents = false,
  }) : defaultChannelId = channelId,
       current = 1,
       onVerifyEvent = verifyEvents ? ((_) => true) : null {
    held[1] = key;
    if (channelId != null) {
      byChannel[channelId] = {1: key};
    } else {
      anyChannel = true;
    }
  }

  /// Creates a key holder holding version 1 keys for multiple channels.
  FakeChatChannelKeysController.channels(
    Map<int, SecureKey> keys, {
    bool verifyEvents = false,
  }) : defaultChannelId = null,
       current = 1,
       onVerifyEvent = verifyEvents ? ((_) => true) : null {
    for (final MapEntry(:key, :value) in keys.entries) {
      byChannel[key] = {1: value};
    }
  }

  /// Default channel for [grant] and [held] lookups; null matches all.
  final int? defaultChannelId;

  /// Whether [single] matches any channel id.
  bool anyChannel = false;

  /// Keys held for [defaultChannelId], keyed by version.
  final Map<int, SecureKey> held = {};

  /// Keys held per channel id and version.
  final Map<int, Map<int, SecureKey>> byChannel = {};

  /// Current key version reported for channels without an explicit override.
  int current;

  /// Optional per-channel current version overrides.
  final Map<int, int> currentByChannel = {};

  /// Optional event signature verification hook; defaults to
  /// `event.signature != null`.
  bool Function(ChatChannelEvent event)? onVerifyEvent;

  /// Makes [version] available, notifying listeners as a grant landing would.
  void grant(int version, SecureKey key, {int? channelId}) {
    final target = channelId ?? defaultChannelId;
    if (target == null) {
      anyChannel = true;
      held[version] = key;
    } else {
      (byChannel[target] ??= {})[version] = key;
      if (target == defaultChannelId) {
        held[version] = key;
      }
    }
    notifyListeners();
  }

  /// Forgets every held key, notifying listeners as locking chat would.
  void forgetAll() {
    held.clear();
    byChannel.clear();
    notifyListeners();
  }

  @override
  Future<bool> ensureKeys(int channelId) async {
    final version = currentVersion(channelId);
    if (anyChannel) return held[version] == null;
    if (byChannel.isNotEmpty) return byChannel[channelId]?[version] == null;
    return defaultChannelId == channelId ? held[version] == null : true;
  }

  @override
  SecureKey? keyFor(int channelId, int version) {
    if (anyChannel) return held[version];
    if (byChannel.containsKey(channelId)) {
      return byChannel[channelId]?[version];
    }
    return defaultChannelId == channelId ? held[version] : null;
  }

  @override
  int currentVersion(int channelId) => currentByChannel[channelId] ?? current;

  @override
  bool verifyEvent(ChatChannelEvent event) =>
      onVerifyEvent?.call(event) ?? event.signature != null;
}

/// An in-memory Quark chat backend supporting messages, attachments across
/// channels, reactions, polls, side conversations, saved messages, offline
/// outages, and event broadcasting.
class FakeChatMessagesQuark {
  /// Creates a fake chat backend using [defaultChannelId] and [epoch].
  FakeChatMessagesQuark({
    this.defaultChannelId = 7,
    DateTime? epoch,
    this.crypto,
    this.key,
    this.multiChannelStrict = false,
  }) : epoch = epoch ?? DateTime.utc(2026, 9, 1);

  /// Channel id used by default helpers such as [post] and [attachmentBodies].
  final int defaultChannelId;

  /// Base timestamp for generated messages, edits, and deletions.
  final DateTime epoch;

  /// Optional crypto instance used by [postSealed] and [seal].
  final ChatCrypto? crypto;

  /// Optional default channel key used by [postSealed] and [seal].
  final SecureKey? key;

  /// When true, uses minimal multi-channel post/attachment semantics suitable
  /// for cross-channel forwarding tests.
  final bool multiChannelStrict;

  /// All stored messages across channels.
  final List<ChatMessage> messages = [];

  /// All stored channel events.
  final List<ChatChannelEvent> events = [];

  /// Reactions keyed by message id.
  final Map<int, List<ChatReaction>> reactions = {};

  /// Polls keyed by message id.
  final Map<int, ChatPoll> polls = {};

  /// Poll answers keyed by message id then author user id.
  final Map<int, Map<int, ChatPollResponse>> answers = {};

  /// Who hears an event on [live]; everyone when unset.
  final audience = Expando<Set<int>>();

  /// Broadcast stream simulating the events socket.
  final live = StreamController<FileEvent>.broadcast();

  /// Broadcast stream simulating socket reconnect notices.
  final reconnects = StreamController<void>.broadcast();

  /// When true, suppresses live event broadcasts.
  bool drop = false;

  /// When true, network fetches throw `http.ClientException('no route')`.
  bool offline = false;

  /// Pages requested via `fetchMessages`, formatted as `newest`, `before=N`,
  /// or `after=N`.
  final List<String> pages = [];

  /// Stores the next post and then throws, simulating a lost response (#3531).
  bool loseResponse = false;

  /// What each client message id was stored as (#3531).
  final Map<String, ChatMessage> byClientId = {};

  /// Attachment ids uploaded via `putAttachment`, in order.
  final List<String> uploadedAttachmentIds = [];

  /// Attachment ids included on the most recent post.
  List<String>? lastAttachmentIds;

  /// How many times an attachment body was downloaded.
  var attachmentDownloads = 0;

  /// Ciphertext uploaded for an attachment id, keyed by `(channelId, id)`.
  final Map<(int, String), List<int>> attachments = {};

  /// View of uploaded attachment bodies keyed by attachment id for
  /// [defaultChannelId].
  Map<String, List<int>> get attachmentBodies => {
    for (final MapEntry(key: (ch, id), :value) in attachments.entries)
      if (ch == defaultChannelId) id: value,
  };

  /// One-shot error thrown on the next `putAttachment` call.
  Object? failNextUpload;

  /// When true, the next `getAttachment` returns a truncated stream.
  bool truncateNextDownload = false;

  /// How many times a client sent typing status.
  var typings = 0;

  /// Each account's saved message ids (#3562).
  final Map<int, Set<int>> savedBy = {};

  /// One-shot error thrown on the next `setSaved` call.
  Object? failNextSave;

  /// How many times a client read side-conversation replies.
  var replyFetches = 0;

  int _nextId = 1;

  /// Returns messages stored in [channelId].
  List<ChatMessage> inChannel(int channelId) => [
    for (final m in messages)
      if (m.channelId == channelId) m,
  ];

  /// Encrypts [text] under [key] and [crypto] for [channelId] (defaulting to
  /// [defaultChannelId]).
  Uint8List seal(String text, {int? channelId}) {
    final c = crypto!;
    final k = key!;
    return c.encrypt(
      utf8.encode(text),
      k,
      additionalData: c.messageAad(
        channelId: channelId ?? defaultChannelId,
        keyVersion: 1,
      ),
    );
  }

  /// Stores [count] encrypted messages reading `m<id>` in [defaultChannelId].
  void postSealed(int count, {DateTime? at, int authorId = 3}) {
    for (var i = 0; i < count; i++) {
      final id = _nextId++;
      messages.add(
        ChatMessage(
          id: id,
          channelId: defaultChannelId,
          authorId: authorId,
          keyVersion: 1,
          ciphertext: seal('m$id'),
          createdAt: at ?? epoch.add(Duration(seconds: id)),
        ),
      );
    }
  }

  /// Replaces message [id]'s ciphertext with sealed [text].
  void editSealed(int id, String text) {
    final i = messages.indexWhere((m) => m.id == id);
    final m = messages[i];
    messages[i] = ChatMessage(
      id: m.id,
      channelId: m.channelId,
      authorId: m.authorId,
      keyVersion: 1,
      ciphertext: seal(text, channelId: m.channelId),
      createdAt: m.createdAt,
      editedAt: epoch.add(const Duration(days: 1)),
    );
  }

  /// Replaces message [id] with a tombstone.
  void deleteSealed(int id) {
    final i = messages.indexWhere((m) => m.id == id);
    messages[i] = messages[i].tombstone(epoch.add(const Duration(days: 1)));
  }

  /// Builds a [ChatMessagesController] wired to this fake Quark.
  ChatMessagesController client(
    ChatChannelKeysController keys,
    ChatCrypto crypto, {
    int? channelId,
    int userId = 2,
    bool selfFromKeys = false,
    int? rootId,
    ChatReadCacheController? readCache,
    bool Function()? isLocked,
    SaveChatAttachmentFn? saveAttachmentFile,
    UploadChatAttachmentFn? uploadAttachmentFile,
    Future<Uint8List?> Function(String name, Uint8List bytes)?
    renderVideoThumbnail,
    Object? fetchMessagesError,
    bool autoDispose = true,
  }) {
    final ch = channelId ?? defaultChannelId;
    final controller = ChatMessagesController(
      channelId: ch,
      rootId: rootId,
      keys: keys,
      crypto: () => (isLocked?.call() ?? false) ? null : crypto,
      readCache: readCache,
      fetchMessages: (cid, {before, after, limit}) async {
        if (fetchMessagesError != null) throw fetchMessagesError;
        if (offline) throw http.ClientException('no route');
        final n = limit ?? 50;
        if (multiChannelStrict) {
          return [
            for (final m in inChannel(cid))
              if (after == null || m.id > after) m,
          ];
        }
        final inCh = messages.where(
          (m) => m.channelId == cid && m.rootId == null,
        );
        ChatMessage withMeta(ChatMessage m) => m.copyWith(
          reactions: reactions[m.id] ?? const [],
          poll: polls[m.id]?.copyWith(answers: visibleAnswers(m.id, userId)),
          saved: savedBy[userId]?.contains(m.id) ?? false,
        );
        if (after != null) {
          pages.add('after=$after');
          return inCh.where((m) => m.id > after).take(n).map(withMeta).toList();
        }
        pages.add(before == null ? 'newest' : 'before=$before');
        final older = inCh
            .where((m) => before == null || m.id < before)
            .map(withMeta)
            .toList();
        return older.sublist(older.length > n ? older.length - n : 0);
      },
      fetchReplies: (rid, {before, after, limit}) async {
        replyFetches++;
        final replies = messages.where((m) => m.rootId == rid);
        return [
          for (final m in replies)
            if ((after == null || m.id > after) &&
                (before == null || m.id < before))
              m,
        ];
      },
      fetchBranches: (cid, {before}) async {
        final newest = <int, ChatMessage>{};
        for (final m in messages) {
          final root = m.rootId;
          if (root == null || m.isDeleted) continue;
          if ((newest[root]?.id ?? 0) < m.id) newest[root] = m;
        }
        final order =
            newest.entries
                .where((e) => before == null || e.value.id < before)
                .toList()
              ..sort((a, b) => b.value.id.compareTo(a.value.id));
        final page = order.take(2).toList();
        return (
          messages: [
            for (final e in page)
              messages
                  .firstWhere((m) => m.id == e.key)
                  .copyWith(
                    branch: ChatBranch(
                      replyCount: messages
                          .where((m) => m.rootId == e.key && !m.isDeleted)
                          .length,
                      lastReplyAt: e.value.createdAt,
                    ),
                  ),
          ],
          nextBefore: page.length == 2 ? page.last.value.id : null,
        );
      },
      postMessage:
          (
            cid,
            keyVersion,
            ciphertext, {
            clientMessageId,
            attachmentIds,
            poll,
            rootId,
          }) async {
            if (multiChannelStrict) {
              final message = ChatMessage(
                id: _nextId++,
                channelId: cid,
                authorId: userId,
                keyVersion: keyVersion,
                ciphertext: ciphertext,
                createdAt: epoch,
              );
              messages.add(message);
              return message;
            }
            lastAttachmentIds = attachmentIds;
            final stored = byClientId[clientMessageId];
            if (stored != null) return stored;
            final message = post(
              cid,
              keyVersion,
              ciphertext,
              poll: poll,
              rootId: rootId,
            );
            if (clientMessageId != null) byClientId[clientMessageId] = message;
            if (loseResponse) {
              loseResponse = false;
              throw Exception('timed out');
            }
            return message;
          },
      sendTyping: (cid) async {
        typings++;
        _emit('chat_typing', {
          'channelId': cid,
          'userId': userId,
        }, hears: {2, 3}..remove(userId));
      },
      editMessage: (id, keyVersion, ciphertext) async => multiChannelStrict
          ? _editQuiet(id, keyVersion, ciphertext)
          : edit(id, keyVersion, ciphertext),
      setSaved: (id, {required saved}) async {
        final error = failNextSave;
        if (error != null) {
          failNextSave = null;
          throw error;
        }
        final mine = savedBy.putIfAbsent(userId, () => {});
        if (saved ? mine.add(id) : mine.remove(id)) {
          _emit(
            'chat_saved_changed',
            {'messageId': id, 'saved': saved},
            hears: {userId},
          );
        }
      },
      deleteMessage: (id) async {
        final i = messages.indexWhere((m) => m.id == id);
        messages[i] = messages[i].tombstone(epoch);
        reactions.remove(id);
        return messages[i];
      },
      addReaction: (messageId, keyVersion, ciphertext) async =>
          react(messageId, userId, keyVersion, ciphertext),
      deleteReaction: (id) async => removeReaction(id),
      answerPoll: (messageId, keyVersion, ciphertext) async =>
          answer(messageId, userId, keyVersion, ciphertext),
      fetchPollAnswers: (messageId) async => visibleAnswers(messageId, userId),
      closePoll: (messageId) async => close(messageId),
      putAttachment: (cid, id, body) async {
        final uploadError = failNextUpload;
        if (uploadError != null) {
          failNextUpload = null;
          throw uploadError;
        }
        uploadedAttachmentIds.add(id);
        final bytes = <int>[
          if (body is Stream<List<int>>)
            for (final part in await body.toList()) ...part
          else
            ...body as List<int>,
        ];
        attachments[(cid, id)] = bytes;
        return bytes.length;
      },
      getAttachment: (cid, id, {sink}) async {
        attachmentDownloads++;
        final stored = attachments[(cid, id)];
        if (stored == null) {
          if (multiChannelStrict) throw const MessageException('not found');
          return Stream<List<int>>.value(const []);
        }
        if (truncateNextDownload) {
          truncateNextDownload = false;
          return Stream<List<int>>.value(
            stored.sublist(0, stored.length > 8 ? 8 : 0),
          );
        }
        return Stream<List<int>>.value(stored);
      },
      currentUserId: selfFromKeys ? null : () => userId,
      fetchEvents: (cid, {after = 0}) async {
        if (offline) throw http.ClientException('no route');
        return events.where((e) => e.id > after).toList();
      },
      events: multiChannelStrict
          ? live.stream
          : live.stream.where((e) => audience[e]?.contains(userId) ?? true),
      reconnects: multiChannelStrict ? const Stream.empty() : reconnects.stream,
      saveAttachmentFile: saveAttachmentFile,
      uploadAttachmentFile: uploadAttachmentFile,
      renderVideoThumbnail: renderVideoThumbnail,
    );
    if (autoDispose) addTearDown(controller.dispose);
    return controller;
  }

  ChatMessage _editQuiet(int id, int keyVersion, Uint8List ciphertext) {
    final i = messages.indexWhere((m) => m.id == id);
    final old = messages[i];
    return messages[i] = ChatMessage(
      id: id,
      channelId: old.channelId,
      authorId: old.authorId,
      keyVersion: keyVersion,
      ciphertext: ciphertext,
      createdAt: old.createdAt,
      editedAt: epoch,
    );
  }

  /// Adds a reaction and broadcasts `chat_reaction_changed`.
  ChatReaction react(
    int messageId,
    int userId,
    int keyVersion,
    Uint8List ciphertext,
  ) {
    final reaction = ChatReaction(
      id: _nextId++,
      messageId: messageId,
      userId: userId,
      keyVersion: keyVersion,
      ciphertext: ciphertext,
      createdAt: epoch,
    );
    (reactions[messageId] ??= []).add(reaction);
    _reactionChanged(reaction.messageId, reaction.id, {
      'id': reaction.id,
      'messageId': messageId,
      'userId': userId,
      'keyVersion': keyVersion,
      'ciphertext': base64Encode(ciphertext),
      'createdAt': epoch.toIso8601String(),
    });
    return reaction;
  }

  /// Removes reaction [id] and broadcasts `chat_reaction_changed`.
  void removeReaction(int id) {
    for (final MapEntry(key: messageId, value: list) in reactions.entries) {
      if (list.any((r) => r.id == id)) {
        list.removeWhere((r) => r.id == id);
        _reactionChanged(messageId, id, null);
        return;
      }
    }
  }

  void _reactionChanged(int messageId, int id, Map<String, Object>? row) {
    if (drop) return;
    live.add(
      FileEvent(
        kind: 'chat_reaction_changed',
        path: '',
        data: jsonDecode(
          jsonEncode({
            'channelId': defaultChannelId,
            'messageId': messageId,
            'reactionId': id,
            'reaction': ?row,
          }),
        ),
      ),
    );
  }

  /// [row] as account [viewer] is served it.
  ChatPollResponse served(ChatPollResponse row, int viewer) => ChatPollResponse(
    id: row.id,
    messageId: row.messageId,
    keyVersion: row.keyVersion,
    ciphertext: row.ciphertext,
    userId: polls[row.messageId]!.anonymous ? null : row.userId,
    mine: row.userId == viewer,
  );

  /// Answers to poll [messageId] visible to [viewer].
  List<ChatPollResponse> visibleAnswers(int messageId, int viewer) {
    final poll = polls[messageId]!;
    final ownOnly = poll.resultsAfterClose && !poll.closed && viewer != 2;
    return [
      for (final row in answers[messageId]?.values ?? <ChatPollResponse>[])
        if (!ownOnly || row.userId == viewer) served(row, viewer),
    ];
  }

  /// Records a poll answer, asserting padded ciphertext length 4136.
  ChatPollResponse answer(
    int messageId,
    int userId,
    int keyVersion,
    Uint8List ciphertext,
  ) {
    final poll = polls[messageId];
    if (poll == null) throw const ApiException(404);
    expect(ciphertext, hasLength(4136));
    final held = answers[messageId]?[userId];
    if (poll.closed || (held != null && !poll.allowChange)) {
      throw const ApiException(409);
    }
    final row = ChatPollResponse(
      id: held?.id ?? _nextId++,
      messageId: messageId,
      userId: userId,
      keyVersion: keyVersion,
      ciphertext: ciphertext,
    );
    (answers[messageId] ??= {})[userId] = row;
    if (poll.anonymous) {
      _emit('chat_poll_answers_changed', {
        'channelId': defaultChannelId,
        'messageId': messageId,
      }, hears: poll.resultsAfterClose ? {2, userId} : null);
      return served(row, userId);
    }
    final event = served(row, 0);
    _emit('chat_poll_answer_changed', {
      'channelId': defaultChannelId,
      'messageId': messageId,
      'answer': {
        'id': event.id,
        'messageId': messageId,
        'userId': ?event.userId,
        'mine': false,
        'keyVersion': keyVersion,
        'ciphertext': base64Encode(ciphertext),
      },
    }, hears: poll.resultsAfterClose ? {2, userId} : null);
    return served(row, userId);
  }

  /// Closes poll [messageId] and broadcasts `chat_poll_closed`.
  ChatPoll close(int messageId) {
    final poll = polls[messageId] = polls[messageId]!.copyWith(closed: true);
    _emit('chat_poll_closed', {
      'channelId': defaultChannelId,
      'messageId': messageId,
    });
    return poll;
  }

  void _emit(String kind, Map<String, Object> data, {Set<int>? hears}) {
    if (drop) return;
    final event = FileEvent(
      kind: kind,
      path: '',
      data: jsonDecode(jsonEncode(data)),
    );
    audience[event] = hears;
    live.add(event);
  }

  /// Replaces message [id]'s ciphertext and broadcasts `chat_message_edited`.
  ChatMessage edit(int id, int keyVersion, Uint8List ciphertext) {
    final i = messages.indexWhere((m) => m.id == id);
    final old = messages[i];
    final edited = messages[i] = ChatMessage(
      id: id,
      channelId: old.channelId,
      authorId: old.authorId,
      keyVersion: keyVersion,
      ciphertext: ciphertext,
      createdAt: old.createdAt,
      editedAt: epoch.add(const Duration(days: 1)),
      rootId: old.rootId,
    );
    _emit('chat_message_edited', {
      'channelId': old.channelId,
      'messageId': id,
      'message': {
        'id': id,
        'channelId': old.channelId,
        'authorId': old.authorId,
        'keyVersion': keyVersion,
        'ciphertext': base64Encode(ciphertext),
        'createdAt': old.createdAt.toIso8601String(),
        'editedAt': edited.editedAt!.toIso8601String(),
        'rootId': ?old.rootId,
      },
    });
    return edited;
  }

  /// Stores a message and broadcasts `chat_message_created` (and
  /// `chat_branch_changed` for replies).
  ChatMessage post(
    int channelId,
    int keyVersion,
    Uint8List ciphertext, {
    ChatPoll? poll,
    int? rootId,
    int authorId = 2,
  }) {
    final id = _nextId++;
    final message = ChatMessage(
      id: id,
      channelId: channelId,
      authorId: authorId,
      keyVersion: keyVersion,
      ciphertext: ciphertext,
      createdAt: epoch.add(Duration(minutes: id * 2)),
      poll: poll,
      rootId: rootId,
    );
    if (poll != null) polls[id] = poll;
    messages.add(message);
    if (!drop) {
      live.add(
        FileEvent(
          kind: 'chat_message_created',
          path: '',
          data: jsonDecode(
            jsonEncode({
              'channelId': channelId,
              'messageId': id,
              'rootId': ?rootId,
              'message': {
                'id': id,
                'channelId': channelId,
                'authorId': authorId,
                'rootId': ?rootId,
                'keyVersion': keyVersion,
                'ciphertext': base64Encode(ciphertext),
                'createdAt': message.createdAt.toIso8601String(),
                'poll': ?poll?.settingsJson(),
              },
            }),
          ),
        ),
      );
    }
    if (rootId != null) {
      final replies = messages.where((m) => m.rootId == rootId && !m.isDeleted);
      _emit('chat_branch_changed', {
        'channelId': channelId,
        'messageId': rootId,
        'replyCount': replies.length,
        'lastReplyAt': message.createdAt.toIso8601String(),
      });
    }
    return message;
  }
}
