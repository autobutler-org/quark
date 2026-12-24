import 'package:flutter/foundation.dart' show listEquals;
import 'package:material_ui/material_ui.dart';

import '../models/book_highlight_color.dart';
import '../models/reading_ruler.dart';
import 'quark_contrast.dart';
import 'quark_theme.dart';
import 'quark_tokens.dart';

/// A named color a person can pick for their own reader palette.
typedef QuarkReaderColor = ({String name, Color color});

/// The colors a book is read in (#4859): the page, its text and links, the
/// selection, and the four highlight colors, kept apart from the app's own
/// [QuarkTokens] so a sepia page can sit inside a dark app.
///
/// The built-in palettes are on [QuarkReaderPalettes]; [QuarkReaderPalette.custom]
/// makes one from a text and a page color a person picks. [themeOver] turns a
/// palette into a theme for the whole reader, so its bars and panels take the
/// page's colors and a dark page does not sit under a white bar.
///
/// ```dart
/// Theme(
///   data: QuarkReaderPalettes.of(context).sepia.themeOver(Theme.of(context)),
///   child: reader,
/// );
/// ```
@immutable
class QuarkReaderPalette {
  /// Creates a palette. [id] is what a person's choice is stored as.
  const QuarkReaderPalette({
    required this.id,
    required this.label,
    required this.page,
    required this.text,
    required this.link,
    required this.selection,
    required this.highlights,
  });

  /// A palette for a text and page color a person picked. Its links are
  /// whichever of two blues reads better on [page], and its highlight colors
  /// keep [text] readable on [page] whenever [text] itself clears
  /// [minimumContrast].
  factory QuarkReaderPalette.custom({
    required Color page,
    required Color text,
  }) {
    final dark = page.computeLuminance() < _darkLuminance;
    return QuarkReaderPalette(
      id: customId,
      label: 'Your own',
      page: page,
      text: text,
      link: moreLegibleOn(page, _linkOnDark, _linkOnLight),
      selection: text.withValues(alpha: 0.25),
      highlights: _deriveCustomHighlights(page, text, dark: dark),
    );
  }

  /// A palette built from the app's own [tokens], for Match the app mode or a
  /// standalone reader widget with no explicit palette.
  factory QuarkReaderPalette.fromTokens(QuarkTokens tokens) {
    final text = tokens.foreground;
    final dark = tokens.background.computeLuminance() < _darkLuminance;
    return QuarkReaderPalette(
      id: 'app',
      label: 'Match the app',
      page: tokens.background,
      text: text,
      link: tokens.primary,
      selection: text.withValues(alpha: 0.25),
      highlights: dark ? _darkHighlights : _lightHighlights,
    );
  }

  /// Derives four highlight colors for a custom [page]/[text] pair. Starts from
  /// the light or dark highlight set and adjusts lightness and alpha when
  /// needed so [text] keeps at least [minimumContrast] over each blended
  /// highlight whenever [text] already clears [minimumContrast] on [page].
  static List<Color> _deriveCustomHighlights(
    Color page,
    Color text, {
    required bool dark,
  }) {
    final base = dark ? _darkHighlights : _lightHighlights;
    if (contrastRatio(text, page) < minimumContrast) return base;
    final textIsLight = text.computeLuminance() > page.computeLuminance();
    return [
      for (final color in base)
        _readableHighlight(
          color,
          page: page,
          text: text,
          darkFill: textIsLight,
        ),
    ];
  }

  static Color _readableHighlight(
    Color candidate, {
    required Color page,
    required Color text,
    required bool darkFill,
  }) {
    if (contrastRatio(text, Color.alphaBlend(candidate, page)) >=
        minimumContrast) {
      return candidate;
    }
    // Shift lightness away from [text] first so the highlight stays visible on
    // tinted pages, then ease alpha down if the page itself is close to the
    // contrast floor.
    final hsl = HSLColor.fromColor(candidate);
    for (var step = 1; step <= 8; step++) {
      final t = step / 8;
      final lightness = darkFill
          ? hsl.lightness * (1 - t * 0.75)
          : hsl.lightness + (0.94 - hsl.lightness) * t;
      final shifted = hsl
          .withLightness(lightness.clamp(0.05, 0.96))
          .toColor()
          .withValues(alpha: candidate.a);
      if (contrastRatio(text, Color.alphaBlend(shifted, page)) >=
          minimumContrast) {
        return shifted;
      }
    }
    for (var step = 1; step <= 8; step++) {
      final alpha = candidate.a * (1 - step / 9);
      final faded = candidate.withValues(alpha: alpha);
      if (contrastRatio(text, Color.alphaBlend(faded, page)) >=
          minimumContrast) {
        return faded;
      }
    }
    return candidate.withValues(alpha: 0.12);
  }

  /// The [id] stored for a palette made by [QuarkReaderPalette.custom].
  static const String customId = 'custom';

  /// The page colors a person can pick for their own palette, each one tap.
  static const List<QuarkReaderColor> customPageChoices = [
    (name: 'White', color: Color(0xFFFFFFFF)),
    (name: 'Cream', color: Color(0xFFFFF8E7)),
    (name: 'Pale yellow', color: Color(0xFFFFF9C4)),
    (name: 'Pale green', color: Color(0xFFE8F5E9)),
    (name: 'Pale blue', color: Color(0xFFE3F2FD)),
    (name: 'Pale pink', color: Color(0xFFFCE4EC)),
    (name: 'Light gray', color: Color(0xFFD9D9D9)),
    (name: 'Navy', color: Color(0xFF0D1B2A)),
    (name: 'Dark brown', color: Color(0xFF2B1D12)),
    (name: 'Black', color: Color(0xFF000000)),
  ];

  /// The text colors a person can pick for their own palette, each one tap.
  static const List<QuarkReaderColor> customTextChoices = [
    (name: 'Black', color: Color(0xFF000000)),
    (name: 'Charcoal', color: Color(0xFF333333)),
    (name: 'Navy', color: Color(0xFF0B2545)),
    (name: 'Brown', color: Color(0xFF4A3520)),
    (name: 'Dark green', color: Color(0xFF1B4332)),
    (name: 'White', color: Color(0xFFFFFFFF)),
    (name: 'Light gray', color: Color(0xFFD8D8D8)),
    (name: 'Cream', color: Color(0xFFF5E6C8)),
    (name: 'Soft yellow', color: Color(0xFFFFE082)),
    (name: 'Mint', color: Color(0xFFB9F6CA)),
  ];

  /// The page color a person's own palette starts with.
  static const Color defaultCustomPage = Color(0xFFFFF8E7);

  /// The text color a person's own palette starts with.
  static const Color defaultCustomText = Color(0xFF333333);

  /// The contrast body text and links need on the page, WCAG AA.
  static const double minimumContrast = 4.5;

  // Under this a page counts as dark, about where white and black text read
  // equally well on it.
  static const double _darkLuminance = 0.18;
  static const Color _linkOnDark = Color(0xFF8AB4F8);
  static const Color _linkOnLight = Color(0xFF1D4ED8);
  static const List<Color> _lightHighlights = [
    Color(0x66FACC15), // yellow
    Color(0x6634D399), // green
    Color(0x6660A5FA), // blue
    Color(0x66F472B6), // pink
  ];
  static const List<Color> _darkHighlights = [
    Color(0x80A16207), // yellow
    Color(0x80047857), // green
    Color(0x801D4ED8), // blue
    Color(0x80BE185D), // pink
  ];
  // Indigo tints for Read Aloud (#4912), visually distinct from the four saved
  // highlight colors (yellow, green, blue, pink).
  static const Color _readAloudSentenceLight = Color(0x266366F1);
  static const Color _readAloudWordLight = Color(0x526366F1);
  static const Color _readAloudSentenceDark = Color(0x33818CF8);
  static const Color _readAloudWordDark = Color(0x61818CF8);

  /// What a choice of this palette is stored as: `white`, `paper`, `sepia`,
  /// `gray`, `dark`, `black`, or [customId].
  final String id;

  /// The palette's name as a person reads it.
  final String label;

  /// The page behind the text.
  final Color page;

  /// The body text.
  final Color text;

  /// Links in the text.
  final Color link;

  /// Selected text's background.
  final Color selection;

  /// The four highlight colors: yellow, green, blue, and pink.
  final List<Color> highlights;

  /// The highlight fill color for [color] in this palette.
  Color highlightFor(BookHighlightColor color) => highlights[color.index];

  /// The four highlight colors in [context]'s active reader theme, falling back
  /// to the built-in dark or white palette when the reader matches the app.
  static List<Color> highlightsOf(BuildContext context) {
    final theme = Theme.of(context);
    final active = theme.extension<QuarkReaderHighlightColors>()?.highlights;
    if (active != null && active.length >= BookHighlightColor.values.length) {
      return active;
    }
    final palettes = QuarkReaderPalettes.of(context);
    return theme.brightness == Brightness.dark
        ? palettes.dark.highlights
        : palettes.white.highlights;
  }

  /// The fill color for [color] in [context]'s active reader theme.
  static Color highlightOf(BuildContext context, BookHighlightColor color) =>
      highlightsOf(context)[color.index];

  /// Soft behind-text tint marking the sentence currently being spoken by Read
  /// Aloud (#4912), guaranteed to keep [text] readable on [page].
  Color get readAloudSentenceColor => _readAloudColor(
    isDark ? _readAloudSentenceDark : _readAloudSentenceLight,
  );

  /// Crisper behind-text tint marking the single word currently being spoken
  /// by Read Aloud (#4912), guaranteed to keep [text] readable on [page].
  Color get readAloudWordColor =>
      _readAloudColor(isDark ? _readAloudWordDark : _readAloudWordLight);

  Color _readAloudColor(Color candidate) {
    if (contrastRatio(text, page) < minimumContrast) return candidate;
    return _readableHighlight(
      candidate,
      page: page,
      text: text,
      darkFill: text.computeLuminance() > page.computeLuminance(),
    );
  }

  /// The Read Aloud sentence and word behind-text highlight colors in
  /// [context]'s active reader theme, falling back to the built-in dark or
  /// white palette when the reader matches the app (#4912).
  static ({Color sentence, Color word}) readAloudColorsOf(
    BuildContext context,
  ) {
    final theme = Theme.of(context);
    final ext = theme.extension<QuarkReaderHighlightColors>();
    if (ext != null &&
        ext.readAloudSentence != null &&
        ext.readAloudWord != null) {
      return (sentence: ext.readAloudSentence!, word: ext.readAloudWord!);
    }
    final palettes = QuarkReaderPalettes.of(context);
    final fallback = theme.brightness == Brightness.dark
        ? palettes.dark
        : palettes.white;
    return (
      sentence: fallback.readAloudSentenceColor,
      word: fallback.readAloudWordColor,
    );
  }

  /// Whether the page is dark, so pictures may be dimmed on it.
  bool get isDark => page.computeLuminance() < _darkLuminance;

  /// The brightness a theme for this palette is built in.
  Brightness get brightness => isDark ? Brightness.dark : Brightness.light;

  /// The opaque preview color for [choice] in the reading ruler color picker.
  Color rulerSwatchColor(ReadingRulerColor choice) => switch (choice) {
    ReadingRulerColor.neutral => Color.lerp(page, text, isDark ? 0.35 : 0.22)!,
    _ => highlights[choice.index - 1].withValues(alpha: 1),
  };

  /// The translucent band fill for `ReadingRulerStyle.tinted` on this palette.
  ///
  /// Derived from [highlights] (or [text] for [ReadingRulerColor.neutral]) and
  /// scaled by [strength] so body text stays readable on every built-in
  /// palette.
  Color rulerBandColor(
    ReadingRulerColor choice,
    ReadingRulerStrength strength,
  ) {
    final factor = switch (strength) {
      ReadingRulerStrength.subtle => 0.45,
      ReadingRulerStrength.medium => 0.72,
      ReadingRulerStrength.strong => 1.0,
    };
    if (choice == ReadingRulerColor.neutral) {
      return text.withValues(alpha: (isDark ? 0.18 : 0.16) * factor);
    }
    final highlight = highlights[choice.index - 1];
    return highlight.withValues(alpha: highlight.a * factor);
  }

  /// The subtle hairline drawn along the top and bottom edges of the reading
  /// ruler band.
  Color rulerBorderColor(ReadingRulerColor choice) => switch (choice) {
    ReadingRulerColor.neutral => text.withValues(alpha: isDark ? 0.38 : 0.28),
    _ => highlights[choice.index - 1].withValues(alpha: isDark ? 0.85 : 0.75),
  };

  /// The veil painted outside the band for `ReadingRulerStyle.dimmed`.
  ///
  /// On dark pages it darkens toward true black so outside text dims even on a
  /// pure black page; on light pages it dims toward [text]. Non-neutral colors
  /// softly tint the veil while keeping the active lines clear.
  Color rulerDimScrimColor(
    ReadingRulerColor choice,
    ReadingRulerStrength strength,
  ) {
    final alpha = switch ((isDark, strength)) {
      (true, ReadingRulerStrength.subtle) => 0.42,
      (true, ReadingRulerStrength.medium) => 0.58,
      (true, ReadingRulerStrength.strong) => 0.74,
      (false, ReadingRulerStrength.subtle) => 0.22,
      (false, ReadingRulerStrength.medium) => 0.38,
      (false, ReadingRulerStrength.strong) => 0.54,
    };
    final base = isDark ? const Color(0xFF000000) : text;
    if (choice == ReadingRulerColor.neutral) {
      return base.withValues(alpha: alpha);
    }
    final tint = highlights[choice.index - 1].withValues(alpha: 1);
    return Color.lerp(
      base,
      tint,
      isDark ? 0.16 : 0.14,
    )!.withValues(alpha: alpha);
  }

  /// [base] recolored for this palette: surfaces from [page], text from
  /// [text], and the accent from [link]. Radii and spacing stay; the status
  /// colors come from the shipped set of the palette's [brightness], so an
  /// error still reads on the page.
  QuarkTokens tokensOver(QuarkTokens base) {
    final status = isDark ? QuarkTokens.dark : QuarkTokens.light;
    final card = Color.alphaBlend(text.withValues(alpha: 0.05), page);
    final border = Color.lerp(page, text, 0.18)!;
    final muted = Color.lerp(text, page, 0.15)!;
    return base.copyWith(
      background: page,
      card: card,
      sidebar: card,
      input: page,
      border: border,
      outline: Color.lerp(page, text, 0.6),
      foreground: text,
      cardForeground: text,
      secondaryForeground: text,
      mutedForeground: muted,
      primary: link,
      primaryForeground: page,
      focus: link,
      chrome: page,
      chromeBorder: border,
      chromeForeground: text,
      chromeSecondaryForeground: text,
      chromeMutedForeground: muted,
      chromePrimary: text,
      error: status.error,
      errorForeground: status.errorForeground,
      warning: status.warning,
      success: status.success,
      eventColors: status.eventColors,
      householdEventColor: status.householdEventColor,
      holidaySurface: status.holidaySurface,
      holidayBorder: status.holidayBorder,
      holidayForeground: status.holidayForeground,
    );
  }

  /// [base] rebuilt from [tokensOver] its tokens, with this palette's
  /// selection color. [base]'s other theme extensions are kept.
  ThemeData themeOver(ThemeData base) {
    final tokens = tokensOver(
      base.extension<QuarkTokens>() ??
          (isDark ? QuarkTokens.dark : QuarkTokens.light),
    );
    final themed = QuarkTheme.from(tokens, brightness);
    return themed.copyWith(
      extensions: [
        for (final extension in base.extensions.values)
          if (extension is! QuarkTokens &&
              extension is! QuarkReaderHighlightColors)
            extension,
        tokens,
        QuarkReaderHighlightColors(
          highlights: highlights,
          readAloudSentence: readAloudSentenceColor,
          readAloudWord: readAloudWordColor,
        ),
      ],
      textSelectionTheme: themed.textSelectionTheme.copyWith(
        selectionColor: selection,
      ),
    );
  }

  /// A copy with the given colors replaced.
  QuarkReaderPalette copyWith({
    Color? page,
    Color? text,
    Color? link,
    Color? selection,
    List<Color>? highlights,
  }) => QuarkReaderPalette(
    id: id,
    label: label,
    page: page ?? this.page,
    text: text ?? this.text,
    link: link ?? this.link,
    selection: selection ?? this.selection,
    highlights: highlights ?? this.highlights,
  );

  @override
  bool operator ==(Object other) =>
      other is QuarkReaderPalette &&
      other.id == id &&
      other.label == label &&
      other.page == page &&
      other.text == text &&
      other.link == link &&
      other.selection == selection &&
      listEquals(other.highlights, highlights);

  @override
  int get hashCode => Object.hash(
    id,
    label,
    page,
    text,
    link,
    selection,
    Object.hashAll(highlights),
  );
}

/// The built-in reader palettes (#4859), White, Paper, Sepia, Gray, Dark and
/// Black, as a theme extension so the widget gallery's theme panel can edit
/// them. A theme without one reads [standard].
///
/// Each one's text and links clear [QuarkReaderPalette.minimumContrast] on
/// its page; a test holds them to it.
///
/// ```dart
/// final palettes = QuarkReaderPalettes.of(context);
/// final sepia = palettes.byId('sepia');
/// ```
@immutable
class QuarkReaderPalettes extends ThemeExtension<QuarkReaderPalettes> {
  /// Creates a set of built-in palettes.
  const QuarkReaderPalettes({
    required this.white,
    required this.paper,
    required this.sepia,
    required this.gray,
    required this.dark,
    required this.black,
  });

  /// The palettes Quark ships.
  static const QuarkReaderPalettes standard = QuarkReaderPalettes(
    white: QuarkReaderPalette(
      id: 'white',
      label: 'White',
      page: Color(0xFFFFFFFF),
      text: Color(0xFF1A1A1A),
      link: Color(0xFF1D4ED8),
      selection: Color(0xFFBFDBFE),
      highlights: QuarkReaderPalette._lightHighlights,
    ),
    paper: QuarkReaderPalette(
      id: 'paper',
      label: 'Paper',
      page: Color(0xFFF8F4EA),
      text: Color(0xFF2B2924),
      link: Color(0xFF1E55A0),
      selection: Color(0xFFD6E2F0),
      highlights: QuarkReaderPalette._lightHighlights,
    ),
    sepia: QuarkReaderPalette(
      id: 'sepia',
      label: 'Sepia',
      page: Color(0xFFF4E6C9),
      text: Color(0xFF4A3520),
      link: Color(0xFF8A3A0E),
      selection: Color(0xFFE2C99A),
      highlights: QuarkReaderPalette._lightHighlights,
    ),
    gray: QuarkReaderPalette(
      id: 'gray',
      label: 'Gray',
      page: Color(0xFF424245),
      text: Color(0xFFECECEA),
      link: Color(0xFFB4D2FF),
      selection: Color(0xFF5E5E63),
      highlights: QuarkReaderPalette._darkHighlights,
    ),
    dark: QuarkReaderPalette(
      id: 'dark',
      label: 'Dark',
      page: Color(0xFF1E1E1F),
      text: Color(0xFFD8D8D6),
      link: Color(0xFF8AB4F8),
      selection: Color(0xFF3A4A66),
      highlights: QuarkReaderPalette._darkHighlights,
    ),
    black: QuarkReaderPalette(
      id: 'black',
      label: 'Black',
      page: Color(0xFF000000),
      text: Color(0xFFC8C8C6),
      link: Color(0xFF8AB4F8),
      selection: Color(0xFF2F3E5C),
      highlights: QuarkReaderPalette._darkHighlights,
    ),
  );

  /// The [QuarkReaderPalettes] in [context]'s theme, or [standard].
  static QuarkReaderPalettes of(BuildContext context) =>
      Theme.of(context).extension<QuarkReaderPalettes>() ?? standard;

  /// Black text on a white page.
  final QuarkReaderPalette white;

  /// Dark text on a warm off-white page.
  final QuarkReaderPalette paper;

  /// Brown text on a sepia page.
  final QuarkReaderPalette sepia;

  /// Light text on a mid-gray page.
  final QuarkReaderPalette gray;

  /// Light gray text on a dark page.
  final QuarkReaderPalette dark;

  /// Gray text on a true black page, for reading in bed with the lights off.
  final QuarkReaderPalette black;

  /// Every palette, lightest first.
  List<QuarkReaderPalette> get all => [white, paper, sepia, gray, dark, black];

  /// The palette stored as [id], or null when none is.
  QuarkReaderPalette? byId(String? id) {
    for (final palette in all) {
      if (palette.id == id) return palette;
    }
    return null;
  }

  @override
  QuarkReaderPalettes copyWith({
    QuarkReaderPalette? white,
    QuarkReaderPalette? paper,
    QuarkReaderPalette? sepia,
    QuarkReaderPalette? gray,
    QuarkReaderPalette? dark,
    QuarkReaderPalette? black,
  }) => QuarkReaderPalettes(
    white: white ?? this.white,
    paper: paper ?? this.paper,
    sepia: sepia ?? this.sepia,
    gray: gray ?? this.gray,
    dark: dark ?? this.dark,
    black: black ?? this.black,
  );

  /// A copy with the palette whose id is [palette]'s replaced by it.
  QuarkReaderPalettes withPalette(QuarkReaderPalette palette) => copyWith(
    white: palette.id == white.id ? palette : null,
    paper: palette.id == paper.id ? palette : null,
    sepia: palette.id == sepia.id ? palette : null,
    gray: palette.id == gray.id ? palette : null,
    dark: palette.id == dark.id ? palette : null,
    black: palette.id == black.id ? palette : null,
  );

  // Reader colors change at once when a theme does; there is nothing between
  // two pages worth drawing.
  @override
  QuarkReaderPalettes lerp(covariant QuarkReaderPalettes? other, double t) =>
      other != null && t >= 0.5 ? other : this;

  @override
  bool operator ==(Object other) =>
      other is QuarkReaderPalettes &&
      other.white == white &&
      other.paper == paper &&
      other.sepia == sepia &&
      other.gray == gray &&
      other.dark == dark &&
      other.black == black;

  @override
  int get hashCode => Object.hash(white, paper, sepia, gray, dark, black);
}

/// Active reader highlight colors attached to a `ThemeData` by
/// [QuarkReaderPalette.themeOver], so widgets inside the reader resolve
/// yellow, green, blue, and pink from the active palette without needing the
/// palette passed down by hand (#4870).
@immutable
class QuarkReaderHighlightColors
    extends ThemeExtension<QuarkReaderHighlightColors> {
  /// Creates a highlight-color extension holding four colors in
  /// [BookHighlightColor] order and optional Read Aloud sentence/word tints.
  const QuarkReaderHighlightColors({
    required this.highlights,
    this.readAloudSentence,
    this.readAloudWord,
  });

  /// The four highlight colors: yellow, green, blue, and pink.
  final List<Color> highlights;

  /// Behind-text tint for the active Read Aloud sentence (#4912).
  final Color? readAloudSentence;

  /// Behind-text tint for the active Read Aloud word (#4912).
  final Color? readAloudWord;

  @override
  QuarkReaderHighlightColors copyWith({
    List<Color>? highlights,
    Color? readAloudSentence,
    Color? readAloudWord,
  }) => QuarkReaderHighlightColors(
    highlights: highlights ?? this.highlights,
    readAloudSentence: readAloudSentence ?? this.readAloudSentence,
    readAloudWord: readAloudWord ?? this.readAloudWord,
  );

  @override
  QuarkReaderHighlightColors lerp(
    covariant QuarkReaderHighlightColors? other,
    double t,
  ) => other != null && t >= 0.5 ? other : this;

  @override
  bool operator ==(Object other) =>
      other is QuarkReaderHighlightColors &&
      listEquals(other.highlights, highlights) &&
      other.readAloudSentence == readAloudSentence &&
      other.readAloudWord == readAloudWord;

  @override
  int get hashCode =>
      Object.hash(Object.hashAll(highlights), readAloudSentence, readAloudWord);
}
