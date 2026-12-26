import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

// The gallery's registry is the one place every exported widget is built
// with data. Its package depends on this one, so reaching it by path is what
// avoids a dependency cycle.
// ignore: avoid_relative_lib_imports
import '../examples/widget_gallery/lib/registry.dart';
import 'support/pump.dart';

/// Distinct marker colors that match no shipped Quark token or Material
/// palette literal, so any hardcoded color in a widget stands out.
final QuarkTokens _markerTokens = QuarkTokens.dark.copyWith(
  background: const Color(0xFF110101),
  card: const Color(0xFF110202),
  sidebar: const Color(0xFF110303),
  border: const Color(0xFF110404),
  outline: const Color(0xFF110505),
  input: const Color(0xFF110606),
  mutedForeground: const Color(0xFF110707),
  secondaryForeground: const Color(0xFF110808),
  foreground: const Color(0xFF110909),
  cardForeground: const Color(0xFF110A0A),
  primary: const Color(0xFF110B0B),
  primaryForeground: const Color(0xFF110C0C),
  focus: const Color(0xFF110D0D),
  chrome: const Color(0xFF110E0E),
  chromeBorder: const Color(0xFF110F0F),
  chromeForeground: const Color(0xFF111010),
  chromeSecondaryForeground: const Color(0xFF111111),
  chromeMutedForeground: const Color(0xFF111212),
  chromePrimary: const Color(0xFF111313),
  error: const Color(0xFF111414),
  errorForeground: const Color(0xFF111515),
  warning: const Color(0xFF111616),
  success: const Color(0xFF111717),
  eventColors: const [
    Color(0xFF111818),
    Color(0xFF111919),
    Color(0xFF111A1A),
    Color(0xFF111B1B),
    Color(0xFF111C1C),
    Color(0xFF111D1D),
  ],
  householdEventColor: const Color(0xFF111E1E),
  holidaySurface: const Color(0xFF112323),
  holidayBorder: const Color(0xFF112424),
  holidayForeground: const Color(0xFF112525),
);

/// Distinct marker colors for [QuarkReaderHighlightColors], matching no shipped
/// palette literal so reader widgets that read highlight colors from the active
/// theme pass while hardcoded highlight fills still fail.
const List<Color> _markerReaderHighlights = [
  Color(0xFF111F1F),
  Color(0xFF112020),
  Color(0xFF112121),
  Color(0xFF112222),
];

/// Gallery entries whose registry fixture supplies colored-box fake photo or
/// video frames (not widget chrome), so bare [ColoredBox] fills in those
/// fixtures are skipped while text, icons, borders and decorations are still
/// checked.
const Set<String> _entriesWithPlaceholderFrames = {
  'HdrBadge',
  'AnimationControls',
  'AnimationPreview',
  'LiveBadge',
  'LiveFrameStrip',
  'PhotoClipControls',
  'PanoramaBadge',
  'VideoBadge',
  'SharedLibraryBadge',
  'GuestUploadBadge',
  'PhotoCommentBadge',
  'StackBadge',
  'PhotoGridTile',
  'TrashedPhotoGrid',
  'PhotoGrid',
  'PhotoGrid (custom order)',
  'PhotoGrid (sections)',
  'PhotoGrid (not loaded yet)',
  'PhotoZoomView',
  'PhotoTimelineScrubber',
  'PhotoYearsView',
  'PhotoMonthsView',
  'DuplicateGroupList',
  'CleanupReviewList',
  'LargeMediaList',
  'TripList',
  'AlbumCover',
  'AlbumSidebar',
  'SubAlbumStrip',
  'SubtitleOverlay',
  'QuarkBookPictureViewer',
};

/// Widgets whose subtrees intentionally display non-token colors (user-hash
/// avatars, color-swatch pickers, or media-overlay badges/captions).
bool _isExemptSubtree(Widget widget) =>
    widget is QuarkAvatar ||
    widget is QuarkThemeColorPicker ||
    widget is PhotoHslPanel ||
    widget is PhotoMarkupControls ||
    widget is CollageControls ||
    widget is SubtitleOverlay ||
    widget is LiveBadge ||
    widget is QuarkReaderPageColorControl ||
    widget is QuarkReaderPdfPageColorControl ||
    widget is QuarkReaderStylesSection ||
    widget is QuarkBookHighlightMenu ||
    widget is QuarkReaderComfortControl;

int _rgb(Color color) => color.toARGB32() & 0x00FFFFFF;

Set<int> _allowedRgb(QuarkTokens tokens, ThemeData theme) {
  final scheme = theme.colorScheme;
  return {
    for (final c in <Color>[
      tokens.background,
      tokens.card,
      tokens.sidebar,
      tokens.border,
      tokens.outline,
      tokens.input,
      tokens.mutedForeground,
      tokens.secondaryForeground,
      tokens.foreground,
      tokens.cardForeground,
      tokens.primary,
      tokens.primaryForeground,
      tokens.focus,
      tokens.chrome,
      tokens.chromeBorder,
      tokens.chromeForeground,
      tokens.chromeSecondaryForeground,
      tokens.chromeMutedForeground,
      tokens.chromePrimary,
      tokens.error,
      tokens.errorForeground,
      tokens.warning,
      tokens.success,
      ...tokens.eventColors,
      tokens.householdEventColor,
      tokens.holidaySurface,
      tokens.holidayBorder,
      tokens.holidayForeground,
      ...?theme.extension<QuarkReaderHighlightColors>()?.highlights,
      scheme.primary,
      scheme.onPrimary,
      scheme.primaryContainer,
      scheme.onPrimaryContainer,
      scheme.secondary,
      scheme.onSecondary,
      scheme.secondaryContainer,
      scheme.onSecondaryContainer,
      scheme.tertiary,
      scheme.onTertiary,
      scheme.tertiaryContainer,
      scheme.onTertiaryContainer,
      scheme.error,
      scheme.onError,
      scheme.errorContainer,
      scheme.onErrorContainer,
      scheme.surface,
      scheme.onSurface,
      scheme.surfaceDim,
      scheme.surfaceBright,
      scheme.surfaceContainerLowest,
      scheme.surfaceContainerLow,
      scheme.surfaceContainer,
      scheme.surfaceContainerHigh,
      scheme.surfaceContainerHighest,
      scheme.onSurfaceVariant,
      scheme.outline,
      scheme.outlineVariant,
      scheme.shadow,
      scheme.scrim,
      scheme.inverseSurface,
      scheme.onInverseSurface,
      scheme.inversePrimary,
      scheme.surfaceTint,
      theme.scaffoldBackgroundColor,
      theme.canvasColor,
      theme.cardColor,
      theme.dividerColor,
      theme.disabledColor,
      theme.highlightColor,
      theme.splashColor,
      theme.hoverColor,
      theme.focusColor,
      theme.hintColor,
    ])
      _rgb(c),
  };
}

/// Holds every gallery entry to the token-color rule: widgets read colors from
/// [QuarkTokens] and the theme derived from it rather than hardcoding literals.
void main() {
  final baseTheme = QuarkTheme.from(_markerTokens, Brightness.dark);
  final theme = baseTheme.copyWith(
    extensions: [
      ...baseTheme.extensions.values,
      const QuarkReaderHighlightColors(highlights: _markerReaderHighlights),
    ],
  );
  final allowed = _allowedRgb(_markerTokens, theme);
  const rootKey = ValueKey('gallery_tokens_root');

  for (final entry in registry) {
    testWidgets('${entry.name} draws its colors from the tokens', (
      tester,
    ) async {
      await pumpAt(
        tester,
        SingleChildScrollView(
          child: KeyedSubtree(
            key: rootKey,
            child: Builder(builder: (context) => entry.build(context, (_) {})),
          ),
        ),
        theme: theme,
      );

      final violations = <String>[];
      final checkColoredBox = !_entriesWithPlaceholderFrames.contains(
        entry.name,
      );

      void checkColor(String source, Color? color) {
        if (color == null || color.a == 0) return;
        if (!allowed.contains(_rgb(color))) {
          violations.add('$source: $color');
        }
      }

      void visit(Element element) {
        final widget = element.widget;
        if (_isExemptSubtree(widget)) return;

        switch (widget) {
          case Text():
            checkColor('Text("${widget.data ?? ''}")', widget.style?.color);
          case Icon():
            checkColor('Icon(${widget.icon})', widget.color);
          case ColoredBox() when checkColoredBox:
            checkColor('ColoredBox', widget.color);
          case DecoratedBox():
            final dec = widget.decoration;
            if (dec is BoxDecoration) {
              checkColor('BoxDecoration.color', dec.color);
              final border = dec.border;
              if (border is Border) {
                for (final side in [
                  border.top,
                  border.right,
                  border.bottom,
                  border.left,
                ]) {
                  if (side.style != BorderStyle.none) {
                    checkColor('BoxDecoration.border', side.color);
                  }
                }
              }
            }
          case Material():
            checkColor('Material.color', widget.color);
          case Divider():
            checkColor('Divider.color', widget.color);
          case ProgressIndicator():
            checkColor('ProgressIndicator.color', widget.color);
            checkColor(
              'ProgressIndicator.backgroundColor',
              widget.backgroundColor,
            );
            checkColor(
              'ProgressIndicator.valueColor',
              widget.valueColor?.value,
            );
          case TabBar():
            checkColor('TabBar.labelColor', widget.labelColor);
            checkColor(
              'TabBar.unselectedLabelColor',
              widget.unselectedLabelColor,
            );
            checkColor('TabBar.indicatorColor', widget.indicatorColor);
            checkColor('TabBar.dividerColor', widget.dividerColor);
          default:
            break;
        }
        element.visitChildren(visit);
      }

      visit(tester.element(find.byKey(rootKey)));

      expect(violations, isEmpty, reason: '${entry.name} hardcoded colors');
    });
  }
}
