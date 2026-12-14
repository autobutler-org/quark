import 'package:quark_widgets/quark_widgets.dart'
    show SubtitleAppearance, SubtitleColor, SubtitleEdge, SubtitleSize;

/// The subtitle choices that follow the account: the `subtitles` object of
/// `/api/v0/settings/me`.
class SubtitlePreferences {
  /// Creates preferences; the defaults are subtitles off, medium white
  /// outlined text.
  const SubtitlePreferences({
    this.language,
    this.appearance = const SubtitleAppearance(),
  });

  /// The language of the track to turn on when a video has one, `und` for a
  /// track whose name carries none; null is off.
  final String? language;

  /// How subtitle text looks.
  final SubtitleAppearance appearance;

  /// Reads the stored object; anything missing or unknown is the default.
  factory SubtitlePreferences.fromJson(Object? json) {
    if (json is! Map<String, dynamic>) return const SubtitlePreferences();
    T pick<T extends Enum>(List<T> values, Object? name, T fallback) =>
        values.where((v) => v.name == name).firstOrNull ?? fallback;
    final language = json['language'];
    return SubtitlePreferences(
      language: language is String && language.isNotEmpty ? language : null,
      appearance: SubtitleAppearance(
        size: pick(SubtitleSize.values, json['size'], SubtitleSize.medium),
        color: pick(SubtitleColor.values, json['color'], SubtitleColor.white),
        edge: pick(SubtitleEdge.values, json['edge'], SubtitleEdge.outline),
      ),
    );
  }

  /// The object to store.
  Map<String, dynamic> toJson() => {
    'language': ?language,
    'size': appearance.size.name,
    'color': appearance.color.name,
    'edge': appearance.edge.name,
  };

  /// These preferences with the given parts changed; [language] is always
  /// replaced, so passing null turns subtitles off.
  SubtitlePreferences copyWith({
    required String? language,
    SubtitleAppearance? appearance,
  }) => SubtitlePreferences(
    language: language,
    appearance: appearance ?? this.appearance,
  );
}
