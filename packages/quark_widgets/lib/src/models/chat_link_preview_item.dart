import 'package:flutter/foundation.dart';

/// A web page's preview as a chat message carries it (#4637): what
/// `QuarkLinkPreviewCard` draws under the message, or above the composer
/// before it is sent.
///
/// Every field but [url] came from the page, by way of the sender, so none
/// of it is trusted: the card draws it as plain text, cut short, and shows
/// [url]'s own host beside it. [image] is a small picture already inside the
/// message, never an address to fetch, so drawing the card asks nothing of
/// the network.
@immutable
class ChatLinkPreviewItem {
  /// Creates a preview of [url].
  const ChatLinkPreviewItem({
    required this.url,
    this.title,
    this.siteName,
    this.description,
    this.image,
  });

  /// The address the preview is for, which a tap on the card opens.
  final Uri url;

  /// The page's title, or null when it offered none.
  final String? title;

  /// The site's own name for itself, such as "Example News"; null when it
  /// offered none.
  final String? siteName;

  /// A sentence or two about the page, or null.
  final String? description;

  /// The page's picture as encoded image bytes, or null when it offered none
  /// or it did not fit in the message.
  final Uint8List? image;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ChatLinkPreviewItem &&
          other.url == url &&
          other.title == title &&
          other.siteName == siteName &&
          other.description == description &&
          listEquals(other.image, image);

  @override
  int get hashCode =>
      Object.hash(url, title, siteName, description, image?.length);
}
