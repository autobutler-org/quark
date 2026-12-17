import 'package:flutter/foundation.dart' show listEquals;
import 'package:material_ui/material_ui.dart';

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
  /// whichever of two blues reads better on [page], and the rest follows
  /// from whether [page] is light or dark.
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
      highlights: dark ? _darkHighlights : _lightHighlights,
    );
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

  /// Whether the page is dark, so pictures may be dimmed on it.
  bool get isDark => page.computeLuminance() < _darkLuminance;

  /// The brightness a theme for this palette is built in.
  Brightness get brightness => isDark ? Brightness.dark : Brightness.light;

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
          if (extension is! QuarkTokens) extension,
        tokens,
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
  }) => QuarkReaderPalette(
    id: id,
    label: label,
    page: page ?? this.page,
    text: text ?? this.text,
    link: link ?? this.link,
    selection: selection ?? this.selection,
    highlights: highlights,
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
