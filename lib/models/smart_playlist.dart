import 'package:quark/models/music_track.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// One leaf rule or nested boolean rule group inside [SmartPlaylistSpec].
class SmartPlaylistRuleNode {
  /// Creates a leaf rule node.
  const SmartPlaylistRuleNode.leaf({
    required String this.field,
    required String this.op,
    this.value,
  }) : match = null,
       rules = const [];

  /// Creates a nested boolean group (`all` or `any`).
  const SmartPlaylistRuleNode.group({
    required String this.match,
    required this.rules,
  }) : field = null,
       op = null,
       value = null;

  /// Parses one rule node from JSON.
  factory SmartPlaylistRuleNode.fromJson(Map<String, dynamic> json) {
    final match = json['match']?.toString();
    if (match != null && match.isNotEmpty) {
      return SmartPlaylistRuleNode.group(
        match: match,
        rules: [
          for (final item
              in (json['rules'] is List ? json['rules'] as List : const [])
                  .whereType<Map<String, dynamic>>())
            SmartPlaylistRuleNode.fromJson(item),
        ],
      );
    }
    return SmartPlaylistRuleNode.leaf(
      field: json['field']?.toString() ?? '',
      op: json['op']?.toString() ?? '',
      value: json['value'],
    );
  }

  /// Group match mode (`all` or `any`), null for leaf rules.
  final String? match;

  /// Child rules for a group node.
  final List<SmartPlaylistRuleNode> rules;

  /// Target field for a leaf rule.
  final String? field;

  /// Comparison operator for a leaf rule.
  final String? op;

  /// Scalar or range value for a leaf rule.
  final Object? value;

  /// True when this node is a nested group.
  bool get isGroup => match != null && match!.isNotEmpty;

  /// Serializes this rule node to JSON matching the backend contract.
  Map<String, Object?> toJson() {
    if (isGroup) {
      return {
        'match': match,
        'rules': [for (final r in rules) r.toJson()],
      };
    }
    return {'field': field, 'op': op, if (value != null) 'value': value};
  }
}

/// Sort configuration for a smart playlist.
class SmartPlaylistSortSpec {
  /// Creates a sort specification.
  const SmartPlaylistSortSpec({this.field = 'albumOrder', this.order = 'asc'});

  /// Parses a sort object from JSON.
  factory SmartPlaylistSortSpec.fromJson(Map<String, dynamic> json) =>
      SmartPlaylistSortSpec(
        field: json['field']?.toString() ?? 'albumOrder',
        order: json['order']?.toString() ?? 'asc',
      );

  /// Wire sort field (`albumOrder`, `addedAt`, `lastPlayed`, `playCount`,
  /// `rating`, `title`, `artist`, `album`, `year`, `durationSec`, `random`).
  final String field;

  /// Sort direction (`asc` or `desc`).
  final String order;

  /// Serializes to JSON.
  Map<String, Object> toJson() => {'field': field, 'order': order};
}

/// Result limits for a smart playlist.
class SmartPlaylistLimitSpec {
  /// Creates a limit specification.
  const SmartPlaylistLimitSpec({this.tracks = 500, this.minutes = 0});

  /// Parses a limit object from JSON.
  factory SmartPlaylistLimitSpec.fromJson(Map<String, dynamic> json) =>
      SmartPlaylistLimitSpec(
        tracks: (json['tracks'] as num?)?.toInt() ?? 500,
        minutes: (json['minutes'] as num?)?.toInt() ?? 0,
      );

  /// Maximum number of tracks (1..10000).
  final int tracks;

  /// Optional maximum duration in minutes (0 means unlimited).
  final int minutes;

  /// Serializes to JSON.
  Map<String, Object> toJson() => {
    'tracks': tracks,
    if (minutes > 0) 'minutes': minutes,
  };
}

/// Portable smart playlist rule specification (`.nsp` JSON document).
class SmartPlaylistSpec {
  /// Creates a smart playlist specification.
  const SmartPlaylistSpec({
    this.version = 1,
    this.match = 'all',
    this.rules = const [],
    this.sort = const SmartPlaylistSortSpec(),
    this.limit = const SmartPlaylistLimitSpec(),
  });

  /// Parses a specification from JSON.
  factory SmartPlaylistSpec.fromJson(
    Map<String, dynamic> json,
  ) => SmartPlaylistSpec(
    version: (json['version'] as num?)?.toInt() ?? 1,
    match: json['match']?.toString() ?? 'all',
    rules: [
      for (final item
          in (json['rules'] is List ? json['rules'] as List : const [])
              .whereType<Map<String, dynamic>>())
        SmartPlaylistRuleNode.fromJson(item),
    ],
    sort: json['sort'] is Map<String, dynamic>
        ? SmartPlaylistSortSpec.fromJson(json['sort'] as Map<String, dynamic>)
        : const SmartPlaylistSortSpec(),
    limit: json['limit'] is Map<String, dynamic>
        ? SmartPlaylistLimitSpec.fromJson(json['limit'] as Map<String, dynamic>)
        : const SmartPlaylistLimitSpec(),
  );

  /// Converts a package-layer [SmartPlaylistDraft] into a wire
  /// [SmartPlaylistSpec].
  factory SmartPlaylistSpec.fromDraft(SmartPlaylistDraft draft) {
    final nodes = <SmartPlaylistRuleNode>[];
    for (final rule in draft.rules) {
      nodes.add(
        SmartPlaylistRuleNode.leaf(
          field: rule.field.id,
          op: rule.op.id,
          value: _encodeRuleValue(rule),
        ),
      );
    }
    return SmartPlaylistSpec(
      version: 1,
      match: draft.matchMode.id,
      rules: nodes,
      sort: SmartPlaylistSortSpec(
        field: draft.sortField.id,
        order: draft.sortOrder.id,
      ),
      limit: SmartPlaylistLimitSpec(
        tracks: draft.trackLimit,
        minutes: draft.maxMinutes ?? 0,
      ),
    );
  }

  /// Schema version (1).
  final int version;

  /// Top-level boolean combinator (`all` or `any`).
  final String match;

  /// Ordered rule nodes.
  final List<SmartPlaylistRuleNode> rules;

  /// Sort order.
  final SmartPlaylistSortSpec sort;

  /// Result caps.
  final SmartPlaylistLimitSpec limit;

  /// Serializes to JSON.
  Map<String, Object> toJson() => {
    'version': version,
    'match': match,
    'rules': [for (final r in rules) r.toJson()],
    'sort': sort.toJson(),
    'limit': limit.toJson(),
  };

  /// Converts this spec into an editable package-layer [SmartPlaylistDraft].
  SmartPlaylistDraft toDraft({required String name}) {
    final draftRules = <SmartPlaylistRuleDraft>[];
    for (final node in rules) {
      if (node.isGroup) {
        for (final child in node.rules) {
          if (!child.isGroup) {
            draftRules.add(_nodeToDraft(child));
          }
        }
      } else {
        draftRules.add(_nodeToDraft(node));
      }
    }
    return SmartPlaylistDraft(
      name: name,
      matchMode: SmartPlaylistMatchMode.fromId(match),
      rules: draftRules.isEmpty
          ? const [
              SmartPlaylistRuleDraft(
                field: SmartPlaylistField.lastPlayed,
                op: SmartPlaylistOperator.inLastDays,
                value: '30',
              ),
            ]
          : draftRules,
      sortField: SmartPlaylistSortField.fromId(sort.field),
      sortOrder: SmartPlaylistSortOrder.fromId(sort.order),
      trackLimit: limit.tracks,
      maxMinutes: limit.minutes > 0 ? limit.minutes : null,
    );
  }
}

Object? _encodeRuleValue(SmartPlaylistRuleDraft rule) {
  if (rule.op.takesNoValue) return null;
  if (rule.field == SmartPlaylistField.loved) {
    return rule.value.trim().toLowerCase() != 'false';
  }
  if (rule.op.takesTwoValues) {
    final lo = int.tryParse(rule.value.trim()) ?? 0;
    final hi = int.tryParse(rule.secondValue.trim()) ?? lo;
    return [lo, hi];
  }
  if (rule.field.isNumeric) {
    return int.tryParse(rule.value.trim()) ?? 0;
  }
  return rule.value.trim();
}

SmartPlaylistRuleDraft _nodeToDraft(SmartPlaylistRuleNode node) {
  final field = SmartPlaylistField.fromId(node.field ?? '');
  final op = SmartPlaylistOperator.fromId(node.op ?? '');
  final raw = node.value;
  if (raw is List && raw.length >= 2) {
    return SmartPlaylistRuleDraft(
      field: field,
      op: op,
      value: raw[0]?.toString() ?? '',
      secondValue: raw[1]?.toString() ?? '',
    );
  }
  return SmartPlaylistRuleDraft(
    field: field,
    op: op,
    value: raw == null ? '' : raw.toString(),
  );
}

/// One evaluated track returned by a smart playlist, carrying the track tags
/// plus the signed-in account's play count, last played time, rating, and
/// favorite flag.
class SmartPlaylistTrack {
  /// Creates an evaluated smart playlist track.
  const SmartPlaylistTrack({
    required this.track,
    this.playCount = 0,
    this.lastPlayedAt,
    this.rating = 0,
    this.loved = false,
    this.addedAt,
  });

  /// Parses one item from a smart playlist's `tracks` array.
  factory SmartPlaylistTrack.fromJson(Map<String, dynamic> json) =>
      SmartPlaylistTrack(
        track: MusicTrack.fromJson(json),
        playCount: (json['playCount'] as num?)?.toInt() ?? 0,
        lastPlayedAt: DateTime.tryParse(json['lastPlayedAt']?.toString() ?? ''),
        rating: (json['rating'] as num?)?.toInt() ?? 0,
        loved: json['loved'] == true,
        addedAt: DateTime.tryParse(json['addedAt']?.toString() ?? ''),
      );

  /// Underlying music library track.
  final MusicTrack track;

  /// Caller's play count for this track.
  final int playCount;

  /// Caller's most recent play timestamp, or null if never played.
  final DateTime? lastPlayedAt;

  /// Caller's 1..5 star rating, or 0 when unrated.
  final int rating;

  /// True when the caller has starred this track.
  final bool loved;

  /// Timestamp when this track was added to the library.
  final DateTime? addedAt;
}

/// Paginated response returned by `GET /api/v0/music/smart-playlists/{name}`.
class SmartPlaylistDetail {
  /// Creates a smart playlist detail response.
  const SmartPlaylistDetail({
    required this.name,
    required this.spec,
    this.ruleSummary = '',
    this.total = 0,
    this.offset = 0,
    this.limit = 100,
    this.seed = 0,
    this.durationMs = 0,
    this.updatedAt,
    this.tracks = const [],
  });

  /// Parses JSON returned by smart playlist GET/POST/PUT endpoints.
  factory SmartPlaylistDetail.fromJson(Map<String, dynamic> json) =>
      SmartPlaylistDetail(
        name: json['name']?.toString() ?? '',
        updatedAt: DateTime.tryParse(json['updatedAt']?.toString() ?? ''),
        spec: json['spec'] is Map<String, dynamic>
            ? SmartPlaylistSpec.fromJson(json['spec'] as Map<String, dynamic>)
            : const SmartPlaylistSpec(),
        ruleSummary: json['ruleSummary']?.toString() ?? '',
        total: (json['total'] as num?)?.toInt() ?? 0,
        offset: (json['offset'] as num?)?.toInt() ?? 0,
        limit: (json['limit'] as num?)?.toInt() ?? 100,
        seed: (json['seed'] as num?)?.toInt() ?? 0,
        durationMs: (json['durationMs'] as num?)?.toInt() ?? 0,
        tracks: [
          for (final item
              in (json['tracks'] is List ? json['tracks'] as List : const [])
                  .whereType<Map<String, dynamic>>())
            SmartPlaylistTrack.fromJson(item),
        ],
      );

  /// Display name without `.nsp`.
  final String name;

  /// Last modification time on disk.
  final DateTime? updatedAt;

  /// Rule specification stored in the `.nsp` file.
  final SmartPlaylistSpec spec;

  /// Plain-English summary of [spec].
  final String ruleSummary;

  /// Total matching tracks (bounded by `spec.limit.tracks`).
  final int total;

  /// Page offset returned by this response.
  final int offset;

  /// Page size returned by this response.
  final int limit;

  /// Deterministic random sort seed to reuse for subsequent pages.
  final int seed;

  /// Duration in milliseconds of the returned page.
  final int durationMs;

  /// Evaluated tracks on this page.
  final List<SmartPlaylistTrack> tracks;
}

/// Response returned by `POST /api/v0/music/smart-playlists/preview`.
class SmartPlaylistPreview {
  /// Creates a preview result.
  const SmartPlaylistPreview({
    this.total = 0,
    this.ruleSummary = '',
    this.durationMs = 0,
    this.tracks = const [],
  });

  /// Parses preview JSON.
  factory SmartPlaylistPreview.fromJson(Map<String, dynamic> json) =>
      SmartPlaylistPreview(
        total: (json['total'] as num?)?.toInt() ?? 0,
        ruleSummary: json['ruleSummary']?.toString() ?? '',
        durationMs: (json['durationMs'] as num?)?.toInt() ?? 0,
        tracks: [
          for (final item
              in (json['tracks'] is List ? json['tracks'] as List : const [])
                  .whereType<Map<String, dynamic>>())
            SmartPlaylistTrack.fromJson(item),
        ],
      );

  /// Total matching tracks (bounded by `spec.limit.tracks`).
  final int total;

  /// Plain-English summary of the evaluated rules.
  final String ruleSummary;

  /// Duration in milliseconds of the sampled tracks.
  final int durationMs;

  /// Sample of matching tracks.
  final List<SmartPlaylistTrack> tracks;
}

/// Per-account rating and favorite state returned by `PUT /api/v0/music/tracks/rating`.
class TrackRatingState {
  /// Creates a track rating state.
  const TrackRatingState({
    required this.relPath,
    this.serial = '',
    this.rating = 0,
    this.loved = false,
  });

  /// Parses JSON from `PUT /api/v0/music/tracks/rating`.
  factory TrackRatingState.fromJson(Map<String, dynamic> json) =>
      TrackRatingState(
        serial: json['serial']?.toString() ?? '',
        relPath: json['relPath']?.toString() ?? '',
        rating: (json['rating'] as num?)?.toInt() ?? 0,
        loved: json['loved'] == true,
      );

  /// Device serial, empty for the internal drive.
  final String serial;

  /// Track path within the device's files namespace.
  final String relPath;

  /// Caller's 1..5 star rating, or 0 when unrated.
  final int rating;

  /// True when starred by the caller.
  final bool loved;
}
