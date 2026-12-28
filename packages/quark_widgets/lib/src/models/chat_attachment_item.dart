import 'package:flutter/foundation.dart';

import 'chat_voice_item.dart';

/// Whether a [ChatAttachmentItem] is a photo, a video, a voice message, or any
/// other file.
///
/// The caller derives this from the media type. The widgets do not sniff
/// bytes, because the package never holds the file.
enum ChatAttachmentKind {
  /// A photo, drawn from [ChatAttachmentTile]'s thumbnail builder.
  image,

  /// A video. The tile shows a play control and does not play it.
  video,

  /// A voice message recorded in chat (#5837), described by
  /// [ChatAttachmentItem.voice].
  voice,

  /// Anything else, drawn as a name and a size.
  file,
}

/// One file attached to a chat message, as the chat widgets draw it.
///
/// No bytes: a thumbnail is a builder on the message list, and opening or
/// playing the file is a callback. [size] is the plaintext size in bytes.
@immutable
class ChatAttachmentItem {
  /// Creates an attachment value.
  const ChatAttachmentItem({
    required this.id,
    required this.name,
    required this.mime,
    required this.size,
    required this.kind,
    this.width,
    this.height,
    this.voice,
  });

  /// The attachment's id, and what keys and callbacks carry.
  final String id;

  /// The file name shown on the tile.
  final String name;

  /// The media type, for example `image/jpeg`. The caller used it to pick
  /// [kind].
  final String mime;

  /// The plaintext size in bytes.
  final int size;

  /// How the tile draws this file.
  final ChatAttachmentKind kind;

  /// The picture's width in pixels as displayed, after any rotation, or null
  /// while it is not known. The thread shapes a photo or a video by it, so a
  /// row keeps its height while the picture loads. Set with [height].
  final int? width;

  /// The picture's height in pixels as displayed, or null with [width].
  final int? height;

  /// The length and waveform of a [ChatAttachmentKind.voice], or null for
  /// anything else.
  final ChatVoiceItem? voice;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ChatAttachmentItem &&
          other.id == id &&
          other.name == name &&
          other.mime == mime &&
          other.size == size &&
          other.kind == kind &&
          other.width == width &&
          other.height == height &&
          other.voice == voice;

  @override
  int get hashCode =>
      Object.hash(id, name, mime, size, kind, width, height, voice);
}
