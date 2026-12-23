import 'package:quark/utils/search_fold.dart';

/// One chat message as this device's search index keeps it (#2429): who said
/// what, and when.
class ChatSearchEntry {
  /// Creates an entry for message [id].
  ChatSearchEntry({
    required this.id,
    required this.authorId,
    required this.sentAt,
    required this.text,
  });

  /// Reads what [toJson] wrote.
  factory ChatSearchEntry.fromJson(List<dynamic> json) => ChatSearchEntry(
    id: json[0] as int,
    authorId: json[1] as int?,
    sentAt: DateTime.fromMillisecondsSinceEpoch(json[2] as int, isUtc: true),
    text: json[3] as String,
  );

  /// The message's id.
  final int id;

  /// The account, or the pseudonym in an anonymous channel, that sent it.
  final int? authorId;

  /// When it was sent.
  final DateTime sentAt;

  /// The text search matches and shows: without Markdown, a poll's question,
  /// or a sticker's name.
  final String text;

  /// [text] as search compares it, whatever the case or accent.
  late final String folded = foldForSearch(text);

  /// The entry as a list, which keeps field names out of a file that repeats
  /// them thousands of times.
  List<Object?> toJson() => [id, authorId, sentAt.millisecondsSinceEpoch, text];
}
