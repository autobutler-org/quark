import 'package:flutter/painting.dart' show FontWeight;
import 'package:quark_icons/quark_icons.dart' show QuarkIcons;
import 'package:quark_widgets/quark_widgets.dart'
    show
        BookFont,
        BookPageAnimation,
        BookParagraphStyle,
        BookProgressDisplay,
        BookReadingMode,
        BookTextAlign,
        ReaderRotationLock,
        ReaderTapLayout,
        ReaderTipArea,
        ReadingRulerSettings;

/// The book reader's "Text and page" choices (#4853, #4856, #4859, #4864): each setting's
/// steps and where it starts. `ReaderSettings` holds a reader's picks; this
/// class says what there is to pick from.
abstract final class ReaderConfig {
  /// The text sizes the A− and A+ buttons and the slider step through, in
  /// logical pixels, smallest first. The top steps are large print and
  /// beyond, for readers who need much more than a phone's largest text.
  static const List<double> textSizes = [
    14,
    16,
    18,
    20,
    22,
    24,
    27,
    30,
    34,
    38,
    43,
    48,
    54,
  ];

  /// The text size a book opens at when the device's own text size is the
  /// standard one. A larger device text size starts higher up [textSizes].
  static const double defaultTextSize = 20;

  /// The boldness steps, lightest first: the weights the bundled fonts ship.
  static const List<FontWeight> weights = [
    FontWeight.w400,
    FontWeight.w500,
    FontWeight.w600,
    FontWeight.w700,
  ];

  /// The weight a book opens at.
  static const FontWeight defaultWeight = FontWeight.w400;

  /// The warmth filter strengths the Cooler and Warmer buttons and slider step
  /// through, from 0.0 (off, neutral) to 1.0 (warmest) (#4861).
  static const List<double> warmthSteps = [
    0.0,
    0.1,
    0.2,
    0.3,
    0.4,
    0.5,
    0.6,
    0.7,
    0.8,
    0.9,
    1.0,
  ];

  /// The warmth filter strength a book opens with: off, so readers who already
  /// use system Night Shift or Night Light are not double-warmed (#4861).
  static const double defaultWarmth = 0.0;

  /// Minimum hardware brightness fraction allowed in the reader (`5%`), so a
  /// phone backlight can never be turned completely black (#5482).
  static const double minBrightness = 0.05;

  /// Maximum hardware brightness fraction allowed in the reader (`100%`).
  static const double maxBrightness = 1.0;

  /// Fallback system brightness fraction used for the slider thumb before the
  /// native display channel answers (#5482).
  static const double defaultSystemBrightnessFallback = 0.55;

  /// The 11 hardware display brightness steps the Dimmer and Brighter buttons
  /// and slider move through on iOS and Android, from `5%` (`0.05`) to `100%`
  /// (`1.0`) (#5482).
  static const List<double> brightnessSteps = [
    0.05,
    0.15,
    0.25,
    0.35,
    0.45,
    0.55,
    0.65,
    0.75,
    0.85,
    0.95,
    1.0,
  ];

  /// When "Dark at night" starts, in minutes after midnight: 9 PM.
  static const int defaultNightStart = 21 * 60;

  /// When "Dark at night" ends, in minutes after midnight: 7 AM.
  static const int defaultNightEnd = 7 * 60;

  /// The page color "Dark at night" uses until the reader picks Black.
  static const String defaultNightColor = 'dark';

  /// The page colors "Dark at night" can use: the last of these picked.
  static const List<String> nightColors = ['dark', 'black'];

  /// Whether pictures are dimmed on a dark page until the reader says not.
  static const bool defaultDimPictures = true;

  /// How opaque a dimmed picture is drawn over a dark page.
  static const double dimmedPictureOpacity = 0.8;

  /// The fonts the Font section offers, in the order shown (#4854). Adding
  /// one is its files and an entry in [BookFont].
  static const List<BookFont> fonts = BookFont.values;

  /// The font a book opens in.
  static const BookFont defaultFont = BookFont.newsreader;

  /// Five line-height multiples from tight to double (#4856).
  static const List<double> lineHeights = [1.2, 1.4, 1.6, 1.8, 2.0];

  /// The line height a book opens at.
  static const double defaultLineHeight = 1.6;

  /// Five side-margin steps in logical pixels, narrowest first (#4856).
  static const List<double> sideMargins = [8, 16, 24, 36, 48];

  /// The side margin a book opens at.
  static const double defaultSideMargin = 24;

  /// The paragraph convention a book opens at: blank space between paragraphs.
  static const BookParagraphStyle defaultParagraphStyle =
      BookParagraphStyle.gap;

  /// Space after each paragraph when [BookParagraphStyle.gap] is chosen.
  static const double paragraphGapSpacing = 14;

  /// First-line indent in ems when [BookParagraphStyle.indent] is chosen.
  static const double paragraphFirstLineIndent = 1.5;

  /// The text alignment a book opens at: left stays default for accessibility
  /// and dyslexia comfort; choosing Justified enables automatic hyphenation
  /// (#4858).
  static const BookTextAlign defaultTextAlign = BookTextAlign.left;

  /// Whether long words hyphenate at the end of a line when justified text is
  /// chosen (#4858). On by default so Justified immediately lays out cleanly.
  static const bool defaultHyphenate = true;

  /// Extra letter-spacing steps in logical pixels, for dyslexia and low-vision
  /// comfort (#4856).
  static const List<double> letterSpacings = [0, 0.5, 1.2, 2.4];

  /// The letter spacing a book opens at.
  static const double defaultLetterSpacing = 0;

  /// Extra word-spacing steps in logical pixels, for dyslexia and low-vision
  /// comfort (#4856).
  static const List<double> wordSpacings = [0, 1.5, 3.5, 6.0];

  /// The word spacing a book opens at.
  static const double defaultWordSpacing = 0;

  /// What the reading progress footer shows until the reader picks another
  /// choice (#4851).
  static const BookProgressDisplay defaultProgressDisplay =
      BookProgressDisplay.page;

  /// Whether hands-free auto-advance stops at the end of each chapter until
  /// the reader turns it on (#4915).
  static const bool defaultStopAtChapterEnd = false;

  /// The reading ruler state a book opens with (#4913).
  static const ReadingRulerSettings defaultReadingRuler =
      ReadingRulerSettings.off;

  /// The tap-area layout a book opens with (#4864, #4916).
  static const ReaderTapLayout defaultTapLayout = ReaderTapLayout.standard;

  /// The share of the page's width each side tap area takes; the middle,
  /// which shows the bars, is what is left (#4864).
  static const double tapEdgeFraction = 1 / 3;

  /// Whether a book opens in pages or one long scroll (#4864).
  static const BookReadingMode defaultReadingMode = BookReadingMode.paged;

  /// How pages move when they turn until the reader picks otherwise (#4864).
  static const BookPageAnimation defaultPageAnimation = BookPageAnimation.slide;

  /// Whether the volume buttons turn pages until the reader turns it on;
  /// off, so the buttons keep changing the volume as people expect (#4864).
  static const bool defaultVolumeKeysTurnPages = false;

  /// Whether the screen stays on while reading (#4864).
  static const bool defaultKeepScreenOn = true;

  /// How long the screen stays on with no page turn, so a reader who falls
  /// asleep does not drain the battery (#4864).
  static const Duration keepScreenOnIdleTimeout = Duration(minutes: 10);

  /// Which way the screen is held until the reader picks (#4864).
  static const ReaderRotationLock defaultRotationLock =
      ReaderRotationLock.followDevice;

  /// The areas shown by `QuarkReaderTips` when a reader opens a PDF for the
  /// first time (#4916).
  static const List<ReaderTipArea> pdfTipAreas = [
    ReaderTipArea(
      id: 'scroll',
      regionLabel: 'Page',
      label: 'Scroll to turn pages, or pinch to zoom',
      icon: QuarkIcons.arrow_downward_rounded,
      flex: 2,
    ),
    ReaderTipArea(
      id: 'jump',
      regionLabel: 'Right edge',
      label: 'Drag here to jump to a page',
      icon: QuarkIcons.arrow_upward_rounded,
    ),
  ];
}
