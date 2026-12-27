import 'package:material_ui/material_ui.dart';

import '../core/quark_menu_label.dart';
import 'quark_theme_color.dart';
import 'quark_tokens.dart';

/// Builds Quark's [ThemeData] from a [QuarkTokens] set.
///
/// The tokens are attached to the result as a [ThemeExtension], so a widget can
/// reach values the Material [ColorScheme] has no slot for — `sidebar`,
/// `warning`, `success`, the spacing scale — with [QuarkTokens.of].
///
/// All four constructors take the theme color the whole theme is derived
/// from, the high-contrast pair included (#3071). It is required, so a caller
/// cannot fall back to classic by leaving it out while the rest of the app
/// wears the picked color (#2786):
///
/// ```dart
/// final themeColor = QuarkThemeColor.parse(settings.themeColor);
/// MaterialApp(
///   theme: QuarkTheme.light(themeColor: themeColor),
///   darkTheme: QuarkTheme.dark(themeColor: themeColor),
///   highContrastTheme: QuarkTheme.highContrastLight(themeColor: themeColor),
///   highContrastDarkTheme: QuarkTheme.highContrastDark(themeColor: themeColor),
/// );
/// ```
abstract final class QuarkTheme {
  /// Quark's dark theme, built from the dark tokens of [themeColor]. That is
  /// [QuarkTokens.dark] for [QuarkThemeColor.classic].
  static ThemeData dark({required QuarkThemeColor themeColor}) =>
      from(themeColor.tokensFor(Brightness.dark), Brightness.dark);

  /// Quark's light theme, built from the light tokens of [themeColor]. That
  /// is [QuarkTokens.light] for [QuarkThemeColor.classic].
  static ThemeData light({required QuarkThemeColor themeColor}) =>
      from(themeColor.tokensFor(Brightness.light), Brightness.light);

  /// Quark's high-contrast dark theme, built from the high-contrast dark
  /// tokens of [themeColor]: neutral surfaces, which a tint would cost the
  /// contrast they exist for, under an accent in the theme color's hue. That
  /// is [QuarkTokens.highContrastDark] for [QuarkThemeColor.classic].
  static ThemeData highContrastDark({required QuarkThemeColor themeColor}) =>
      from(
        themeColor.tokensFor(Brightness.dark, highContrast: true),
        Brightness.dark,
      );

  /// Quark's high-contrast light theme, built from the high-contrast light
  /// tokens of [themeColor]. That is [QuarkTokens.highContrastLight] for
  /// [QuarkThemeColor.classic].
  static ThemeData highContrastLight({required QuarkThemeColor themeColor}) =>
      from(
        themeColor.tokensFor(Brightness.light, highContrast: true),
        Brightness.light,
      );

  /// Builds a [ThemeData] for [brightness] out of [tokens].
  ///
  /// Every color, radius, and border in the returned theme comes from [tokens],
  /// which is what lets the widget gallery's theme panel restyle the whole app
  /// from edited values.
  static ThemeData from(QuarkTokens tokens, Brightness brightness) {
    // Icons outside a menu. A menu row uses [quarkMenuIconSize], the bar
    // glyph, so the menu that drops from a chip matches the chip.
    const iconSize = 20.0;
    // The card is about 1.1:1 from the canvas, and the hairline [QuarkTokens.border]
    // about 1.3:1, so neither separates a menu on the classic canvases. The
    // outline clears 3:1 on both. [MenuAnchor] reads [menuTheme], not
    // [popupMenuTheme], so the two carry the same panel (#4099). No minimum
    // width: the anchors that need one set 160, 200, or 220 themselves.
    final menuShape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(tokens.radiusLg),
      side: BorderSide(color: tokens.outline),
    );
    final menuPadding = EdgeInsets.symmetric(vertical: tokens.spacingSm);

    final colorScheme = ColorScheme.fromSeed(
      seedColor: tokens.primary,
      brightness: brightness,
      surface: tokens.card,
      onSurface: tokens.foreground,
      primary: tokens.primary,
      onPrimary: tokens.primaryForeground,
      secondary: tokens.sidebar,
      onSecondary: tokens.secondaryForeground,
      error: tokens.error,
      onError: tokens.errorForeground,
      outline: tokens.outline,
      outlineVariant: tokens.border,
      // Left to `fromSeed`, the containers are Material tones of the accent
      // that match no Quark surface, and a bar filled with one drifts from
      // the chrome beside it (#2786). They run from the page to a well:
      // `surfaceContainer` is what Material fills a navigation bar with, so
      // it is the chrome, and the highest is the card under a faint wash of
      // the text color, for filled fields and header cells.
      surfaceContainerLowest: tokens.background,
      surfaceContainerLow: tokens.sidebar,
      surfaceContainer: tokens.chrome,
      surfaceContainerHigh: tokens.card,
      surfaceContainerHighest: Color.alphaBlend(
        tokens.foreground.withValues(alpha: 0.08),
        tokens.card,
      ),
    );

    // Material shows the pointing hand over its buttons on the web only: a
    // native app gets the arrow. Quark shows the hand everywhere, over what is
    // enabled (#5717). What Material gives no theme for (a bare [InkWell], a
    // chip, a dropdown) sets the same cursor itself.
    const cursor = WidgetStateMouseCursor.clickable;

    return ThemeData(
      brightness: brightness,
      colorScheme: colorScheme,
      scaffoldBackgroundColor: tokens.background,
      // Geist is the UI face, bundled with the package. The family is written
      // out in full so a style that names another face, such as Roboto in a
      // layout test, does not keep looking inside this package.
      fontFamily: 'packages/quark_widgets/Geist',
      useMaterial3: true,
      // Material's desktop defaults (shrinkWrap targets, compact density) bring
      // a stock button down to 32px. A touchscreen laptop, a Chromebook or a
      // tablet asking for the desktop site all report a desktop platform, so
      // every platform keeps the 48dp touch target (#2605, #2939).
      materialTapTargetSize: MaterialTapTargetSize.padded,
      visualDensity: VisualDensity.standard,
      extensions: <ThemeExtension<dynamic>>[tokens],
      appBarTheme: AppBarTheme(
        backgroundColor: tokens.chrome,
        foregroundColor: tokens.chromeForeground,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        // Bar buttons are bordered, so they need a gap from the screen edge
        // that a bare icon's own padding used to provide.
        actionsPadding: EdgeInsets.only(right: tokens.spacingSm),
      ),
      cardTheme: CardThemeData(
        color: tokens.card,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(tokens.radiusLg),
          side: BorderSide(color: tokens.border),
        ),
        elevation: 0,
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: tokens.input,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(tokens.radiusMd),
          borderSide: BorderSide(color: tokens.outline),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(tokens.radiusMd),
          borderSide: BorderSide(color: tokens.outline),
        ),
        // [QuarkTokens.focusRingWidth], two pixels or more, not one. A keyboard user has no pointer to tell them
        // where they are, and a focused field that differs from a resting one
        // only in hue is invisible to anyone who cannot separate those two
        // colors (#2028).
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(tokens.radiusMd),
          borderSide: BorderSide(
            color: tokens.focus,
            width: tokens.focusRingWidth,
          ),
        ),
        focusedErrorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(tokens.radiusMd),
          borderSide: BorderSide(
            color: tokens.error,
            width: tokens.focusRingWidth,
          ),
        ),
        labelStyle: TextStyle(color: tokens.secondaryForeground),
        hintStyle: TextStyle(color: tokens.mutedForeground),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: tokens.primary,
          foregroundColor: tokens.primaryForeground,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(tokens.radiusMd),
          ),
        ).copyWith(side: focusRing(tokens), mouseCursor: cursor),
      ),
      elevatedButtonTheme: const ElevatedButtonThemeData(
        style: ButtonStyle(mouseCursor: cursor),
      ),
      segmentedButtonTheme: const SegmentedButtonThemeData(
        style: ButtonStyle(mouseCursor: cursor),
      ),
      floatingActionButtonTheme: const FloatingActionButtonThemeData(
        mouseCursor: cursor,
      ),
      radioTheme: const RadioThemeData(mouseCursor: cursor),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style:
            OutlinedButton.styleFrom(
              foregroundColor: tokens.secondaryForeground,
              side: BorderSide(color: tokens.border),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(tokens.radiusMd),
              ),
            ).copyWith(
              side: focusRing(tokens, resting: tokens.border),
              mouseCursor: cursor,
            ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: tokens.primary,
        ).copyWith(side: focusRing(tokens), mouseCursor: cursor),
      ),
      // Material's only focus cue for an icon button is a faint tint, and a
      // bare glyph has no edge for a tint to show against (#2604).
      iconButtonTheme: IconButtonThemeData(
        style: ButtonStyle(side: focusRing(tokens), mouseCursor: cursor),
      ),
      dividerTheme: DividerThemeData(color: tokens.border, thickness: 1),
      drawerTheme: DrawerThemeData(backgroundColor: tokens.chrome),
      listTileTheme: ListTileThemeData(
        textColor: tokens.foreground,
        iconColor: tokens.secondaryForeground,
      ),
      // An on switch is a solid accent track with the accent's foreground
      // for a thumb; a translucent accent track was 1.4:1 on a light card
      // (#2600). An off track is the input fill inside an [QuarkTokens.outline]
      // edge: the fill alone disappears on a light card.
      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) {
            return tokens.primaryForeground;
          }
          return tokens.mutedForeground;
        }),
        trackColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) return tokens.primary;
          return tokens.input;
        }),
        trackOutlineColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) return tokens.primary;
          return tokens.outline;
        }),
      ),
      checkboxTheme: CheckboxThemeData(
        mouseCursor: cursor,
        fillColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) return tokens.primary;
          return Colors.transparent;
        }),
        side: BorderSide(color: tokens.outline, width: 1.5),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(tokens.radiusSm),
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: tokens.card,
        contentTextStyle: TextStyle(color: tokens.foreground),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(tokens.radiusMd),
        ),
      ),
      menuTheme: MenuThemeData(
        style: MenuStyle(
          backgroundColor: WidgetStatePropertyAll(tokens.card),
          surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
          elevation: const WidgetStatePropertyAll(0),
          shape: WidgetStatePropertyAll(menuShape),
          padding: WidgetStatePropertyAll(menuPadding),
        ),
      ),
      popupMenuTheme: PopupMenuThemeData(
        mouseCursor: cursor,
        color: tokens.card,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        shape: menuShape,
        menuPadding: menuPadding,
      ),
      menuButtonTheme: MenuButtonThemeData(
        style: ButtonStyle(
          mouseCursor: cursor,
          // Start, not center: a centered row parks the label in the middle
          // of the menu, away from its icon.
          alignment: AlignmentDirectional.centerStart,
          // A one-line list tile is 56. A menu row stays a 48dp target.
          minimumSize: const WidgetStatePropertyAll(
            Size(64, kMinInteractiveDimension),
          ),
          iconSize: const WidgetStatePropertyAll(quarkMenuIconSize),
          // Hover focuses the row. A null side falls through to the
          // text-button focus ring, which is the blue outline on that row.
          // BorderSide.none is a real value, so the wash below is all hover
          // paints. Keyboard focus, with no pointer on the row, keeps the
          // ring (#2028, #4099).
          side: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.focused) &&
                !states.contains(WidgetState.hovered)) {
              return BorderSide(
                color: tokens.focus,
                width: tokens.focusRingWidth,
              );
            }
            return BorderSide.none;
          }),
          overlayColor: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.selected) ||
                states.contains(WidgetState.pressed)) {
              return tokens.foreground.withValues(alpha: 0.12);
            }
            if (states.contains(WidgetState.hovered) ||
                states.contains(WidgetState.focused)) {
              return tokens.foreground.withValues(alpha: 0.08);
            }
            return Colors.transparent;
          }),
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: tokens.card,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(tokens.radiusLg),
          side: BorderSide(color: tokens.border),
        ),
      ),
      iconTheme: IconThemeData(
        color: tokens.secondaryForeground,
        size: iconSize,
      ),
    );
  }

  /// The outline a button wears while it holds keyboard focus:
  /// [QuarkTokens.focusRingWidth] pixels of [QuarkTokens.focus].
  ///
  /// Material's own focus cue for a button is a faint overlay tint, which on a
  /// filled button sits on top of a color it barely differs from. The ring is
  /// [QuarkTokens.focus] rather than [QuarkTokens.primary], because classic
  /// fills buttons with ink and a ring in that same color disappears (#2028).
  /// A keyboard user needs to see where they are before they press Enter, on
  /// a sign-in form most of all.
  ///
  /// [resting] is the border the button wears the rest of the time, or null
  /// for no border at all. A button that sets its own `side` replaces the
  /// theme's, so it passes its border through here to keep the outline
  /// (#2604).
  static WidgetStateProperty<BorderSide?> focusRing(
    QuarkTokens tokens, {
    Color? resting,
  }) {
    return WidgetStateProperty.resolveWith((states) {
      if (states.contains(WidgetState.focused)) {
        return BorderSide(color: tokens.focus, width: tokens.focusRingWidth);
      }
      return resting == null ? null : BorderSide(color: resting);
    });
  }
}
