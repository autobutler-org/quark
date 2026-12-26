import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:quark/models/feed.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/authenticated_service.dart';

/// Thrown by [FeedsService.addFeed] when a discovered site page offers several
/// feeds and the user must choose one of [candidates] (#3714).
class FeedCandidatesException implements Exception {
  /// Builds an exception carrying discovered feed [candidates].
  const FeedCandidatesException(this.candidates);

  /// Discovered candidate feeds offered by the site.
  final List<FeedCandidate> candidates;

  @override
  String toString() =>
      'FeedCandidatesException(${candidates.length} candidates)';
}

/// Client for `/api/v1/feeds*`: subscriptions, entry listing, and cross-device
/// read/starred state synchronization (#3714, #3715, #3719).
class FeedsService with AuthenticatedService {
  FeedsService._();

  /// The singleton instance used for authenticated feed API calls.
  static final FeedsService instance = FeedsService._();

  /// Lists the signed-in account's feed subscriptions with unread counts,
  /// plus the published feeds it sees, hidden ones included (#5175).
  ///
  /// api: GET /api/v1/feeds
  static Future<List<FeedSubscription>> listFeeds() async {
    final response = await instance.authenticatedGet(_uri());
    _check(response, 'list feeds');
    return (jsonDecode(response.body) as List? ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(FeedSubscription.fromJson)
        .toList(growable: false);
  }

  /// Subscribes to a feed URL, or discovers feeds from a site URL when
  /// [discover] is true. Throws [FeedCandidatesException] on 409 when a site
  /// offers multiple feeds. [groupIds] lets an admin publish the feed to
  /// those groups (#5175).
  ///
  /// api: POST /api/v1/feeds
  static Future<FeedSubscription> addFeed({
    required String url,
    String name = '',
    String folder = '',
    bool discover = false,
    List<int> groupIds = const [],
  }) async {
    final response = await instance.authenticatedPost(
      _uri(),
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode({
        'url': url,
        'name': name,
        'folder': folder,
        'discover': discover,
        if (groupIds.isNotEmpty) 'groupIds': groupIds,
      }),
    );
    if (response.statusCode == 409) {
      final decoded = _tryDecodeObject(response.body);
      final rawCandidates = decoded?['candidates'];
      if (rawCandidates is List && rawCandidates.isNotEmpty) {
        throw FeedCandidatesException([
          for (final item in rawCandidates.whereType<Map<String, dynamic>>())
            FeedCandidate.fromJson(item),
        ]);
      }
    }
    _check(response, 'add feed');
    return FeedSubscription.fromJson(
      jsonDecode(response.body) as Map<String, dynamic>,
    );
  }

  /// Fetches a single subscription owned by the signed-in account.
  ///
  /// api: GET /api/v1/feeds/{id}
  static Future<FeedSubscription> getFeed(int id) async {
    final response = await instance.authenticatedGet(_uri('/$id'));
    _check(response, 'load feed $id');
    return FeedSubscription.fromJson(
      jsonDecode(response.body) as Map<String, dynamic>,
    );
  }

  /// Renames subscription [id], moves it to [folder], sets [notifyMode], or
  /// sets the groups it is published to with [groupIds] (admin only, #5175):
  /// a list publishes the caller's own feed or regroups a published one, and
  /// an empty list unpublishes it back to its publisher.
  ///
  /// api: PATCH /api/v1/feeds/{id}
  static Future<FeedSubscription> updateFeed(
    int id, {
    String? name,
    String? folder,
    FeedNotifyMode? notifyMode,
    List<int>? groupIds,
  }) async {
    final response = await instance.authenticatedPatch(
      _uri('/$id'),
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode({
        'name': ?name,
        'folder': ?folder,
        if (notifyMode != null) 'notifyMode': notifyMode.apiValue,
        'groupIds': ?groupIds,
      }),
    );
    _check(response, 'update feed $id');
    return FeedSubscription.fromJson(
      jsonDecode(response.body) as Map<String, dynamic>,
    );
  }

  /// Unsubscribes from feed [id] and deletes its stored entries. On a
  /// published feed an admin removes it for everyone who sees it (#5175).
  ///
  /// api: DELETE /api/v1/feeds/{id}
  static Future<void> deleteFeed(int id) async {
    final response = await instance.authenticatedDelete(_uri('/$id'));
    _check(response, 'delete feed $id');
  }

  /// Hides published feed [id] from the signed-in account only (#5175).
  ///
  /// api: PUT /api/v1/feeds/{id}/hidden
  static Future<void> hideFeed(int id) async {
    final response = await instance.authenticatedPut(_uri('/$id/hidden'));
    _check(response, 'hide feed $id');
  }

  /// Shows hidden published feed [id] again (#5175).
  ///
  /// api: DELETE /api/v1/feeds/{id}/hidden
  static Future<void> showFeed(int id) async {
    final response = await instance.authenticatedDelete(_uri('/$id/hidden'));
    _check(response, 'show feed $id');
  }

  /// Polls all subscriptions owned by the signed-in account immediately.
  ///
  /// api: POST /api/v1/feeds/sync
  static Future<FeedSyncRunSummary> syncAllFeeds() async {
    final response = await instance.authenticatedPost(_uri('/sync'));
    _check(response, 'sync feeds');
    return FeedSyncRunSummary.fromJson(
      jsonDecode(response.body) as Map<String, dynamic>,
    );
  }

  /// Polls subscription [id] immediately.
  ///
  /// api: POST /api/v1/feeds/{id}/sync
  static Future<FeedSyncSummary> syncFeed(int id) async {
    final response = await instance.authenticatedPost(_uri('/$id/sync'));
    _check(response, 'sync feed $id');
    return FeedSyncSummary.fromJson(
      jsonDecode(response.body) as Map<String, dynamic>,
    );
  }

  /// Lists entries from the caller's subscriptions newest-first.
  ///
  /// api: GET /api/v1/feeds/entries
  static Future<FeedEntryListResult> listEntries({
    int? feedId,
    String? folder,
    bool unreadOnly = false,
    bool starredOnly = false,
    int? limit,
    int? offset,
  }) async {
    final query = <String, String>{
      if (feedId != null) 'feedId': '$feedId',
      'folder': ?folder,
      if (unreadOnly) 'unreadOnly': 'true',
      if (starredOnly) 'starredOnly': 'true',
      if (limit != null) 'limit': '$limit',
      if (offset != null) 'offset': '$offset',
    };
    final base = _uri('/entries');
    final uri = query.isEmpty ? base : base.replace(queryParameters: query);
    final response = await instance.authenticatedGet(uri);
    _check(response, 'list feed entries');
    return FeedEntryListResult.fromJson(
      jsonDecode(response.body) as Map<String, dynamic>,
    );
  }

  /// Fetches a single entry with its read/starred state and proxy image keys.
  ///
  /// api: GET /api/v1/feeds/entries/{id}
  static Future<FeedEntry> getEntry(int id) async {
    final response = await instance.authenticatedGet(_uri('/entries/$id'));
    _check(response, 'load feed entry $id');
    return FeedEntry.fromJson(
      jsonDecode(response.body) as Map<String, dynamic>,
    );
  }

  /// Returns the Quark image proxy URL for [imageKey] in entry [entryId].
  ///
  /// Clients must never load third-party `<img src>` URLs directly; all article
  /// images pass through this authenticated Quark proxy endpoint.
  ///
  /// api: GET /api/v1/feeds/entries/{id}/images/{key}
  static Uri entryImageUrl(int entryId, String imageKey) =>
      _uri('/entries/$entryId/images/${Uri.encodeComponent(imageKey)}');

  /// Fetches the bytes of proxied image [imageKey] for entry [entryId] with
  /// the caller's authentication headers.
  ///
  /// api: GET /api/v1/feeds/entries/{id}/images/{key}
  static Future<Uint8List> fetchEntryImage(int entryId, String imageKey) async {
    final response = await instance.authenticatedGet(
      entryImageUrl(entryId, imageKey),
    );
    _check(response, 'load feed image');
    return response.bodyBytes;
  }

  /// Explicitly updates [read] and/or [starred] state for entry [id].
  ///
  /// api: PATCH /api/v1/feeds/entries/{id}/state
  static Future<FeedEntryState> updateEntryState(
    int id, {
    bool? read,
    bool? starred,
  }) async {
    final response = await instance.authenticatedPatch(
      _uri('/entries/$id/state'),
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode({'read': ?read, 'starred': ?starred}),
    );
    _check(response, 'update feed entry state $id');
    return FeedEntryState.fromJson(
      jsonDecode(response.body) as Map<String, dynamic>,
    );
  }

  /// Reconciles queued offline entry state operations under the #3719 conflict
  /// rule (read wins over unread; starred wins over unstarred).
  ///
  /// api: POST /api/v1/feeds/entries/state/reconcile
  static Future<FeedReconcileResult> reconcileEntryStates(
    List<FeedStateOp> items,
  ) async {
    final response = await instance.authenticatedPost(
      _uri('/entries/state/reconcile'),
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode({
        'items': [for (final item in items) item.toJson()],
      }),
    );
    _check(response, 'reconcile feed entry states');
    return FeedReconcileResult.fromJson(
      jsonDecode(response.body) as Map<String, dynamic>,
    );
  }

  /// Marks matching unread entries read in a single server operation and
  /// returns how many entries were marked.
  ///
  /// api: POST /api/v1/feeds/mark-read
  static Future<int> markAllRead({
    int? feedId,
    String? folder,
    DateTime? before,
  }) async {
    final response = await instance.authenticatedPost(
      _uri('/mark-read'),
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode({
        'feedId': ?feedId,
        'folder': ?folder,
        if (before != null) 'before': before.toUtc().toIso8601String(),
      }),
    );
    _check(response, 'mark feed entries read');
    final decoded = jsonDecode(response.body) as Map<String, dynamic>;
    return (decoded['markedCount'] as num?)?.toInt() ?? 0;
  }

  /// Dismisses active feed entry notifications, optionally scoped to [feedId]
  /// (#3717).
  ///
  /// api: POST /api/v1/feeds/notifications/dismiss
  static Future<int> dismissNotifications({int? feedId}) async {
    final response = await instance.authenticatedPost(
      _uri('/notifications/dismiss'),
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode({'feedId': ?feedId}),
    );
    _check(response, 'dismiss feed notifications');
    final decoded = jsonDecode(response.body) as Map<String, dynamic>;
    return (decoded['dismissedCount'] as num?)?.toInt() ?? 0;
  }

  /// Exports all subscriptions owned by the signed-in account as an OPML 2.0
  /// XML document (#3718).
  ///
  /// api: GET /api/v1/feeds/opml
  static Future<Uint8List> exportOpml() async {
    final response = await instance.authenticatedGet(_uri('/opml'));
    _check(response, 'export subscriptions');
    return response.bodyBytes;
  }

  /// Previews an OPML subscription import without mutating the database (#3718).
  ///
  /// api: POST /api/v1/feeds/opml/preview
  static Future<OpmlPreviewResult> previewOpmlImport(Uint8List bytes) async {
    final response = await instance.authenticatedPost(
      _uri('/opml/preview'),
      headers: const {'Content-Type': 'text/x-opml'},
      body: bytes,
    );
    _check(response, 'preview OPML import');
    return OpmlPreviewResult.fromJson(
      jsonDecode(response.body) as Map<String, dynamic>,
    );
  }

  /// Imports feed subscriptions from an OPML 1.0/2.0 document (#3718).
  ///
  /// api: POST /api/v1/feeds/opml/import
  static Future<OpmlImportResult> importOpml(Uint8List bytes) async {
    final response = await instance.authenticatedPost(
      _uri('/opml/import'),
      headers: const {'Content-Type': 'text/x-opml'},
      body: bytes,
    );
    _check(response, 'import OPML subscriptions');
    return OpmlImportResult.fromJson(
      jsonDecode(response.body) as Map<String, dynamic>,
    );
  }

  /// api: none
  static Uri _uri([String suffix = '']) =>
      apiBaseUri.resolve('$apiBasePath/feeds$suffix');

  static Map<String, dynamic>? _tryDecodeObject(String body) {
    try {
      final decoded = jsonDecode(body);
      return decoded is Map<String, dynamic> ? decoded : null;
    } on FormatException {
      return null;
    }
  }

  static void _check(http.Response response, String context) =>
      throwUnlessOk(response, context, clientErrorsOnly: true);
}
