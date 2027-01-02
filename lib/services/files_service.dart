import 'dart:async';
import 'dart:convert';
import 'dart:io' show Directory, File;

import 'package:flutter/foundation.dart';
import 'package:flutter_quill/flutter_quill.dart' show Document;
import 'package:http/http.dart' as http;
import 'package:quark/controllers/document_draft_controller.dart';
import 'package:quark/models/cleanup_queue.dart';
import 'package:quark/models/copy_format.dart';
import 'package:quark/models/download_strip.dart';
import 'package:quark/models/duplicate_group.dart';
import 'package:quark/models/file_node.dart';
import 'package:quark/models/look_back.dart';
import 'package:quark/models/paginated_photos_response.dart';
import 'package:quark/models/photo_export.dart';
import 'package:quark/models/photo_filter.dart';
import 'package:quark/models/photo_media_type_counts.dart';
import 'package:quark/models/photo_metadata.dart';
import 'package:quark/models/photo_sort.dart';
import 'package:quark/models/photo_storage_usage.dart';
import 'package:quark/models/photo_timeline.dart';
import 'package:quark/models/photo_visibility.dart';
import 'package:quark/models/thumbnail_probe.dart';
import 'package:quark/models/transcode_format.dart';
import 'package:quark/models/video_edit_state.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/services/demo_library.dart';
import 'package:quark/services/file_save.dart';
import 'package:quark/services/client_thumbnails.dart';
import 'package:quark/services/photo_disk_cache.dart';
import 'package:quark/services/thumbnail_backfill.dart';
import 'package:quark/services/upload_batch.dart';
import 'package:quark/utils/document_pdf.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/file_browser_path_utils.dart';
import 'package:quark/utils/file_kind.dart';
import 'package:quark/utils/web_download.dart' as web_download;
import 'package:quark_widgets/quark_widgets.dart'
    show
        PhotoAdjustments,
        PhotoExportFormat,
        PhotoExportSettings,
        VideoPlaybackEdits;

class FilesRequestException implements Exception {
  const FilesRequestException({
    required this.statusCode,
    required this.message,
  });

  final int statusCode;
  final String message;

  @override
  String toString() => message;
}

/// What "Open as Quark doc" wrote: the new `.qdoc`'s files-relative [path],
/// whether the document was too long to convert whole, and sentences naming
/// what the `.qdoc` could not hold.
typedef DocumentConversion = ({
  String path,
  bool truncated,
  List<String> warnings,
});

/// What `FilesService.saveFile` saved: where it landed, and whether it went
/// out with its location although removal was asked for, because the Quark
/// cannot remove it from that type (#4177).
typedef SavedDownload = ({String savedAt, bool locationKept});

/// A copy of a file on this device, on its way to another app.
class SendableCopy {
  /// Creates a copy at [path], which [delete] removes through [onDelete].
  const SendableCopy({
    required this.path,
    this.locationKept = false,
    Future<void> Function()? onDelete,
  }) : _onDelete = onDelete;

  /// Where it is: on disk, under the name the other app gets, or in a
  /// browser the address of a blob, which has no name.
  final String path;

  /// Whether a photo kept its location although the account asked for it to
  /// be removed.
  final bool locationKept;

  final Future<void> Function()? _onDelete;

  /// Removes it from disk, or from the browser's memory.
  Future<void> delete() async => _onDelete?.call();
}

/// Calls `/api/v1/files` and its neighbors: listing, searching, uploading and downloading files, archives, photos
/// and thumbnails; deleting, moving, converting and extracting them; video edits; and the installed version and
/// updates.
class FilesService with AuthenticatedService {
  static final FilesService _instance = FilesService._();
  FilesService._();
  static FilesService get instance => _instance;

  static String _responseMessage(
    http.Response response, {
    required String fallback,
  }) {
    final error = serverErrorText(response.body);
    return error is String && error.trim().isNotEmpty ? error : fallback;
  }

  /// Throws for a delete or move the Quark refused.
  ///
  /// Only a 403 carries the Quark's own sentence ("you do not have permission
  /// to change this", "a home folder can't be deleted or moved"), because those
  /// are hand-written. A 400 or 500 from these routes carries a Go error's
  /// text, paths and all, so it travels as a bare status instead.
  static Never _throwRefusal(http.Response response, String context) {
    final status = response.statusCode;
    if (status == 403) {
      throwApiError(status, _responseMessage(response, fallback: ''), context);
    }
    throwFileApiError(status, response.body, context);
  }

  /// The URL a player streams the file at [filePath] from. In demo mode it is
  /// the bundled asset's own, since a player makes requests by itself (#5668).
  ///
  /// api: GET /api/v1/files/download
  static Uri constructMediaUrl(String filePath, {String? serial}) =>
      AppSettings.instance.demoMode.value
      ? DemoLibrary.mediaUrl(filePath)
      : _tokenUrl('$apiBasePath/files/download', 'filePath', filePath, serial);

  /// The URL a player streams a motion photo's embedded video from (#3502).
  /// [relPath] names the photo; the video is read out of it.
  ///
  /// api: GET /api/v1/photos/motion-video
  static Uri constructMotionVideoUrl(String relPath, {String? serial}) =>
      _tokenUrl('$apiBasePath/photos/motion-video', 'relPath', relPath, serial);

  /// A media URL at [endpoint] for the file named by [pathParam], carrying
  /// the session token.
  static Uri _tokenUrl(
    String endpoint,
    String pathParam,
    String filePath,
    String? serial,
  ) {
    final querySegments = <String>[
      '$pathParam=${Uri.encodeQueryComponent(filePath)}',
    ];

    final serialValue = serial?.trim() ?? '';
    if (serialValue.isNotEmpty) {
      querySegments.add('serial=${Uri.encodeQueryComponent(serialValue)}');
    }
    // Include token so the browser <video> element (which cannot send custom
    // Authorization headers) can still authenticate against the endpoint.
    final token = AppSettings.instance.bearerToken;
    if (token != null && token.isNotEmpty) {
      querySegments.add('token=${Uri.encodeQueryComponent(token)}');
    }
    final endpointUri = apiBaseUri.resolve(endpoint);
    return endpointUri.replace(query: querySegments.join('&'));
  }

  /// Construct a URL for the thumbnail endpoint.
  /// The backend exposes thumbnails at /api/v1/thumbnails/*filePath where filePath is a
  /// path-like segment. Each path segment is percent-encoded to preserve slashes.
  ///
  /// [version], from `thumbnailVersion`, goes in `v`: when it is current the
  /// Quark answers with an immutable response, so the thumbnail is not asked
  /// for again until a rotation or a new file changes the URL (#4217).
  ///
  /// api: GET /api/v1/thumbnails/{filePath}
  static Uri constructThumbnailUrl(
    String filePath, {
    String? serial,
    String? size,
    String? version,
  }) {
    final trimmed = filePath.trim();
    final normalized = trimmed.startsWith('/') ? trimmed.substring(1) : trimmed;
    final encodedPath = normalized
        .split('/')
        .map((s) => Uri.encodeComponent(s))
        .join('/');
    final endpointUri = apiBaseUri.resolve(
      '$apiBasePath/thumbnails/$encodedPath',
    );

    // Build query params — include token when set so Image.network() (which
    // cannot set custom headers) can still authenticate.
    final params = <String, String>{};
    final serialValue = serial?.trim() ?? '';
    if (serialValue.isNotEmpty) params['serial'] = serialValue;
    if (size != null && size.isNotEmpty) params['size'] = size;
    if (version != null) params['v'] = version;
    final token = AppSettings.instance.bearerToken;
    if (token != null && token.isNotEmpty) params['token'] = token;

    return params.isEmpty
        ? endpointUri
        : endpointUri.replace(queryParameters: params);
  }

  /// Fetches a paginated list of photos from the dedicated photos endpoint.
  ///
  /// Returns a [PaginatedPhotosResponse] with photos, total count, offset, and
  /// limit. [filter] narrows it (#3567): to the caller's favorites, to photos
  /// carrying every one of its tags, to file names containing its `q`, and to
  /// the household's shared library (#4181). An
  /// empty one lists the library. The total is the match count either way
  /// (#3523). [addedWithinDays] keeps the
  /// photos added in that many days, for Recently added (#4180), and the
  /// total counts those.
  ///
  /// Videos come back beside the photos, flagged `isVideo` (#3428): the Photos
  /// library is the only caller, and it shows them.
  ///
  /// The library leaves out the caller's archived and private photos.
  /// [collection] lists one of those instead (#4487): the archive, or the
  /// private collection, which answers 403 while it is locked.
  ///
  /// api: GET /api/v1/photos
  static Future<PaginatedPhotosResponse> getPhotos({
    int offset = 0,
    int limit = 50,
    String? serial,
    PhotoSortField sort = PhotoSortField.added,
    PhotoSortOrder order = PhotoSortOrder.desc,
    PhotoFilter filter = PhotoFilter.none,
    int? addedWithinDays,
    PhotoMark? collection,
  }) => _getPhotoPage(
    offset: offset,
    limit: limit,
    sort: sort.apiValue,
    order: order.apiValue,
    serial: serial,
    filter: filter,
    addedWithinDays: addedWithinDays,
    collection: collection,
  );

  /// The photos and videos the caller can see that were taken at or after
  /// [from] and before [to], oldest first, a page at a time (#4830). The
  /// Quark matches the capture dates it has already read, so a photo it has
  /// not dated yet is left out and counted in `pendingDates`.
  ///
  /// api: GET /api/v1/photos
  static Future<PaginatedPhotosResponse> getPhotosTakenBetween(
    DateTime from,
    DateTime to, {
    int offset = 0,
    int limit = 50,
  }) => _getPhotoPage(
    offset: offset,
    limit: limit,
    sort: PhotoSortField.taken.apiValue,
    order: PhotoSortOrder.asc.apiValue,
    takenFrom: from,
    takenTo: to,
  );

  /// The biggest photos and videos the caller can read, largest first, a
  /// page at a time, for the Photos storage view (#4189). The library's own
  /// sort menu never offers size, so it is not a [PhotoSortField].
  ///
  /// api: GET /api/v1/photos
  static Future<PaginatedPhotosResponse> getLargestPhotos({
    int offset = 0,
    int limit = 50,
  }) => _getPhotoPage(
    offset: offset,
    limit: limit,
    sort: 'size',
    order: PhotoSortOrder.desc.apiValue,
  );

  /// Where the caller's photo and video space went (#4189): per drive, per
  /// account for an admin, and what each drive's trash holds.
  ///
  /// api: GET /api/v1/photos/storage
  static Future<PhotoStorageUsage> getPhotoStorageUsage() async {
    final response = await instance.authenticatedGet(
      apiBaseUri.resolve('$apiBasePath/photos/storage'),
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw ApiException(response.statusCode, 'Failed to load photo storage');
    }
    final decoded = jsonDecode(response.body);
    if (decoded is! Map<String, dynamic>) {
      throw Exception('Unexpected photo storage response format');
    }
    return PhotoStorageUsage.fromJson(decoded);
  }

  /// How many photos each month of the library holds, in the order
  /// [getPhotos] pages it in [sort] and [order] (#4494), with months cut in
  /// this device's time zone. [sort] has to be a date sort. [filter] narrows
  /// the count the way it narrows [getPhotos].
  ///
  /// api: GET /api/v1/photos/timeline
  static Future<PhotoTimelineResponse> getPhotoTimeline({
    PhotoSortField sort = PhotoSortField.added,
    PhotoSortOrder order = PhotoSortOrder.desc,
    PhotoFilter filter = PhotoFilter.none,
  }) async {
    final uri = apiBaseUri
        .resolve('$apiBasePath/photos/timeline')
        .replace(
          queryParameters: {
            'sort': sort.apiValue,
            'order': order.apiValue,
            'utcOffset': '${DateTime.now().timeZoneOffset.inMinutes}',
            // As getPhotos lists them, so the counts line up with its pages.
            'includeVideos': 'true',
            'stacks': 'true',
            ...filter.queryParameters,
          },
        );
    final response = await instance.authenticatedGet(uri);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw ApiException(response.statusCode, 'Failed to load photo timeline');
    }
    final decoded = jsonDecode(response.body);
    if (decoded is! Map<String, dynamic>) {
      throw Exception('Unexpected photo timeline response format');
    }
    return PhotoTimelineResponse.fromJson(decoded);
  }

  /// How many of the account's photos and videos are each kind of media
  /// (#4178), for the Media types section of the Photos sidebar. The Quark
  /// reads the kinds from file names and headers, once per file.
  ///
  /// api: GET /api/v1/photos/kinds
  static Future<PhotoMediaTypeCounts> getMediaTypeCounts() async {
    final response = await instance.authenticatedGet(
      apiBaseUri.resolve('$apiBasePath/photos/kinds'),
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw ApiException(response.statusCode, 'Failed to load media types');
    }
    final decoded = jsonDecode(response.body);
    if (decoded is! Map<String, dynamic>) {
      throw Exception('Unexpected media types response format');
    }
    return PhotoMediaTypeCounts.fromJson(decoded);
  }

  /// The signed-in account's look-back (#3497): its photos taken on this
  /// calendar day, and in this week, in earlier years, with this device's
  /// time zone deciding what today is.
  ///
  /// api: GET /api/v1/photos/look-back
  static Future<LookBackResponse> getLookBack() async {
    final uri = apiBaseUri
        .resolve('$apiBasePath/photos/look-back')
        .replace(
          queryParameters: {
            'utcOffset': '${DateTime.now().timeZoneOffset.inMinutes}',
          },
        );
    final response = await instance.authenticatedGet(uri);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw ApiException(response.statusCode, 'Failed to load look-back');
    }
    final decoded = jsonDecode(response.body);
    if (decoded is! Map<String, dynamic>) {
      throw Exception('Unexpected look-back response format');
    }
    return LookBackResponse.fromJson(decoded);
  }

  /// Keeps the photo at [relPath] on [serial] out of the account's
  /// look-back from now on.
  ///
  /// api: POST /api/v1/photos/look-back/dismiss
  static Future<void> dismissLookBackPhoto({
    required String relPath,
    String serial = '',
  }) async {
    final response = await instance.authenticatedPost(
      apiBaseUri.resolve('$apiBasePath/photos/look-back/dismiss'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({'serial': serial, 'relPath': relPath}),
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw ApiException(response.statusCode, 'Failed to dismiss photo');
    }
  }

  /// One page of `GET /api/v1/photos`, for [getPhotos] and
  /// [getLargestPhotos].
  ///
  /// api: none
  static Future<PaginatedPhotosResponse> _getPhotoPage({
    required int offset,
    required int limit,
    required String sort,
    required String order,
    String? serial,
    PhotoFilter filter = PhotoFilter.none,
    int? addedWithinDays,
    PhotoMark? collection,
    DateTime? takenFrom,
    DateTime? takenTo,
  }) async {
    final querySegments = <String>[
      'offset=$offset',
      'limit=$limit',
      'sort=$sort',
      'order=$order',
      'includeVideos=true',
      // Always asked for: whether the grid folds them is a setting on this
      // device, which the stack ids leave to the client (#4184).
      'stacks=true',
    ];
    final serialValue = serial?.trim() ?? '';
    if (serialValue.isNotEmpty) {
      querySegments.add('serial=${Uri.encodeQueryComponent(serialValue)}');
    }
    final filterQuery = Uri(queryParameters: filter.queryParameters).query;
    if (filterQuery.isNotEmpty) querySegments.add(filterQuery);
    if (addedWithinDays != null) {
      querySegments.add('addedWithinDays=$addedWithinDays');
    }
    if (collection != null) {
      querySegments.add('collection=${collection.apiValue}');
    }
    for (final (name, at) in [('takenFrom', takenFrom), ('takenTo', takenTo)]) {
      if (at == null) continue;
      final value = Uri.encodeQueryComponent(at.toUtc().toIso8601String());
      querySegments.add('$name=$value');
    }

    final endpointUri = apiBaseUri.resolve('$apiBasePath/photos');
    final uri = endpointUri.replace(query: querySegments.join('&'));

    final response = await instance.authenticatedGet(uri);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw ApiException(response.statusCode, 'Failed to load photos');
    }

    final decoded = jsonDecode(response.body);
    if (decoded is! Map<String, dynamic>) {
      throw Exception('Unexpected photos response format');
    }

    return PaginatedPhotosResponse.fromJson(decoded);
  }

  /// The cleanup review (#3500): bursts, screenshots and very large videos
  /// in the caller's library. It lists only; nothing is deleted.
  ///
  /// api: GET /api/v1/photos/cleanup
  static Future<CleanupQueue> getCleanupQueue() async {
    final response = await instance.authenticatedGet(
      apiBaseUri.resolve('$apiBasePath/photos/cleanup'),
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw ApiException(response.statusCode, 'Failed to load cleanup review');
    }
    final decoded = jsonDecode(response.body);
    if (decoded is! Map<String, dynamic>) {
      throw Exception('Unexpected cleanup review response format');
    }
    return CleanupQueue.fromJson(decoded);
  }

  /// The groups of duplicate photos the caller can see (#1666).
  ///
  /// api: GET /api/v1/photos/duplicates
  static Future<List<DuplicateGroup>> getDuplicates() async {
    final response = await instance.authenticatedGet(
      apiBaseUri.resolve('$apiBasePath/photos/duplicates'),
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw ApiException(response.statusCode, 'Failed to load duplicates');
    }
    final decoded = jsonDecode(response.body);
    if (decoded is! Map<String, dynamic>) {
      throw Exception('Unexpected duplicates response format');
    }
    return [
      for (final g in (decoded['groups'] as List<dynamic>? ?? const []))
        DuplicateGroup.fromJson(g as Map<String, dynamic>),
    ];
  }

  /// Moves the duplicate copy [delete] to the trash after carrying its
  /// favorites, album memberships and rotation onto the copy [keep] (#4185).
  /// A failure leaves both copies and their rows as they were.
  ///
  /// api: POST /api/v1/photos/duplicates/merge
  static Future<void> mergeDuplicate({
    required DuplicateCopy keep,
    required DuplicateCopy delete,
  }) async {
    final response = await instance.authenticatedPost(
      apiBaseUri.resolve('$apiBasePath/photos/duplicates/merge'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({
        'keep': {'deviceSerial': keep.deviceSerial, 'relPath': keep.relPath},
        'delete': {
          'deviceSerial': delete.deviceSerial,
          'relPath': delete.relPath,
        },
      }),
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      _throwRefusal(response, 'Failed to merge duplicate');
    }
  }

  /// The `serial` values for a listing filter, trimmed. A blank one is kept:
  /// inside a non-empty filter it names the internal drive, while no values
  /// at all means every device (#3201).
  static List<String> _serialFilter(List<String>? serials) => [
    for (final serial in serials ?? const <String>[]) serial.trim(),
  ];

  /// api: GET /api/v1/files
  static Future<List<FileNode>> getFiles(
    String path, {
    List<String>? serials,
    Future<void>? abortTrigger,
  }) async {
    final rootDir = toRootDir(path);
    final serialValues = _serialFilter(serials);

    final querySegments = <String>[];
    if (rootDir.isNotEmpty) {
      querySegments.add('rootDir=${Uri.encodeQueryComponent(rootDir)}');
    }
    for (final serial in serialValues) {
      querySegments.add('serial=${Uri.encodeQueryComponent(serial)}');
    }

    final endpointUri = apiBaseUri.resolve('$apiBasePath/files');
    final uri = querySegments.isEmpty
        ? endpointUri
        : endpointUri.replace(query: querySegments.join('&'));

    final response = await instance.authenticatedGet(
      uri,
      abortTrigger: abortTrigger,
    );
    if (isNoDeviceRefusal(response.statusCode, response.body)) {
      throw const DriveNotConnected('Failed to load files');
    }
    if (isDeviceIoRefusal(response.statusCode, response.body)) {
      throw const DriveNotResponding('Failed to load files');
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw FilesRequestException(
        statusCode: response.statusCode,
        message: _responseMessage(
          response,
          fallback: 'Failed to load files (${response.statusCode})',
        ),
      );
    }

    final decoded = jsonDecode(response.body);
    if (decoded is! List) {
      throw Exception('Unexpected files response format');
    }

    return decoded
        .whereType<Map<String, dynamic>>()
        .map(FileNode.fromJson)
        .toList(growable: false);
  }

  /// Returns all files of [fileType] across all devices, newest-modified first.
  /// [fileType] should be one of the server-defined type strings: 'qdoc', 'qsheet', etc.
  ///
  /// api: GET /api/v1/files/by-type
  static Future<List<FileNode>> getFilesByType(
    String fileType, {
    List<String>? serials,
  }) async {
    final querySegments = <String>[
      'fileType=${Uri.encodeQueryComponent(fileType)}',
    ];
    for (final serial in _serialFilter(serials)) {
      querySegments.add('serial=${Uri.encodeQueryComponent(serial)}');
    }
    final uri = apiBaseUri
        .resolve('$apiBasePath/files/by-type')
        .replace(query: querySegments.join('&'));

    final response = await instance.authenticatedGet(uri);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throwFileApiError(
        response.statusCode,
        response.body,
        'Failed to load files by type',
      );
    }
    final decoded = jsonDecode(response.body);
    // The backend always returns a JSON array (even when empty: []).
    // Guard defensively: if for any reason the response is not a list
    // (e.g. a transitional server version wrapping data in an object,
    // or an error body slipping through with a 2xx status), return []
    // rather than throwing — the UI will show the friendly empty state
    // instead of a raw exception message.
    if (decoded is! List) {
      return const [];
    }
    return decoded
        .whereType<Map<String, dynamic>>()
        .map(FileNode.fromJson)
        .toList(growable: false);
  }

  /// Returns recently modified files across all devices, newest first.
  ///
  /// api: GET /api/v1/files/recent
  static Future<List<FileNode>> getRecentFiles({
    int limit = 20,
    List<String>? serials,
  }) async {
    final querySegments = <String>['limit=$limit'];
    for (final serial in _serialFilter(serials)) {
      querySegments.add('serial=${Uri.encodeQueryComponent(serial)}');
    }
    final uri = apiBaseUri
        .resolve('$apiBasePath/files/recent')
        .replace(query: querySegments.join('&'));

    final response = await instance.authenticatedGet(uri);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throwFileApiError(
        response.statusCode,
        response.body,
        'Failed to load recent files',
      );
    }
    final decoded = jsonDecode(response.body);
    if (decoded is! List) {
      throw Exception('Unexpected response format for recent files');
    }
    return decoded
        .whereType<Map<String, dynamic>>()
        .map(FileNode.fromJson)
        .toList(growable: false);
  }

  /// api: GET /api/v1/files/search
  static Future<List<FileNode>> searchFiles(
    String query, {
    List<String>? serials,
  }) async {
    final serialValues = _serialFilter(serials);
    final querySegments = <String>[];
    querySegments.add('query=${Uri.encodeQueryComponent(query)}');
    for (final serial in serialValues) {
      querySegments.add('serial=${Uri.encodeQueryComponent(serial)}');
    }
    final endpointUri = apiBaseUri.resolve('$apiBasePath/files/search');
    final uri = querySegments.isEmpty
        ? endpointUri
        : endpointUri.replace(query: querySegments.join('&'));
    final response = await instance.authenticatedGet(uri);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throwFileApiError(
        response.statusCode,
        response.body,
        'Failed to load files',
      );
    }

    final decoded = jsonDecode(response.body);
    if (decoded is! List) {
      throw Exception('Unexpected files response format');
    }

    return decoded
        .whereType<Map<String, dynamic>>()
        .map(FileNode.fromJson)
        .toList(growable: false);
  }

  /// Lists the direct children of [subPath] inside the archive at [filePath].
  /// Returns the entries as [FileNode]s with [isDir] set appropriately.
  /// No data is extracted to disk — only archive headers are read.
  ///
  /// api: GET /api/v1/files/list-archive
  static Future<List<FileNode>> listArchiveEntries(
    String filePath, {
    String subPath = '',
    String? serial,
  }) async {
    final querySegments = <String>[
      'filePath=${Uri.encodeQueryComponent(filePath)}',
    ];
    if (subPath.isNotEmpty) {
      querySegments.add('subPath=${Uri.encodeQueryComponent(subPath)}');
    }
    final serialValue = serial?.trim() ?? '';
    if (serialValue.isNotEmpty) {
      querySegments.add('serial=${Uri.encodeQueryComponent(serialValue)}');
    }
    final endpointUri = apiBaseUri.resolve('$apiBasePath/files/list-archive');
    final uri = endpointUri.replace(query: querySegments.join('&'));
    final response = await instance.authenticatedGet(uri);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throwFileApiError(
        response.statusCode,
        response.body,
        'Failed to list archive entries',
      );
    }
    final decoded = jsonDecode(response.body);
    if (decoded is! List) {
      throw Exception('Unexpected archive listing response format');
    }
    return decoded
        .whereType<Map<String, dynamic>>()
        .map(FileNode.fromJson)
        .toList(growable: false);
  }

  /// api: POST /api/v1/files/extract
  static Future<void> extractFile(String filePath, {String? serial}) async {
    final querySegments = <String>[
      'filePath=${Uri.encodeQueryComponent(filePath)}',
    ];
    final serialValue = serial?.trim() ?? '';
    if (serialValue.isNotEmpty) {
      querySegments.add('serial=${Uri.encodeQueryComponent(serialValue)}');
    }
    final endpointUri = apiBaseUri.resolve('$apiBasePath/files/extract');
    final uri = endpointUri.replace(query: querySegments.join('&'));
    final response = await instance.authenticatedPost(uri);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throwFileApiError(
        response.statusCode,
        response.body,
        'Failed to extract file',
      );
    }
  }

  /// Converts the workbook (`.xlsx`, `.xlsm`, `.ods` or `.xls`) at [filePath]
  /// into a sibling `.qsheet` and returns the new file's path. The workbook is left in place.
  ///
  /// Throws an [ApiException] with status 409 when a `.qsheet` of that name
  /// already exists and [overwrite] was not set, so the caller can offer to
  /// replace it rather than silently overwriting the user's own work.
  ///
  /// api: POST /api/v1/files/convert/xlsx
  static Future<String> convertXlsxToQsheet(
    String filePath, {
    String? serial,
    bool overwrite = false,
  }) async {
    final querySegments = <String>[
      'filePath=${Uri.encodeQueryComponent(filePath)}',
    ];
    final serialValue = serial?.trim() ?? '';
    if (serialValue.isNotEmpty) {
      querySegments.add('serial=${Uri.encodeQueryComponent(serialValue)}');
    }
    if (overwrite) {
      querySegments.add('overwrite=true');
    }
    final endpointUri = apiBaseUri.resolve('$apiBasePath/files/convert/xlsx');
    final uri = endpointUri.replace(query: querySegments.join('&'));
    final response = await instance.authenticatedPost(uri);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      // The conflict is answered by the caller, not by the message the Quark
      // sent with it, so the status is what travels.
      throwFileApiError(
        response.statusCode,
        response.body,
        'Failed to convert spreadsheet',
      );
    }
    final decoded = jsonDecode(response.body);
    if (decoded is! Map<String, dynamic>) {
      throw Exception('Unexpected convert response format');
    }
    final path = decoded['path'] as String? ?? '';
    if (path.isEmpty) {
      throw Exception('Convert response carried no path');
    }
    return path;
  }

  /// Converts the .docx, .docm, .odt or .rtf document at [filePath] into a
  /// sibling `.qdoc` ("Open as Quark doc") and says where it landed and what
  /// it could not hold. The document is left in place.
  ///
  /// Throws an [ApiException] with status 409 when a `.qdoc` of that name
  /// already exists and [overwrite] was not set, so the caller can offer to
  /// replace it rather than silently overwriting the user's own work.
  ///
  /// api: POST /api/v1/files/convert/document
  static Future<DocumentConversion> convertDocumentToQdoc(
    String filePath, {
    String? serial,
    bool overwrite = false,
  }) async {
    final serialValue = serial?.trim() ?? '';
    final uri = apiBaseUri
        .resolve('$apiBasePath/files/convert/document')
        .replace(
          query: [
            'filePath=${Uri.encodeQueryComponent(filePath)}',
            if (serialValue.isNotEmpty)
              'serial=${Uri.encodeQueryComponent(serialValue)}',
            if (overwrite) 'overwrite=true',
          ].join('&'),
        );
    final response = await instance.authenticatedPost(uri);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      // The conflict is answered by the caller, so the status is what travels.
      throwFileApiError(
        response.statusCode,
        response.body,
        'Failed to convert document',
      );
    }
    final decoded = jsonDecode(response.body);
    final path = decoded is Map<String, dynamic> ? decoded['path'] : null;
    if (path is! String || path.isEmpty) {
      throw Exception('Convert response carried no path');
    }
    final warnings = decoded['warnings'];
    return (
      path: path,
      truncated: decoded['truncated'] == true,
      warnings: [
        if (warnings is List)
          for (final warning in warnings)
            if (warning is String) warning,
      ],
    );
  }

  /// Returns filesystem metadata for [filePath]: whether it is a directory
  /// and its resolved [fileType] string (e.g. "image", "qdoc", "folder").
  /// Throws if the path does not exist or the request fails: a
  /// [DriveNotConnected] when [serial] names a drive that is not attached.
  ///
  /// api: GET /api/v1/files/stat
  static Future<({bool isDir, String fileType, String name})> statFile(
    String filePath, {
    String? serial,
  }) async {
    final querySegments = <String>[
      'filePath=${Uri.encodeQueryComponent(filePath)}',
    ];
    final serialValue = serial?.trim() ?? '';
    if (serialValue.isNotEmpty) {
      querySegments.add('serial=${Uri.encodeQueryComponent(serialValue)}');
    }
    final endpointUri = apiBaseUri.resolve('$apiBasePath/files/stat');
    final uri = endpointUri.replace(query: querySegments.join('&'));
    final response = await instance.authenticatedGet(uri);
    if (isNoDeviceRefusal(response.statusCode, response.body)) {
      throw const DriveNotConnected('Failed to stat file');
    }
    if (isDeviceIoRefusal(response.statusCode, response.body)) {
      throw const DriveNotResponding('Failed to stat file');
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw FilesRequestException(
        statusCode: response.statusCode,
        message: _responseMessage(
          response,
          fallback: 'Failed to stat file (${response.statusCode})',
        ),
      );
    }
    final decoded = jsonDecode(response.body);
    if (decoded is! Map<String, dynamic>) {
      throw Exception('Unexpected stat response format');
    }
    return (
      isDir: decoded['isDir'] as bool? ?? false,
      fileType: decoded['fileType'] as String? ?? 'generic',
      name: decoded['name'] as String? ?? '',
    );
  }

  /// Sets the modification time of the file at [filePath] on the device
  /// [serial] names to [modifiedAt] (#3973), so a backed-up photo keeps the
  /// date it was taken rather than the date it was uploaded.
  ///
  /// Throws an [ApiException] when the Quark refuses: 400 for a folder or a
  /// time out of range, 403 without write access, 404 for a file that is not
  /// there, 501 for a device that cannot keep the time. Throws a plain
  /// [Exception] when the answer is not the endpoint's, as from a Quark too
  /// old to have it, which answers with its web app.
  ///
  /// api: PUT /api/v1/files/modified-time
  static Future<void> setModifiedTime(
    String filePath, {
    String? serial,
    required DateTime modifiedAt,
  }) async {
    final response = await instance.authenticatedPut(
      apiBaseUri.resolve('$apiBasePath/files/modified-time'),
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode({
        'filePath': filePath,
        'serial': serial?.trim() ?? '',
        'modifiedAt': modifiedAt.toUtc().toIso8601String(),
      }),
    );
    if (response.statusCode != 200) {
      throwFileApiError(
        response.statusCode,
        response.body,
        'set a modification time',
      );
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(response.body);
    } on FormatException {
      throw Exception('Unexpected modified-time response');
    }
    if (decoded is! Map<String, dynamic> || decoded['modifiedAt'] is! String) {
      throw Exception('Unexpected modified-time response');
    }
  }

  /// api: DELETE /api/v1/files
  static Future<void> deleteFile(
    String rootDir,
    String fileName, {
    String? deviceSerial,
  }) async {
    final queryParams = <String, Object>{
      'rootDir': rootDir,
      'filePaths': fileName,
    };
    final serial = deviceSerial?.trim() ?? '';
    if (serial.isNotEmpty) {
      queryParams['serial'] = serial;
    }

    final endpointUri = apiBaseUri.resolve('$apiBasePath/files');
    final uri = endpointUri.replace(queryParameters: queryParams);

    final response = await instance.authenticatedDelete(uri);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      _throwRefusal(response, 'Failed to delete file');
    }
  }

  /// Deletes multiple files/folders in a single request.
  ///
  /// All [nodes] must share the same device serial (or all belong to the
  /// internal storage). Callers are responsible for grouping nodes by serial
  /// before calling this method.
  ///
  /// api: DELETE /api/v1/files
  static Future<void> deleteFiles(
    List<String> filePaths, {
    String? rootDir,
    String? deviceSerial,
  }) async {
    if (filePaths.isEmpty) return;
    // The backend accepts repeated `filePaths` query params.
    final querySegments = <String>[];
    if (rootDir != null && rootDir.isNotEmpty) {
      querySegments.add('rootDir=${Uri.encodeQueryComponent(rootDir)}');
    }
    for (final p in filePaths) {
      querySegments.add('filePaths=${Uri.encodeQueryComponent(p)}');
    }
    final serial = deviceSerial?.trim() ?? '';
    if (serial.isNotEmpty) {
      querySegments.add('serial=${Uri.encodeQueryComponent(serial)}');
    }
    final uri = apiBaseUri
        .resolve('$apiBasePath/files')
        .replace(query: querySegments.join('&'));
    final response = await instance.authenticatedDelete(uri);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      _throwRefusal(response, 'Failed to delete files');
    }
  }

  /// api: PUT /api/v1/files
  static Future<void> moveFile(
    String oldPath,
    String newPath, {
    String? oldDeviceSerial,
    String? newDeviceSerial,
  }) async {
    final endpointUri = apiBaseUri.resolve('$apiBasePath/files');
    final requestBody = <String, String>{
      'oldFilePath': oldPath,
      'newFilePath': newPath,
    };

    final oldSerial = oldDeviceSerial?.trim() ?? '';
    if (oldSerial.isNotEmpty) {
      requestBody['oldDeviceSerial'] = oldSerial;
    }

    final newSerial = newDeviceSerial?.trim() ?? '';
    if (newSerial.isNotEmpty) {
      requestBody['newDeviceSerial'] = newSerial;
    }

    final body = jsonEncode(requestBody);

    final response = await instance.authenticatedPut(
      endpointUri,
      headers: {'Content-Type': 'application/json'},
      body: body,
    );

    if (response.statusCode < 200 || response.statusCode >= 300) {
      _throwRefusal(response, 'Failed to move file');
    }
    unawaited(
      DocumentDraftController.followMove(
        oldPath,
        newPath,
        fromSerial: oldSerial,
        toSerial: newSerial,
      ),
    );
  }

  /// Creates [folderName] inside [folderPath] on the device with [serial],
  /// or on built-in storage when it is null or empty.
  ///
  /// api: POST /api/v1/files/folder/{folderDir}
  static Future<void> createFolder(
    String folderPath,
    String folderName, {
    String? serial,
  }) async {
    final trimmedFolderPath = folderPath.trim();
    final endpointPath = trimmedFolderPath.isEmpty
        ? '$apiBasePath/files/folder/'
        : _joinPaths('$apiBasePath/files/folder', trimmedFolderPath);
    final trimmedSerial = serial?.trim() ?? '';
    final endpointUri = apiBaseUri
        .resolve(endpointPath)
        .replace(
          queryParameters: trimmedSerial.isEmpty
              ? null
              : {'serial': trimmedSerial},
        );

    final request = http.MultipartRequest('POST', endpointUri);
    request.fields['folderName'] = folderName;

    final response = await instance.authenticatedSend(request);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      final body = await response.stream.bytesToString();
      throwFileApiError(response.statusCode, body, 'Failed to create folder');
    }
    await response.stream.drain<void>();
  }

  /// Sends [formDataFiles] to [uploadPath].
  ///
  /// A name already in use comes back as an [ApiException] with status 409
  /// unless the caller says what to do about it: [overwrite] replaces what is
  /// there, [keepBoth] lands the new file under a free name. The Quark never
  /// renames a file on its own (#2016).
  ///
  /// [baseSha256] makes an [overwrite] of one file conditional (#5388): it is
  /// the SHA-256, in hex, of the copy the edit started from. When the file no
  /// longer holds that content, or is gone, the Quark changes nothing and this
  /// throws an [ApiException] with status 412. A Quark too old to know it
  /// ignores it and overwrites.
  ///
  /// Returns the files-relative path each file landed at, in the order sent,
  /// so a caller can act on a file [keepBoth] renamed (#2240). A Quark too old
  /// to report them answers with an empty list.
  ///
  /// A refusal partway through the batch throws an [UploadBatchFailure] naming
  /// the files that landed before it (#3533); [sendUploadBatch] resends only
  /// the rest.
  ///
  /// api: POST /api/v1/files/upload
  /// api: POST /api/v1/files/upload/{rootDir}
  static Future<List<String>> uploadFilesFromFormData(
    String uploadPath,
    List<http.MultipartFile> formDataFiles, {
    String? serial,
    bool overwrite = false,
    bool keepBoth = false,
    String? baseSha256,
  }) async {
    final uploadEndpointPath = _joinPaths(
      '$apiBasePath/files/upload',
      uploadPath,
    );
    final endpointUri = apiBaseUri.resolve(uploadEndpointPath);

    final serialValue = serial?.trim() ?? '';
    final queryParams = <String, String>{
      if (serialValue.isNotEmpty) 'serial': serialValue,
      if (overwrite) 'overwrite': 'true',
      if (keepBoth) 'keepBoth': 'true',
      'baseSha256': ?baseSha256,
    };
    final uri = queryParams.isEmpty
        ? endpointUri
        : endpointUri.replace(queryParameters: queryParams);

    final request = http.MultipartRequest('POST', uri);
    request.files.addAll(formDataFiles);

    final response = await instance.authenticatedSend(request);
    // Either answer is a list of names, bounded by the files in this request.
    final body = await response.stream.bytesToString();
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throwUploadFailure(response.statusCode, body, 'Failed to upload files');
    }

    final decoded = body.isEmpty ? null : jsonDecode(body);
    final paths = decoded is Map<String, dynamic> ? decoded['paths'] : null;
    return paths is List ? paths.whereType<String>().toList() : const [];
  }

  /// Uploads [bytes] as one file called [name] into [folder], with the same
  /// [serial], [overwrite], [keepBoth] and [baseSha256] as
  /// [uploadFilesFromFormData], and returns where it landed (empty from a Quark too old to say).
  static Future<List<String>> uploadBytes(
    String folder,
    String name,
    List<int> bytes, {
    String? serial,
    bool overwrite = false,
    bool keepBoth = false,
    String? baseSha256,
  }) => uploadFilesFromFormData(
    folder,
    [http.MultipartFile.fromBytes('files', bytes, filename: name)],
    serial: serial,
    overwrite: overwrite,
    keepBoth: keepBoth,
    baseSha256: baseSha256,
  );

  /// Uploads a photo or video's client-rendered [thumbnail] for the file at
  /// [path] (#2379), a HEIC's or video's screen-sized [preview] (#4470), or
  /// an audio file's waveform [peaks] (#4929), any of them:
  /// `PUT /api/v1/thumbnails/{path}`. Used after a resumable upload, whose
  /// session ends when the file lands, by the backfill, and by the audio
  /// player once it has measured a recording.
  ///
  /// api: PUT /api/v1/thumbnails/{filePath}
  static Future<void> putThumbnail({
    required String path,
    String? serial,
    Uint8List? thumbnail,
    Uint8List? preview,
    Uint8List? peaks,
  }) async {
    final normalized = path.trim().replaceFirst(RegExp(r'^/+'), '');
    final encodedPath = normalized
        .split('/')
        .map(Uri.encodeComponent)
        .join('/');
    final serialValue = serial?.trim() ?? '';
    final uri = apiBaseUri
        .resolve('$apiBasePath/thumbnails/$encodedPath')
        .replace(
          queryParameters: serialValue.isEmpty ? null : {'serial': serialValue},
        );

    final name = normalized.split('/').last;
    final request = http.MultipartRequest('PUT', uri)
      ..files.addAll([
        if (thumbnail != null) thumbnailPart(name, thumbnail),
        if (preview != null) previewPart(name, preview),
        if (peaks != null)
          http.MultipartFile.fromBytes('peaks', peaks, filename: name),
      ]);
    final response = await instance.authenticatedSend(request);
    await response.stream.drain<void>();
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw ApiException(response.statusCode, 'Failed to upload the thumbnail');
    }
  }

  /// Saves the file at [filePath] to this device: streamed by the browser on
  /// the web, through the platform's save dialog everywhere else. A folder
  /// arrives as a zip.
  ///
  /// A photo loses what [strip] names on the way (#4177), by default the
  /// account's choice ([AppSettings.downloadStrip]). The choice is always
  /// sent: a native request that left it out would get the stored bytes.
  /// Returns null when the save was canceled, and otherwise whether the file
  /// went out with its location anyway, because the Quark cannot remove it
  /// from that type: from the `X-Quark-Metadata-Removed` header natively, and
  /// on the web, where the browser saves the file and the app never sees the
  /// answer, from the extension ([DownloadStrip.keepsLocationOf]).
  ///
  /// api: GET /api/v1/files/download
  static Future<SavedDownload?> saveFile(
    String filePath, {
    String? serial,
    String? fileName,
    DownloadStrip? strip,
  }) async {
    final choice = strip ?? AppSettings.instance.downloadStrip;
    final name = fileName ?? filePath.split('/').last;
    var locationKept = kIsWeb && choice.keepsLocationOf(name);
    final savedAt = await _saveDownload(
      _buildDownloadUri(filePath, serial: serial, query: choice.query),
      fileName: fileName,
      fallbackPath: filePath,
      onHeaders: (headers) => locationKept =
          choice.location &&
          carriesLocation(name) &&
          headers[metadataRemovedHeader] == 'false',
    );
    return savedAt == null
        ? null
        : (savedAt: savedAt, locationKept: locationKept);
  }

  /// The header a download answers with when it was asked to strip a photo:
  /// `true` when it did, `false` when the type cannot be stripped and the
  /// file went out as stored (`fileutil.MetadataRemovedHeader`), lowercase
  /// as the http package hands it over.
  static const String metadataRemovedHeader = 'x-quark-metadata-removed';

  /// Saves the entry at [entryPath] inside the archive at [archivePath], the
  /// way [saveFile] saves a file: streamed, never held whole in memory.
  static Future<String?> saveArchiveFile(
    String archivePath,
    String entryPath, {
    String? serial,
    String? fileName,
  }) => _saveDownload(
    _buildArchiveFileUri(archivePath, entryPath, serial: serial),
    fileName: fileName,
    fallbackPath: entryPath,
  );

  /// The most files one selection zip may hold, the Quark's
  /// `zipselectionutil.MaxPaths`.
  static const int maxSelectionZipPaths = 2000;

  /// The name the Quark gives a selection zip.
  static const String selectionZipName = 'selection.zip';

  /// Saves the files [paths] name, from any folders on any devices, as one
  /// zip (#4195): streamed by the browser on the web, through the platform's
  /// save dialog everywhere else. A file the Quark cannot read is left out
  /// and named in a `skipped.txt` inside the zip rather than failing it.
  /// [paths] holds 1 to [maxSelectionZipPaths] files. Returns where it was
  /// saved, or null when the save was canceled or the browser has it.
  ///
  /// api: POST /api/v1/files/download-selection
  static Future<String?> saveSelectionZip(
    List<({String serial, String filePath})> paths,
  ) async {
    if (kIsWeb) {
      // A form cannot send the Authorization header, so it carries a token
      // bound to exactly these paths.
      final (:token, :selection) = await createSelectionDownloadToken(paths);
      return web_download.submitFormForDownload(
        _selectionUri.replace(
          queryParameters: {'downloadToken': token, 'filePath': selection},
        ),
        _selectionFields(paths),
      );
    }
    return saveDownloadThroughDialog(
      fileNameFor: (headers) => _resolveDownloadFileName(
        headers['content-disposition'],
        fallbackPath: selectionZipName,
      ),
      download: () => downloadSelectionZip(paths),
    );
  }

  /// Streams the zip of the files [paths] name onto disk, the way
  /// [saveSelectionZip] does on a native platform. The caller owns the
  /// returned file and must delete it. Not available on web.
  ///
  /// api: POST /api/v1/files/download-selection
  static Future<DownloadedFile> downloadSelectionZip(
    List<({String serial, String filePath})> paths,
  ) => instance.authenticatedDownload(
    _selectionUri,
    fields: _selectionFields(paths),
  );

  /// Asks the Quark for a token that authenticates one selection download of
  /// exactly [paths], and the selection it is bound to, which the download
  /// passes back as `filePath`.
  ///
  /// api: POST /api/v1/files/download-selection-token
  static Future<({String token, String selection})>
  createSelectionDownloadToken(
    List<({String serial, String filePath})> paths,
  ) async {
    final response = await instance.authenticatedPost(
      apiBaseUri.resolve('$apiBasePath/files/download-selection-token'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({'paths': _selectionJson(paths)}),
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw ApiException(response.statusCode, 'Failed to issue download token');
    }
    final decoded = jsonDecode(response.body);
    final (token, selection) = decoded is Map<String, dynamic>
        ? (decoded['token'], decoded['selection'])
        : (null, null);
    if (token is! String ||
        token.isEmpty ||
        selection is! String ||
        selection.isEmpty) {
      throw Exception('Selection token response had no token');
    }
    return (token: token, selection: selection);
  }

  /// Where a selection zip is downloaded from.
  ///
  /// api: none
  static Uri get _selectionUri =>
      apiBaseUri.resolve('$apiBasePath/files/download-selection');

  static List<Map<String, String>> _selectionJson(
    List<({String serial, String filePath})> paths,
  ) => [
    for (final path in paths)
      {'serial': path.serial, 'filePath': path.filePath},
  ];

  static Map<String, String> _selectionFields(
    List<({String serial, String filePath})> paths,
  ) => {'paths': jsonEncode(_selectionJson(paths))};

  /// Saves [uri]'s file: through the browser on the web, through the save
  /// dialog elsewhere, where [onHeaders] sees the answer's headers.
  ///
  /// api: none
  static Future<String?> _saveDownload(
    Uri uri, {
    String? fileName,
    required String fallbackPath,
    void Function(Map<String, String> headers)? onHeaders,
  }) async {
    if (kIsWeb) {
      // The browser saves the file itself, streaming it to disk. Holding the
      // response here instead ran the tab out of memory near a gigabyte
      // (#2226). A link cannot send the Authorization header, so it carries a
      // token issued for this path and serial. The token lasts for one
      // download, so the browser can resume it with a Range request (#2270).
      final token = await _createDownloadToken(uri.queryParameters);
      return web_download.saveUrlForDownload(
        uri.replace(
          queryParameters: {...uri.queryParameters, 'downloadToken': token},
        ),
        _resolveDownloadFileName(
          null,
          preferredName: fileName,
          fallbackPath: fallbackPath,
        ),
      );
    }

    return _saveThroughDialog(
      uri,
      fileName: fileName,
      fallbackPath: fallbackPath,
      onHeaders: onHeaders,
    );
  }

  /// Saves a copy of the file at [filePath] in [format] under [fileName], or
  /// as [saveFile] does with none. Null when the save was canceled.
  ///
  /// A PDF uses [document] when the editor already holds it in memory (#6036),
  /// or fetches [filePath] once and reports through [onPdfChecked] whether the
  /// PDF shows every character (#5886). Every other format is built from the
  /// file as last saved, so a caller with unsaved edits saves them first.
  ///
  /// A CSV holds one tab of a spreadsheet: the one at position [tab], or the
  /// first without one (#6095).
  ///
  /// api: GET /api/v1/files/export/csv
  /// api: GET /api/v1/files/export/docx
  /// api: GET /api/v1/files/export/html
  /// api: GET /api/v1/files/export/md
  /// api: GET /api/v1/files/export/pptx
  /// api: GET /api/v1/files/export/txt
  /// api: GET /api/v1/files/export/xlsx
  static Future<SavedDownload?> saveCopy(
    String filePath, {
    String? serial,
    required String fileName,
    CopyFormat? format,
    Document? document,
    int? tab,
    void Function(bool showsAll)? onPdfChecked,
  }) async {
    if (format == null || format == CopyFormat.quark) {
      return saveFile(filePath, serial: serial, fileName: fileName);
    }
    if (format == CopyFormat.pdf) {
      final (:pdf, :showsAll) = await _documentPdf(
        filePath,
        serial: serial,
        document: document,
      );
      onPdfChecked?.call(showsAll);
      final savedAt = await saveBytesToFile(pdf, fileName);
      return savedAt == null ? null : (savedAt: savedAt, locationKept: false);
    }
    final savedAt = await _saveExport(
      filePath,
      serial: serial,
      fileName: fileName,
      endpoint: _exportEndpoint(format),
      query: {if (format == CopyFormat.csv && tab != null) 'tab': '$tab'},
    );
    return savedAt == null ? null : (savedAt: savedAt, locationKept: false);
  }

  /// Where the Quark exports a file as [format].
  ///
  /// api: none
  static String _exportEndpoint(CopyFormat format) =>
      '$apiBasePath/files/export/${format.extension!.substring(1)}';

  /// Whether the document at [filePath] keeps every character as a PDF.
  ///
  /// api: none
  static Future<bool> pdfShowsAll(String filePath, {String? serial}) async {
    final bytes = await downloadFileBytes(filePath, serial: serial);
    return pdfShowsAllOf(documentFromBytes(bytes ?? Uint8List(0)));
  }

  /// [document] — or the `.qdoc` stored at [filePath] when [document] is null —
  /// as a PDF, along with whether the PDF shows every character of it.
  ///
  /// api: none
  static Future<({Uint8List pdf, bool showsAll})> _documentPdf(
    String filePath, {
    String? serial,
    Document? document,
  }) async {
    final resolved =
        document ??
        documentFromBytes(
          await downloadFileBytes(filePath, serial: serial) ?? Uint8List(0),
        );
    final showsAll = await pdfShowsAllOf(resolved);
    final pdf = await documentPdf(resolved);
    if (pdf == null) throw Exception('No PDF came of $filePath');
    return (pdf: pdf, showsAll: showsAll);
  }

  /// Saves what [endpoint] exports the file at [filePath] as, with [query]
  /// beside its path, under [fileName]: through the browser's download on the
  /// web, the platform's save dialog everywhere else.
  ///
  /// api: none
  static Future<String?> _saveExport(
    String filePath, {
    String? serial,
    required String fileName,
    required String endpoint,
    Map<String, String> query = const {},
  }) async {
    final uri = _buildDownloadUri(
      filePath,
      serial: serial,
      endpoint: endpoint,
      query: query,
    );
    if (kIsWeb) {
      // A download-token link only reaches the download routes, so the export
      // comes through here and the browser holds it whole: a workbook is no
      // larger than the sheet the editor already holds, a presentation that
      // plus its pictures.
      final response = await instance.authenticatedGet(uri);
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw ApiException(response.statusCode, 'Failed to export $filePath');
      }
      return web_download.saveBytesForDownload(response.bodyBytes, fileName);
    }
    return _saveThroughDialog(uri, fileName: fileName, fallbackPath: filePath);
  }

  /// Streams [uri] to a temp file and saves it through the platform's save
  /// dialog. It used to arrive as bodyBytes and then be copied again by
  /// Uint8List.fromList, costing twice the file's size in RAM before the
  /// dialog even opened (#1723).
  ///
  /// api: none
  static Future<String?> _saveThroughDialog(
    Uri uri, {
    String? fileName,
    required String fallbackPath,
    void Function(Map<String, String> headers)? onHeaders,
  }) => saveDownloadThroughDialog(
    fileNameFor: (headers) => _resolveDownloadFileName(
      headers['content-disposition'],
      preferredName: fileName,
      fallbackPath: fallbackPath,
    ),
    download: () async {
      final downloaded = await instance.authenticatedDownload(uri);
      onHeaders?.call(downloaded.headers);
      return downloaded;
    },
  );

  /// Streams a file onto disk under [fileName], for handing to another app,
  /// and returns where it landed. The body never enters memory: it used to
  /// arrive whole as bytes first, however large the file.
  ///
  /// The other app reads the file after this returns, so it cannot be deleted
  /// here. The previous one is deleted on the next call instead, which keeps
  /// at most one such file on disk. Not available on web.
  ///
  /// The file is leaving for another app, so a photo loses what the account
  /// chose to remove from downloads ([AppSettings.downloadStrip], #4177).
  ///
  /// api: none
  static Future<String> downloadForOpenWith(
    String filePath, {
    String? serial,
    required String fileName,
  }) async {
    final copy = await downloadForSending(
      filePath,
      serial: serial,
      fileName: fileName,
    );
    await keepForOtherApp([copy]);
    return copy.path;
  }

  /// Fetches a copy of a file for the system's share menu, in [format] or as
  /// it is stored, under the name [fileName], and says whether a photo kept its location although the
  /// account asked for it to be removed, because the Quark cannot remove it
  /// from that type (#4177).
  ///
  /// The caller owns the copy until it hands it over with [keepForOtherApp],
  /// and deletes it otherwise. See [authenticatedDownload] for [abortTrigger]
  /// and [onProgress]. A browser holds the copy whole, so there the caller
  /// stops one that is too big.
  ///
  /// api: GET /api/v1/files/download
  /// api: GET /api/v1/files/export/docx
  /// api: GET /api/v1/files/export/pptx
  /// api: GET /api/v1/files/export/txt
  /// api: GET /api/v1/files/export/xlsx
  static Future<SendableCopy> downloadForSending(
    String filePath, {
    String? serial,
    required String fileName,
    CopyFormat? format,
    Future<void>? abortTrigger,
    void Function(int received, int? total)? onProgress,
  }) async {
    if (format == CopyFormat.pdf) {
      final (:pdf, showsAll: _) = await _documentPdf(filePath, serial: serial);
      if (kIsWeb) {
        final url = await web_download.holdAsBlob(Stream.value(pdf));
        return SendableCopy(
          path: url,
          onDelete: () async => web_download.releaseBlob(url),
        );
      }
      final dir = await Directory.systemTemp.createTemp('quark_send_');
      final file = await File('${dir.path}/$fileName').writeAsBytes(pdf);
      return SendableCopy(
        path: file.path,
        onDelete: () => dir.delete(recursive: true),
      );
    }
    final strip = AppSettings.instance.downloadStrip;
    final uri = format == null || format == CopyFormat.quark
        ? _buildDownloadUri(filePath, serial: serial, query: strip.query)
        : _buildDownloadUri(
            filePath,
            serial: serial,
            endpoint: _exportEndpoint(format),
          );
    bool keptLocation(Map<String, String> headers) =>
        strip.location &&
        carriesLocation(fileName) &&
        headers[metadataRemovedHeader] == 'false';
    if (kIsWeb) {
      final (:body, :headers) = await instance.authenticatedDownloadStream(
        uri,
        abortTrigger: abortTrigger,
        onProgress: onProgress,
      );
      final url = await web_download.holdAsBlob(body);
      return SendableCopy(
        path: url,
        locationKept: keptLocation(headers),
        onDelete: () async => web_download.releaseBlob(url),
      );
    }
    final downloaded = await instance.authenticatedDownload(
      uri,
      abortTrigger: abortTrigger,
      onProgress: onProgress,
    );
    // The other app picks a handler by extension, so the file needs its name.
    final source = File(downloaded.path);
    final named = await source.rename('${source.parent.path}/$fileName');
    return SendableCopy(
      path: named.path,
      locationKept: keptLocation(downloaded.headers),
      onDelete: downloaded.delete,
    );
  }

  /// Says [copies] are going to another app, which reads them after this
  /// returns. The ones handed over before them are deleted, which keeps at most
  /// one such set on disk.
  ///
  /// api: none
  static Future<void> keepForOtherApp(List<SendableCopy> copies) async {
    final previous = _handedOver;
    if (identical(previous, copies)) return;
    _handedOver = copies;
    for (final copy in previous) {
      await copy.delete();
    }
  }

  static List<SendableCopy> _handedOver = const [];

  /// Streams the file at [filePath] onto a temporary file, never whole into
  /// memory: what Save to phone hands the photo library (#4167). The caller
  /// owns the returned file and must delete it. Not available on web.
  ///
  /// api: GET /api/v1/files/download
  static Future<DownloadedFile> downloadToTemporaryFile(
    String filePath, {
    String? serial,
  }) => instance.authenticatedDownload(
    _buildDownloadUri(filePath, serial: serial),
  );

  /// Saves raw bytes to disk (or browser download) using the same logic as [saveFile].
  static Future<String?> saveBytesToFile(
    Uint8List bytes,
    String fileName,
  ) async {
    if (kIsWeb) {
      return web_download.saveBytesForDownload(bytes, fileName);
    }
    return saveBytesThroughDialog(bytes, fileName);
  }

  /// Downloads a single file from inside an archive without extracting to disk.
  ///
  /// With [convertImages], an image `Image.memory` cannot decode is requested
  /// as a JPEG (#1851). `isJpeg` says whether one came back: an older Quark,
  /// or a camera RAW entry, answers with the original bytes instead.
  ///
  /// api: GET /api/v1/files/download-archive-file
  static Future<({Uint8List bytes, bool isJpeg})> downloadArchiveFileBytes(
    String archivePath,
    String entryPath, {
    String? serial,
    bool convertImages = false,
  }) async {
    final uri = _buildArchiveFileUri(
      archivePath,
      entryPath,
      serial: serial,
      convertImages: convertImages,
    );
    final response = await instance.authenticatedGet(uri);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw ApiException(
        response.statusCode,
        'Failed to download archive file',
      );
    }
    final contentType = response.headers['content-type'] ?? '';
    return (
      bytes: response.bodyBytes,
      isJpeg: contentType.startsWith('image/jpeg'),
    );
  }

  /// A photo comes from the copy kept on this device when there is one, and
  /// is kept there once fetched (#4221): a HEIC's preview among the previews,
  /// any other image among the originals. So does a photo opened in an
  /// earlier session open with no network.
  ///
  /// api: GET /api/v1/files/download
  static Future<Uint8List?> downloadFileBytes(
    String filePath, {
    String? serial,
    String? fileName,
  }) {
    if (heicImageExtensions.contains(fileExtension(filePath))) {
      return PhotoDiskCache.preview(
        filePath,
        serial: serial,
        download: () => _storedPreviewBytes(filePath, serial: serial),
      );
    }
    if (fileKindForName(filePath) == FileKind.image) {
      return PhotoDiskCache.original(
        filePath,
        serial: serial,
        download: () => _downloadBytes(filePath, serial: serial),
      );
    }
    return _downloadBytes(filePath, serial: serial);
  }

  /// The photo at [filePath] from the Quark, exactly as [downloadFileBytes]
  /// gives it but never from or into the device's cache: for a kept album
  /// (#4222), which files it among its own. A HEIC comes as its
  /// preview, any other photo as its original.
  ///
  /// api: GET /api/v1/files/download
  /// api: GET /api/v1/thumbnails/{filePath}
  static Future<Uint8List?> fetchPhotoBytes(
    String filePath, {
    String? serial,
  }) => heicImageExtensions.contains(fileExtension(filePath))
      ? _storedPreviewBytes(filePath, serial: serial)
      : _downloadBytes(filePath, serial: serial);

  /// The file at [filePath] from the Quark, as [downloadFileBytes] gives it.
  ///
  /// api: GET /api/v1/files/download
  static Future<Uint8List?> _downloadBytes(
    String filePath, {
    String? serial,
  }) async {
    final baseUri = _buildDownloadUri(filePath, serial: serial);
    var uri = baseUri;
    final ext = fileExtension(filePath);
    if (serverConvertedImageExtensions.contains(ext)) {
      // Not just a web concern: Flutter's built-in image decoder (Skia, via
      // Image.memory) can't decode TIFF/BMP/AVIF/JXL/RAW on every platform
      // without a dedicated codec plugin, which this app doesn't bundle.
      // Request the server-side JPEG conversion everywhere, not only on web
      // (#1567, #4201, #4653).
      final params = Map<String, String>.from(uri.queryParameters);
      params['format'] = 'jpeg';
      uri = uri.replace(queryParameters: params);
    }
    var response = await instance.authenticatedGet(uri);
    // A JPEG XL over the server's 24 MP decode cap is refused with 422 (#4653).
    // Fall back to the original file so platforms that decode JPEG XL natively
    // still show it and others report that it cannot be shown here.
    if (response.statusCode == 422 && ext == '.jxl') {
      response = await instance.authenticatedGet(baseUri);
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throwFileApiError(
        response.statusCode,
        response.body,
        'Failed to download file',
      );
    }

    return response.bodyBytes;
  }

  /// The preview of the HEIC at [filePath]: the screen-sized one the Quark
  /// makes (#4202). When the Quark cannot decode the file, this client renders
  /// and uploads one where it can (#4470), and otherwise the answer is its
  /// largest thumbnail, rendered and uploaded first with none stored yet.
  ///
  /// api: GET /api/v1/thumbnails/{filePath}
  static Future<Uint8List> _storedPreviewBytes(
    String filePath, {
    String? serial,
  }) async {
    final previewUri = constructThumbnailUrl(
      filePath,
      serial: serial,
      size: 'preview',
    );
    var preview = await instance.authenticatedGet(previewUri);
    if (preview.statusCode == 404 &&
        await ThumbnailBackfill.instance.fillPreview(
          path: filePath,
          serial: serial,
        )) {
      preview = await instance.authenticatedGet(previewUri);
    }
    if (preview.statusCode >= 200 && preview.statusCode < 300) {
      return preview.bodyBytes;
    }
    final uri = constructThumbnailUrl(filePath, serial: serial, size: 'lg');
    var response = await instance.authenticatedGet(uri);
    if (response.statusCode == 404 &&
        await ThumbnailBackfill.instance.fill(path: filePath, serial: serial)) {
      response = await instance.authenticatedGet(uri);
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw ApiException(response.statusCode, 'Failed to load the preview');
    }
    return response.bodyBytes;
  }

  /// Asks the Quark for the small thumbnail of [filePath], or the [size]
  /// named (`preview` for a HEIC's or video's preview, #4470), and reads what
  /// the answer says about it (#2381): served, missing, or missing with
  /// `clientRender`, meaning a client may render one and PUT it, and with the
  /// `reason` the Quark could not (#3559).
  ///
  /// api: GET /api/v1/thumbnails/{filePath}
  static Future<ThumbnailProbe> probeThumbnail(
    String filePath, {
    String? serial,
    String size = 'sm',
  }) async {
    final uri = constructThumbnailUrl(filePath, serial: serial, size: size);
    final response = await instance.authenticatedGet(uri);
    if (response.statusCode >= 200 && response.statusCode < 300) {
      return const ThumbnailProbe(served: true);
    }
    if (response.statusCode != 404) {
      throw ApiException(response.statusCode, 'Failed to check the thumbnail');
    }
    final Object? body;
    try {
      body = jsonDecode(response.body);
    } on FormatException {
      return const ThumbnailProbe(served: false);
    }
    if (body is! Map<String, dynamic> || body['clientRender'] != true) {
      return const ThumbnailProbe(served: false);
    }
    return ThumbnailProbe(
      served: false,
      clientRender: true,
      modTime: body['modTime'] as String? ?? '',
      reason: body['reason'] as String? ?? '',
    );
  }

  /// The original bytes of [filePath], never converted. For files a client
  /// renders a thumbnail from itself: a HEIC is a few MB.
  ///
  /// api: GET /api/v1/files/download
  static Future<Uint8List> downloadOriginalBytes(
    String filePath, {
    String? serial,
  }) async {
    final response = await instance.authenticatedGet(
      _buildDownloadUri(filePath, serial: serial),
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throwFileApiError(
        response.statusCode,
        response.body,
        'Failed to download file',
      );
    }
    return response.bodyBytes;
  }

  /// api: GET /api/v1/photos/metadata
  static Future<PhotoMetadata> getPhotoMetadata(
    String relPath, {
    String? serial,
  }) async {
    final params = <String, String>{'relPath': relPath};
    final serialValue = serial?.trim() ?? '';
    if (serialValue.isNotEmpty) params['serial'] = serialValue;
    final uri = apiBaseUri
        .resolve('$apiBasePath/photos/metadata')
        .replace(queryParameters: params);
    final response = await instance.authenticatedGet(uri);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw ApiException(response.statusCode, 'Failed to load photo metadata');
    }
    return PhotoMetadata.fromJson(
      jsonDecode(response.body) as Map<String, dynamic>,
    );
  }

  /// Persists [rotationQuarters] (0–3) for a photo on the server.
  /// A value of 0 removes the rotation record entirely.
  ///
  /// api: POST /api/v1/photos/rotate
  static Future<void> rotatePhoto(
    String relPath, {
    String? serial,
    required int rotationQuarters,
  }) async {
    final uri = apiBaseUri.resolve('$apiBasePath/photos/rotate');
    final body = jsonEncode({
      'relPath': relPath,
      'serial': serial?.trim() ?? '',
      'rotationQuarters': rotationQuarters % 4,
    });
    final response = await instance.authenticatedPost(
      uri,
      headers: {'Content-Type': 'application/json'},
      body: body,
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw ApiException(response.statusCode, 'Failed to save rotation');
    }
    // The Quark rewrote the photo, so the copy on this device is stale.
    await PhotoDiskCache.evict(relPath, serial: serial);
  }

  /// Saves [caption] as the caption of the photo at [relPath] (#4176) and
  /// returns it as the Quark stored it, trimmed. A blank caption removes the
  /// typed one, so the caption the file carries shows again. Needs write
  /// access to the photo; the file itself is never changed.
  ///
  /// api: PUT /api/v1/photos/caption
  static Future<String> savePhotoCaption(
    String relPath, {
    String? serial,
    required String caption,
  }) async {
    final uri = apiBaseUri.resolve('$apiBasePath/photos/caption');
    final response = await instance.authenticatedPut(
      uri,
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({
        'relPath': relPath,
        'serial': serial?.trim() ?? '',
        'caption': caption,
      }),
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw ApiException(response.statusCode, 'Failed to save caption');
    }
    final body = jsonDecode(response.body) as Map<String, dynamic>;
    return (body['caption'] as String?) ?? '';
  }

  /// Makes [frame], a JPEG a client rendered of the Live Photo's motion at
  /// [offset], the photo's key photo (#4159), and returns the choice as the
  /// Quark recorded it. The choice of an account that can write the photo is
  /// the one everyone sees; one that can only read it chooses for itself.
  ///
  /// api: PUT /api/v1/photos/key-frame
  static Future<PhotoKeyFrame> savePhotoKeyFrame(
    String relPath, {
    String? serial,
    required Duration offset,
    required Uint8List frame,
  }) async {
    final serialValue = serial?.trim() ?? '';
    final uri = apiBaseUri
        .resolve('$apiBasePath/photos/key-frame')
        .replace(
          queryParameters: {
            'relPath': relPath,
            if (serialValue.isNotEmpty) 'serial': serialValue,
            'offsetMs': '${offset.inMilliseconds}',
          },
        );
    final request = http.MultipartRequest('PUT', uri)
      ..files.add(
        http.MultipartFile.fromBytes('frame', frame, filename: 'frame.jpg'),
      );
    final response = await http.Response.fromStream(
      await instance.authenticatedSend(request),
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw ApiException(response.statusCode, 'Failed to save the key photo');
    }
    // The photo's preview is cut from the key photo, so the one kept here
    // shows the old choice.
    await PhotoDiskCache.evict(relPath, serial: serial);
    return PhotoKeyFrame.fromJson(
      jsonDecode(response.body) as Map<String, dynamic>,
    );
  }

  /// Puts the Live Photo at [relPath] back to the camera's still (#4159): for
  /// everyone when the account can write it, for itself alone otherwise.
  ///
  /// api: DELETE /api/v1/photos/key-frame
  static Future<void> resetPhotoKeyFrame(
    String relPath, {
    String? serial,
  }) async {
    final serialValue = serial?.trim() ?? '';
    final uri = apiBaseUri
        .resolve('$apiBasePath/photos/key-frame')
        .replace(
          queryParameters: {
            'relPath': relPath,
            if (serialValue.isNotEmpty) 'serial': serialValue,
          },
        );
    final response = await instance.authenticatedDelete(uri);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw ApiException(response.statusCode, 'Failed to reset the key photo');
    }
    await PhotoDiskCache.evict(relPath, serial: serial);
  }

  /// Finishes a photo edit (#4163): sends [bytes], the rendered edit, to the
  /// Quark and returns the path of the file that now holds it.
  ///
  /// Without [asCopy] the edit is saved over the photo at [relPath], which
  /// keeps its path, albums and favorite; the Quark keeps the original for
  /// [revertPhotoEdit]. With [asCopy] it is written as a new photo beside the
  /// original, or in [destDir], and the original is not touched.
  ///
  /// The Quark answers 422 to a save over a photo in another format than
  /// [bytes], which a caller answers by offering the copy.
  ///
  /// api: POST /api/v1/photos/edit
  static Future<String> savePhotoEdit(
    String relPath,
    Uint8List bytes, {
    String? serial,
    bool asCopy = false,
    String? destDir,
  }) async {
    final uri = apiBaseUri
        .resolve('$apiBasePath/photos/edit')
        .replace(
          queryParameters: {
            'relPath': relPath,
            'serial': serial?.trim() ?? '',
            'mode': asCopy ? 'copy' : 'replace',
            if (asCopy && destDir != null) 'destDir': destDir,
          },
        );
    final response = await instance.authenticatedPost(
      uri,
      headers: {'Content-Type': 'application/octet-stream'},
      body: bytes,
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throwFileApiError(
        response.statusCode,
        response.body,
        'Failed to save the photo edit',
      );
    }
    // A save over the photo changed its content under the same path.
    if (!asCopy) await PhotoDiskCache.evict(relPath, serial: serial);
    final json = jsonDecode(response.body) as Map<String, dynamic>;
    return json['relPath'] as String;
  }

  /// Asks the Quark for auto-fix's adjustments for the photo at [relPath]
  /// (#4197): levels chosen from its own histogram, every slider 0, the same
  /// every time for the same photo. Nothing is saved.
  ///
  /// api: POST /api/v1/photos/edit/adjust/auto
  static Future<PhotoAdjustments> autoPhotoAdjustments(
    String relPath, {
    String? serial,
  }) async {
    final uri = apiBaseUri.resolve('$apiBasePath/photos/edit/adjust/auto');
    final response = await instance.authenticatedPost(
      uri,
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({'relPath': relPath, 'serial': serial?.trim() ?? ''}),
    );
    if (response.statusCode != 200) {
      throw ApiException(response.statusCode, 'Failed to auto-fix the photo');
    }
    final body = jsonDecode(response.body) as Map<String, dynamic>;
    return PhotoAdjustments.fromJson(
      body['adjustments'] as Map<String, dynamic>? ?? const {},
    );
  }

  /// Draws a small copy of the photo at [relPath] with the [adjustments]
  /// (light and color, #4204; levels and curves, #4536), the JSON of a `PhotoAdjustments`, no larger than
  /// [maxSide] on its long side, and returns it as JPEG bytes. The Quark
  /// draws it with the formula [savePhotoAdjustments] saves with.
  ///
  /// api: POST /api/v1/photos/edit/adjust/preview
  static Future<Uint8List> previewPhotoAdjustments(
    String relPath,
    Map<String, Object> adjustments, {
    String? serial,
    int maxSide = 1280,
  }) async {
    final uri = apiBaseUri.resolve('$apiBasePath/photos/edit/adjust/preview');
    final response = await instance.authenticatedPost(
      uri,
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({
        'relPath': relPath,
        'serial': serial?.trim() ?? '',
        'maxSide': maxSide,
        'adjustments': adjustments,
      }),
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw ApiException(response.statusCode, 'Failed to preview the edit');
    }
    return response.bodyBytes;
  }

  /// Applies the [adjustments] (light and color, #4204; levels and curves,
  /// #4536) to the photo at
  /// [relPath] and finishes the edit the way [savePhotoEdit] does, returning
  /// the path of the file that now holds it. The Quark renders the edit from
  /// the photo itself, at full size.
  ///
  /// The Quark can save over a JPEG or a PNG only; any other format answers
  /// 422, and [asCopy] is the way to keep the edit.
  ///
  /// api: POST /api/v1/photos/edit/adjust
  static Future<String> savePhotoAdjustments(
    String relPath,
    Map<String, Object> adjustments, {
    String? serial,
    bool asCopy = false,
    String? destDir,
  }) async {
    final uri = apiBaseUri.resolve('$apiBasePath/photos/edit/adjust');
    final response = await instance.authenticatedPost(
      uri,
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({
        'relPath': relPath,
        'serial': serial?.trim() ?? '',
        'mode': asCopy ? 'copy' : 'replace',
        if (asCopy && destDir != null) 'destDir': destDir,
        'adjustments': adjustments,
      }),
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throwFileApiError(
        response.statusCode,
        response.body,
        'Failed to save the photo edit',
      );
    }
    // A save over the photo changed its content under the same path.
    if (!asCopy) await PhotoDiskCache.evict(relPath, serial: serial);
    final json = jsonDecode(response.body) as Map<String, dynamic>;
    return json['relPath'] as String;
  }

  /// Blurs regions of the photo at [relPath], or breaks them into blocks
  /// (#4207), and finishes the edit the way [savePhotoEdit] does, returning
  /// the path of the file that now holds it. The Quark renders the edit from the photo
  /// itself, at full size, from [regions]: the JSON of each
  /// `PhotoRetouchRegion`, applied in order.
  ///
  /// The Quark can save over a JPEG or a PNG only; any other format answers
  /// 422, and [asCopy] is the way to keep the edit.
  ///
  /// api: POST /api/v1/photos/edit/retouch
  static Future<String> savePhotoRetouch(
    String relPath,
    List<Map<String, Object?>> regions, {
    String? serial,
    bool asCopy = false,
    String? destDir,
  }) async {
    final uri = apiBaseUri.resolve('$apiBasePath/photos/edit/retouch');
    final response = await instance.authenticatedPost(
      uri,
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({
        'relPath': relPath,
        'serial': serial?.trim() ?? '',
        'mode': asCopy ? 'copy' : 'replace',
        if (asCopy && destDir != null) 'destDir': destDir,
        'retouch': {'regions': regions},
      }),
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throwFileApiError(
        response.statusCode,
        response.body,
        'Failed to save the photo edit',
      );
    }
    // A save over the photo changed its content under the same path.
    if (!asCopy) await PhotoDiskCache.evict(relPath, serial: serial);
    final json = jsonDecode(response.body) as Map<String, dynamic>;
    return json['relPath'] as String;
  }

  /// Draws [marks] on the photo at [relPath] (#4196), the JSON of each
  /// `PhotoMarkupMark` in order, and finishes the edit the way
  /// [savePhotoEdit] does, returning the path of the file that now holds
  /// it. The Quark renders the marks on the photo itself, at full size.
  ///
  /// The Quark can save over a JPEG or a PNG only; any other format answers
  /// 422, and [asCopy] is the way to keep the edit.
  ///
  /// api: POST /api/v1/photos/edit/markup
  static Future<String> savePhotoMarkup(
    String relPath,
    List<Map<String, Object?>> marks, {
    String? serial,
    bool asCopy = false,
  }) async {
    final uri = apiBaseUri.resolve('$apiBasePath/photos/edit/markup');
    final response = await instance.authenticatedPost(
      uri,
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({
        'relPath': relPath,
        'serial': serial?.trim() ?? '',
        'mode': asCopy ? 'copy' : 'replace',
        'markup': {'marks': marks},
      }),
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throwFileApiError(
        response.statusCode,
        response.body,
        'Failed to save the photo edit',
      );
    }
    // A save over the photo changed its content under the same path.
    if (!asCopy) await PhotoDiskCache.evict(relPath, serial: serial);
    final json = jsonDecode(response.body) as Map<String, dynamic>;
    return json['relPath'] as String;
  }

  /// The marks kept on the photo at [relPath] by the last markup saved over
  /// it (#4644), the JSON of each `PhotoMarkupMark` in order, or none when
  /// it carries none: it was never saved over with markup, was changed since
  /// by anything else, or was reverted. They are drawn over the photo's
  /// original, which [downloadPhotoMarkupBase] previews.
  ///
  /// api: GET /api/v1/photos/edit/markup
  static Future<List<Map<String, dynamic>>> loadPhotoMarkup(
    String relPath, {
    String? serial,
  }) async {
    final uri = apiBaseUri
        .resolve('$apiBasePath/photos/edit/markup')
        .replace(
          queryParameters: {
            'relPath': relPath,
            if (serial != null && serial.trim().isNotEmpty)
              'serial': serial.trim(),
          },
        );
    final response = await instance.authenticatedGet(uri);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw ApiException(response.statusCode, 'Failed to load the markup');
    }
    final json = jsonDecode(response.body) as Map<String, dynamic>;
    return [
      for (final mark in json['marks'] as List<dynamic>? ?? const [])
        mark as Map<String, dynamic>,
    ];
  }

  /// A preview of what the markup editor draws over for the photo at
  /// [relPath], as JPEG bytes no larger than [maxSide] on its long side: the
  /// photo's original when it carries kept marks, so they can be changed
  /// without the old ones showing through, and the photo itself otherwise.
  ///
  /// api: GET /api/v1/photos/edit/markup/base
  static Future<Uint8List> downloadPhotoMarkupBase(
    String relPath, {
    String? serial,
    int maxSide = 1280,
  }) async {
    final uri = apiBaseUri
        .resolve('$apiBasePath/photos/edit/markup/base')
        .replace(
          queryParameters: {
            'relPath': relPath,
            if (serial != null && serial.trim().isNotEmpty)
              'serial': serial.trim(),
            'maxSide': '$maxSide',
          },
        );
    final response = await instance.authenticatedGet(uri);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw ApiException(response.statusCode, 'Failed to load the photo');
    }
    return response.bodyBytes;
  }

  /// Draws a small copy of the photo at [relPath] with its perspective and
  /// lens corrected by [geometry] (#4206), the JSON of a `PhotoGeometry`, no
  /// larger than [maxSide] on its long side, and returns it as JPEG bytes.
  /// The Quark draws it with the mapping [savePhotoGeometry] saves with.
  ///
  /// api: POST /api/v1/photos/edit/geometry/preview
  static Future<Uint8List> previewPhotoGeometry(
    String relPath,
    Map<String, Object?> geometry, {
    String? serial,
    int maxSide = 1280,
  }) async {
    final uri = apiBaseUri.resolve('$apiBasePath/photos/edit/geometry/preview');
    final response = await instance.authenticatedPost(
      uri,
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({
        'relPath': relPath,
        'serial': serial?.trim() ?? '',
        'maxSide': maxSide,
        'geometry': geometry,
      }),
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw ApiException(response.statusCode, 'Failed to preview the edit');
    }
    return response.bodyBytes;
  }

  /// Corrects the photo at [relPath]'s perspective and lens (#4206) and
  /// finishes the edit the way [savePhotoEdit] does, returning the path of
  /// the file that now holds it. The Quark renders the correction from the
  /// photo itself, at full size, from [geometry]: the JSON of a
  /// `PhotoGeometry`.
  ///
  /// The Quark can save over a JPEG or a PNG only; any other format answers
  /// 422, and [asCopy] is the way to keep the edit.
  ///
  /// api: POST /api/v1/photos/edit/geometry
  static Future<String> savePhotoGeometry(
    String relPath,
    Map<String, Object?> geometry, {
    String? serial,
    bool asCopy = false,
    String? destDir,
  }) async {
    final uri = apiBaseUri.resolve('$apiBasePath/photos/edit/geometry');
    final response = await instance.authenticatedPost(
      uri,
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({
        'relPath': relPath,
        'serial': serial?.trim() ?? '',
        'mode': asCopy ? 'copy' : 'replace',
        if (asCopy && destDir != null) 'destDir': destDir,
        'geometry': geometry,
      }),
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw ApiException(response.statusCode, 'Failed to save the photo edit');
    }
    // A save over the photo changed its content under the same path.
    if (!asCopy) await PhotoDiskCache.evict(relPath, serial: serial);
    final json = jsonDecode(response.body) as Map<String, dynamic>;
    return json['relPath'] as String;
  }

  /// Puts the photo at [relPath] back to its original, the file it held
  /// before the first edit saved over it (#4163).
  ///
  /// api: POST /api/v1/photos/edit/revert
  static Future<void> revertPhotoEdit(String relPath, {String? serial}) async {
    final uri = apiBaseUri.resolve('$apiBasePath/photos/edit/revert');
    final response = await instance.authenticatedPost(
      uri,
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({'relPath': relPath, 'serial': serial?.trim() ?? ''}),
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw ApiException(response.statusCode, 'Failed to revert the photo');
    }
    await PhotoDiskCache.evict(relPath, serial: serial);
  }

  /// Exports [photos] as new files made the way [settings] says (#4209):
  /// beside each photo, or in [folder] on [folderSerial]. The photos are not
  /// touched. One photo is exported before this returns, and the answer names
  /// the new file; several run as one job on the Quark, and the answer names
  /// the job, whose progress the Jobs list shows.
  ///
  /// api: POST /api/v1/photos/export
  static Future<PhotoExportOutcome> exportPhotos(
    List<({String serial, String relPath})> photos,
    PhotoExportSettings settings, {
    String? folder,
    String folderSerial = '',
  }) async {
    final uri = apiBaseUri.resolve('$apiBasePath/photos/export');
    final response = await instance.authenticatedPost(
      uri,
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({
        'photos': [
          for (final photo in photos)
            {'serial': photo.serial, 'relPath': photo.relPath},
        ],
        'options': _photoExportOptions(settings),
        if (folder != null)
          'folder': {'serial': folderSerial, 'relPath': folder},
      }),
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw ApiException(response.statusCode, 'Failed to export photos');
    }
    final json = jsonDecode(response.body) as Map<String, dynamic>;
    return (
      relPath: json['relPath'] as String?,
      jobId: (json['jobId'] as num?)?.toInt(),
    );
  }

  /// Saves the photo at [relPath], made the way [settings] says, to this
  /// device as `<name> (export).<ext>` (#4209). Nothing is written on the
  /// Quark. Returns where it was saved, or null when the save was canceled.
  ///
  /// api: GET /api/v1/photos/export
  static Future<String?> savePhotoExport(
    String relPath,
    PhotoExportSettings settings, {
    String? serial,
  }) async {
    final uri = apiBaseUri
        .resolve('$apiBasePath/photos/export')
        .replace(
          queryParameters: {
            'relPath': relPath,
            'serial': serial?.trim() ?? '',
            for (final MapEntry(:key, :value) in _photoExportOptions(
              settings,
            ).entries)
              key: '$value',
          },
        );
    final base = relPath.split('/').last;
    final dot = base.lastIndexOf('.');
    final fileName =
        '${dot > 0 ? base.substring(0, dot) : base} (export).'
        '${settings.format == PhotoExportFormat.png ? 'png' : 'jpg'}';
    if (kIsWeb) {
      // A download-token link only reaches the download routes, so the
      // export comes through here, the size it was asked to be.
      final response = await instance.authenticatedGet(uri);
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw ApiException(response.statusCode, 'Failed to export $relPath');
      }
      return web_download.saveBytesForDownload(response.bodyBytes, fileName);
    }
    return _saveThroughDialog(uri, fileName: fileName, fallbackPath: relPath);
  }

  /// The export options [settings] names, as the export API takes them.
  static Map<String, Object> _photoExportOptions(
    PhotoExportSettings settings,
  ) => {
    'format': settings.format.wire,
    'longEdge': settings.longEdge,
    if (settings.format.isLossy) 'quality': settings.quality,
    'metadata': settings.metadata.wire,
  };

  /// Duplicates a photo on the server. Returns the relative path of the new
  /// file (e.g. "photos/IMG_001_copy.jpg").
  ///
  /// api: POST /api/v1/photos/copy
  static Future<String> copyPhoto(String relPath, {String? serial}) async {
    final uri = apiBaseUri.resolve('$apiBasePath/photos/copy');
    final body = jsonEncode({
      'relPath': relPath,
      'serial': serial?.trim() ?? '',
    });
    final response = await instance.authenticatedPost(
      uri,
      headers: {'Content-Type': 'application/json'},
      body: body,
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw ApiException(response.statusCode, 'Failed to copy photo');
    }
    final data = jsonDecode(response.body) as Map<String, dynamic>;
    return data['relPath'] as String;
  }

  /// Copies the short clip paired with the photo at [relPath] into [destDir],
  /// a folder on the same drive, and returns the copy's relative path. A
  /// motion photo's embedded video is written out as `<name>.mp4`. The photo
  /// and its clip are left as they are.
  ///
  /// api: POST /api/v1/photos/export-clip
  static Future<String> exportPhotoClip(
    String relPath, {
    required String destDir,
    String? serial,
  }) async {
    final uri = apiBaseUri.resolve('$apiBasePath/photos/export-clip');
    final response = await instance.authenticatedPost(
      uri,
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({
        'relPath': relPath,
        'serial': serial?.trim() ?? '',
        'destDir': destDir,
      }),
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw ApiException(response.statusCode, 'Failed to export clip');
    }
    final data = jsonDecode(response.body) as Map<String, dynamic>;
    return data['relPath'] as String;
  }

  /// Asks the Quark for a token that authenticates one download of the file
  /// [downloadQuery] names, so the browser can fetch it with a plain link.
  ///
  /// api: POST /api/v1/files/download-token
  static Future<String> _createDownloadToken(
    Map<String, String> downloadQuery,
  ) async {
    final uri = apiBaseUri
        .resolve('$apiBasePath/files/download-token')
        .replace(queryParameters: downloadQuery);
    final response = await instance.authenticatedPost(uri);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw ApiException(response.statusCode, 'Failed to issue download token');
    }
    final decoded = jsonDecode(response.body);
    final token = decoded is Map<String, dynamic> ? decoded['token'] : null;
    if (token is! String || token.isEmpty) {
      throw Exception('Download token response had no token');
    }
    return token;
  }

  /// api: none
  static Uri _buildArchiveFileUri(
    String archivePath,
    String entryPath, {
    String? serial,
    bool convertImages = false,
  }) {
    final querySegments = <String>[
      'filePath=${Uri.encodeQueryComponent(archivePath)}',
      'entryPath=${Uri.encodeQueryComponent(entryPath)}',
    ];
    final serialValue = serial?.trim() ?? '';
    if (serialValue.isNotEmpty) {
      querySegments.add('serial=${Uri.encodeQueryComponent(serialValue)}');
    }
    if (convertImages &&
        serverConvertedImageExtensions.contains(fileExtension(entryPath))) {
      querySegments.add('format=jpeg');
    }
    final endpointUri = apiBaseUri.resolve(
      '$apiBasePath/files/download-archive-file',
    );
    return endpointUri.replace(query: querySegments.join('&'));
  }

  /// The download endpoint's URL for [filePath], with no credential in it:
  /// for a reader that sends [authHeaders] itself, as the PDF viewer does.
  ///
  /// Always a full address: with the web build's host, `/`, it is resolved
  /// against [page] (the page's own address, [Uri.base] by default). The PDF
  /// engine fetches from a `blob:` worker, which cannot resolve a relative
  /// one (#5277).
  static Uri downloadUrl(String filePath, {String? serial, Uri? page}) {
    final uri = _buildDownloadUri(filePath, serial: serial);
    return uri.hasAuthority ? uri : (page ?? Uri.base).resolveUri(uri);
  }

  /// [endpoint] with the file and device query every per-file GET takes,
  /// and [query] after them.
  static Uri _buildDownloadUri(
    String filePath, {
    String? serial,
    String endpoint = '$apiBasePath/files/download',
    Map<String, String> query = const {},
  }) {
    final querySegments = <String>[
      'filePath=${Uri.encodeQueryComponent(filePath)}',
    ];

    final serialValue = serial?.trim() ?? '';
    if (serialValue.isNotEmpty) {
      querySegments.add('serial=${Uri.encodeQueryComponent(serialValue)}');
    }
    for (final MapEntry(:key, :value) in query.entries) {
      querySegments.add('$key=${Uri.encodeQueryComponent(value)}');
    }

    final endpointUri = apiBaseUri.resolve(endpoint);
    return endpointUri.replace(query: querySegments.join('&'));
  }

  static String _resolveDownloadFileName(
    String? contentDisposition, {
    String? preferredName,
    required String fallbackPath,
  }) {
    final explicitName = preferredName?.trim() ?? '';
    if (explicitName.isNotEmpty) {
      return explicitName;
    }

    final extractedName = _extractFileNameFromContentDisposition(
      contentDisposition,
    );
    if (extractedName != null && extractedName.isNotEmpty) {
      return extractedName;
    }

    final normalized = fallbackPath.trim();
    if (normalized.isEmpty) {
      return 'download';
    }

    final withoutTrailing = normalized.endsWith('/')
        ? normalized.substring(0, normalized.length - 1)
        : normalized;
    if (withoutTrailing.isEmpty) {
      return 'download';
    }

    final lastSlash = withoutTrailing.lastIndexOf('/');
    if (lastSlash < 0 || lastSlash == withoutTrailing.length - 1) {
      return withoutTrailing;
    }
    return withoutTrailing.substring(lastSlash + 1);
  }

  static String? _extractFileNameFromContentDisposition(String? headerValue) {
    if (headerValue == null || headerValue.trim().isEmpty) {
      return null;
    }

    final utf8Match = RegExp(
      r"filename\*=UTF-8''([^;]+)",
      caseSensitive: false,
    ).firstMatch(headerValue);
    if (utf8Match != null) {
      return Uri.decodeFull(utf8Match.group(1) ?? '').replaceAll('"', '');
    }

    final basicMatch = RegExp(
      r'filename="?([^";]+)"?',
      caseSensitive: false,
    ).firstMatch(headerValue);
    if (basicMatch != null) {
      return basicMatch.group(1)?.trim();
    }

    return null;
  }

  static String _joinPaths(String basePath, String appendPath) {
    final normalizedBase = basePath.endsWith('/')
        ? basePath.substring(0, basePath.length - 1)
        : basePath;
    final normalizedAppend = appendPath.trim();

    if (normalizedAppend.isEmpty) {
      return normalizedBase;
    }

    final strippedAppend = normalizedAppend.startsWith('/')
        ? normalizedAppend.substring(1)
        : normalizedAppend;
    return '$normalizedBase/$strippedAppend';
  }

  /// api: GET /api/v1/version
  static Future<Map<String, dynamic>> getInstalledVersion() async {
    final endpointUri = apiBaseUri.resolve('$apiBasePath/version');
    final response = await instance.authenticatedGet(endpointUri);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw ApiException(
        response.statusCode,
        'Failed to get installed version',
      );
    }
    final decoded = jsonDecode(response.body);
    if (decoded is! Map) {
      throw Exception('Unexpected version response format');
    }
    return Map<String, dynamic>.from(decoded);
  }

  /// Queues a trim of [relPath] to the range [startMs, endMs] into a new file
  /// beside it, and returns the job's id. The job's progress, and once it
  /// completes the clip and where it really starts, arrive as for any job.
  /// An audio-only file, such as a voice memo, is cut the same way (#4930).
  ///
  /// api: POST /api/v1/videos/trim
  static Future<int> trimVideo(
    String relPath, {
    String? serial,
    required int startMs,
    required int endMs,
  }) async {
    final uri = apiBaseUri.resolve('$apiBasePath/videos/trim');
    final body = jsonEncode({
      'relPath': relPath,
      'serial': serial?.trim() ?? '',
      'startMs': startMs,
      'endMs': endMs,
    });
    final response = await instance.authenticatedPost(
      uri,
      headers: {'Content-Type': 'application/json'},
      body: body,
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throwVideoApiError(
        response.statusCode,
        response.body,
        'Failed to trim video',
      );
    }
    final data = jsonDecode(response.body) as Map<String, dynamic>;
    return (data['jobId'] as num).toInt();
  }

  /// Queues a conversion of [relPath] into [format], one of the formats
  /// [listTranscodeFormats] lists for it, and returns the job's id, which
  /// `JobsService` can look up. The streams are copied, never re-encoded.
  ///
  /// api: POST /api/v1/videos/transcode
  static Future<int> transcodeVideo(
    String relPath, {
    String? serial,
    required String format,
  }) async {
    final uri = apiBaseUri.resolve('$apiBasePath/videos/transcode');
    final body = jsonEncode({
      'relPath': relPath,
      'serial': serial?.trim() ?? '',
      'format': format,
      // The one quality there is. A Quark from before conversions became
      // stream copies only (#2380) still requires the field.
      'quality': 'original',
    });
    final response = await instance.authenticatedPost(
      uri,
      headers: {'Content-Type': 'application/json'},
      body: body,
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throwVideoApiError(
        response.statusCode,
        response.body,
        'Failed to start transcode',
      );
    }
    final data = jsonDecode(response.body) as Map<String, dynamic>;
    return (data['jobId'] as num).toInt();
  }

  /// The formats the video at [relPath] can be converted to, in the order to
  /// offer them: those whose container holds its codecs, leaving out its own,
  /// along with any detected tracks, subtitles, chapters, rotation, or
  /// metadata that converting into each format would drop.
  ///
  /// api: GET /api/v1/videos/transcode/formats
  static Future<List<TranscodeFormat>> listTranscodeFormats(
    String relPath, {
    String? serial,
  }) async {
    final uri = apiBaseUri
        .resolve('$apiBasePath/videos/transcode/formats')
        .replace(
          queryParameters: {'relPath': relPath, 'serial': serial?.trim() ?? ''},
        );
    final response = await instance.authenticatedGet(uri);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throwVideoApiError(
        response.statusCode,
        response.body,
        'Failed to list transcode formats',
      );
    }
    return TranscodeFormat.listFromJson(
      jsonDecode(response.body) as Map<String, dynamic>,
    );
  }

  /// Reads the saved edit state and playback instructions of [relPath] (#4210).
  ///
  /// api: GET /api/v1/videos/edit
  static Future<VideoEditState> getVideoEdit(
    String relPath, {
    String? serial,
  }) async {
    final uri = apiBaseUri
        .resolve('$apiBasePath/videos/edit')
        .replace(
          queryParameters: {'relPath': relPath, 'serial': serial?.trim() ?? ''},
        );
    final response = await instance.authenticatedGet(uri);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throwVideoApiError(
        response.statusCode,
        response.body,
        'Failed to load video edits',
      );
    }
    return VideoEditState.fromJson(
      jsonDecode(response.body) as Map<String, dynamic>,
    );
  }

  /// Queues a video edit job (rotate, flip, crop, color) for [relPath] and
  /// returns its job id (#4210).
  ///
  /// api: POST /api/v1/videos/edit
  static Future<int> editVideo(
    String relPath, {
    String? serial,
    required String mode,
    int rotateDelta = 0,
    VideoPlaybackEdits edits = VideoPlaybackEdits.none,
    String? destDir,
  }) async {
    final uri = apiBaseUri.resolve('$apiBasePath/videos/edit');
    final payload = <String, Object?>{
      'relPath': relPath,
      'serial': serial?.trim() ?? '',
      'mode': mode,
      if (destDir != null && destDir.isNotEmpty) 'destDir': destDir,
      if (rotateDelta != 0) 'rotateDelta': rotateDelta,
      if (!edits.isIdentity) 'edits': edits.toJson(),
    };
    final response = await instance.authenticatedPost(
      uri,
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode(payload),
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throwVideoApiError(
        response.statusCode,
        response.body,
        'Failed to save video edits',
      );
    }
    final data = jsonDecode(response.body) as Map<String, dynamic>;
    return (data['jobId'] as num).toInt();
  }

  /// Reverts [relPath] to its untouched original and clears saved playback
  /// instructions, returning whether the video file bytes were restored (#4210).
  ///
  /// api: POST /api/v1/videos/edit/revert
  static Future<bool> revertVideoEdit(String relPath, {String? serial}) async {
    final uri = apiBaseUri.resolve('$apiBasePath/videos/edit/revert');
    final response = await instance.authenticatedPost(
      uri,
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({'relPath': relPath, 'serial': serial?.trim() ?? ''}),
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throwVideoApiError(
        response.statusCode,
        response.body,
        'Failed to revert video edits',
      );
    }
    final data = jsonDecode(response.body) as Map<String, dynamic>;
    return data['revertedFile'] == true;
  }
}
