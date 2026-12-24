/// Immutable value types and plain-language presets for smart playlist
/// package widgets (#3001).
library;

import 'playlist_io_models.dart';

/// Whether a smart playlist requires songs to match every rule or any rule.
enum SmartPlaylistMatchMode {
  /// Every rule must match (`AND`).
  all('all', 'all'),

  /// At least one rule must match (`OR`).
  any('any', 'any');

  const SmartPlaylistMatchMode(this.id, this.label);

  /// Wire identifier (`all` or `any`).
  final String id;

  /// Plain wording inserted into "Include songs that match [label] of these rules".
  final String label;

  /// Parses [id], defaulting to [all].
  static SmartPlaylistMatchMode fromId(String id) =>
      id.trim().toLowerCase() == 'any' ? any : all;
}

/// Operators supported by smart playlist rules, with plain-language labels.
enum SmartPlaylistOperator {
  /// Exact match (`is`).
  isEqual('is', 'is'),

  /// Negated exact match (`isNot`).
  isNot('isNot', 'is not'),

  /// Case-insensitive substring match (`contains`).
  contains('contains', 'contains'),

  /// Negated substring match (`notContains`).
  notContains('notContains', 'does not contain'),

  /// Prefix match (`startsWith`).
  startsWith('startsWith', 'starts with'),

  /// Suffix match (`endsWith`).
  endsWith('endsWith', 'ends with'),

  /// Numeric minimum (`gte`).
  gte('gte', 'is at least'),

  /// Numeric maximum (`lte`).
  lte('lte', 'is at most'),

  /// Inclusive numeric range (`between`).
  between('between', 'is between'),

  /// Missing value (`isEmpty`).
  isEmpty('isEmpty', 'is blank'),

  /// Relative recency window in days (`inLastDays`).
  inLastDays('inLastDays', 'in the last … days'),

  /// Outside a relative recency window in days (`notInLastDays`).
  notInLastDays('notInLastDays', 'not in the last … days'),

  /// Never played (`never`).
  never('never', 'never played'),

  /// No star rating (`unrated`).
  unrated('unrated', 'is unrated'),

  /// Inside folder path prefix (`under`).
  under('under', 'is in folder'),

  /// Outside folder path prefix (`notUnder`).
  notUnder('notUnder', 'is not in folder');

  const SmartPlaylistOperator(this.id, this.label);

  /// Wire identifier matching the backend allowlist.
  final String id;

  /// Plain-English label shown in the rule editor.
  final String label;

  /// True when this operator takes no value input.
  bool get takesNoValue => this == isEmpty || this == never || this == unrated;

  /// True when this operator takes two numeric bounds (`[min, max]`).
  bool get takesTwoValues => this == between;

  /// Looks up an operator by wire [id], defaulting to [isEqual].
  static SmartPlaylistOperator fromId(String id) {
    final clean = id.trim();
    for (final op in values) {
      if (op.id == clean) return op;
    }
    return SmartPlaylistOperator.isEqual;
  }
}

/// Metadata and listening-state fields available in smart playlist rules.
enum SmartPlaylistField {
  /// Genre tag (`genre`).
  genre('genre', 'Genre'),

  /// Release year (`year`).
  year('year', 'Year'),

  /// Per-account star rating 1..5 (`rating`).
  rating('rating', 'Rating'),

  /// Per-account favorite flag (`loved`).
  loved('loved', 'Favorite'),

  /// Most recent play timestamp (`lastPlayed`).
  lastPlayed('lastPlayed', 'Last played'),

  /// Total play count (`playCount`).
  playCount('playCount', 'Play count'),

  /// Date the song was added to the library (`addedAt`).
  addedAt('addedAt', 'Date added'),

  /// Song title (`title`).
  title('title', 'Title'),

  /// Track artist (`artist`).
  artist('artist', 'Artist'),

  /// Album artist (`albumArtist`).
  albumArtist('albumArtist', 'Album artist'),

  /// Album title (`album`).
  album('album', 'Album'),

  /// Playing length in seconds (`durationSec`).
  durationSec('durationSec', 'Length (seconds)'),

  /// Classical composer (`composer`).
  composer('composer', 'Composer'),

  /// Classical musical work (`work`).
  work('work', 'Work'),

  /// Containing folder path (`folder`).
  folder('folder', 'Folder'),

  /// Audio file extension (`format`).
  format('format', 'File format');

  const SmartPlaylistField(this.id, this.label);

  /// Wire identifier matching the backend allowlist.
  final String id;

  /// Plain-English label shown in the rule editor.
  final String label;

  /// Operators allowed for this field.
  List<SmartPlaylistOperator> get supportedOperators => switch (this) {
    genre ||
    title ||
    artist ||
    albumArtist ||
    album ||
    composer ||
    work => const [
      SmartPlaylistOperator.isEqual,
      SmartPlaylistOperator.isNot,
      SmartPlaylistOperator.contains,
      SmartPlaylistOperator.notContains,
      SmartPlaylistOperator.startsWith,
      SmartPlaylistOperator.endsWith,
    ],
    year => const [
      SmartPlaylistOperator.isEqual,
      SmartPlaylistOperator.isNot,
      SmartPlaylistOperator.gte,
      SmartPlaylistOperator.lte,
      SmartPlaylistOperator.between,
      SmartPlaylistOperator.isEmpty,
    ],
    rating => const [
      SmartPlaylistOperator.gte,
      SmartPlaylistOperator.isEqual,
      SmartPlaylistOperator.lte,
      SmartPlaylistOperator.unrated,
    ],
    loved => const [SmartPlaylistOperator.isEqual],
    lastPlayed => const [
      SmartPlaylistOperator.inLastDays,
      SmartPlaylistOperator.notInLastDays,
      SmartPlaylistOperator.never,
    ],
    playCount => const [
      SmartPlaylistOperator.gte,
      SmartPlaylistOperator.isEqual,
      SmartPlaylistOperator.lte,
      SmartPlaylistOperator.between,
    ],
    addedAt => const [
      SmartPlaylistOperator.inLastDays,
      SmartPlaylistOperator.notInLastDays,
    ],
    durationSec => const [
      SmartPlaylistOperator.gte,
      SmartPlaylistOperator.lte,
      SmartPlaylistOperator.between,
    ],
    folder => const [
      SmartPlaylistOperator.under,
      SmartPlaylistOperator.notUnder,
    ],
    format => const [SmartPlaylistOperator.isEqual],
  };

  /// Default operator chosen when switching to this field.
  SmartPlaylistOperator get defaultOperator => supportedOperators.first;

  /// Default primary value when switching to this field.
  String get defaultValue => switch (this) {
    genre => 'Jazz',
    year => '1970',
    rating => '4',
    loved => 'true',
    lastPlayed => '30',
    playCount => '1',
    addedAt => '30',
    durationSec => '300',
    folder => 'Music',
    format => 'flac',
    _ => '',
  };

  /// Default secondary value for `between` rules.
  String get defaultSecondValue => switch (this) {
    year => '1979',
    playCount => '10',
    durationSec => '600',
    _ => '',
  };

  /// True when numeric input is expected for this field's value.
  bool get isNumeric =>
      this == year ||
      this == rating ||
      this == lastPlayed ||
      this == playCount ||
      this == addedAt ||
      this == durationSec;

  /// Looks up a field by wire [id], defaulting to [genre].
  static SmartPlaylistField fromId(String id) {
    final clean = id.trim();
    for (final field in values) {
      if (field.id == clean) return field;
    }
    return SmartPlaylistField.genre;
  }
}

/// Sort fields supported by smart playlists.
enum SmartPlaylistSortField {
  /// Default album order (`albumOrder`).
  albumOrder('albumOrder', 'Album order'),

  /// Date added (`addedAt`).
  addedAt('addedAt', 'Recently added'),

  /// Last played (`lastPlayed`).
  lastPlayed('lastPlayed', 'Recently played'),

  /// Play count (`playCount`).
  playCount('playCount', 'Most played'),

  /// Star rating (`rating`).
  rating('rating', 'Highest rated'),

  /// Song title (`title`).
  title('title', 'Title'),

  /// Track artist (`artist`).
  artist('artist', 'Artist'),

  /// Album title (`album`).
  album('album', 'Album'),

  /// Release year (`year`).
  year('year', 'Year'),

  /// Playing length (`durationSec`).
  durationSec('durationSec', 'Length'),

  /// Seeded shuffle (`random`).
  random('random', 'Shuffle');

  const SmartPlaylistSortField(this.id, this.label);

  /// Wire identifier matching the backend allowlist.
  final String id;

  /// Plain-English label shown in the sort picker.
  final String label;

  /// Default sort direction for this field.
  SmartPlaylistSortOrder get defaultOrder => switch (this) {
    addedAt || lastPlayed || playCount || rating => SmartPlaylistSortOrder.desc,
    _ => SmartPlaylistSortOrder.asc,
  };

  /// Looks up a sort field by wire [id], defaulting to [albumOrder].
  static SmartPlaylistSortField fromId(String id) {
    final clean = id.trim();
    for (final field in values) {
      if (field.id == clean) return field;
    }
    return SmartPlaylistSortField.albumOrder;
  }
}

/// Sort direction (`asc` or `desc`).
enum SmartPlaylistSortOrder {
  /// Ascending (`asc`).
  asc('asc', 'Ascending'),

  /// Descending (`desc`).
  desc('desc', 'Descending');

  const SmartPlaylistSortOrder(this.id, this.label);

  /// Wire identifier (`asc` or `desc`).
  final String id;

  /// Plain label shown in the sort direction toggle.
  final String label;

  /// Parses [id], defaulting to [asc].
  static SmartPlaylistSortOrder fromId(String id) =>
      id.trim().toLowerCase() == 'desc' ? desc : asc;
}

/// One editable rule row inside [SmartPlaylistDraft].
class SmartPlaylistRuleDraft {
  /// Creates an immutable rule draft.
  const SmartPlaylistRuleDraft({
    required this.field,
    required this.op,
    this.value = '',
    this.secondValue = '',
  });

  /// Target field.
  final SmartPlaylistField field;

  /// Comparison operator.
  final SmartPlaylistOperator op;

  /// Primary rule value encoded as string for form editing.
  final String value;

  /// Upper bound when [op] is [SmartPlaylistOperator.between].
  final String secondValue;

  /// Returns a copy with any provided fields replaced.
  SmartPlaylistRuleDraft copyWith({
    SmartPlaylistField? field,
    SmartPlaylistOperator? op,
    String? value,
    String? secondValue,
  }) => SmartPlaylistRuleDraft(
    field: field ?? this.field,
    op: op ?? this.op,
    value: value ?? this.value,
    secondValue: secondValue ?? this.secondValue,
  );

  /// Plain-language clause describing this single rule.
  String get plainClause {
    final v = value.trim();
    final v2 = secondValue.trim();
    switch (field) {
      case SmartPlaylistField.lastPlayed:
        return switch (op) {
          SmartPlaylistOperator.never => 'songs I have never played',
          SmartPlaylistOperator.inLastDays => _lastDaysPhrase(
            'songs I played in the last',
            v,
          ),
          SmartPlaylistOperator.notInLastDays => _lastDaysPhrase(
            'songs not played in the last',
            v,
          ),
          _ => 'last played ${op.label} $v',
        };
      case SmartPlaylistField.addedAt:
        return switch (op) {
          SmartPlaylistOperator.inLastDays => _lastDaysPhrase(
            'songs added in the last',
            v,
          ),
          SmartPlaylistOperator.notInLastDays => _lastDaysPhrase(
            'songs added more than',
            v,
            suffix: 'ago',
          ),
          _ => 'added ${op.label} $v',
        };
      case SmartPlaylistField.rating:
        return switch (op) {
          SmartPlaylistOperator.unrated => 'unrated songs',
          SmartPlaylistOperator.gte => 'rated $v+ stars',
          SmartPlaylistOperator.lte => 'rated $v stars or less',
          _ => 'rated $v stars',
        };
      case SmartPlaylistField.loved:
        return v.toLowerCase() == 'false' ? 'not in favorites' : 'favorites';
      case SmartPlaylistField.playCount:
        return switch (op) {
          SmartPlaylistOperator.isEqual when v == '0' => 'never played',
          SmartPlaylistOperator.gte => 'played at least $v times',
          SmartPlaylistOperator.lte => 'played at most $v times',
          SmartPlaylistOperator.between => 'played $v to $v2 times',
          _ => 'played $v times',
        };
      case SmartPlaylistField.year:
        return switch (op) {
          SmartPlaylistOperator.isEmpty => 'year is blank',
          SmartPlaylistOperator.between => 'released between $v and $v2',
          SmartPlaylistOperator.gte => 'from $v or later',
          SmartPlaylistOperator.lte => 'from $v or earlier',
          SmartPlaylistOperator.isNot => 'year is not $v',
          _ => 'released in $v',
        };
      case SmartPlaylistField.durationSec:
        return switch (op) {
          SmartPlaylistOperator.between => 'length $v–$v2 seconds',
          SmartPlaylistOperator.gte => 'at least $v seconds long',
          SmartPlaylistOperator.lte => 'at most $v seconds long',
          _ => 'length $v seconds',
        };
      case SmartPlaylistField.folder:
        return op == SmartPlaylistOperator.notUnder
            ? 'not in folder "$v"'
            : 'in folder "$v"';
      case SmartPlaylistField.format:
        return 'format is ${v.toUpperCase()}';
      default:
        return '${field.label.toLowerCase()} ${op.label} "$v"';
    }
  }
}

String _lastDaysPhrase(String prefix, String rawDays, {String suffix = ''}) {
  final n = int.tryParse(rawDays);
  final span = switch (n) {
    1 => 'day',
    7 => 'week',
    30 => 'month',
    365 => 'year',
    null => '$rawDays days',
    _ => '$n days',
  };
  final tail = suffix.isEmpty ? '' : ' $suffix';
  return '$prefix $span$tail';
}

/// Complete editable draft of a smart playlist passed to [SmartPlaylistEditor].
class SmartPlaylistDraft {
  /// Creates an editable smart playlist draft.
  const SmartPlaylistDraft({
    this.name = '',
    this.matchMode = SmartPlaylistMatchMode.all,
    this.rules = const [
      SmartPlaylistRuleDraft(
        field: SmartPlaylistField.lastPlayed,
        op: SmartPlaylistOperator.inLastDays,
        value: '30',
      ),
    ],
    this.sortField = SmartPlaylistSortField.lastPlayed,
    this.sortOrder = SmartPlaylistSortOrder.desc,
    this.trackLimit = 500,
    this.maxMinutes,
  });

  /// Display name of the smart playlist.
  final String name;

  /// Whether songs must match all rules or any rule.
  final SmartPlaylistMatchMode matchMode;

  /// Ordered rule rows.
  final List<SmartPlaylistRuleDraft> rules;

  /// Field used to order matching tracks.
  final SmartPlaylistSortField sortField;

  /// Sort direction.
  final SmartPlaylistSortOrder sortOrder;

  /// Maximum number of songs included (1..10000).
  final int trackLimit;

  /// Optional maximum total duration in minutes.
  final int? maxMinutes;

  /// Returns a copy with any provided fields replaced.
  SmartPlaylistDraft copyWith({
    String? name,
    SmartPlaylistMatchMode? matchMode,
    List<SmartPlaylistRuleDraft>? rules,
    SmartPlaylistSortField? sortField,
    SmartPlaylistSortOrder? sortOrder,
    int? trackLimit,
    int? maxMinutes,
    bool clearMaxMinutes = false,
  }) => SmartPlaylistDraft(
    name: name ?? this.name,
    matchMode: matchMode ?? this.matchMode,
    rules: rules ?? this.rules,
    sortField: sortField ?? this.sortField,
    sortOrder: sortOrder ?? this.sortOrder,
    trackLimit: trackLimit ?? this.trackLimit,
    maxMinutes: clearMaxMinutes ? null : (maxMinutes ?? this.maxMinutes),
  );

  /// Plain-English sentence describing what this smart playlist includes,
  /// for example `"Songs I played in the last month"`.
  String get plainSummary {
    if (rules.isEmpty) return 'All songs in your library';
    if (rules.length == 1) {
      final clause = rules.first.plainClause;
      if (clause.isEmpty) return 'All songs in your library';
      return clause[0].toUpperCase() + clause.substring(1);
    }
    final joiner = matchMode == SmartPlaylistMatchMode.any ? ' or ' : ' and ';
    final body = [for (final r in rules) r.plainClause].join(joiner);
    return 'Songs where $body';
  }
}

/// A one-tap starter template shown at the top of [SmartPlaylistEditor].
class SmartPlaylistPreset {
  /// Creates a starter template.
  const SmartPlaylistPreset({
    required this.id,
    required this.label,
    required this.draft,
  });

  /// Stable key suffix (`smart_playlist_preset_<id>`).
  final String id;

  /// Plain label shown on the chip.
  final String label;

  /// Editable draft populated when tapped.
  final SmartPlaylistDraft draft;
}

/// Default plain-language starter presets for creating a smart playlist.
const List<SmartPlaylistPreset> defaultSmartPlaylistPresets = [
  SmartPlaylistPreset(
    id: 'played_last_month',
    label: 'Played in the last month',
    draft: SmartPlaylistDraft(
      name: 'Played in the last month',
      matchMode: SmartPlaylistMatchMode.all,
      rules: [
        SmartPlaylistRuleDraft(
          field: SmartPlaylistField.lastPlayed,
          op: SmartPlaylistOperator.inLastDays,
          value: '30',
        ),
      ],
      sortField: SmartPlaylistSortField.lastPlayed,
      sortOrder: SmartPlaylistSortOrder.desc,
      trackLimit: 200,
    ),
  ),
  SmartPlaylistPreset(
    id: 'favorites',
    label: 'Favorites',
    draft: SmartPlaylistDraft(
      name: 'Favorites',
      matchMode: SmartPlaylistMatchMode.all,
      rules: [
        SmartPlaylistRuleDraft(
          field: SmartPlaylistField.loved,
          op: SmartPlaylistOperator.isEqual,
          value: 'true',
        ),
      ],
      sortField: SmartPlaylistSortField.lastPlayed,
      sortOrder: SmartPlaylistSortOrder.desc,
      trackLimit: 500,
    ),
  ),
  SmartPlaylistPreset(
    id: 'recently_added',
    label: 'Recently added',
    draft: SmartPlaylistDraft(
      name: 'Recently added',
      matchMode: SmartPlaylistMatchMode.all,
      rules: [
        SmartPlaylistRuleDraft(
          field: SmartPlaylistField.addedAt,
          op: SmartPlaylistOperator.inLastDays,
          value: '30',
        ),
      ],
      sortField: SmartPlaylistSortField.addedAt,
      sortOrder: SmartPlaylistSortOrder.desc,
      trackLimit: 200,
    ),
  ),
  SmartPlaylistPreset(
    id: 'forgotten_favorites',
    label: 'Forgotten favorites',
    draft: SmartPlaylistDraft(
      name: 'Forgotten favorites',
      matchMode: SmartPlaylistMatchMode.all,
      rules: [
        SmartPlaylistRuleDraft(
          field: SmartPlaylistField.rating,
          op: SmartPlaylistOperator.gte,
          value: '4',
        ),
        SmartPlaylistRuleDraft(
          field: SmartPlaylistField.lastPlayed,
          op: SmartPlaylistOperator.notInLastDays,
          value: '90',
        ),
      ],
      sortField: SmartPlaylistSortField.rating,
      sortOrder: SmartPlaylistSortOrder.desc,
      trackLimit: 100,
    ),
  ),
  SmartPlaylistPreset(
    id: 'never_played',
    label: 'Never played',
    draft: SmartPlaylistDraft(
      name: 'Never played',
      matchMode: SmartPlaylistMatchMode.all,
      rules: [
        SmartPlaylistRuleDraft(
          field: SmartPlaylistField.playCount,
          op: SmartPlaylistOperator.isEqual,
          value: '0',
        ),
      ],
      sortField: SmartPlaylistSortField.addedAt,
      sortOrder: SmartPlaylistSortOrder.desc,
      trackLimit: 200,
    ),
  ),
];

/// Export format choices for a smart playlist, adding portable `.nsp` rules
/// alongside frozen track-list exports.
const List<PlaylistIoExportFormatOption> smartPlaylistExportOptions = [
  ...defaultPlaylistExportOptions,
  PlaylistIoExportFormatOption(
    id: 'nsp',
    label: 'Smart playlist rules',
    extensionLabel: '.nsp',
    description: 'Saves the rules themselves for another Quark or Navidrome.',
  ),
];
