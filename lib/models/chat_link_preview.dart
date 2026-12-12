import 'dart:convert';
import 'dart:typed_data';

import 'package:quark/utils/chat_config.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// A web page's preview, made once on the sender's device and carried inside
/// the encrypted message (#4637), so no reader ever contacts the page.
///
/// Every field but [url] came from the page, so it is untrusted twice over:
/// [clean] strips control and direction-changing characters, folds
/// whitespace and cuts it to length, and [fromJson] applies it again on the
/// reader's side, since a reader cannot trust the sender's app either.
/// [image] is a small, already downscaled picture: encoded bytes, never an
/// address.
class ChatLinkPreview {
  /// Creates a preview of [url]. Use [fromPage] for text read off a page.
  const ChatLinkPreview({
    required this.url,
    this.title,
    this.siteName,
    this.description,
    this.image,
  });

  /// A preview of [url] from what a page said about itself, each field
  /// [clean]ed. An empty [image] is none.
  factory ChatLinkPreview.fromPage(
    Uri url, {
    String? title,
    String? siteName,
    String? description,
    Uint8List? image,
  }) => ChatLinkPreview(
    url: url.toString(),
    title: clean(title, ChatConfig.linkPreviewTitleMaxLength),
    siteName: clean(siteName, ChatConfig.linkPreviewSiteMaxLength),
    description: clean(description, ChatConfig.linkPreviewDescriptionMaxLength),
    image: image == null || image.isEmpty ? null : image,
  );

  /// The address, exactly as `ChatLinks.firstIn` found it in the message's
  /// text. A reader shows the card only while the text's first address is
  /// still this one.
  final String url;

  /// The page's title, or null.
  final String? title;

  /// The site's name for itself, or null.
  final String? siteName;

  /// The page's description, or null.
  final String? description;

  /// The downscaled picture's encoded bytes, or null.
  final Uint8List? image;

  /// This preview with no picture: what is sent when the picture would push
  /// the message past its cap.
  ChatLinkPreview withoutImage() => ChatLinkPreview(
    url: url,
    title: title,
    siteName: siteName,
    description: description,
  );

  /// The `preview` object inside a message's JSON. Empty fields are left
  /// out.
  Map<String, Object> toJson() {
    final image = this.image;
    return {
      'url': url,
      'title': ?title,
      'site': ?siteName,
      'description': ?description,
      if (image != null && image.isNotEmpty) 'image': base64Encode(image),
    };
  }

  /// Reads a message's `preview` object, or null when it is missing or not
  /// one: a bad preview costs the card, never the message. A field of the
  /// wrong type is dropped, and text is [clean]ed again.
  static ChatLinkPreview? fromJson(Object? json) {
    if (json is! Map<String, dynamic>) return null;
    final url = json['url'];
    final uri = url is String ? Uri.tryParse(url) : null;
    if (uri == null ||
        !(uri.isScheme('http') || uri.isScheme('https')) ||
        uri.host.isEmpty) {
      return null;
    }
    String? text(String key) =>
        json[key] is String ? json[key] as String : null;
    Uint8List? image;
    final encoded = json['image'];
    if (encoded is String) {
      try {
        image = base64Decode(encoded);
      } on FormatException {
        image = null;
      }
    }
    return ChatLinkPreview(
      url: url as String,
      title: clean(text('title'), ChatConfig.linkPreviewTitleMaxLength),
      siteName: clean(text('site'), ChatConfig.linkPreviewSiteMaxLength),
      description: clean(
        text('description'),
        ChatConfig.linkPreviewDescriptionMaxLength,
      ),
      image: image == null || image.isEmpty ? null : image,
    );
  }

  /// This preview as the chat widgets draw it.
  ChatLinkPreviewItem toItem() => ChatLinkPreviewItem(
    url: Uri.parse(url),
    title: title,
    siteName: siteName,
    description: description,
    image: image,
  );

  /// Control characters, and the bidirectional overrides and isolates that
  /// could make page text read in an order it was not written in.
  static final RegExp _unsafe = RegExp(
    r'[\u0000-\u001f\u007f-\u009f\u200e\u200f\u202a-\u202e\u2066-\u2069]',
  );

  /// [text] fit to show: unsafe characters out, whitespace folded to single
  /// spaces, trimmed, and at most [maxLength] characters (whole code points,
  /// with an ellipsis when cut). Null when nothing is left.
  static String? clean(String? text, int maxLength) {
    if (text == null) return null;
    final folded = text
        .replaceAll(RegExp(r'\s+'), ' ')
        .replaceAll(_unsafe, '')
        .trim();
    if (folded.isEmpty) return null;
    final runes = folded.runes;
    if (runes.length <= maxLength) return folded;
    return '${String.fromCharCodes(runes.take(maxLength - 1)).trimRight()}…';
  }
}
