import 'package:flutter/foundation.dart';

/// One sticker (#4410): an entry in a bundled pack's manifest, or the
/// reference a sticker message carries.
///
/// A message names its sticker by [pack] and [id], which is all a reader
/// needs to draw it from the art inside the app, plus [name], so a reader
/// whose app has no such sticker can still say what it was. [group] and
/// [tags] are the manifest's, for the picker's headings and search; a
/// reference read from a message leaves them empty.
@immutable
class ChatStickerItem {
  /// Creates a sticker [id] from [pack], called [name].
  const ChatStickerItem({
    required this.pack,
    required this.id,
    required this.name,
    this.group = '',
    this.tags = const [],
  });

  /// The pack it comes from, such as `quark`.
  final String pack;

  /// Its id within [pack], lowercase words joined by `-`, such as
  /// `waving-cat`. Also the name of its art file.
  final String id;

  /// What it is called, lowercase, such as `waving cat`: its tooltip, what
  /// a screen reader says, and what an app without it shows.
  final String name;

  /// The picker heading it is listed under, such as `Greetings`. Empty on a
  /// reference read from a message.
  final String group;

  /// More words search finds it by, beside [name].
  final List<String> tags;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ChatStickerItem &&
          other.pack == pack &&
          other.id == id &&
          other.name == name &&
          other.group == group &&
          listEquals(other.tags, tags);

  @override
  int get hashCode => Object.hash(pack, id, name, group, Object.hashAll(tags));
}
