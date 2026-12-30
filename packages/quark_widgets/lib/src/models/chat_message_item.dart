import 'package:flutter/foundation.dart';

import 'chat_attachment_item.dart';
import 'chat_branch_item.dart';
import 'chat_link_preview_item.dart';
import 'chat_poll_item.dart';
import 'chat_quote_item.dart';
import 'chat_reaction_item.dart';
import 'chat_sticker_item.dart';

/// What a [ChatMessageItem] is, which decides how a message list draws it.
enum ChatMessageKind {
  /// Something a person wrote, with its decrypted [ChatMessageItem.body].
  text,

  /// A line the channel itself records: a key rotation, or someone joining or
  /// leaving. Drawn as one line with a glyph and its time, with no author
  /// header.
  system,

  /// A message that arrived before the key that decrypts it. Drawn as a
  /// placeholder under its author.
  waitingForKey,

  /// A message its author deleted. Drawn as a tombstone under its author.
  deleted,

  /// A poll, drawn under its author as a `QuarkPollCard` from
  /// [ChatMessageItem.poll].
  poll,
}

/// One line in a chat channel as the chat widgets need it.
///
/// The package's own view of a message, so no widget imports the app's model.
/// The body is plaintext: decrypting it is the caller's job, and a message
/// that cannot be decrypted yet is [ChatMessageKind.waitingForKey]. A text
/// message may carry [attachments]. The kind stays text; the files are not
/// a separate kind.
@immutable
class ChatMessageItem {
  /// Creates a message value.
  const ChatMessageItem({
    required this.id,
    required this.authorId,
    required this.authorName,
    this.authorLabel,
    required this.sentAt,
    this.body = '',
    this.kind = ChatMessageKind.text,
    this.isUnverified = false,
    this.isEncryptionEvent = false,
    this.reactions = const [],
    this.attachments = const [],
    this.poll,
    this.isEdited = false,
    this.quote,
    this.branch,
    this.linkPreview,
    this.isForwarded = false,
    this.isSaved = false,
    this.isPinned = false,
    this.hasReminder = false,
    this.sticker,
    this.isInVoice = false,
    this.deliveryLabel,
  });

  /// The message's id on the Quark, and what keys and callbacks carry.
  final String id;

  /// The id of the account that sent it, handed to the avatar builder.
  final String authorId;

  /// The name shown above the author's messages.
  final String authorName;

  /// The label the author chose for this chat (#5386), shown after their name;
  /// null shows none.
  final String? authorLabel;

  /// When the message was sent, in the time zone it should be shown in.
  final DateTime sentAt;

  /// The text of a [ChatMessageKind.text] or [ChatMessageKind.system] line.
  /// Ignored for the other kinds, which draw their own copy.
  final String body;

  /// What the message is, which decides how it is drawn.
  final ChatMessageKind kind;

  /// Whether the signature on this line could not be checked, such as a
  /// membership change nobody vouched for. Drawn in the warning color.
  final bool isUnverified;

  /// Whether this [ChatMessageKind.system] line is about the channel's
  /// encryption, such as a new key. Such a line, like an unverified one,
  /// offers an explanation in `QuarkMessageList`.
  final bool isEncryptionEvent;

  /// The message's reactions, one per emoji, in the order to draw them.
  /// Only a [ChatMessageKind.text] message draws them.
  final List<ChatReactionItem> reactions;

  /// Files on a [ChatMessageKind.text] message, drawn under the body. Empty
  /// for every other kind, and for a text message with none. An empty [body]
  /// with a non-empty list draws only these.
  final List<ChatAttachmentItem> attachments;

  /// The poll a [ChatMessageKind.poll] message carries. Ignored for the other
  /// kinds; a poll message without one draws nothing in its body.
  final ChatPollItem? poll;

  /// Whether its author edited a [ChatMessageKind.text] message after
  /// sending it (#2426), which draws "(edited)" under the body.
  final bool isEdited;

  /// The message a [ChatMessageKind.text] message quotes as a reply
  /// (#2426), drawn above its body; null when it quotes none.
  final ChatQuoteItem? quote;

  /// The side conversation branched from this message (#3561), drawn under
  /// it as a chip; null while it has no replies.
  final ChatBranchItem? branch;

  /// The preview of the first web address in a [ChatMessageKind.text]
  /// message's [body] (#4637), drawn under it as a `QuarkLinkPreviewCard`;
  /// null when the sender sent none.
  final ChatLinkPreviewItem? linkPreview;

  /// Whether a [ChatMessageKind.text] message is a copy its author forwarded
  /// from elsewhere (#4638), which draws "Forwarded" above its body. Who
  /// wrote the original, and where, are not carried.
  final bool isForwarded;

  /// Whether the reader has this message on their own saved list (#3562),
  /// which turns its menu's "Save" into "Remove from saved".
  final bool isSaved;

  /// Whether this message is pinned in its channel (#5498), which marks it
  /// and turns its menu's "Pin message" into "Unpin message".
  final bool isPinned;

  /// Whether this device holds an active reminder for this message (#5500),
  /// which turns its menu's "Remind me…" into "Cancel reminder".
  final bool hasReminder;

  /// The sticker a [ChatMessageKind.text] message is (#4410), drawn as the
  /// picture itself, about 140dp square, in place of its [body], which holds
  /// the caption an older app shows instead. Null for any other message.
  final ChatStickerItem? sticker;

  /// Whether a [ChatMessageKind.text] message says its author is in the voice
  /// room (#5944), drawn as one small line of its [body] with no author header.
  final bool isInVoice;

  /// Optional plain-word delivery mark shown on the sender's device once the
  /// Quark stores the message (for example `"Sent"` or
  /// `"Written 2:14 PM · Sent 3:02 PM"`, #3702). Null when not shown.
  final String? deliveryLabel;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ChatMessageItem &&
          other.id == id &&
          other.authorId == authorId &&
          other.authorName == authorName &&
          other.authorLabel == authorLabel &&
          other.sentAt == sentAt &&
          other.body == body &&
          other.kind == kind &&
          other.isUnverified == isUnverified &&
          other.isEncryptionEvent == isEncryptionEvent &&
          listEquals(other.reactions, reactions) &&
          listEquals(other.attachments, attachments) &&
          other.poll == poll &&
          other.isEdited == isEdited &&
          other.quote == quote &&
          other.branch == branch &&
          other.linkPreview == linkPreview &&
          other.isForwarded == isForwarded &&
          other.isSaved == isSaved &&
          other.isPinned == isPinned &&
          other.hasReminder == hasReminder &&
          other.sticker == sticker &&
          other.isInVoice == isInVoice &&
          other.deliveryLabel == deliveryLabel;

  @override
  int get hashCode => Object.hashAll([
    id,
    authorId,
    authorName,
    authorLabel,
    sentAt,
    body,
    kind,
    isUnverified,
    isEncryptionEvent,
    Object.hashAll(reactions),
    Object.hashAll(attachments),
    poll,
    isEdited,
    quote,
    branch,
    linkPreview,
    isForwarded,
    isSaved,
    isPinned,
    hasReminder,
    sticker,
    isInVoice,
    deliveryLabel,
  ]);
}
