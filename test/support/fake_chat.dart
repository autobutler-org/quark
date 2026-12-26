import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:quark/controllers/chat_channel_keys_controller.dart';
import 'package:quark/controllers/chat_channel_previews_controller.dart';
import 'package:quark/controllers/chat_controller.dart';
import 'package:quark/controllers/chat_read_cache_controller.dart';
import 'package:quark/controllers/chat_messages_controller.dart';
import 'package:quark/controllers/chat_outbox_controller.dart';
import 'package:quark/controllers/chat_pins_controller.dart';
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

  /// Runs on every [sendAttachment]; throw from it to fail the upload.
  Future<void> Function()? onSendAttachment;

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

  @override
  Future<void> sendAttachment({
    required String name,
    required String mime,
    required Uint8List bytes,
    String caption = '',
    String? clientMessageId,
  }) async {
    sentAttachments.add('$name|$caption');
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
}
