import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:quark/models/photo_tag.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/utils/error_text.dart';

/// Calls `/api/v1/photos/tags` (#3567): the signed-in account's own photo
/// tags, putting them on and taking them off photos, and every account's
/// tags on one photo.
///
/// A refusal the Quark words for a person (a name that is too long, too many
/// tags) goes through [throwApiError], which passes that text on. A name the
/// account already uses is a 409 the app words itself: it comes out as an
/// [ApiException] with that status, which [Errors.photoTag] reads.
class PhotoTagsService with AuthenticatedService {
  PhotoTagsService._();
  static final PhotoTagsService instance = PhotoTagsService._();

  /// What the Quark says when the account already has a tag with a name.
  static const _nameTaken = 'you already have a tag with that name';

  /// The account's tags, each with how many photos it can read carry it.
  ///
  /// api: GET /api/v1/photos/tags
  static Future<List<PhotoTag>> listTags() async {
    final response = await instance.authenticatedGet(_tagsUri());
    _check(response, 'list photo tags');
    return (jsonDecode(response.body) as List? ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(PhotoTag.fromJson)
        .toList(growable: false);
  }

  /// Creates a tag named [name], on no photos yet.
  ///
  /// api: POST /api/v1/photos/tags
  static Future<PhotoTag> createTag(String name) async {
    final response = await instance.authenticatedPost(
      _tagsUri(),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({'name': name}),
    );
    _check(response, 'create photo tag');
    return PhotoTag.fromJson(jsonDecode(response.body) as Map<String, dynamic>);
  }

  /// Renames the account's tag [id] to [name]. The photos keep it.
  ///
  /// api: PATCH /api/v1/photos/tags/{id}
  static Future<PhotoTag> renameTag(int id, String name) async {
    final response = await instance.authenticatedPatch(
      _tagsUri('/$id'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({'name': name}),
    );
    _check(response, 'rename photo tag $id');
    return PhotoTag.fromJson(jsonDecode(response.body) as Map<String, dynamic>);
  }

  /// Deletes the account's tag [id], taking it off every photo. The photos
  /// themselves are untouched.
  ///
  /// api: DELETE /api/v1/photos/tags/{id}
  static Future<void> deleteTag(int id) async {
    final response = await instance.authenticatedDelete(_tagsUri('/$id'));
    _check(response, 'delete photo tag $id');
  }

  /// Puts the tags named in [add] on every one of [photos], creating any
  /// name the account has no tag for, and takes the tags with the ids in
  /// [remove] off them. A photo the account cannot read is skipped.
  ///
  /// api: POST /api/v1/photos/tags/apply
  static Future<PhotoTagsApplied> applyTags(
    List<PhotoTagTarget> photos, {
    List<String> add = const [],
    List<int> remove = const [],
  }) async {
    final response = await instance.authenticatedPost(
      _tagsUri('/apply'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({
        'photos': [
          for (final photo in photos)
            {'deviceSerial': photo.serial, 'relPath': photo.relPath},
        ],
        'add': add,
        'remove': remove,
      }),
    );
    _check(response, 'apply photo tags');
    return PhotoTagsApplied.fromJson(
      jsonDecode(response.body) as Map<String, dynamic>,
    );
  }

  /// Every account's tags on [photo], the account's own marked
  /// [PhotoTagOnPhoto.mine]. A photo the account cannot read is a 404.
  ///
  /// api: GET /api/v1/photos/tags/photo
  static Future<List<PhotoTagOnPhoto>> listTagsOnPhoto(
    PhotoTagTarget photo,
  ) async {
    final response = await instance.authenticatedGet(
      _tagsUri('/photo').replace(
        queryParameters: {'serial': photo.serial, 'relPath': photo.relPath},
      ),
    );
    _check(response, 'list tags on a photo');
    return (jsonDecode(response.body) as List? ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(PhotoTagOnPhoto.fromJson)
        .toList(growable: false);
  }

  /// api: none
  static Uri _tagsUri([String suffix = '']) =>
      apiBaseUri.resolve('$apiBasePath/photos/tags$suffix');

  /// Throws for a refused [response]. The Quark's text is copy for a 4xx and
  /// a diagnostic for a 5xx.
  static void _check(http.Response response, String context) {
    if (response.statusCode == 409 &&
        serverErrorText(response.body) == _nameTaken) {
      throw ApiException(409, context);
    }
    throwUnlessOk(response, context, clientErrorsOnly: true);
  }
}
