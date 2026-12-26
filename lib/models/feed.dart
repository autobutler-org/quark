import 'package:flutter/foundation.dart';

/// Per-feed notification opt-in mode (#3717).
enum FeedNotifyMode {
  off('off', 'Off'),
  all('all', 'All new articles'),
  digest('digest', 'Digest only');

  const FeedNotifyMode(this.apiValue, this.label);

  /// Wire value sent to and returned by `/api/v1/feeds*`.
  final String apiValue;

  /// Human-readable label shown in feed settings.
  final String label;

  /// Parses an API notification mode string, defaulting unknown values to
  /// [off].
  static FeedNotifyMode fromApi(String? raw) => switch (raw) {
    'all' => FeedNotifyMode.all,
    'digest' => FeedNotifyMode.digest,
    _ => FeedNotifyMode.off,
  };
}

/// A subscribed RSS/Atom/JSON feed returned by `/api/v1/feeds` (#3714, #3719).
class FeedSubscription {
  /// Builds a subscription model.
  const FeedSubscription({
    required this.id,
    required this.url,
    this.title = '',
    this.name = '',
    this.siteLink = '',
    this.icon = '',
    this.folder = '',
    this.etag = '',
    this.lastModified = '',
    this.lastFetchedAt,
    this.nextFetchAt,
    this.lastError = '',
    this.consecutiveFailures = 0,
    this.failing = false,
    this.notifyMode = FeedNotifyMode.off,
    this.dedupeAnomaly = false,
    this.unreadCount = 0,
    this.published = false,
    this.groups = const [],
    this.hidden = false,
    this.createdAt,
    this.updatedAt,
  });

  final int id;
  final String url;
  final String title;
  final String name;
  final String siteLink;
  final String icon;
  final String folder;
  final String etag;
  final String lastModified;
  final DateTime? lastFetchedAt;
  final DateTime? nextFetchAt;
  final String lastError;
  final int consecutiveFailures;
  final bool failing;
  final FeedNotifyMode notifyMode;
  final bool dedupeAnomaly;
  final int unreadCount;

  /// Whether an admin published this feed to one or more groups (#5175).
  /// Its [url] is empty unless the caller is an admin.
  final bool published;

  /// The groups a published feed reaches, `everyone` first. Only an admin is
  /// sent them; empty for anyone else and on a personal feed.
  final List<FeedPublishedGroup> groups;

  /// Whether the caller hid this published feed. Always false on a personal
  /// feed.
  final bool hidden;
  final DateTime? createdAt;
  final DateTime? updatedAt;

  /// Label chosen by the account, falling back to publisher title or URL, or
  /// to "Untitled feed" when a published feed's address is withheld.
  String get displayTitle => name.isNotEmpty
      ? name
      : (title.isNotEmpty ? title : (url.isNotEmpty ? url : 'Untitled feed'));

  /// Parses a subscription from the backend JSON shape.
  factory FeedSubscription.fromJson(Map<String, dynamic> json) =>
      FeedSubscription(
        id: (json['id'] as num?)?.toInt() ?? 0,
        url: json['url'] as String? ?? '',
        title: json['title'] as String? ?? '',
        name: json['name'] as String? ?? '',
        siteLink: json['siteLink'] as String? ?? '',
        icon: json['icon'] as String? ?? '',
        folder: json['folder'] as String? ?? '',
        etag: json['etag'] as String? ?? '',
        lastModified: json['lastModified'] as String? ?? '',
        lastFetchedAt: _parseNullableDateTime(json['lastFetchedAt']),
        nextFetchAt: _parseNullableDateTime(json['nextFetchAt']),
        lastError: json['lastError'] as String? ?? '',
        consecutiveFailures:
            (json['consecutiveFailures'] as num?)?.toInt() ?? 0,
        failing: json['failing'] as bool? ?? false,
        notifyMode: FeedNotifyMode.fromApi(json['notifyMode'] as String?),
        dedupeAnomaly: json['dedupeAnomaly'] as bool? ?? false,
        unreadCount: (json['unreadCount'] as num?)?.toInt() ?? 0,
        published: json['published'] as bool? ?? false,
        groups: (json['groups'] as List? ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(FeedPublishedGroup.fromJson)
            .toList(growable: false),
        hidden: json['hidden'] as bool? ?? false,
        createdAt: _parseNullableDateTime(json['createdAt']),
        updatedAt: _parseNullableDateTime(json['updatedAt']),
      );

  /// Serializes this subscription to JSON.
  Map<String, dynamic> toJson() => {
    'id': id,
    'url': url,
    'title': title,
    'name': name,
    'siteLink': siteLink,
    'icon': icon,
    'folder': folder,
    'etag': etag,
    'lastModified': lastModified,
    'lastFetchedAt': lastFetchedAt?.toUtc().toIso8601String(),
    'nextFetchAt': nextFetchAt?.toUtc().toIso8601String(),
    'lastError': lastError,
    'consecutiveFailures': consecutiveFailures,
    'failing': failing,
    'notifyMode': notifyMode.apiValue,
    'dedupeAnomaly': dedupeAnomaly,
    'unreadCount': unreadCount,
    'published': published,
    'groups': [for (final g in groups) g.toJson()],
    'hidden': hidden,
    if (createdAt != null) 'createdAt': createdAt!.toUtc().toIso8601String(),
    if (updatedAt != null) 'updatedAt': updatedAt!.toUtc().toIso8601String(),
  };

  /// Returns a copy with updated fields.
  FeedSubscription copyWith({
    String? name,
    String? folder,
    FeedNotifyMode? notifyMode,
    bool? dedupeAnomaly,
    int? unreadCount,
    bool? published,
    List<FeedPublishedGroup>? groups,
    bool? hidden,
  }) => FeedSubscription(
    id: id,
    url: url,
    title: title,
    name: name ?? this.name,
    siteLink: siteLink,
    icon: icon,
    folder: folder ?? this.folder,
    etag: etag,
    lastModified: lastModified,
    lastFetchedAt: lastFetchedAt,
    nextFetchAt: nextFetchAt,
    lastError: lastError,
    consecutiveFailures: consecutiveFailures,
    failing: failing,
    notifyMode: notifyMode ?? this.notifyMode,
    dedupeAnomaly: dedupeAnomaly ?? this.dedupeAnomaly,
    unreadCount: unreadCount ?? this.unreadCount,
    published: published ?? this.published,
    groups: groups ?? this.groups,
    hidden: hidden ?? this.hidden,
    createdAt: createdAt,
    updatedAt: updatedAt,
  );
}

/// A group a published feed reaches, as an admin is sent it (#5175).
class FeedPublishedGroup {
  /// Creates a group reference.
  const FeedPublishedGroup({required this.id, required this.name});

  /// The group's id.
  final int id;

  /// The group's name; `everyone` is the built-in group of every account.
  final String name;

  /// Parses one entry of a feed's `groups`.
  factory FeedPublishedGroup.fromJson(Map<String, dynamic> json) =>
      FeedPublishedGroup(
        id: (json['id'] as num?)?.toInt() ?? 0,
        name: json['name'] as String? ?? '',
      );

  /// Serializes for the offline cache.
  Map<String, dynamic> toJson() => {'id': id, 'name': name};
}

/// A feed link discovered on a site page when subscribing with `discover: true`.
class FeedCandidate {
  /// Builds a candidate feed link.
  const FeedCandidate({required this.url, this.title = '', this.type = ''});

  final String url;
  final String title;
  final String type;

  /// Parses a candidate from JSON.
  factory FeedCandidate.fromJson(Map<String, dynamic> json) => FeedCandidate(
    url: json['url'] as String? ?? '',
    title: json['title'] as String? ?? '',
    type: json['type'] as String? ?? '',
  );

  /// Serializes this candidate to JSON.
  Map<String, dynamic> toJson() => {'url': url, 'title': title, 'type': type};
}

/// Sync result for a single feed subscription.
class FeedSyncSummary {
  /// Builds a single-feed sync summary.
  const FeedSyncSummary({
    required this.feedId,
    this.newEntries = 0,
    this.firstSync = false,
    this.notModified = false,
    this.failed = false,
    this.failing = false,
    this.dedupeAnomaly = false,
  });

  final int feedId;
  final int newEntries;
  final bool firstSync;
  final bool notModified;
  final bool failed;
  final bool failing;
  final bool dedupeAnomaly;

  /// Parses a single-feed sync summary from JSON.
  factory FeedSyncSummary.fromJson(Map<String, dynamic> json) =>
      FeedSyncSummary(
        feedId: (json['feedId'] as num?)?.toInt() ?? 0,
        newEntries: (json['newEntries'] as num?)?.toInt() ?? 0,
        firstSync: json['firstSync'] as bool? ?? false,
        notModified: json['notModified'] as bool? ?? false,
        failed: json['failed'] as bool? ?? false,
        failing: json['failing'] as bool? ?? false,
        dedupeAnomaly: json['dedupeAnomaly'] as bool? ?? false,
      );
}

/// Sync summary across all subscriptions owned by the caller.
class FeedSyncRunSummary {
  /// Builds a sync run summary.
  const FeedSyncRunSummary({
    required this.startedAt,
    required this.finishedAt,
    this.feedsPolled = 0,
    this.notModified = 0,
    this.newEntries = 0,
    this.failures = 0,
    this.feeds = const [],
  });

  final DateTime startedAt;
  final DateTime finishedAt;
  final int feedsPolled;
  final int notModified;
  final int newEntries;
  final int failures;
  final List<FeedSyncSummary> feeds;

  /// Parses a sync run summary from JSON.
  factory FeedSyncRunSummary.fromJson(Map<String, dynamic> json) =>
      FeedSyncRunSummary(
        startedAt: _parseRequiredDateTime(json['startedAt']),
        finishedAt: _parseRequiredDateTime(json['finishedAt']),
        feedsPolled: (json['feedsPolled'] as num?)?.toInt() ?? 0,
        notModified: (json['notModified'] as num?)?.toInt() ?? 0,
        newEntries: (json['newEntries'] as num?)?.toInt() ?? 0,
        failures: (json['failures'] as num?)?.toInt() ?? 0,
        feeds: (json['feeds'] as List? ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(FeedSyncSummary.fromJson)
            .toList(growable: false),
      );
}

/// Rewritten proxy image reference stored for a [FeedEntry].
@immutable
class FeedEntryImage {
  /// Builds an entry image reference.
  const FeedEntryImage({required this.imageKey});

  final String imageKey;

  /// Parses an entry image reference from JSON.
  factory FeedEntryImage.fromJson(Map<String, dynamic> json) =>
      FeedEntryImage(imageKey: json['imageKey'] as String? ?? '');

  /// Serializes this image reference to JSON.
  Map<String, dynamic> toJson() => {'imageKey': imageKey};

  @override
  bool operator ==(Object other) =>
      other is FeedEntryImage && other.imageKey == imageKey;

  @override
  int get hashCode => imageKey.hashCode;
}

/// A stored feed article entry paired with the account's read/starred state.
@immutable
class FeedEntry {
  /// Builds a feed entry model.
  const FeedEntry({
    required this.id,
    required this.feedId,
    required this.guid,
    this.url = '',
    this.title = '',
    this.author = '',
    this.publishedAt,
    required this.fetchedAt,
    this.content = '',
    this.read = false,
    this.readAt,
    this.starred = false,
    this.images = const [],
  });

  final int id;
  final int feedId;
  final String guid;
  final String url;
  final String title;
  final String author;
  final DateTime? publishedAt;
  final DateTime fetchedAt;
  final String content;
  final bool read;
  final DateTime? readAt;
  final bool starred;
  final List<FeedEntryImage> images;

  /// Effective entry timestamp used for ordering and `before` filtering.
  DateTime get effectiveTimestamp => publishedAt ?? fetchedAt;

  /// Parses a feed entry from JSON.
  factory FeedEntry.fromJson(Map<String, dynamic> json) {
    final readAt = _parseNullableDateTime(json['readAt']);
    return FeedEntry(
      id: (json['id'] as num?)?.toInt() ?? 0,
      feedId: (json['feedId'] as num?)?.toInt() ?? 0,
      guid: json['guid'] as String? ?? '',
      url: json['url'] as String? ?? '',
      title: json['title'] as String? ?? '',
      author: json['author'] as String? ?? '',
      publishedAt: _parseNullableDateTime(json['publishedAt']),
      fetchedAt: _parseRequiredDateTime(json['fetchedAt']),
      content: json['content'] as String? ?? '',
      read: json['read'] as bool? ?? (readAt != null),
      readAt: readAt,
      starred: json['starred'] as bool? ?? false,
      images: (json['images'] as List? ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(FeedEntryImage.fromJson)
          .toList(growable: false),
    );
  }

  /// Serializes this entry to JSON.
  Map<String, dynamic> toJson() => {
    'id': id,
    'feedId': feedId,
    'guid': guid,
    'url': url,
    'title': title,
    'author': author,
    'publishedAt': publishedAt?.toUtc().toIso8601String(),
    'fetchedAt': fetchedAt.toUtc().toIso8601String(),
    'content': content,
    'read': read,
    'readAt': readAt?.toUtc().toIso8601String(),
    'starred': starred,
    if (images.isNotEmpty) 'images': [for (final img in images) img.toJson()],
  };

  /// Returns a copy with updated read/starred fields.
  FeedEntry copyWith({
    bool? read,
    DateTime? readAt,
    bool clearReadAt = false,
    bool? starred,
    List<FeedEntryImage>? images,
  }) => FeedEntry(
    id: id,
    feedId: feedId,
    guid: guid,
    url: url,
    title: title,
    author: author,
    publishedAt: publishedAt,
    fetchedAt: fetchedAt,
    content: content,
    read: read ?? this.read,
    readAt: clearReadAt ? null : (readAt ?? this.readAt),
    starred: starred ?? this.starred,
    images: images ?? this.images,
  );
}

/// Per-account read/starred state for a single entry.
@immutable
class FeedEntryState {
  /// Builds an entry state model.
  const FeedEntryState({
    required this.entryId,
    required this.feedId,
    required this.read,
    this.readAt,
    required this.starred,
    required this.updatedAt,
  });

  final int entryId;
  final int feedId;
  final bool read;
  final DateTime? readAt;
  final bool starred;
  final DateTime updatedAt;

  /// Parses an entry state from JSON.
  factory FeedEntryState.fromJson(Map<String, dynamic> json) {
    final readAt = _parseNullableDateTime(json['readAt']);
    return FeedEntryState(
      entryId: (json['entryId'] as num?)?.toInt() ?? 0,
      feedId: (json['feedId'] as num?)?.toInt() ?? 0,
      read: json['read'] as bool? ?? (readAt != null),
      readAt: readAt,
      starred: json['starred'] as bool? ?? false,
      updatedAt: _parseRequiredDateTime(json['updatedAt']),
    );
  }

  /// Serializes this entry state to JSON.
  Map<String, dynamic> toJson() => {
    'entryId': entryId,
    'feedId': feedId,
    'read': read,
    'readAt': readAt?.toUtc().toIso8601String(),
    'starred': starred,
    'updatedAt': updatedAt.toUtc().toIso8601String(),
  };

  @override
  bool operator ==(Object other) =>
      other is FeedEntryState &&
      other.entryId == entryId &&
      other.feedId == feedId &&
      other.read == read &&
      other.readAt == readAt &&
      other.starred == starred &&
      other.updatedAt == updatedAt;

  @override
  int get hashCode =>
      Object.hash(entryId, feedId, read, readAt, starred, updatedAt);
}

/// Paginated response from `GET /api/v1/feeds/entries`.
class FeedEntryListResult {
  /// Builds a paginated entry list response.
  const FeedEntryListResult({
    required this.entries,
    required this.total,
    required this.limit,
    required this.offset,
  });

  final List<FeedEntry> entries;
  final int total;
  final int limit;
  final int offset;

  /// Parses an entry list response from JSON.
  factory FeedEntryListResult.fromJson(Map<String, dynamic> json) =>
      FeedEntryListResult(
        entries: (json['entries'] as List? ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(FeedEntry.fromJson)
            .toList(growable: false),
        total: (json['total'] as num?)?.toInt() ?? 0,
        limit: (json['limit'] as num?)?.toInt() ?? 0,
        offset: (json['offset'] as num?)?.toInt() ?? 0,
      );
}

/// Queued offline read/starred operation for reconciliation (#3719).
@immutable
class FeedStateOp {
  /// Builds an offline state operation.
  const FeedStateOp({required this.entryId, this.read, this.starred});

  final int entryId;
  final bool? read;
  final bool? starred;

  /// Merges [other] into this operation using #3719's conflict rule:
  /// read wins over unread, and starred wins over unstarred.
  FeedStateOp merge(FeedStateOp other) {
    assert(other.entryId == entryId);
    return FeedStateOp(
      entryId: entryId,
      read: _mergeWinningFlag(read, other.read),
      starred: _mergeWinningFlag(starred, other.starred),
    );
  }

  static bool? _mergeWinningFlag(bool? a, bool? b) {
    if (a == true || b == true) return true;
    return a ?? b;
  }

  /// Parses an operation from JSON.
  factory FeedStateOp.fromJson(Map<String, dynamic> json) => FeedStateOp(
    entryId: (json['entryId'] as num?)?.toInt() ?? 0,
    read: json['read'] as bool?,
    starred: json['starred'] as bool?,
  );

  /// Serializes this operation to JSON.
  Map<String, dynamic> toJson() => {
    'entryId': entryId,
    'read': ?read,
    'starred': ?starred,
  };

  @override
  bool operator ==(Object other) =>
      other is FeedStateOp &&
      other.entryId == entryId &&
      other.read == read &&
      other.starred == starred;

  @override
  int get hashCode => Object.hash(entryId, read, starred);
}

/// Queued offline bulk mark-all-read operation (#3719).
@immutable
class FeedMarkAllReadOp {
  /// Builds a mark-all-read operation.
  const FeedMarkAllReadOp({this.feedId, this.folder, this.before});

  final int? feedId;
  final String? folder;
  final DateTime? before;

  /// Parses a mark-all-read operation from JSON.
  factory FeedMarkAllReadOp.fromJson(Map<String, dynamic> json) =>
      FeedMarkAllReadOp(
        feedId: (json['feedId'] as num?)?.toInt(),
        folder: json['folder'] as String?,
        before: _parseNullableDateTime(json['before']),
      );

  /// Serializes this operation to JSON.
  Map<String, dynamic> toJson() => {
    'feedId': ?feedId,
    'folder': ?folder,
    if (before != null) 'before': before!.toUtc().toIso8601String(),
  };

  @override
  bool operator ==(Object other) =>
      other is FeedMarkAllReadOp &&
      other.feedId == feedId &&
      other.folder == folder &&
      other.before == before;

  @override
  int get hashCode => Object.hash(feedId, folder, before);
}

/// Result returned by `POST /api/v1/feeds/entries/state/reconcile`.
class FeedReconcileResult {
  /// Builds a reconciliation result.
  const FeedReconcileResult({required this.states, required this.changed});

  final List<FeedEntryState> states;
  final int changed;

  /// Parses a reconciliation result from JSON.
  factory FeedReconcileResult.fromJson(Map<String, dynamic> json) =>
      FeedReconcileResult(
        states: (json['states'] as List? ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(FeedEntryState.fromJson)
            .toList(growable: false),
        changed: (json['changed'] as num?)?.toInt() ?? 0,
      );
}

/// Single entry change inside a `feed_state_changed` event.
@immutable
class FeedEntryStateChange {
  /// Builds an entry state change payload.
  const FeedEntryStateChange({
    required this.feedId,
    required this.entryId,
    required this.read,
    required this.starred,
  });

  final int feedId;
  final int entryId;
  final bool read;
  final bool starred;

  /// Parses an entry state change payload from JSON.
  factory FeedEntryStateChange.fromJson(Map<String, dynamic> json) =>
      FeedEntryStateChange(
        feedId: (json['feedId'] as num?)?.toInt() ?? 0,
        entryId: (json['entryId'] as num?)?.toInt() ?? 0,
        read: json['read'] as bool? ?? false,
        starred: json['starred'] as bool? ?? false,
      );
}

/// Decoded payload of a `feed_state_changed` real-time event (#3719).
class FeedStateChangedEvent {
  /// Builds a decoded `feed_state_changed` payload.
  const FeedStateChangedEvent({
    this.entries = const [],
    this.markAllRead = false,
    this.feedId,
    this.folder,
    this.before,
    this.markedCount = 0,
    this.unreadCounts = const {},
  });

  final List<FeedEntryStateChange> entries;
  final bool markAllRead;
  final int? feedId;
  final String? folder;
  final DateTime? before;
  final int markedCount;
  final Map<int, int> unreadCounts;

  /// Parses a `feed_state_changed` payload from JSON.
  factory FeedStateChangedEvent.fromJson(Map<String, dynamic> json) {
    final rawCounts = json['unreadCounts'];
    final counts = <int, int>{};
    if (rawCounts is Map) {
      for (final entry in rawCounts.entries) {
        final id = int.tryParse('${entry.key}');
        final value = (entry.value as num?)?.toInt();
        if (id != null && value != null) {
          counts[id] = value;
        }
      }
    }
    final rawFeedId = (json['feedId'] as num?)?.toInt();
    return FeedStateChangedEvent(
      entries: (json['entries'] as List? ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(FeedEntryStateChange.fromJson)
          .toList(growable: false),
      markAllRead: json['markAllRead'] as bool? ?? false,
      feedId: rawFeedId != null && rawFeedId > 0 ? rawFeedId : null,
      folder: json['folder'] as String?,
      before: _parseNullableDateTime(json['before']),
      markedCount: (json['markedCount'] as num?)?.toInt() ?? 0,
      unreadCounts: Map<int, int>.unmodifiable(counts),
    );
  }
}

/// Outcome status of one outline inside an OPML preview or import (#3718).
enum OpmlImportItemStatus {
  /// Valid new feed ready to subscribe during preview.
  add('add'),

  /// Subscription successfully created during import.
  added('added'),

  /// Skipped because the feed already exists or appeared earlier in the file.
  duplicate('duplicate'),

  /// Rejected by URL/SSRF validation or storage.
  failed('failed');

  const OpmlImportItemStatus(this.apiValue);

  /// Wire value returned by Quark's OPML endpoints.
  final String apiValue;

  /// Parses an API status string, defaulting unknown values to [failed].
  static OpmlImportItemStatus fromApi(String? raw) => switch (raw) {
    'add' => OpmlImportItemStatus.add,
    'added' => OpmlImportItemStatus.added,
    'duplicate' => OpmlImportItemStatus.duplicate,
    'failed' => OpmlImportItemStatus.failed,
    _ => OpmlImportItemStatus.failed,
  };
}

/// One parsed OPML `<outline>` feed entry in an import preview or result (#3718).
@immutable
class OpmlImportItem {
  /// Builds an OPML import item.
  const OpmlImportItem({
    this.title = '',
    required this.url,
    this.folder = '',
    this.siteLink = '',
    required this.status,
    this.reason = '',
    this.feedId,
  });

  /// Outline title (`title` or `text` attribute).
  final String title;

  /// Canonical or raw feed URL from `xmlUrl`.
  final String url;

  /// Flattened OPML folder path, or empty when unfiled.
  final String folder;

  /// Validated optional `htmlUrl`, or empty.
  final String siteLink;

  /// Preview or import status.
  final OpmlImportItemStatus status;

  /// Human-readable reason for skipped or failed outlines.
  final String reason;

  /// Created subscription ID when [status] is [OpmlImportItemStatus.added].
  final int? feedId;

  /// Display title falling back to [url] when the outline omitted a title.
  String get displayTitle => title.trim().isNotEmpty
      ? title.trim()
      : (url.isNotEmpty ? url : 'Untitled feed');

  /// Parses an OPML import item from JSON.
  factory OpmlImportItem.fromJson(Map<String, dynamic> json) {
    final rawFeedId = (json['feedId'] as num?)?.toInt();
    return OpmlImportItem(
      title: json['title'] as String? ?? '',
      url: json['url'] as String? ?? '',
      folder: json['folder'] as String? ?? '',
      siteLink: json['siteLink'] as String? ?? '',
      status: OpmlImportItemStatus.fromApi(json['status'] as String?),
      reason: json['reason'] as String? ?? '',
      feedId: rawFeedId != null && rawFeedId > 0 ? rawFeedId : null,
    );
  }

  /// Serializes this OPML import item to JSON.
  Map<String, dynamic> toJson() => {
    'title': title,
    'url': url,
    'folder': folder,
    if (siteLink.isNotEmpty) 'siteLink': siteLink,
    'status': status.apiValue,
    if (reason.isNotEmpty) 'reason': reason,
    'feedId': ?feedId,
  };

  @override
  bool operator ==(Object other) =>
      other is OpmlImportItem &&
      other.title == title &&
      other.url == url &&
      other.folder == folder &&
      other.siteLink == siteLink &&
      other.status == status &&
      other.reason == reason &&
      other.feedId == feedId;

  @override
  int get hashCode =>
      Object.hash(title, url, folder, siteLink, status, reason, feedId);
}

/// Non-mutating preview returned by `POST /api/v1/feeds/opml/preview` (#3718).
@immutable
class OpmlPreviewResult {
  /// Builds an OPML preview summary.
  const OpmlPreviewResult({
    this.total = 0,
    this.toAdd = 0,
    this.duplicates = 0,
    this.failed = 0,
    this.items = const [],
  });

  /// Total feed outlines parsed.
  final int total;

  /// Valid new subscriptions that will be added.
  final int toAdd;

  /// Duplicate entries (already subscribed or repeated in-file) that will skip.
  final int duplicates;

  /// Invalid or rejected outlines that will be reported as failed.
  final int failed;

  /// Per-outline preview outcomes in document order.
  final List<OpmlImportItem> items;

  /// Parses an OPML preview result from JSON.
  factory OpmlPreviewResult.fromJson(Map<String, dynamic> json) =>
      OpmlPreviewResult(
        total: (json['total'] as num?)?.toInt() ?? 0,
        toAdd: (json['toAdd'] as num?)?.toInt() ?? 0,
        duplicates: (json['duplicates'] as num?)?.toInt() ?? 0,
        failed: (json['failed'] as num?)?.toInt() ?? 0,
        items: (json['items'] as List? ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(OpmlImportItem.fromJson)
            .toList(growable: false),
      );
}

/// Result returned by `POST /api/v1/feeds/opml/import` (#3718).
@immutable
class OpmlImportResult {
  /// Builds an OPML import result summary.
  const OpmlImportResult({
    this.total = 0,
    this.added = 0,
    this.duplicates = 0,
    this.failed = 0,
    this.items = const [],
  });

  /// Total feed outlines processed.
  final int total;

  /// Subscriptions created during import.
  final int added;

  /// Duplicate outlines skipped.
  final int duplicates;

  /// Invalid or failed outlines.
  final int failed;

  /// Per-outline import outcomes in document order.
  final List<OpmlImportItem> items;

  /// Parses an OPML import result from JSON.
  factory OpmlImportResult.fromJson(Map<String, dynamic> json) =>
      OpmlImportResult(
        total: (json['total'] as num?)?.toInt() ?? 0,
        added: (json['added'] as num?)?.toInt() ?? 0,
        duplicates: (json['duplicates'] as num?)?.toInt() ?? 0,
        failed: (json['failed'] as num?)?.toInt() ?? 0,
        items: (json['items'] as List? ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(OpmlImportItem.fromJson)
            .toList(growable: false),
      );
}

DateTime? _parseNullableDateTime(Object? raw) {
  if (raw is! String || raw.isEmpty) return null;
  return DateTime.tryParse(raw)?.toUtc();
}

DateTime _parseRequiredDateTime(Object? raw) =>
    _parseNullableDateTime(raw) ??
    DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
