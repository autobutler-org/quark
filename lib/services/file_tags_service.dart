import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:quark/models/file_node.dart';
import 'package:quark/models/photo_tag.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/utils/error_text.dart';

/// A file or folder a tag goes on or comes off: its drive's serial, empty for
/// the internal drive, and its path on that drive.
typedef FileTagTarget = PhotoTagTarget;

/// Calls `/api/v1/files/tags` and `/api/v1/files/by-tag` (#337): the signed-in
/// account's own file tags, applying and removing them on files and folders,
/// and listing files carrying a set of tags.
///
/// Reuses the same tag model and underlying tag store as photo tags, while
/// keeping every account's tags strictly private to that account.
class FileTagsService with AuthenticatedService {
  FileTagsService._();
  static final FileTagsService instance = FileTagsService._();

  /// What the Quark says when the account already has a tag with a name.
  static const _nameTaken = 'you already have a tag with that name';

  /// The account's tags, each with how many readable files and folders carry
  /// it.
  ///
  /// api: GET /api/v1/files/tags
  static Future<List<PhotoTag>> listTags() async {
    final response = await instance.authenticatedGet(_tagsUri());
    _check(response, 'list file tags');
    return (jsonDecode(response.body) as List? ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(PhotoTag.fromJson)
        .toList(growable: false);
  }

  /// Creates a tag named [name], on no files yet.
  ///
  /// api: POST /api/v1/files/tags
  static Future<PhotoTag> createTag(String name) async {
    final response = await instance.authenticatedPost(
      _tagsUri(),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({'name': name}),
    );
    _check(response, 'create file tag');
    return PhotoTag.fromJson(jsonDecode(response.body) as Map<String, dynamic>);
  }

  /// Renames the account's tag [id] to [name]. Every file and folder carrying
  /// it keeps it.
  ///
  /// api: PATCH /api/v1/files/tags/{id}
  static Future<PhotoTag> renameTag(int id, String name) async {
    final response = await instance.authenticatedPatch(
      _tagsUri('/$id'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({'name': name}),
    );
    _check(response, 'rename file tag $id');
    return PhotoTag.fromJson(jsonDecode(response.body) as Map<String, dynamic>);
  }

  /// Deletes the account's tag [id], taking it off every file and folder. The
  /// files themselves are untouched.
  ///
  /// api: DELETE /api/v1/files/tags/{id}
  static Future<void> deleteTag(int id) async {
    final response = await instance.authenticatedDelete(_tagsUri('/$id'));
    _check(response, 'delete file tag $id');
  }

  /// Puts the tags named in [add] on every item in [files], creating any name
  /// the account has no tag for, and takes the tags with the ids in [remove]
  /// off them. Items the account cannot read are skipped.
  ///
  /// api: POST /api/v1/files/tags/apply
  static Future<PhotoTagsApplied> applyTags(
    List<FileTagTarget> files, {
    List<String> add = const [],
    List<int> remove = const [],
  }) async {
    final response = await instance.authenticatedPost(
      _tagsUri('/apply'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({
        'files': [
          for (final file in files)
            {'deviceSerial': file.serial, 'relPath': file.relPath},
        ],
        'add': add,
        'remove': remove,
      }),
    );
    _check(response, 'apply file tags');
    return PhotoTagsApplied.fromJson(
      jsonDecode(response.body) as Map<String, dynamic>,
    );
  }

  /// The account's own tags on [file]. Another account's tags on the same
  /// item are never returned. An unreadable item is a 404.
  ///
  /// api: GET /api/v1/files/tags/item
  static Future<List<PhotoTag>> listTagsOnFile(FileTagTarget file) async {
    final response = await instance.authenticatedGet(
      _tagsUri('/item').replace(
        queryParameters: {'serial': file.serial, 'relPath': file.relPath},
      ),
    );
    _check(response, 'list tags on a file');
    return (jsonDecode(response.body) as List? ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(PhotoTag.fromJson)
        .toList(growable: false);
  }

  /// Lists every readable file and folder carrying all tags in [tagIds].
  /// Optional [serials] restricts the results to those drives.
  ///
  /// api: GET /api/v1/files/by-tag
  static Future<List<FileNode>> listFilesByTag(
    List<int> tagIds, {
    List<String>? serials,
  }) async {
    final query = <String>[
      for (final id in tagIds) 'tag=$id',
      if (serials != null)
        for (final serial in serials)
          'serial=${Uri.encodeQueryComponent(serial)}',
    ].join('&');
    final uri = apiBaseUri.resolve('$apiBasePath/files/by-tag?$query');
    final response = await instance.authenticatedGet(uri);
    _check(response, 'list files by tag');
    return (jsonDecode(response.body) as List? ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(FileNode.fromJson)
        .toList(growable: false);
  }

  /// api: none
  static Uri _tagsUri([String suffix = '']) =>
      apiBaseUri.resolve('$apiBasePath/files/tags$suffix');

  static void _check(http.Response response, String context) {
    if (response.statusCode == 409 &&
        serverErrorText(response.body) == _nameTaken) {
      throw ApiException(409, context);
    }
    throwUnlessOk(response, context, clientErrorsOnly: true);
  }
}
