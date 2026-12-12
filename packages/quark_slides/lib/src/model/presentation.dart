import '../format/json_fields.dart';
import 'deck_font.dart';
import 'slide.dart';
import 'slide_size.dart';
import 'slide_transition_spec.dart';
import 'unset.dart';
import '../theme/slide_theme.dart';

/// A whole presentation: its [title], the [size] every slide shares, the
/// [fonts] it carries, the [theme] it is styled with, the
/// [defaultTransition] slides without their own play, and its [slides] in
/// show order.
///
/// Presentations are immutable; every edit produces a new one, which is
/// what makes undo a matter of keeping the old one. Read and write them as
/// `.qslide` with `QslideCodec`.
///
/// ```dart
/// final deck = Presentation(
///   title: 'Quarterly review',
///   slides: [Slide(id: 's1')],
/// );
/// ```
class Presentation {
  /// Creates a presentation; [size] defaults to [SlideSize.widescreen].
  Presentation({
    this.title = '',
    SlideSize? size,
    List<DeckFont> fonts = const [],
    this.theme,
    this.defaultTransition = SlideTransitionSpec.none,
    List<Slide> slides = const [],
    this.extra = const {},
  }) : size = size ?? SlideSize.widescreen,
       fonts = List.unmodifiable(fonts),
       slides = List.unmodifiable(slides);

  /// The presentation's title, shown in file listings and the window.
  final String title;

  /// The size of every slide.
  final SlideSize size;

  /// The font files the deck carries, one per typeface style, for the host
  /// app to register before drawing it; empty for none. An older reader
  /// keeps them as an unknown field and draws the text in fallback fonts.
  final List<DeckFont> fonts;

  /// The deck's theme, stored in the file, or `null` for none: the host's
  /// own colors, as `SlideCanvas` takes them from its style and the ambient
  /// `ColorScheme`. Role colors and unset text styles resolve against it.
  final SlideTheme? theme;

  /// The transition a slide whose own `Slide.transition` is `null` comes
  /// on with; [SlideTransitionSpec.none] by default.
  final SlideTransitionSpec defaultTransition;

  /// The slides, in show order.
  final List<Slide> slides;

  /// Fields a newer writer added that this version does not read.
  final JsonMap extra;

  /// The index of the slide with [slideId] in [slides], or -1.
  int indexOfSlide(String slideId) => slides.indexWhere((s) => s.id == slideId);

  /// The slide with [slideId], or `null` when there is none.
  Slide? slideById(String slideId) {
    final index = indexOfSlide(slideId);
    return index < 0 ? null : slides[index];
  }

  /// The transition [slide] comes onto the screen with: its own, or the
  /// [defaultTransition].
  SlideTransitionSpec transitionFor(Slide slide) =>
      slide.transition ?? defaultTransition;

  static const _known = {
    'schemaVersion',
    'title',
    'size',
    'fonts',
    'theme',
    'transition',
    'slides',
  };

  /// Reads the presentation fields of a `.qslide` root object at [path].
  /// `QslideCodec.decode` checks `schemaVersion` before calling this.
  factory Presentation.fromJson(Object? value, [String path = r'$']) {
    final json = asObject(value, path);
    final slides = optionalList(json, 'slides', path);
    final fonts = optionalList(json, 'fonts', path);
    return Presentation(
      title: optionalString(json, 'title', path) ?? '',
      size: json['size'] == null
          ? null
          : SlideSize.fromJson(json['size'], '$path.size'),
      fonts: [
        for (var i = 0; i < fonts.length; i++)
          DeckFont.fromJson(fonts[i], '$path.fonts[$i]'),
      ],
      theme: json['theme'] == null
          ? null
          : SlideTheme.fromJson(json['theme'], '$path.theme'),
      defaultTransition: json['transition'] == null
          ? SlideTransitionSpec.none
          : SlideTransitionSpec.fromJson(
              json['transition'],
              '$path.transition',
            ),
      slides: [
        for (var i = 0; i < slides.length; i++)
          Slide.fromJson(slides[i], '$path.slides[$i]'),
      ],
      extra: unknownFields(json, _known),
    );
  }

  /// The presentation fields of a `.qslide` root object, without
  /// `schemaVersion`; `QslideCodec.encode` adds it.
  JsonMap toJson() => {
    ...extra,
    'title': title,
    'size': size.toJson(),
    if (fonts.isNotEmpty) 'fonts': [for (final f in fonts) f.toJson()],
    if (theme != null) 'theme': theme!.toJson(),
    if (defaultTransition != SlideTransitionSpec.none)
      'transition': defaultTransition.toJson(),
    'slides': [for (final s in slides) s.toJson()],
  };

  /// Returns a copy with the given fields replaced; pass `null` as [theme]
  /// for none.
  Presentation copyWith({
    String? title,
    SlideSize? size,
    List<DeckFont>? fonts,
    Object? theme = unset,
    SlideTransitionSpec? defaultTransition,
    List<Slide>? slides,
  }) => Presentation(
    title: title ?? this.title,
    size: size ?? this.size,
    fonts: fonts ?? this.fonts,
    theme: identical(theme, unset) ? this.theme : theme as SlideTheme?,
    defaultTransition: defaultTransition ?? this.defaultTransition,
    slides: slides ?? this.slides,
    extra: extra,
  );

  @override
  bool operator ==(Object other) =>
      other is Presentation &&
      other.title == title &&
      other.size == size &&
      listEquals(other.fonts, fonts) &&
      other.theme == theme &&
      other.defaultTransition == defaultTransition &&
      listEquals(other.slides, slides) &&
      jsonEquals(other.extra, extra);

  @override
  int get hashCode => Object.hash(
    title,
    size,
    Object.hashAll(fonts),
    theme,
    defaultTransition,
    Object.hashAll(slides),
    jsonHash(extra),
  );

  @override
  String toString() => 'Presentation($title, ${slides.length} slides)';
}
