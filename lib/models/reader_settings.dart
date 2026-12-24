import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart' show Color, FontWeight, TimeOfDay;
import 'package:quark/utils/reader_config.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// How a person likes their books to look (#4853), kept on this device for
/// each account through `AppSettings.readerSettings` and never sent to the
/// Quark.
///
/// Each field holds the value chosen, not a position in a
/// [ReaderConfig] table, so a table that gains or loses steps still reads
/// what was stored; a value off the table snaps to its nearest step.
///
/// The page color (#4859) is [pageColor], the id of one of
/// [QuarkReaderPalettes], [QuarkReaderPalette.customId] for the reader's own
/// [customText] on [customPage], or null to match the app. With
/// [darkAtNight] on, [paletteAt] swaps in [nightColor] between [nightStart]
/// and [nightEnd] by the device's clock.
///
/// How pages turn (#4864) and page warmth (#4861) are kept here too:
/// [warmth], [readingMode], [pageAnimation], [tapLayout],
/// [volumeKeysTurnPages], [keepScreenOn] and [rotationLock]. These describe
/// the device in hand, so saved reading styles leave them alone.
///
/// To add a setting: give [ReaderConfig] its default (and steps, if it has
/// them), add a field here with that default, a line in [fromJson], [toJson],
/// [copyWith], `==` and [hashCode], and map it in [bookReaderStyleFor]. A
/// stored value written before the field existed reads as its default.
///
/// ```dart
/// final bigger = settings.copyWith(textSize: ReaderConfig.textSizes.last);
/// ```
@immutable
class ReaderSettings {
  /// Creates reader settings; anything left out takes its default.
  const ReaderSettings({
    this.textSize = ReaderConfig.defaultTextSize,
    this.weight = ReaderConfig.defaultWeight,
    this.warmth = ReaderConfig.defaultWarmth,
    this.pageColor,
    this.customPage = QuarkReaderPalette.defaultCustomPage,
    this.customText = QuarkReaderPalette.defaultCustomText,
    this.darkAtNight = false,
    this.nightStart = ReaderConfig.defaultNightStart,
    this.nightEnd = ReaderConfig.defaultNightEnd,
    this.nightColor = ReaderConfig.defaultNightColor,
    this.dimPictures = ReaderConfig.defaultDimPictures,
    this.font = ReaderConfig.defaultFont,
    this.lineHeight = ReaderConfig.defaultLineHeight,
    this.sideMargin = ReaderConfig.defaultSideMargin,
    this.paragraphStyle = ReaderConfig.defaultParagraphStyle,
    this.textAlign = ReaderConfig.defaultTextAlign,
    this.hyphenate = ReaderConfig.defaultHyphenate,
    this.letterSpacing = ReaderConfig.defaultLetterSpacing,
    this.wordSpacing = ReaderConfig.defaultWordSpacing,
    this.highlightColor = BookHighlightColor.yellow,
    this.progressDisplay = ReaderConfig.defaultProgressDisplay,
    this.stopAtChapterEnd = ReaderConfig.defaultStopAtChapterEnd,
    this.readingRuler = ReaderConfig.defaultReadingRuler,
    this.tapLayout = ReaderConfig.defaultTapLayout,
    this.readingMode = ReaderConfig.defaultReadingMode,
    this.pageAnimation = ReaderConfig.defaultPageAnimation,
    this.volumeKeysTurnPages = ReaderConfig.defaultVolumeKeysTurnPages,
    this.keepScreenOn = ReaderConfig.defaultKeepScreenOn,
    this.rotationLock = ReaderConfig.defaultRotationLock,
  });

  /// The settings a book opens with before the reader picks anything: the
  /// defaults, with the text size scaled by the device's own text size
  /// [systemTextScale] and snapped to the nearest step.
  factory ReaderSettings.startingAt(double systemTextScale) => ReaderSettings(
    textSize:
        ReaderConfig.textSizes[nearestStep(
          ReaderConfig.textSizes,
          ReaderConfig.defaultTextSize * systemTextScale,
        )],
  );

  /// Reads settings stored by [toJson]. A missing or unreadable field takes
  /// its default.
  factory ReaderSettings.fromJson(Map<String, Object?> json) {
    final page = switch (json['pageColor']) {
      final String id
          when id == QuarkReaderPalette.customId ||
              QuarkReaderPalettes.standard.byId(id) != null =>
        id,
      _ => null,
    };
    final night = json['nightColor'];
    Color color(String key, Color fallback) => switch (json[key]) {
      final int value => Color(value),
      _ => fallback,
    };
    int minutes(String key, int fallback) => switch (json[key]) {
      final int value when value >= 0 && value < _minutesPerDay => value,
      _ => fallback,
    };
    bool flag(String key, bool fallback) => switch (json[key]) {
      final bool value => value,
      _ => fallback,
    };
    final font = json['font'];
    final tapLayout = json['tapLayout'];
    final rulerStyle = json['readingRulerStyle'];
    final rulerLines = json['readingRulerLines'];
    final rulerColor = json['readingRulerColor'];
    final rulerStrength = json['readingRulerStrength'];
    final defaultRuler = ReaderConfig.defaultReadingRuler;
    return ReaderSettings(
      textSize: _snap(
        json['textSize'],
        ReaderConfig.textSizes,
        ReaderConfig.defaultTextSize,
      ),
      weight: json['weight'] is num
          ? ReaderConfig.weights[nearestStep(
              _weightValues,
              (json['weight']! as num).toDouble(),
            )]
          : ReaderConfig.defaultWeight,
      warmth: _snap(
        json['warmth'],
        ReaderConfig.warmthSteps,
        ReaderConfig.defaultWarmth,
      ),
      pageColor: page,
      customPage: color('customPage', QuarkReaderPalette.defaultCustomPage),
      customText: color('customText', QuarkReaderPalette.defaultCustomText),
      darkAtNight: flag('darkAtNight', false),
      nightStart: minutes('nightStart', ReaderConfig.defaultNightStart),
      nightEnd: minutes('nightEnd', ReaderConfig.defaultNightEnd),
      nightColor: ReaderConfig.nightColors.contains(night)
          ? night! as String
          : ReaderConfig.defaultNightColor,
      dimPictures: flag('dimPictures', ReaderConfig.defaultDimPictures),
      font: font is String
          ? BookFont.values.asNameMap()[font] ?? ReaderConfig.defaultFont
          : ReaderConfig.defaultFont,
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
      hyphenate: flag('hyphenate', ReaderConfig.defaultHyphenate),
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
      highlightColor: BookHighlightColor.parse(
        json['highlightColor'] is String
            ? json['highlightColor']! as String
            : null,
      ),
      progressDisplay:
          BookProgressDisplay.parse(json['progressDisplay']) ??
          ReaderConfig.defaultProgressDisplay,
      stopAtChapterEnd: flag(
        'stopAtChapterEnd',
        ReaderConfig.defaultStopAtChapterEnd,
      ),
      readingRuler: ReadingRulerSettings(
        enabled: flag('readingRulerEnabled', defaultRuler.enabled),
        style: rulerStyle is String
            ? ReadingRulerStyle.values.asNameMap()[rulerStyle] ??
                  defaultRuler.style
            : defaultRuler.style,
        lines:
            rulerLines is int &&
                ReadingRulerSettings.lineChoices.contains(rulerLines)
            ? rulerLines
            : defaultRuler.lines,
        color: rulerColor is String
            ? ReadingRulerColor.values.asNameMap()[rulerColor] ??
                  defaultRuler.color
            : defaultRuler.color,
        strength: rulerStrength is String
            ? ReadingRulerStrength.values.asNameMap()[rulerStrength] ??
                  defaultRuler.strength
            : defaultRuler.strength,
      ),
      tapLayout: tapLayout is String
          ? ReaderTapLayout.values.asNameMap()[tapLayout] ??
                ReaderConfig.defaultTapLayout
          : ReaderConfig.defaultTapLayout,
      readingMode: _enumByName(
        json['readingMode'],
        BookReadingMode.values,
        ReaderConfig.defaultReadingMode,
      ),
      pageAnimation: _enumByName(
        json['pageAnimation'],
        BookPageAnimation.values,
        ReaderConfig.defaultPageAnimation,
      ),
      volumeKeysTurnPages: flag(
        'volumeKeysTurnPages',
        ReaderConfig.defaultVolumeKeysTurnPages,
      ),
      keepScreenOn: flag('keepScreenOn', ReaderConfig.defaultKeepScreenOn),
      rotationLock: _enumByName(
        json['rotationLock'],
        ReaderRotationLock.values,
        ReaderConfig.defaultRotationLock,
      ),
    );
  }

  static double _snap(Object? raw, List<double> table, double fallback) =>
      raw is num ? table[nearestStep(table, raw.toDouble())] : fallback;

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

  static const int _minutesPerDay = 24 * 60;

  static final _weightValues = [
    for (final weight in ReaderConfig.weights) weight.value.toDouble(),
  ];

  /// The body text size in logical pixels.
  final double textSize;

  /// The body text weight, one of [ReaderConfig.weights].
  final FontWeight weight;

  /// Warm-light color-temperature filter strength, from 0.0 (off) to 1.0
  /// (#4861).
  final double warmth;

  /// The chosen page color's palette id, [QuarkReaderPalette.customId], or
  /// null to match the app's light or dark theme.
  final String? pageColor;

  /// The page color of the reader's own palette.
  final Color customPage;

  /// The text color of the reader's own palette.
  final Color customText;

  /// Whether the page turns [nightColor] between [nightStart] and [nightEnd].
  final bool darkAtNight;

  /// When night starts, in minutes after midnight.
  final int nightStart;

  /// When night ends, in minutes after midnight; before [nightStart] for a
  /// night that runs past midnight.
  final int nightEnd;

  /// The palette id used at night: `dark` or `black`, whichever was last
  /// picked.
  final String nightColor;

  /// Whether pictures are dimmed on a dark page.
  final bool dimPictures;

  /// The font books are drawn in.
  final BookFont font;

  /// The line height as a multiple of [textSize].
  final double lineHeight;

  /// The margin on each side of the text column in logical pixels.
  final double sideMargin;

  /// Whether paragraphs are separated by a gap or an indented first line.
  final BookParagraphStyle paragraphStyle;

  /// The alignment of paragraphs the book does not align itself.
  final BookTextAlign textAlign;

  /// Whether long words split with a hyphen at the end of a line when
  /// [textAlign] is [BookTextAlign.justify] (#4858).
  final bool hyphenate;

  /// Extra space between letters in logical pixels.
  final double letterSpacing;

  /// Extra space between words in logical pixels.
  final double wordSpacing;

  /// The highlight color last picked by the reader (#4870).
  final BookHighlightColor highlightColor;

  /// What the quiet reading progress footer shows (#4851).
  final BookProgressDisplay progressDisplay;

  /// Whether hands-free auto-advance stops at chapter boundaries (#4915).
  final bool stopAtChapterEnd;

  /// The reading ruler settings (#4913).
  final ReadingRulerSettings readingRuler;

  /// Which tap-area layout turns pages in paged mode (#4864, #4916).
  final ReaderTapLayout tapLayout;

  /// Whether books are read in pages or one long scroll (#4864).
  final BookReadingMode readingMode;

  /// How pages move when they turn (#4864).
  final BookPageAnimation pageAnimation;

  /// Whether the volume buttons turn pages, where the device has them
  /// (#4864).
  final bool volumeKeysTurnPages;

  /// Whether the screen stays on while reading, until
  /// [ReaderConfig.keepScreenOnIdleTimeout] passes with no page turn (#4864).
  final bool keepScreenOn;

  /// Which way the screen is held while a book is open (#4864).
  final ReaderRotationLock rotationLock;

  /// The index in [ReaderConfig.textSizes] nearest [textSize].
  int get textSizeStep => nearestStep(ReaderConfig.textSizes, textSize);

  /// The index in [ReaderConfig.weights] nearest [weight].
  int get weightStep => nearestStep(_weightValues, weight.value.toDouble());

  /// The index in [ReaderConfig.warmthSteps] nearest [warmth].
  int get warmthStep => nearestStep(ReaderConfig.warmthSteps, warmth);

  /// [nightStart] as a time of day.
  TimeOfDay get nightStartTime =>
      TimeOfDay(hour: nightStart ~/ 60, minute: nightStart % 60);

  /// [nightEnd] as a time of day.
  TimeOfDay get nightEndTime =>
      TimeOfDay(hour: nightEnd ~/ 60, minute: nightEnd % 60);

  /// Whether [now] falls in the night, with [darkAtNight] on. A night that
  /// starts and ends at the same time never comes.
  bool isNightAt(DateTime now) {
    if (!darkAtNight || nightStart == nightEnd) return false;
    final minute = now.hour * 60 + now.minute;
    return nightStart < nightEnd
        ? minute >= nightStart && minute < nightEnd
        : minute >= nightStart || minute < nightEnd;
  }

  /// The next time after [now] that the night starts or ends, or null when
  /// it never changes.
  DateTime? nextChangeAfter(DateTime now) {
    if (!darkAtNight || nightStart == nightEnd) return null;
    final midnight = DateTime(now.year, now.month, now.day);
    DateTime next(int minutes) {
      final today = midnight.add(Duration(minutes: minutes));
      return today.isAfter(now)
          ? today
          : DateTime(now.year, now.month, now.day + 1, 0, minutes);
    }

    final start = next(nightStart);
    final end = next(nightEnd);
    return start.isBefore(end) ? start : end;
  }

  /// The palette the page is drawn in at [now], out of [palettes]; null to
  /// match the app.
  QuarkReaderPalette? paletteAt(DateTime now, QuarkReaderPalettes palettes) {
    if (isNightAt(now)) return palettes.byId(nightColor);
    if (pageColor == QuarkReaderPalette.customId) {
      return QuarkReaderPalette.custom(page: customPage, text: customText);
    }
    return palettes.byId(pageColor);
  }

  /// The index in [ReaderConfig.lineHeights] nearest [lineHeight].
  int get lineHeightStep => nearestStep(ReaderConfig.lineHeights, lineHeight);

  /// The index in [ReaderConfig.sideMargins] nearest [sideMargin].
  int get sideMarginStep => nearestStep(ReaderConfig.sideMargins, sideMargin);

  /// The index in [ReaderConfig.letterSpacings] nearest [letterSpacing].
  int get letterSpacingStep =>
      nearestStep(ReaderConfig.letterSpacings, letterSpacing);

  /// The index in [ReaderConfig.wordSpacings] nearest [wordSpacing].
  int get wordSpacingStep =>
      nearestStep(ReaderConfig.wordSpacings, wordSpacing);

  /// The settings as a JSON object for storage.
  Map<String, Object> toJson() => {
    'textSize': textSize,
    'weight': weight.value,
    'warmth': warmth,
    'pageColor': ?pageColor,
    'customPage': customPage.toARGB32(),
    'customText': customText.toARGB32(),
    'darkAtNight': darkAtNight,
    'nightStart': nightStart,
    'nightEnd': nightEnd,
    'nightColor': nightColor,
    'dimPictures': dimPictures,
    'font': font.name,
    'lineHeight': lineHeight,
    'sideMargin': sideMargin,
    'paragraphStyle': paragraphStyle.name,
    'textAlign': textAlign.name,
    'hyphenate': hyphenate,
    'letterSpacing': letterSpacing,
    'wordSpacing': wordSpacing,
    'highlightColor': highlightColor.name,
    'progressDisplay': progressDisplay.name,
    'stopAtChapterEnd': stopAtChapterEnd,
    'readingRulerEnabled': readingRuler.enabled,
    'readingRulerStyle': readingRuler.style.name,
    'readingRulerLines': readingRuler.lines,
    'readingRulerColor': readingRuler.color.name,
    'readingRulerStrength': readingRuler.strength.name,
    'tapLayout': tapLayout.name,
    'readingMode': readingMode.name,
    'pageAnimation': pageAnimation.name,
    'volumeKeysTurnPages': volumeKeysTurnPages,
    'keepScreenOn': keepScreenOn,
    'rotationLock': rotationLock.name,
  };

  /// A copy with the given fields replaced. [pageColor] is a function so
  /// null, Match the app, can be chosen.
  ReaderSettings copyWith({
    double? textSize,
    FontWeight? weight,
    double? warmth,
    ValueGetter<String?>? pageColor,
    Color? customPage,
    Color? customText,
    bool? darkAtNight,
    int? nightStart,
    int? nightEnd,
    String? nightColor,
    bool? dimPictures,
    BookFont? font,
    double? lineHeight,
    double? sideMargin,
    BookParagraphStyle? paragraphStyle,
    BookTextAlign? textAlign,
    bool? hyphenate,
    double? letterSpacing,
    double? wordSpacing,
    BookHighlightColor? highlightColor,
    BookProgressDisplay? progressDisplay,
    bool? stopAtChapterEnd,
    ReadingRulerSettings? readingRuler,
    ReaderTapLayout? tapLayout,
    BookReadingMode? readingMode,
    BookPageAnimation? pageAnimation,
    bool? volumeKeysTurnPages,
    bool? keepScreenOn,
    ReaderRotationLock? rotationLock,
  }) => ReaderSettings(
    textSize: textSize ?? this.textSize,
    weight: weight ?? this.weight,
    warmth: warmth ?? this.warmth,
    pageColor: pageColor == null ? this.pageColor : pageColor(),
    customPage: customPage ?? this.customPage,
    customText: customText ?? this.customText,
    darkAtNight: darkAtNight ?? this.darkAtNight,
    nightStart: nightStart ?? this.nightStart,
    nightEnd: nightEnd ?? this.nightEnd,
    nightColor: nightColor ?? this.nightColor,
    dimPictures: dimPictures ?? this.dimPictures,
    font: font ?? this.font,
    lineHeight: lineHeight ?? this.lineHeight,
    sideMargin: sideMargin ?? this.sideMargin,
    paragraphStyle: paragraphStyle ?? this.paragraphStyle,
    textAlign: textAlign ?? this.textAlign,
    hyphenate: hyphenate ?? this.hyphenate,
    letterSpacing: letterSpacing ?? this.letterSpacing,
    wordSpacing: wordSpacing ?? this.wordSpacing,
    highlightColor: highlightColor ?? this.highlightColor,
    progressDisplay: progressDisplay ?? this.progressDisplay,
    stopAtChapterEnd: stopAtChapterEnd ?? this.stopAtChapterEnd,
    readingRuler: readingRuler ?? this.readingRuler,
    tapLayout: tapLayout ?? this.tapLayout,
    readingMode: readingMode ?? this.readingMode,
    pageAnimation: pageAnimation ?? this.pageAnimation,
    volumeKeysTurnPages: volumeKeysTurnPages ?? this.volumeKeysTurnPages,
    keepScreenOn: keepScreenOn ?? this.keepScreenOn,
    rotationLock: rotationLock ?? this.rotationLock,
  );

  @override
  bool operator ==(Object other) =>
      other is ReaderSettings &&
      other.textSize == textSize &&
      other.weight == weight &&
      other.warmth == warmth &&
      other.pageColor == pageColor &&
      other.customPage == customPage &&
      other.customText == customText &&
      other.darkAtNight == darkAtNight &&
      other.nightStart == nightStart &&
      other.nightEnd == nightEnd &&
      other.nightColor == nightColor &&
      other.dimPictures == dimPictures &&
      other.font == font &&
      other.lineHeight == lineHeight &&
      other.sideMargin == sideMargin &&
      other.paragraphStyle == paragraphStyle &&
      other.textAlign == textAlign &&
      other.hyphenate == hyphenate &&
      other.letterSpacing == letterSpacing &&
      other.wordSpacing == wordSpacing &&
      other.highlightColor == highlightColor &&
      other.progressDisplay == progressDisplay &&
      other.stopAtChapterEnd == stopAtChapterEnd &&
      other.readingRuler == readingRuler &&
      other.tapLayout == tapLayout &&
      other.readingMode == readingMode &&
      other.pageAnimation == pageAnimation &&
      other.volumeKeysTurnPages == volumeKeysTurnPages &&
      other.keepScreenOn == keepScreenOn &&
      other.rotationLock == rotationLock;

  @override
  int get hashCode => Object.hashAll([
    textSize,
    weight,
    warmth,
    pageColor,
    customPage,
    customText,
    darkAtNight,
    nightStart,
    nightEnd,
    nightColor,
    dimPictures,
    font,
    lineHeight,
    sideMargin,
    paragraphStyle,
    textAlign,
    hyphenate,
    letterSpacing,
    wordSpacing,
    highlightColor,
    progressDisplay,
    stopAtChapterEnd,
    readingRuler,
    tapLayout,
    readingMode,
    pageAnimation,
    volumeKeysTurnPages,
    keepScreenOn,
    rotationLock,
  ]);

  /// The index of the value in [steps] nearest [value]; the lower one on a
  /// tie.
  static int nearestStep(List<double> steps, double value) {
    var best = 0;
    for (var i = 1; i < steps.length; i++) {
      if ((steps[i] - value).abs() < (steps[best] - value).abs()) best = i;
    }
    return best;
  }
}

/// The page style `QuarkBookView` draws with for [settings]. Its colors come
/// from the theme, which the reader page builds from the palette.
BookReaderStyle bookReaderStyleFor(
  ReaderSettings settings, {
  BookHyphenator? hyphenator,
}) => BookReaderStyle(
  fontFamily: settings.font.fontFamily,
  fontSize: settings.textSize,
  fontWeight: settings.weight,
  lineHeight: settings.lineHeight,
  sideMargin: settings.sideMargin,
  paragraphSpacing: settings.paragraphStyle == BookParagraphStyle.gap
      ? ReaderConfig.paragraphGapSpacing
      : 0,
  paragraphIndent: settings.paragraphStyle == BookParagraphStyle.indent
      ? ReaderConfig.paragraphFirstLineIndent
      : 0,
  textAlign: settings.textAlign,
  hyphenator: settings.textAlign == BookTextAlign.justify && settings.hyphenate
      ? hyphenator
      : null,
  letterSpacing: settings.letterSpacing,
  wordSpacing: settings.wordSpacing,
);
