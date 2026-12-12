import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:quark/models/chat_link_preview.dart';
import 'package:quark/utils/chat_config.dart';
import 'package:quark/utils/link_preview_html.dart';

/// iOS, Android and desktop make previews on the sender's device (#4637).
bool get canFetchLinkPreviewsPlatform => true;

/// The preview of [url], made on this device.
///
/// api: none
Future<ChatLinkPreview?> fetchLinkPreviewPlatform(Uri url) =>
    fetchLinkPreviewIo(url);

/// Fetches [url]'s title and Open Graph tags, and a downscaled copy of its
/// picture, or null when there is nothing to show (#4637).
///
/// Reads at most [ChatConfig.linkPreviewPageMaxBytes] of the page and stops
/// at the end of its head, runs nothing in it, and follows at most five
/// redirects. The picture is fetched only from an http(s) address, refused
/// past [ChatConfig.linkPreviewImageSourceMaxBytes], and handed to
/// [downscale], which by default makes a PNG no wider or taller than
/// [ChatConfig.linkPreviewImageMaxDimension] and no larger than
/// [ChatConfig.linkPreviewImageMaxBytes]. The whole fetch gives up after
/// [timeout], closing its connections. Every failure is null, never thrown.
///
/// api: none
@visibleForTesting
Future<ChatLinkPreview?> fetchLinkPreviewIo(
  Uri url, {
  Duration timeout = ChatConfig.linkPreviewTimeout,
  Future<Uint8List?> Function(Uint8List bytes)? downscale,
}) async {
  if (!(url.isScheme('http') || url.isScheme('https')) || url.host.isEmpty) {
    return null;
  }
  final client = HttpClient()
    ..connectionTimeout = timeout
    ..userAgent = 'Mozilla/5.0 (compatible; Quark link preview)';
  try {
    return await _fetch(
      client,
      url,
      downscale ?? downscaleLinkPreviewImage,
    ).timeout(timeout);
  } on Object catch (e) {
    debugPrint('[link_preview_fetch_io.dart] no preview of ${url.host}: $e');
    return null;
  } finally {
    client.close(force: true);
  }
}

/// api: none
Future<ChatLinkPreview?> _fetch(
  HttpClient client,
  Uri url,
  Future<Uint8List?> Function(Uint8List bytes) downscale,
) async {
  final response = await _get(
    client,
    url,
    accept: 'text/html,application/xhtml+xml',
  );
  final type = response.headers.contentType?.mimeType;
  if (response.statusCode != HttpStatus.ok ||
      (type != 'text/html' && type != 'application/xhtml+xml')) {
    return null;
  }
  final page = await _read(
    response,
    ChatConfig.linkPreviewPageMaxBytes,
    stopAtHeadEnd: true,
  );
  final charset = response.headers.contentType?.charset?.toLowerCase();
  final html = const {'iso-8859-1', 'latin1', 'windows-1252'}.contains(charset)
      ? latin1.decode(page)
      : utf8.decode(page, allowMalformed: true);
  final tags = readLinkPreviewTags(html);

  // A relative picture is relative to where the redirects ended.
  var pageUrl = url;
  for (final hop in response.redirects) {
    pageUrl = pageUrl.resolveUri(hop.location);
  }
  Uint8List? image;
  final imageRef = tags.image;
  final imageUrl = imageRef == null ? null : Uri.tryParse(imageRef);
  if (imageUrl != null) {
    image = await _image(client, pageUrl.resolveUri(imageUrl), downscale);
  }
  final preview = ChatLinkPreview.fromPage(
    url,
    title: tags.title,
    siteName: tags.siteName,
    description: tags.description,
    image: image,
  );
  final empty =
      preview.title == null &&
      preview.siteName == null &&
      preview.description == null &&
      preview.image == null;
  return empty ? null : preview;
}

/// The page's picture at [url], downscaled, or null. A picture that fails
/// costs only itself: the card keeps its text.
///
/// api: none
Future<Uint8List?> _image(
  HttpClient client,
  Uri url,
  Future<Uint8List?> Function(Uint8List bytes) downscale,
) async {
  if (!(url.isScheme('http') || url.isScheme('https')) || url.host.isEmpty) {
    return null;
  }
  try {
    final response = await _get(client, url, accept: 'image/*');
    const max = ChatConfig.linkPreviewImageSourceMaxBytes;
    if (response.statusCode != HttpStatus.ok ||
        response.headers.contentType?.primaryType != 'image' ||
        response.contentLength > max) {
      return null;
    }
    final bytes = await _read(response, max + 1);
    if (bytes.length > max) return null;
    final small = await downscale(bytes);
    if (small == null ||
        small.isEmpty ||
        small.length > ChatConfig.linkPreviewImageMaxBytes) {
      return null;
    }
    return small;
  } on Object catch (e) {
    debugPrint('[link_preview_fetch_io.dart] no picture from ${url.host}: $e');
    return null;
  }
}

/// A GET of [url] with no cookies, credentials or referrer, which the
/// client never had.
///
/// api: none
Future<HttpClientResponse> _get(
  HttpClient client,
  Uri url, {
  required String accept,
}) async {
  final request = await client.getUrl(url);
  request
    ..followRedirects = true
    ..maxRedirects = 5
    ..headers.set(HttpHeaders.acceptHeader, accept);
  return request.close();
}

/// Up to [max] bytes of [response]'s body. With [stopAtHeadEnd], stops
/// after the chunk that closes the page's head, since nothing a preview
/// reads comes after it. Leaving the loop early cancels the download.
///
/// api: none
Future<Uint8List> _read(
  HttpClientResponse response,
  int max, {
  bool stopAtHeadEnd = false,
}) async {
  final builder = BytesBuilder(copy: false);
  await for (final chunk in response) {
    final room = max - builder.length;
    builder.add(chunk.length > room ? chunk.sublist(0, room) : chunk);
    if (builder.length >= max) break;
    if (stopAtHeadEnd &&
        String.fromCharCodes(chunk).toLowerCase().contains('</head')) {
      break;
    }
  }
  return builder.takeBytes();
}

/// [encoded] as a PNG whose longest side is at most
/// [ChatConfig.linkPreviewImageMaxDimension], smaller still until it fits in
/// [ChatConfig.linkPreviewImageMaxBytes], or null when it will not decode
/// or fit. Decoding at the target size keeps a large picture from being
/// held whole.
Future<Uint8List?> downscaleLinkPreviewImage(Uint8List encoded) async {
  try {
    for (
      var side = ChatConfig.linkPreviewImageMaxDimension;
      side >= 32;
      side = side * 3 ~/ 4
    ) {
      final png = await _png(encoded, side);
      if (png.length <= ChatConfig.linkPreviewImageMaxBytes) return png;
    }
  } on Object catch (e) {
    debugPrint('[link_preview_fetch_io.dart] picture will not decode: $e');
  }
  return null;
}

Future<Uint8List> _png(Uint8List encoded, int side) async {
  final buffer = await ui.ImmutableBuffer.fromUint8List(encoded);
  final codec = await ui.instantiateImageCodecWithSize(
    buffer,
    getTargetSize: (width, height) {
      if (width <= side && height <= side) {
        return ui.TargetImageSize(width: width, height: height);
      }
      return width >= height
          ? ui.TargetImageSize(width: side)
          : ui.TargetImageSize(height: side);
    },
  );
  final ui.Image image;
  try {
    image = (await codec.getNextFrame()).image;
  } finally {
    codec.dispose();
  }
  try {
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    if (data == null) throw StateError('PNG encoding returned no data');
    return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
  } finally {
    image.dispose();
  }
}
