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
/// palette literal, so any hardcoded color in a widget stands out in both dark
/// and light modes.
QuarkTokens _markerTokensFor(QuarkTokens base, int prefix) {
  Color c(int slot) => Color(prefix | (slot << 8) | slot);
  return base.copyWith(
    background: c(0x01),
    card: c(0x02),
    sidebar: c(0x03),
    border: c(0x04),
    outline: c(0x05),
    input: c(0x06),
    mutedForeground: c(0x07),
    secondaryForeground: c(0x08),
    foreground: c(0x09),
    cardForeground: c(0x0A),
    primary: c(0x0B),
    primaryForeground: c(0x0C),
    focus: c(0x0D),
    chrome: c(0x0E),
    chromeBorder: c(0x0F),
    chromeForeground: c(0x10),
    chromeSecondaryForeground: c(0x11),
    chromeMutedForeground: c(0x12),
    chromePrimary: c(0x13),
    error: c(0x14),
    errorForeground: c(0x15),
    warning: c(0x16),
    success: c(0x17),
    eventColors: [c(0x18), c(0x19), c(0x1A), c(0x1B), c(0x1C), c(0x1D)],
    householdEventColor: c(0x1E),
    holidaySurface: c(0x23),
    holidayBorder: c(0x24),
    holidayForeground: c(0x25),
  );
}

final QuarkTokens _darkMarkerTokens = _markerTokensFor(
  QuarkTokens.dark,
  0xFF110000,
);
final QuarkTokens _lightMarkerTokens = _markerTokensFor(
  QuarkTokens.light,
  0xFF220000,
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

/// Holds every gallery entry to the token-color rule in both dark and light
/// modes: widgets read colors from [QuarkTokens] and the theme derived from it
/// rather than hardcoding literals.
void main() {
  (String, ThemeData, Set<int>) buildMode(
    String label,
    QuarkTokens tokens,
    Brightness brightness,
  ) {
    final baseTheme = QuarkTheme.from(tokens, brightness);
    final theme = baseTheme.copyWith(
      extensions: [
        ...baseTheme.extensions.values,
        const QuarkReaderHighlightColors(highlights: _markerReaderHighlights),
      ],
    );
    return (label, theme, _allowedRgb(tokens, theme));
  }

  final modes = [
    buildMode('dark', _darkMarkerTokens, Brightness.dark),
    buildMode('light', _lightMarkerTokens, Brightness.light),
  ];
  const rootKey = ValueKey('gallery_tokens_root');

  for (final entry in registry) {
    testWidgets('${entry.name} draws its colors from the tokens', (
      tester,
    ) async {
      final violations = <String>[];
      final checkColoredBox = !_entriesWithPlaceholderFrames.contains(
        entry.name,
      );

      for (final (modeLabel, theme, allowed) in modes) {
        // Unmount between dark and light so MaterialApp's AnimatedTheme mounts
        // fresh instead of animating from the previous mode's marker colors.
        await tester.pumpWidget(const SizedBox.shrink());
        await pumpAt(
          tester,
          SingleChildScrollView(
            child: KeyedSubtree(
              key: rootKey,
              child: Builder(
                builder: (context) => entry.build(context, (_) {}),
              ),
            ),
          ),
          theme: theme,
        );

        void checkColor(String source, Color? color) {
          if (color == null || color.a == 0) return;
          if (!allowed.contains(_rgb(color))) {
            violations.add('$modeLabel $source: $color');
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
      }

      expect(violations, isEmpty, reason: '${entry.name} hardcoded colors');
    });
  }
}
