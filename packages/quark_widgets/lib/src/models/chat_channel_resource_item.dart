import 'package:flutter/foundation.dart';

/// The kind of household item a standing channel resource points at (#5538).
enum ChatChannelResourceKind {
  /// A Quark document (`.qdoc`).
  doc,

  /// A Quark spreadsheet (`.qsheet`).
  sheet,

  /// A folder in Files.
  folder,

  /// Any other file in Files.
  file,

  /// A photo album in Photos.
  album,

  /// A sealed resource waiting on a channel key version.
  locked;

  /// Human-readable kind label shown in subtitles.
  String get displayName => switch (this) {
    ChatChannelResourceKind.doc => 'Document',
    ChatChannelResourceKind.sheet => 'Sheet',
    ChatChannelResourceKind.folder => 'Folder',
    ChatChannelResourceKind.file => 'File',
    ChatChannelResourceKind.album => 'Photo album',
    ChatChannelResourceKind.locked => 'Encrypted resource',
  };
}

/// One standing resource on a channel's shared resource list (#5538), as
/// `QuarkChannelResourceList` draws it: its decrypted kind, title, and
/// attribution — or [isLocked] while waiting for a channel key version,
/// [isUnavailable] when the signed-in account lacks access or the target was
/// moved, and [isUnverified] when unsigned or failing signature verification.
@immutable
class ChatChannelResourceItem {
  /// Creates a channel resource item.
  const ChatChannelResourceItem({
    required this.id,
    required this.kind,
    required this.label,
    required this.subtitle,
    this.isLocked = false,
    this.isUnavailable = false,
    this.isUnverified = false,
  });

  /// The resource row's id, carried by widget keys and callbacks.
  final String id;

  /// What kind of Quark item this resource points at.
  final ChatChannelResourceKind kind;

  /// The decrypted resource title (ignored when [isLocked] is true).
  final String label;

  /// Secondary attribution line, such as `"Document · Added by ada"`.
  final String subtitle;

  /// True when the signed-in member does not yet hold the channel key version
  /// needed to open this resource's sealed reference.
  final bool isLocked;

  /// True when an open-time permission check reported that the signed-in
  /// account cannot access this file or album, or that it was moved.
  final bool isUnavailable;

  /// True when the resource carries no Ed25519 signature or failed signature
  /// verification against the attacher's pinned signing key.
  final bool isUnverified;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ChatChannelResourceItem &&
          other.id == id &&
          other.kind == kind &&
          other.label == label &&
          other.subtitle == subtitle &&
          other.isLocked == isLocked &&
          other.isUnavailable == isUnavailable &&
          other.isUnverified == isUnverified;

  @override
  int get hashCode => Object.hash(
    id,
    kind,
    label,
    subtitle,
    isLocked,
    isUnavailable,
    isUnverified,
  );
}
