import 'package:material_ui/material_ui.dart'
    show Brightness, Color, FontWeight;
import 'package:quark/models/reader_settings.dart';
import 'package:quark/utils/reader_config.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// One named set of book reader settings (#4863): font, text size, boldness,
/// spacing, margins, alignment and page color.
///
/// Built-in presets ([builtIns]) ship with the app; user-saved styles are
/// stored in the account's settings (`GET` / `PUT /api/v1/settings/me` under
/// [settingsKey]) so they travel across devices while each device keeps its
/// own active [ReaderSettings] locally.
///
/// ```dart
/// final style = ReaderStyle.fromSettings(
///   id: 'evening',
///   name: 'Evening',
///   settings: controller.readerSettings,
/// );
/// final applied = style.applyTo(controller.readerSettings);
/// ```
class ReaderStyle {
  /// Creates a reading style with the given values.
  const ReaderStyle({
    required this.id,
    required this.name,
    this.font = ReaderConfig.defaultFont,
    this.textSize = ReaderConfig.defaultTextSize,
    this.weight = ReaderConfig.defaultWeight,
    this.lineHeight = ReaderConfig.defaultLineHeight,
    this.sideMargin = ReaderConfig.defaultSideMargin,
    this.paragraphStyle = ReaderConfig.defaultParagraphStyle,
    this.textAlign = ReaderConfig.defaultTextAlign,
    this.letterSpacing = ReaderConfig.defaultLetterSpacing,
    this.wordSpacing = ReaderConfig.defaultWordSpacing,
    this.pageColor,
    this.customPage = QuarkReaderPalette.defaultCustomPage,
    this.customText = QuarkReaderPalette.defaultCustomText,
    this.dimPictures = ReaderConfig.defaultDimPictures,
    this.isBuiltIn = false,
  });

  /// Captures the style fields of [settings] under [id] and [name].
  factory ReaderStyle.fromSettings({
    required String id,
    required String name,
    required ReaderSettings settings,
  }) => ReaderStyle(
    id: id,
    name: name,
    font: settings.font,
    textSize: settings.textSize,
    weight: settings.weight,
    lineHeight: settings.lineHeight,
    sideMargin: settings.sideMargin,
    paragraphStyle: settings.paragraphStyle,
    textAlign: settings.textAlign,
    letterSpacing: settings.letterSpacing,
    wordSpacing: settings.wordSpacing,
    pageColor: settings.pageColor,
    customPage: settings.customPage,
    customText: settings.customText,
    dimPictures: settings.dimPictures,
  );

  /// Parses one style from the account's `readerStyles` JSON, or returns null
  /// when the entry has no usable id or name.
  static ReaderStyle? tryFromJson(Object? raw) {
    if (raw is! Map) return null;
    final json = raw.cast<String, Object?>();
    final id = json['id'];
    final name = json['name'];
    if (id is! String || id.isEmpty || name is! String || name.trim().isEmpty) {
      return null;
    }
    final page = switch (json['pageColor']) {
      final String p
          when p == QuarkReaderPalette.customId ||
              QuarkReaderPalettes.standard.byId(p) != null =>
        p,
      _ => null,
    };
    final font = json['font'];
    return ReaderStyle(
      id: id,
      name: name,
      font: font is String
          ? BookFont.values.asNameMap()[font] ?? ReaderConfig.defaultFont
          : ReaderConfig.defaultFont,
      textSize: _snap(
        json['textSize'],
        ReaderConfig.textSizes,
        ReaderConfig.defaultTextSize,
      ),
      weight: json['weight'] is num
          ? ReaderConfig.weights[ReaderSettings.nearestStep(
              _weightValues,
              (json['weight']! as num).toDouble(),
            )]
          : ReaderConfig.defaultWeight,
      lineHeight: _snap(
        json['lineHeight'],
        ReaderConfig.lineHeights,
        ReaderConfig.defaultLineHeight,
      ),
      sideMargin: _snap(
        json['sideMargin'],
        ReaderConfig.sideMargins,
        ReaderConfig.defaultSideMargin,
      ),
      paragraphStyle: _enumByName(
        json['paragraphStyle'],
        BookParagraphStyle.values,
        ReaderConfig.defaultParagraphStyle,
      ),
      textAlign: _enumByName(
        json['textAlign'],
        BookTextAlign.values,
        ReaderConfig.defaultTextAlign,
      ),
      letterSpacing: _snap(
        json['letterSpacing'],
        ReaderConfig.letterSpacings,
        ReaderConfig.defaultLetterSpacing,
      ),
      wordSpacing: _snap(
        json['wordSpacing'],
        ReaderConfig.wordSpacings,
        ReaderConfig.defaultWordSpacing,
      ),
      pageColor: page,
      customPage:
          parseHexColor(json['customPage']) ??
          QuarkReaderPalette.defaultCustomPage,
      customText:
          parseHexColor(json['customText']) ??
          QuarkReaderPalette.defaultCustomText,
      dimPictures: json['dimPictures'] is bool
          ? json['dimPictures']! as bool
          : ReaderConfig.defaultDimPictures,
    );
  }

  /// Parses the `readerStyles` array from `/settings/me`, skipping any
  /// malformed entry.
  static List<ReaderStyle> listFromJson(Object? raw) {
    if (raw is! List) return const [];
    return [for (final item in raw) ?tryFromJson(item)];
  }

  /// The JSON field name under `/settings/me`.
  static const String settingsKey = 'readerStyles';

  /// Maximum number of saved styles an account can store (enforced by server).
  static const int maxSavedStyles = 20;

  /// Longest saved style name in characters/bytes (enforced by server).
  static const int maxNameLength = 100;

  /// Built-in preset ids.
  static const String standardId = 'standard';
  static const String largePrintId = 'largePrint';
  static const String highContrastId = 'highContrast';
  static const String compactId = 'compact';
  static const String nightId = 'night';

  /// Warm dim text color used by the built-in Night style on a pure black
  /// page (clears WCAG AAA at 9.4:1 contrast).
  static const Color nightTextColor = Color(0xFFC8A97E);

  /// The five built-in reading styles, with High contrast following
  /// [brightness].
  static List<ReaderStyle> builtIns({required Brightness brightness}) {
    final dark = brightness == Brightness.dark;
    return [
      const ReaderStyle(id: standardId, name: 'Standard', isBuiltIn: true),
      const ReaderStyle(
        id: largePrintId,
        name: 'Large print',
        font: BookFont.atkinsonHyperlegible,
        textSize: 30,
        weight: FontWeight.w500,
        lineHeight: 1.8,
        isBuiltIn: true,
      ),
      ReaderStyle(
        id: highContrastId,
        name: 'High contrast',
        weight: FontWeight.w700,
        pageColor: QuarkReaderPalette.customId,
        customPage: dark ? const Color(0xFF000000) : const Color(0xFFFFFFFF),
        customText: dark ? const Color(0xFFFFFFFF) : const Color(0xFF000000),
        isBuiltIn: true,
      ),
      const ReaderStyle(
        id: compactId,
        name: 'Compact',
        textSize: 16,
        lineHeight: 1.2,
        sideMargin: 16,
        paragraphStyle: BookParagraphStyle.indent,
        isBuiltIn: true,
      ),
      const ReaderStyle(
        id: nightId,
        name: 'Night',
        pageColor: QuarkReaderPalette.customId,
        customPage: Color(0xFF000000),
        customText: nightTextColor,
        isBuiltIn: true,
      ),
    ];
  }

  /// Stable identifier for this style.
  final String id;

  /// Display name shown on the style chip.
  final String name;

  /// Font family choice.
  final BookFont font;

  /// Body text size in logical pixels.
  final double textSize;

  /// Body text weight.
  final FontWeight weight;

  /// Line height multiple.
  final double lineHeight;

  /// Side margin in logical pixels.
  final double sideMargin;

  /// Paragraph separation convention.
  final BookParagraphStyle paragraphStyle;

  /// Body text alignment.
  final BookTextAlign textAlign;

  /// Extra letter spacing in logical pixels.
  final double letterSpacing;

  /// Extra word spacing in logical pixels.
  final double wordSpacing;

  /// Palette id, [QuarkReaderPalette.customId], or null to match the app.
  final String? pageColor;

  /// Custom page color when [pageColor] is [QuarkReaderPalette.customId].
  final Color customPage;

  /// Custom text color when [pageColor] is [QuarkReaderPalette.customId].
  final Color customText;

  /// Whether pictures are dimmed on dark pages.
  final bool dimPictures;

  /// Whether this is one of the shipped presets.
  final bool isBuiltIn;

  /// Applies this style's choices onto [current], keeping device-level night
  /// schedule settings intact.
  ReaderSettings applyTo(ReaderSettings current) => current.copyWith(
    font: font,
    textSize: textSize,
    weight: weight,
    lineHeight: lineHeight,
    sideMargin: sideMargin,
    paragraphStyle: paragraphStyle,
    textAlign: textAlign,
    letterSpacing: letterSpacing,
    wordSpacing: wordSpacing,
    pageColor: () => pageColor,
    customPage: pageColor == QuarkReaderPalette.customId ? customPage : null,
    customText: pageColor == QuarkReaderPalette.customId ? customText : null,
    nightColor: ReaderConfig.nightColors.contains(pageColor) ? pageColor : null,
    dimPictures: dimPictures,
  );

  /// Whether [settings] matches every visual setting in this style.
  bool matches(ReaderSettings settings) =>
      settings.font == font &&
      settings.textSize == textSize &&
      settings.weight == weight &&
      settings.lineHeight == lineHeight &&
      settings.sideMargin == sideMargin &&
      settings.paragraphStyle == paragraphStyle &&
      settings.textAlign == textAlign &&
      settings.letterSpacing == letterSpacing &&
      settings.wordSpacing == wordSpacing &&
      settings.pageColor == pageColor &&
      (pageColor != QuarkReaderPalette.customId ||
          (settings.customPage == customPage &&
              settings.customText == customText)) &&
      settings.dimPictures == dimPictures;

  /// Maps this style into a package [BookReaderStyleItem] for display.
  BookReaderStyleItem toItem(QuarkReaderPalettes palettes) {
    final List<(Color, Color)> faces;
    if (pageColor == null) {
      faces = [
        (QuarkTokens.light.background, QuarkTokens.light.foreground),
        (QuarkTokens.dark.background, QuarkTokens.dark.foreground),
      ];
    } else if (pageColor == QuarkReaderPalette.customId) {
      faces = [(customPage, customText)];
    } else {
      final palette = palettes.byId(pageColor);
      faces = palette == null
          ? [
              (QuarkTokens.light.background, QuarkTokens.light.foreground),
              (QuarkTokens.dark.background, QuarkTokens.dark.foreground),
            ]
          : [(palette.page, palette.text)];
    }
    return BookReaderStyleItem(
      id: id,
      name: name,
      previewFaces: faces,
      fontFamily: font.fontFamily,
      fontWeight: weight,
      isBuiltIn: isBuiltIn,
    );
  }

  /// Returns a copy with [name] replaced.
  ReaderStyle renamed(String name) => ReaderStyle(
    id: id,
    name: name,
    font: font,
    textSize: textSize,
    weight: weight,
    lineHeight: lineHeight,
    sideMargin: sideMargin,
    paragraphStyle: paragraphStyle,
    textAlign: textAlign,
    letterSpacing: letterSpacing,
    wordSpacing: wordSpacing,
    pageColor: pageColor,
    customPage: customPage,
    customText: customText,
    dimPictures: dimPictures,
    isBuiltIn: isBuiltIn,
  );

  /// Serializes this style to the JSON format `PUT /api/v1/settings/me` expects.
  Map<String, Object> toJson() => {
    'id': id,
    'name': name,
    'font': font.name,
    'textSize': textSize,
    'weight': weight.value,
    'lineHeight': lineHeight,
    'sideMargin': sideMargin,
    'paragraphStyle': paragraphStyle.name,
    'textAlign': textAlign.name,
    'letterSpacing': letterSpacing,
    'wordSpacing': wordSpacing,
    'pageColor': ?pageColor,
    if (pageColor == QuarkReaderPalette.customId) ...{
      'customPage': colorToHex(customPage),
      'customText': colorToHex(customText),
    },
    'dimPictures': dimPictures,
  };

  /// Encodes an opaque [color] as lowercase `#rrggbb`.
  static String colorToHex(Color color) {
    final rgb = color.toARGB32() & 0xFFFFFF;
    return '#${rgb.toRadixString(16).padLeft(6, '0')}';
  }

  /// Parses a `#rrggbb` hex string into an opaque [Color], or null if invalid.
  static Color? parseHexColor(Object? raw) {
    if (raw is! String || raw.length != 7 || !raw.startsWith('#')) return null;
    final rgb = int.tryParse(raw.substring(1), radix: 16);
    return rgb == null ? null : Color(0xFF000000 | rgb);
  }

  static double _snap(Object? raw, List<double> table, double fallback) =>
      raw is num
      ? table[ReaderSettings.nearestStep(table, raw.toDouble())]
      : fallback;

  static T _enumByName<T extends Enum>(
    Object? raw,
    List<T> values,
    T fallback,
  ) {
    if (raw is! String) return fallback;
    for (final value in values) {
      if (value.name == raw) return value;
    }
    return fallback;
  }

  static final _weightValues = [
    for (final w in ReaderConfig.weights) w.value.toDouble(),
  ];

  @override
  bool operator ==(Object other) =>
      other is ReaderStyle &&
      other.id == id &&
      other.name == name &&
      other.font == font &&
      other.textSize == textSize &&
      other.weight == weight &&
      other.lineHeight == lineHeight &&
      other.sideMargin == sideMargin &&
      other.paragraphStyle == paragraphStyle &&
      other.textAlign == textAlign &&
      other.letterSpacing == letterSpacing &&
      other.wordSpacing == wordSpacing &&
      other.pageColor == pageColor &&
      other.customPage == customPage &&
      other.customText == customText &&
      other.dimPictures == dimPictures &&
      other.isBuiltIn == isBuiltIn;

  @override
  int get hashCode => Object.hash(
    id,
    name,
    font,
    textSize,
    weight,
    lineHeight,
    sideMargin,
    paragraphStyle,
    textAlign,
    letterSpacing,
    wordSpacing,
    pageColor,
    customPage,
    customText,
    dimPictures,
    isBuiltIn,
  );
}
