import 'dart:convert';
import 'dart:typed_data';

import 'package:quark/models/chat_channel_keys.dart';
import 'package:quark/models/chat_link_preview.dart';
import 'package:quark/models/chat_poll.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// One chat message as the Quark stores it (#2418): who sent it, when, under
/// which channel key version, and ciphertext the Quark can't open.
///
/// [ciphertext] is `nonce || XChaCha20-Poly1305 output`, with the channel id
/// and key version bound as additional data (`ChatCrypto.messageAad`), and
/// [rootId] too on a side conversation's reply. A deleted message is a tombstone: [deletedAt] set, no ciphertext, no
/// [reactions] and no [poll]. [branch] summarizes the side conversation
/// branched from it, a deleted one's too. [saved] is whether the signed-in
/// account has it on its saved list (#3562), as a page of messages reports
/// it; an event never carries it.
class ChatMessage {
  /// Builds a message explicitly; tests use it.
  const ChatMessage({
    required this.id,
    required this.channelId,
    required this.authorId,
    required this.keyVersion,
    required this.ciphertext,
    required this.createdAt,
    this.editedAt,
    this.deletedAt,
    this.reactions = const [],
    this.poll,
    this.rootId,
    this.branch,
    this.saved = false,
    this.pinned = false,
  });

  /// Increasing within the Quark, across every channel.
  final int id;

  /// The channel it was posted in.
  final int channelId;

  /// Who sent it, 0 once that account is deleted.
  final int authorId;

  /// The channel key version it was encrypted under.
  final int keyVersion;

  /// The encrypted body, null once deleted.
  final Uint8List? ciphertext;

  /// When the Quark stored it.
  final DateTime createdAt;

  /// When it was last edited, if ever.
  final DateTime? editedAt;

  /// When it was deleted, if it was.
  final DateTime? deletedAt;

  /// Its reactions, oldest first (#2426), still encrypted.
  final List<ChatReaction> reactions;

  /// Its settings, state and visible answers when it is a poll (#3893).
  final ChatPoll? poll;

  /// The channel message whose side conversation this is a reply in
  /// (#4345), null on a channel message.
  final int? rootId;

  /// Its side conversation as the channel page or `chat_branch_changed`
  /// last reported it (#4346), null when it never had a live reply.
  final ChatBranch? branch;

  /// Whether the signed-in account had it on its saved list (#3562) when
  /// the page holding it was read. False from an event.
  final bool saved;

  /// Whether the message was pinned in its channel (#5498) when the page
  /// holding it was read.
  final bool pinned;

  /// Whether this is a tombstone.
  bool get isDeleted => deletedAt != null;

  /// This message as a tombstone, for a `chat_message_deleted` event, which
  /// carries only the id.
  ChatMessage tombstone(DateTime at) => ChatMessage(
    id: id,
    channelId: channelId,
    authorId: authorId,
    keyVersion: keyVersion,
    ciphertext: null,
    createdAt: createdAt,
    editedAt: editedAt,
    deletedAt: deletedAt ?? at,
    rootId: rootId,
    branch: branch,
  );

  /// This message with [reactions], [poll], [branch], [saved] or [pinned] in
  /// place of its own.
  ChatMessage copyWith({
    List<ChatReaction>? reactions,
    ChatPoll? poll,
    ChatBranch? branch,
    bool? saved,
    bool? pinned,
  }) => ChatMessage(
    id: id,
    channelId: channelId,
    authorId: authorId,
    keyVersion: keyVersion,
    ciphertext: ciphertext,
    createdAt: createdAt,
    editedAt: editedAt,
    deletedAt: deletedAt,
    reactions: reactions == null
        ? this.reactions
        : List.unmodifiable(reactions),
    poll: poll ?? this.poll,
    rootId: rootId,
    branch: branch ?? this.branch,
    saved: saved ?? this.saved,
    pinned: pinned ?? this.pinned,
  );

  /// This message with [reactions] in place of its own.
  ChatMessage withReactions(List<ChatReaction> reactions) =>
      copyWith(reactions: reactions);

  /// This message as [ChatMessage.fromJson] reads it, for the on-device read
  /// cache (#5430). The ciphertext stays ciphertext.
  Map<String, dynamic> toJson() => {
    'id': id,
    'channelId': channelId,
    'authorId': authorId,
    'keyVersion': keyVersion,
    'ciphertext': ?_base64OrNull(ciphertext),
    'createdAt': createdAt.toUtc().toIso8601String(),
    'editedAt': ?editedAt?.toUtc().toIso8601String(),
    'deletedAt': ?deletedAt?.toUtc().toIso8601String(),
    'reactions': [for (final r in reactions) r.toJson()],
    'poll': ?poll?.toJson(),
    'rootId': ?rootId,
    'branch': ?branch?.toJson(),
    'saved': saved,
    if (pinned) 'pinned': true,
  };

  static String? _base64OrNull(Uint8List? bytes) =>
      bytes == null ? null : base64Encode(bytes);

  /// Reads one message as the API or a `chat_message_created` event sends it.
  factory ChatMessage.fromJson(Map<String, dynamic> json) {
    DateTime? time(String key) {
      final value = json[key] as String?;
      return value == null ? null : DateTime.parse(value);
    }

    final ciphertext = json['ciphertext'] as String?;
    return ChatMessage(
      id: (json['id'] as num).toInt(),
      channelId: (json['channelId'] as num).toInt(),
      authorId: (json['authorId'] as num?)?.toInt() ?? 0,
      keyVersion: (json['keyVersion'] as num).toInt(),
      ciphertext: ciphertext == null ? null : base64Decode(ciphertext),
      createdAt: DateTime.parse(json['createdAt'] as String),
      editedAt: time('editedAt'),
      deletedAt: time('deletedAt'),
      reactions: List.unmodifiable([
        for (final r in json['reactions'] as List? ?? const [])
          ChatReaction.fromJson(r as Map<String, dynamic>),
      ]),
      poll: json['poll'] is Map<String, dynamic>
          ? ChatPoll.fromJson(json['poll'] as Map<String, dynamic>)
          : null,
      rootId: (json['rootId'] as num?)?.toInt(),
      branch: json['branch'] is Map<String, dynamic>
          ? ChatBranch.fromJson(json['branch'] as Map<String, dynamic>)
          : null,
      saved: json['saved'] == true,
      pinned: json['pinned'] == true,
    );
  }
}

/// One entry of the signed-in account's saved list (#3562): the save's id,
/// which pages the list, when it was saved, and the message, still
/// encrypted under its channel's key.
class ChatSavedMessage {
  /// Builds an entry explicitly; tests use it.
  const ChatSavedMessage({
    required this.id,
    required this.savedAt,
    required this.message,
  });

  /// The save's id, the `before` of the page after it.
  final int id;

  /// When it was saved.
  final DateTime savedAt;

  /// The message as its channel holds it.
  final ChatMessage message;

  /// Reads one entry of `GET /chat/saved`.
  factory ChatSavedMessage.fromJson(Map<String, dynamic> json) =>
      ChatSavedMessage(
        id: (json['id'] as num).toInt(),
        savedAt: DateTime.parse(json['savedAt'] as String),
        message: ChatMessage.fromJson(json['message'] as Map<String, dynamic>),
      );
}

/// One entry of a channel's shared pinned messages list (#5498): when it was
/// pinned, who pinned it, and the sealed message as the channel holds it.
class ChatPinnedMessage {
  /// Builds an entry explicitly; tests use it.
  const ChatPinnedMessage({
    required this.pinnedAt,
    required this.message,
    this.pinnedBy = 0,
    this.pinnedByName = '',
  });

  /// When it was pinned.
  final DateTime pinnedAt;

  /// Who pinned it (or their pseudonym in an anonymous channel), 0 once
  /// deleted.
  final int pinnedBy;

  /// The pinner's username (or alias in an anonymous channel), empty once
  /// deleted.
  final String pinnedByName;

  /// The message as its channel holds it, still encrypted.
  final ChatMessage message;

  /// Reads one entry of `GET /chat/channels/{id}/pins` or
  /// `POST /chat/channels/{id}/pins`.
  factory ChatPinnedMessage.fromJson(Map<String, dynamic> json) =>
      ChatPinnedMessage(
        pinnedAt: DateTime.parse(json['pinnedAt'] as String),
        pinnedBy: (json['pinnedBy'] as num?)?.toInt() ?? 0,
        pinnedByName: json['pinnedByName'] as String? ?? '',
        message: ChatMessage.fromJson(json['message'] as Map<String, dynamic>),
      );
}

/// A channel message's side conversation as the Quark reports it (#4346):
/// how many replies to it are live, and when the newest was posted.
class ChatBranch {
  /// Builds a summary explicitly; tests use it.
  const ChatBranch({
    required this.replyCount,
    this.lastReplyAt,
    this.unreadCount = 0,
    this.involved = false,
  });

  /// Live replies; 0 once every one was deleted.
  final int replyCount;

  /// When the newest live reply was posted, null when there is none.
  final DateTime? lastReplyAt;

  /// Live replies after the signed-in account's marker in the branch that
  /// someone else wrote (#4349).
  final int unreadCount;

  /// Whether the signed-in account wrote the root or has a live reply here,
  /// which is when [unreadCount] counts toward the channel's badge (#4349).
  final bool involved;

  /// This summary as [ChatBranch.fromJson] reads it.
  Map<String, dynamic> toJson() => {
    'replyCount': replyCount,
    'lastReplyAt': ?lastReplyAt?.toUtc().toIso8601String(),
    'unreadCount': unreadCount,
    'involved': involved,
  };

  /// Reads a message's `branch`, or a `chat_branch_changed` event's data,
  /// which carries only [replyCount] and [lastReplyAt].
  factory ChatBranch.fromJson(Map<dynamic, dynamic> json) {
    final at = json['lastReplyAt'] as String?;
    return ChatBranch(
      replyCount: (json['replyCount'] as num?)?.toInt() ?? 0,
      lastReplyAt: at == null ? null : DateTime.parse(at),
      unreadCount: (json['unreadCount'] as num?)?.toInt() ?? 0,
      involved: json['involved'] as bool? ?? false,
    );
  }

  /// This summary with the given fields replaced.
  ChatBranch copyWith({
    int? replyCount,
    DateTime? lastReplyAt,
    int? unreadCount,
    bool? involved,
  }) => ChatBranch(
    replyCount: replyCount ?? this.replyCount,
    lastReplyAt: lastReplyAt ?? this.lastReplyAt,
    unreadCount: unreadCount ?? this.unreadCount,
    involved: involved ?? this.involved,
  );
}

/// One reaction as the Quark stores it (#2426): who reacted to which message
/// and when, and the emoji as ciphertext the Quark can't open.
///
/// [ciphertext] is `nonce || XChaCha20-Poly1305 output` of the padded emoji
/// (`ChatCrypto.padReaction`), bound to the channel, key version, message and
/// reacting account (`ChatCrypto.reactionAad`).
class ChatReaction {
  /// Builds a reaction explicitly; tests use it.
  const ChatReaction({
    required this.id,
    required this.messageId,
    required this.userId,
    required this.keyVersion,
    required this.ciphertext,
    required this.createdAt,
  });

  /// Increasing within the Quark.
  final int id;

  /// The message reacted to.
  final int messageId;

  /// Who reacted.
  final int userId;

  /// The channel key version it was encrypted under.
  final int keyVersion;

  /// The encrypted, padded emoji.
  final Uint8List ciphertext;

  /// When the Quark stored it.
  final DateTime createdAt;

  /// This reaction as [ChatReaction.fromJson] reads it.
  Map<String, dynamic> toJson() => {
    'id': id,
    'messageId': messageId,
    'userId': userId,
    'keyVersion': keyVersion,
    'ciphertext': base64Encode(ciphertext),
    'createdAt': createdAt.toUtc().toIso8601String(),
  };

  /// Reads one reaction as the API or a `chat_reaction_changed` event sends
  /// it.
  factory ChatReaction.fromJson(Map<String, dynamic> json) => ChatReaction(
    id: (json['id'] as num).toInt(),
    messageId: (json['messageId'] as num).toInt(),
    userId: (json['userId'] as num).toInt(),
    keyVersion: (json['keyVersion'] as num).toInt(),
    ciphertext: base64Decode(json['ciphertext'] as String),
    createdAt: DateTime.parse(json['createdAt'] as String),
  );
}

/// One file from a decrypted attachment message.
///
/// The thumbnail, when the sender included one, is raw image bytes. [key]
/// and [nonce] open the file; they stay in memory with the rest of the
/// plaintext.
class ChatOpenAttachment {
  /// Copies the fields a decrypted attachment message carries for one file.
  const ChatOpenAttachment({
    required this.id,
    required this.name,
    required this.mime,
    required this.size,
    required this.key,
    required this.nonce,
    this.thumbnail,
    this.width,
    this.height,
    this.voice,
  });

  /// 64 lowercase hex characters, chosen by the sender.
  final String id;

  /// File name from the sender.
  final String name;

  /// Media type from the sender.
  final String mime;

  /// Plaintext size in bytes.
  final int size;

  /// File key. 32 bytes.
  final Uint8List key;

  /// Nonce prefix. 16 bytes.
  final Uint8List nonce;

  /// Raw thumbnail bytes, or null when the sender omitted one.
  final Uint8List? thumbnail;

  /// The width in pixels of a photo or a video as displayed (#5836), or null
  /// when the sender gave none.
  final int? width;

  /// The height that goes with [width]; both are set or neither is.
  final int? height;

  /// What makes this a voice message (#5837), or null for any other file.
  final ChatVoiceItem? voice;

  /// What a list or a quote calls it: its [name], or "Voice message".
  String get label => voice == null ? name : ChatVoiceItem.label;
}

/// A [ChatReaction] with its emoji, when the client could open it.
final class ChatOpenReaction {
  /// Wraps [reaction] with what it decrypted to.
  const ChatOpenReaction({required this.reaction, this.emoji});

  /// The stored reaction.
  final ChatReaction reaction;

  /// The emoji, or null while its key hasn't arrived or when it won't open.
  final String? emoji;
}

/// What the client could make of a [ChatMessage].
enum ChatMessageState {
  /// Decrypted; the text is there.
  ready,

  /// This account has no grant of the message's key version yet, so it waits
  /// for a member to share it, and opens on its own when one does.
  waiting,

  /// The key is there but the ciphertext doesn't open under it: tampered
  /// with, or moved from another channel or version.
  unreadable,

  /// A tombstone.
  deleted,
}

/// One line of a channel's timeline: a message, or a membership or key event
/// shown as a system line.
///
/// `ChatMessagesController.entries` merges both, oldest first.
sealed class ChatTimelineEntry {
  const ChatTimelineEntry();

  /// When the Quark recorded it; the timeline's order.
  DateTime get createdAt;
}

/// A message in the timeline, with its plaintext when [state] is
/// [ChatMessageState.ready]. The text lives only in memory.
final class ChatTimelineMessage extends ChatTimelineEntry {
  /// Wraps [message] with what the client made of it.
  const ChatTimelineMessage({
    required this.message,
    required this.state,
    this.text,
    this.reactions = const [],
    this.attachments = const [],
    this.replyTo,
    this.question,
    this.pollAnswers = const [],
    this.linkPreview,
    this.forwarded = false,
    this.sticker,
    this.inVoice = false,
    this.scheduledFor,
  });

  /// The stored message.
  final ChatMessage message;

  /// Whether [text] is there, and why not.
  final ChatMessageState state;

  /// The decrypted body, only when [state] is [ChatMessageState.ready].
  final String? text;

  /// The message's reactions, each with its emoji when it opened.
  final List<ChatOpenReaction> reactions;

  /// Files from an attachment message, in order, including any thumbnail
  /// bytes. Empty when the plaintext was ordinary text. The file key stays
  /// in memory with the caption and is not written down.
  final List<ChatOpenAttachment> attachments;

  /// The id of the message this one quotes (#2426), read from inside the
  /// ciphertext; null when it quotes none.
  final int? replyTo;

  /// The poll's questions when the message is a poll whose [text] carries
  /// them (#3894); null for text, which a poll that won't parse is too.
  final ChatPollQuestion? question;

  /// A poll's visible answers, each with what it opened to.
  final List<ChatOpenPollAnswer> pollAnswers;

  /// The preview of the first web address in [text] the sender's device made
  /// (#4637), read from inside the ciphertext; null when there is none, or
  /// when it is not for the address [text] actually starts with.
  final ChatLinkPreview? linkPreview;

  /// Whether the message is a copy its author forwarded (#4638), read from
  /// inside the ciphertext.
  final bool forwarded;

  /// The bundled sticker the message is (#4410), read from inside the
  /// ciphertext; null for any other message. [text] is then its fallback
  /// caption.
  final ChatStickerItem? sticker;

  /// Whether the message says its author is in the direct message's voice room
  /// (#5944), read from inside the ciphertext. [text] says it in words.
  final bool inVoice;

  /// When this message was originally scheduled to deliver on the sender's
  /// device, carried inside the ciphertext only when sent late (#5499).
  final DateTime? scheduledFor;

  @override
  DateTime get createdAt => message.createdAt;
}

/// A channel event in the timeline, shown as a system line.
final class ChatTimelineSystem extends ChatTimelineEntry {
  /// Wraps [event] with whether its actor's signature checks out.
  const ChatTimelineSystem({required this.event, required this.isVerified});

  /// The membership or key event.
  final ChatChannelEvent event;

  /// Whether the actor signed it and the signature verifies. An unsigned
  /// event, such as an admin adding themselves, is shown as unverified.
  final bool isVerified;

  /// The inverse of [isVerified], as `ChatMessageItem.isUnverified` reads.
  bool get isUnverified => !isVerified;

  @override
  DateTime get createdAt => event.createdAt;
}
