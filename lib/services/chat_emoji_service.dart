import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The household's own emoji on the Quark (#5366): listing them, downloading
/// a picture, adding one and, for an admin, removing one.
///
/// Only `ChatEmojiController` reads pictures, the whole set ahead of time.
/// Asking for one because a message shows it would tell the Quark which emoji
/// an encrypted message holds.
class ChatEmojiService with AuthenticatedService {
  ChatEmojiService._();

  /// The one instance, for the [AuthenticatedService] helpers.
  static final ChatEmojiService instance = ChatEmojiService._();

  /// The Quark's limit on a picture upload, 10 MiB.
  static const int maxBytes = 10 << 20;

  /// The route for emoji [name], or for the whole set without one.
  ///
  /// api: none
  static Uri _uri([String name = '']) => apiBaseUri.resolve(
    name.isEmpty ? '$apiBasePath/chat/emoji' : '$apiBasePath/chat/emoji/$name',
  );

  /// Every emoji's version (its `updatedAt`) by name, in name order. Null from
  /// a Quark that predates household emoji, whose answer is a 404.
  ///
  /// api: GET /api/v1/chat/emoji
  static Future<Map<String, int>?> list() async {
    final response = await instance.authenticatedGet(_uri());
    if (response.statusCode == 404) return null;
    throwUnlessOk(response, 'list household emoji', clientErrorsOnly: true);
    final body = jsonDecode(response.body);
    return {
      if (body case {'emoji': final List<dynamic> emoji})
        for (final entry in emoji)
          if (entry case {
            'name': final String name,
            'updatedAt': final num updatedAt,
          } when ChatEmojis.isHouseholdName(name))
            name: updatedAt.toInt(),
    };
  }

  /// The PNG of emoji [name] at [version], from [list].
  ///
  /// api: GET /api/v1/chat/emoji/{name}
  static Future<Uint8List> read(String name, int version) async {
    final response = await instance.authenticatedGet(
      _uri(name).replace(queryParameters: {'v': '$version'}),
    );
    throwUnlessOk(response, 'read a household emoji', serverText: false);
    return response.bodyBytes;
  }

  /// Adds the image [bytes], picked as [filename], as emoji [name]. The Quark
  /// shrinks it and drops what else the file says, such as where it was taken.
  ///
  /// Over [maxBytes] throws [Errors.pictureTooLarge] without sending
  /// anything. A refusal carries the Quark's own reason.
  ///
  /// api: PUT /api/v1/chat/emoji/{name}
  static Future<void> add(
    String name, {
    required Uint8List bytes,
    required String filename,
  }) async {
    if (bytes.length > maxBytes) {
      throw const MessageException(Errors.pictureTooLarge);
    }
    final request = http.MultipartRequest('PUT', _uri(name))
      ..files.add(
        http.MultipartFile.fromBytes('file', bytes, filename: filename),
      );
    throwUnlessOk(
      await http.Response.fromStream(await instance.authenticatedSend(request)),
      'add a household emoji',
      clientErrorsOnly: true,
    );
  }

  /// Removes emoji [name], which only an admin may. One that is already gone
  /// is no failure.
  ///
  /// api: DELETE /api/v1/chat/emoji/{name}
  static Future<void> remove(String name) async {
    final response = await instance.authenticatedDelete(_uri(name));
    if (response.statusCode == 404) return;
    throwUnlessOk(response, 'remove a household emoji', clientErrorsOnly: true);
  }
}
