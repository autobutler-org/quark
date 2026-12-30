import 'dart:ui' show lerpDouble;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:material_ui/material_ui.dart';

import '../layout/quark_chrome.dart';

/// The design tokens every Quark widget draws from: colors, corner radii, and
/// a spacing scale.
///
/// Tokens are values, not constants, so they can be edited at runtime — the
/// widget gallery's theme panel rebuilds the whole app from an edited
/// [QuarkTokens]. A widget that hardcodes a color instead of reading a token
/// stops following the panel, which is how you spot it.
///
/// Reach them through the theme:
///
/// ```dart
/// final tokens = QuarkTokens.of(context);
/// Container(
///   color: tokens.card,
///   padding: EdgeInsets.all(tokens.spacingMd),
/// );
/// ```
///
/// [QuarkTokens.dark] and [QuarkTokens.light] are the two everyday sets the
/// app ships, and what the `classic` theme color yields. Every other theme
/// color derives a set of its own; see `QuarkThemeColor.tokensFor`.
/// [QuarkTokens.highContrastDark] and [QuarkTokens.highContrastLight] replace
/// them for someone who asks for more contrast; a theme color other than
/// `classic` recolors their accent and nothing else, through
/// `QuarkThemeColor.tokensFor(brightness, highContrast: true)`.
@immutable
class QuarkTokens extends ThemeExtension<QuarkTokens> {
  /// Creates a token set. Every value is required so a new token cannot be
  /// silently defaulted into a theme that has not been designed for it.
  const QuarkTokens({
    required this.background,
    required this.card,
    required this.sidebar,
    required this.border,
    required this.outline,
    required this.input,
    required this.mutedForeground,
    required this.secondaryForeground,
    required this.foreground,
    required this.cardForeground,
    required this.primary,
    required this.primaryForeground,
    required this.focus,
    required this.chrome,
    required this.chromeBorder,
    required this.chromeForeground,
    required this.chromeSecondaryForeground,
    required this.chromeMutedForeground,
    required this.chromePrimary,
    required this.error,
    required this.errorForeground,
    required this.warning,
    required this.success,
    required this.radiusSm,
    required this.radiusMd,
    required this.radiusLg,
    required this.spacingXs,
    required this.spacingSm,
    required this.spacingMd,
    required this.spacingLg,
    required this.spacingXl,
    required this.focusRingWidth,
    required this.eventColors,
    required this.householdEventColor,
    required this.holidaySurface,
    required this.holidayBorder,
    required this.holidayForeground,
  });

  /// The page behind every surface, used as the scaffold background.
  final Color background;

  /// The surface color for cards, dialogs, menus, and snack bars.
  final Color card;

  /// The recessed content surface: side panels, list headers, and strips.
  ///
  /// The app bar and the drawer were drawn in it too, and still match it in
  /// the shipped sets, but they read [chrome] now.
  final Color sidebar;

  /// Decorative hairlines: dividers, and the edges of cards, menus and
  /// dialogs. WCAG 1.4.11 exempts these, so they stay quiet; a boundary that
  /// identifies a control uses [outline].
  final Color border;

  /// The boundary of a control that has nothing else to show where it is:
  /// unfocused text fields, checkbox sides and an off switch's track. It
  /// clears 3:1 on every content surface (WCAG 1.4.11, #2600).
  final Color outline;

  /// The fill behind text fields and other editable inputs.
  final Color input;

  /// De-emphasized text: hints, placeholders, and disabled labels.
  final Color mutedForeground;

  /// Secondary text and icons — labels, captions, and icon buttons.
  final Color secondaryForeground;

  /// Primary body text on [background].
  final Color foreground;

  /// Primary body text on [card].
  final Color cardForeground;

  /// The accent: filled buttons, selection, and links.
  ///
  /// Classic ships this as ink, the product site's filled-button color.
  /// Nobody picks it. A `QuarkThemeColor` other than classic derives it from
  /// the picked hue so that it stands out from the content surfaces and from
  /// [chrome] alike. Keyboard focus is [focus], not this: a ring drawn in the
  /// button's own fill disappears on an ink button.
  final Color primary;

  /// Text and icons drawn on top of [primary].
  final Color primaryForeground;

  /// The keyboard focus ring, on fields, buttons, and other controls.
  ///
  /// It is not [primary]. Classic draws filled buttons in ink, and a ring in
  /// that same color is invisible on them (#2028). The product site uses a
  /// blue that stays off the fill.
  final Color focus;

  /// The surface of the chrome: the app bar and the navigation drawer.
  ///
  /// The shipped sets give it the same color as [sidebar]. A derived theme
  /// color makes it clearly colored, which is why text on it has tokens of
  /// its own; [onChrome] swaps them in for a widget that sits on it.
  final Color chrome;

  /// Hairlines on [chrome]: the bar's edge, and the outline of a bar button.
  final Color chromeBorder;

  /// Primary text on [chrome], such as the page name beside the brand badge.
  final Color chromeForeground;

  /// Secondary text and icons on [chrome]: bar buttons and their labels.
  final Color chromeSecondaryForeground;

  /// De-emphasized text on [chrome]: hints and disabled bar buttons.
  final Color chromeMutedForeground;

  /// The accent as drawn on [chrome]: the brand badge, a selected chip, the
  /// active drawer row. [primaryForeground] is legible on it too.
  ///
  /// The shipped sets give it the color of [primary]. On same-hue chrome a
  /// derived theme pushes it further than [primary] has to go.
  final Color chromePrimary;

  /// The error accent for destructive actions and failure states.
  final Color error;

  /// Text and icons drawn on top of [error].
  ///
  /// This sits on the error fill, so it has to contrast with [error] rather
  /// than tint toward it: a lighter shade of the same red reads as a disabled
  /// label on a destructive button (#1789).
  final Color errorForeground;

  /// The warning accent for non-blocking problems.
  final Color warning;

  /// The success accent for completed actions.
  final Color success;

  /// The tight corner radius, for checkboxes and other small controls.
  final double radiusSm;

  /// The default corner radius, for buttons, inputs, and menus.
  final double radiusMd;

  /// The generous corner radius, for cards and dialogs.
  final double radiusLg;

  /// The tightest gap in the spacing scale.
  final double spacingXs;

  /// A small gap: between an icon and its label, or between chips.
  final double spacingSm;

  /// The default gap: padding inside a card, between form rows.
  final double spacingMd;

  /// A large gap: between sections of a page.
  final double spacingLg;

  /// The widest gap in the spacing scale, for page-level margins.
  final double spacingXl;

  /// How thick, in logical pixels, the outline a control wears while it holds
  /// keyboard focus is. The high-contrast sets draw it heavier.
  final double focusRingWidth;

  /// The colors a person can give a calendar event, in the order the picker
  /// offers them. The first is every event's default: a blue of its own, which
  /// does not follow the theme color. An event stores its index, so reordering
  /// these recolors saved events. They also color the device tags in Files,
  /// whose outline is the only cue left when a tag is squeezed, so each is at
  /// least 3:1 on [card] (#3936).
  final List<Color> eventColors;

  /// The neutral color of an event left to its people that is for several
  /// of them or for the whole household (#4838), where [eventColors] are each
  /// one person's. A stone gray well apart from slate in lightness, so it
  /// does not pass for a person's color, and at least 3:1 on [card].
  final Color householdEventColor;

  /// The quiet recessed background fill of a read-only public holiday chip or
  /// banner (#4887), distinct from household [eventColors] and
  /// [householdEventColor].
  final Color holidaySurface;

  /// The hairline outline of a read-only public holiday pill (#4887), clearing
  /// WCAG 1.4.11 non-text contrast (3:1) against every content surface.
  final Color holidayBorder;

  /// The secondary-weight text and icon color inside a public holiday pill or
  /// banner (#4887), clearing WCAG AA (4.5:1) on [holidaySurface] and every
  /// content surface, and WCAG AAA (7:1) in high-contrast sets.
  final Color holidayForeground;

  /// The dark token set, and Quark's default appearance.
  ///
  /// Held to WCAG AA (#2600): every text token, the status colors included,
  /// is at least 4.5:1 on every surface it is drawn on, text on a fill is
  /// 4.5:1 on that fill, and [outline] and the accent are 3:1.
  static const QuarkTokens dark = QuarkTokens(
    background: Color(0xFF161615),
    card: Color(0xFF1D1D1B),
    sidebar: Color(0xFF252523),
    border: Color(0xFF2D2C29),
    // The site's strong border is about 1.4:1 on these surfaces. A control
    // boundary has to clear 3:1, so this is that border lightened until it does.
    outline: Color(0xFF73726F),
    input: Color(0xFF252523),
    mutedForeground: Color(0xFF9C9A94),
    secondaryForeground: Color(0xFFD6D5D0),
    foreground: Color(0xFFF2F1EE),
    cardForeground: Color(0xFFF2F1EE),
    primary: Color(0xFFF2F1EE),
    primaryForeground: Color(0xFF161615),
    focus: Color(0xFF8CC7EE),
    chrome: Color(0xFF161615),
    chromeBorder: Color(0xFF2D2C29),
    chromeForeground: Color(0xFFF2F1EE),
    chromeSecondaryForeground: Color(0xFFD6D5D0),
    chromeMutedForeground: Color(0xFF9C9A94),
    chromePrimary: Color(0xFFF2F1EE),
    // Lightened from #EF4444, which fell under 4.5:1 on the sunken surface.
    error: Color(0xFFF15656),
    errorForeground: Color(0xFF161615),
    warning: Color(0xFFF59E0B),
    success: Color(0xFF10B981),
    radiusSm: 4,
    radiusMd: 6,
    radiusLg: 12,
    spacingXs: 4,
    spacingSm: 8,
    spacingMd: 16,
    spacingLg: 24,
    spacingXl: 32,
    focusRingWidth: 2,
    eventColors: [
      Color(0xFF0EA5E9), // sky
      Color(0xFF10B981), // green
      Color(0xFFF59E0B), // amber
      Color(0xFF8B5CF6), // violet
      Color(0xFFF43F5E), // rose
      Color(0xFF94A3B8), // slate
    ],
    householdEventColor: Color(0xFFD6D3D1), // stone, lighter than slate
    holidaySurface: Color(0xFF222428),
    holidayBorder: Color(0xFF767D89),
    holidayForeground: Color(0xFFD2D6DC),
  );

  /// The light token set, held to the same targets as [dark].
  static const QuarkTokens light = QuarkTokens(
    background: Color(0xFFF7F6F3),
    card: Color(0xFFFFFFFF),
    sidebar: Color(0xFFEFEEE9),
    border: Color(0xFFE6E4DE),
    // The site's strong border is about 1.5:1 on white. A control boundary
    // has to clear 3:1, so this is that border darkened until it does.
    outline: Color(0xFF86847F),
    input: Color(0xFFFFFFFF),
    mutedForeground: Color(0xFF6A6964),
    secondaryForeground: Color(0xFF2F3437),
    foreground: Color(0xFF111111),
    cardForeground: Color(0xFF111111),
    primary: Color(0xFF111111),
    primaryForeground: Color(0xFFFFFFFF),
    focus: Color(0xFF1F6C9F),
    chrome: Color(0xFFF7F6F3),
    chromeBorder: Color(0xFFE6E4DE),
    chromeForeground: Color(0xFF111111),
    chromeSecondaryForeground: Color(0xFF2F3437),
    chromeMutedForeground: Color(0xFF6A6964),
    chromePrimary: Color(0xFF111111),
    error: Color(0xFFB91C1C),
    errorForeground: Color(0xFFFFFFFF),
    // Darkened from #9A4A07, which fell under 4.5:1 on a warning-tinted sunken
    // surface.
    warning: Color(0xFF944707),
    success: Color(0xFF047857),
    radiusSm: 4,
    radiusMd: 6,
    radiusLg: 12,
    spacingXs: 4,
    spacingSm: 8,
    spacingMd: 16,
    spacingLg: 24,
    spacingXl: 32,
    focusRingWidth: 2,
    eventColors: [
      Color(0xFF0284C7), // sky, darker so its outline is 3:1 on white (#3936)
      Color(0xFF059669), // green
      Color(0xFFD97706), // amber
      Color(0xFF7C3AED), // violet
      Color(0xFFE11D48), // rose
      Color(0xFF64748B), // slate
    ],
    householdEventColor: Color(0xFF44403C), // stone, darker than slate
    holidaySurface: Color(0xFFF1F2F4),
    holidayBorder: Color(0xFF7A828F),
    holidayForeground: Color(0xFF3B424D),
  );

  /// The high-contrast dark set, for someone who has asked for more contrast.
  ///
  /// Aims for WCAG AAA: every text token is at least 7:1 on every surface,
  /// borders are at least 3:1, and the focus ring is heavier. This is the
  /// `classic` set. Another theme color swaps in an accent of its own hue,
  /// held to the same 7:1, and leaves the surfaces neutral: a tinted surface
  /// costs contrast.
  static const QuarkTokens highContrastDark = QuarkTokens(
    background: Color(0xFF161615),
    card: Color(0xFF1D1D1B),
    sidebar: Color(0xFF252523),
    border: Color(0xFFA3A3A3),
    outline: Color(0xFFA3A3A3),
    input: Color(0xFF252523),
    mutedForeground: Color(0xFFCCCCCC),
    secondaryForeground: Color(0xFFE5E5E5),
    foreground: Color(0xFFFFFFFF),
    cardForeground: Color(0xFFFFFFFF),
    primary: Color(0xFF7DD3FC),
    primaryForeground: Color(0xFF000000),
    focus: Color(0xFF8CC7EE),
    chrome: Color(0xFF161615),
    chromeBorder: Color(0xFFA3A3A3),
    chromeForeground: Color(0xFFFFFFFF),
    chromeSecondaryForeground: Color(0xFFE5E5E5),
    chromeMutedForeground: Color(0xFFCCCCCC),
    chromePrimary: Color(0xFF7DD3FC),
    error: Color(0xFFFF9C9C),
    errorForeground: Color(0xFF000000),
    warning: Color(0xFFFFD54F),
    success: Color(0xFF6EE7B7),
    radiusSm: 4,
    radiusMd: 6,
    radiusLg: 12,
    spacingXs: 4,
    spacingSm: 8,
    spacingMd: 16,
    spacingLg: 24,
    spacingXl: 32,
    focusRingWidth: 3,
    eventColors: [
      Color(0xFF0EA5E9), // sky
      Color(0xFF10B981), // green
      Color(0xFFF59E0B), // amber
      Color(0xFF8B5CF6), // violet
      Color(0xFFF43F5E), // rose
      Color(0xFF94A3B8), // slate
    ],
    householdEventColor: Color(0xFFD6D3D1), // stone, lighter than slate
    holidaySurface: Color(0xFF202226),
    holidayBorder: Color(0xFFA8B0BC),
    holidayForeground: Color(0xFFECEFF4),
  );

  /// The high-contrast light set, for someone who has asked for more
  /// contrast. Held to the same targets as [highContrastDark].
  static const QuarkTokens highContrastLight = QuarkTokens(
    background: Color(0xFFF7F6F3),
    card: Color(0xFFFFFFFF),
    sidebar: Color(0xFFEFEEE9),
    border: Color(0xFF595959),
    outline: Color(0xFF595959),
    input: Color(0xFFFFFFFF),
    mutedForeground: Color(0xFF404040),
    secondaryForeground: Color(0xFF262626),
    foreground: Color(0xFF000000),
    cardForeground: Color(0xFF000000),
    primary: Color(0xFF00436E),
    primaryForeground: Color(0xFFFFFFFF),
    focus: Color(0xFF1F6C9F),
    chrome: Color(0xFFF7F6F3),
    chromeBorder: Color(0xFF595959),
    chromeForeground: Color(0xFF000000),
    chromeSecondaryForeground: Color(0xFF262626),
    chromeMutedForeground: Color(0xFF404040),
    chromePrimary: Color(0xFF00436E),
    error: Color(0xFF9F0000),
    errorForeground: Color(0xFFFFFFFF),
    warning: Color(0xFF7A4A00),
    success: Color(0xFF00603A),
    radiusSm: 4,
    radiusMd: 6,
    radiusLg: 12,
    spacingXs: 4,
    spacingSm: 8,
    spacingMd: 16,
    spacingLg: 24,
    spacingXl: 32,
    focusRingWidth: 3,
    eventColors: [
      Color(0xFF0284C7), // sky, darker so its outline is 3:1 on white (#3936)
      Color(0xFF059669), // green
      Color(0xFFD97706), // amber
      Color(0xFF7C3AED), // violet
      Color(0xFFE11D48), // rose
      Color(0xFF64748B), // slate
    ],
    householdEventColor: Color(0xFF44403C), // stone, darker than slate
    holidaySurface: Color(0xFFEFF1F4),
    holidayBorder: Color(0xFF4B525E),
    holidayForeground: Color(0xFF1F242B),
  );

  /// The tokens attached to the nearest [Theme], falling back to [dark] when a
  /// widget is rendered under a bare [ThemeData] (a test, or a host app that
  /// has not adopted [QuarkTheme]).
  ///
  /// Under a [QuarkChrome] the result is [onChrome], so a widget placed in the
  /// app bar or the drawer reads chrome colors without knowing where it is.
  static QuarkTokens of(BuildContext context) {
    final tokens = Theme.of(context).extension<QuarkTokens>() ?? dark;
    return QuarkChrome.isOn(context) ? tokens.onChrome : tokens;
  }

  /// These tokens as a widget sitting on [chrome] should read them: text,
  /// hairlines and the accent swapped for their chrome counterparts,
  /// everything else as it is.
  ///
  /// The surfaces stay, [input] included: a bar button keeps the content's
  /// input fill, and chrome text is legible on it as well. For the shipped
  /// sets this is the same set, so the classic look does not move.
  QuarkTokens get onChrome => copyWith(
    border: chromeBorder,
    foreground: chromeForeground,
    cardForeground: chromeForeground,
    secondaryForeground: chromeSecondaryForeground,
    mutedForeground: chromeMutedForeground,
    primary: chromePrimary,
  );

  /// The background of the reader's own chat messages (#5985): the accent over
  /// [background], enough of it to tell them apart at a glance.
  Color get ownMessage =>
      Color.alphaBlend(primary.withValues(alpha: 0.24), background);

  /// These tokens as a widget sitting on [ownMessage] should read them. Muted
  /// text, the accent and warnings fall under 4.5:1 there, so each moves toward
  /// [foreground].
  QuarkTokens get onOwnMessage => copyWith(
    mutedForeground: Color.lerp(secondaryForeground, foreground, 0.5),
    secondaryForeground: Color.lerp(secondaryForeground, foreground, 0.5),
    primary: Color.lerp(primary, foreground, 0.5),
    warning: Color.lerp(warning, foreground, 0.4),
  );

  @override
  QuarkTokens copyWith({
    Color? background,
    Color? card,
    Color? sidebar,
    Color? border,
    Color? outline,
    Color? input,
    Color? mutedForeground,
    Color? secondaryForeground,
    Color? foreground,
    Color? cardForeground,
    Color? primary,
    Color? primaryForeground,
    Color? focus,
    Color? chrome,
    Color? chromeBorder,
    Color? chromeForeground,
    Color? chromeSecondaryForeground,
    Color? chromeMutedForeground,
    Color? chromePrimary,
    Color? error,
    Color? errorForeground,
    Color? warning,
    Color? success,
    double? radiusSm,
    double? radiusMd,
    double? radiusLg,
    double? spacingXs,
    double? spacingSm,
    double? spacingMd,
    double? spacingLg,
    double? spacingXl,
    double? focusRingWidth,
    List<Color>? eventColors,
    Color? householdEventColor,
    Color? holidaySurface,
    Color? holidayBorder,
    Color? holidayForeground,
  }) {
    return QuarkTokens(
      background: background ?? this.background,
      card: card ?? this.card,
      sidebar: sidebar ?? this.sidebar,
      border: border ?? this.border,
      outline: outline ?? this.outline,
      input: input ?? this.input,
      mutedForeground: mutedForeground ?? this.mutedForeground,
      secondaryForeground: secondaryForeground ?? this.secondaryForeground,
      foreground: foreground ?? this.foreground,
      cardForeground: cardForeground ?? this.cardForeground,
      primary: primary ?? this.primary,
      primaryForeground: primaryForeground ?? this.primaryForeground,
      focus: focus ?? this.focus,
      chrome: chrome ?? this.chrome,
      chromeBorder: chromeBorder ?? this.chromeBorder,
      chromeForeground: chromeForeground ?? this.chromeForeground,
      chromeSecondaryForeground:
          chromeSecondaryForeground ?? this.chromeSecondaryForeground,
      chromeMutedForeground:
          chromeMutedForeground ?? this.chromeMutedForeground,
      chromePrimary: chromePrimary ?? this.chromePrimary,
      error: error ?? this.error,
      errorForeground: errorForeground ?? this.errorForeground,
      warning: warning ?? this.warning,
      success: success ?? this.success,
      radiusSm: radiusSm ?? this.radiusSm,
      radiusMd: radiusMd ?? this.radiusMd,
      radiusLg: radiusLg ?? this.radiusLg,
      spacingXs: spacingXs ?? this.spacingXs,
      spacingSm: spacingSm ?? this.spacingSm,
      spacingMd: spacingMd ?? this.spacingMd,
      spacingLg: spacingLg ?? this.spacingLg,
      spacingXl: spacingXl ?? this.spacingXl,
      focusRingWidth: focusRingWidth ?? this.focusRingWidth,
      eventColors: eventColors ?? this.eventColors,
      householdEventColor: householdEventColor ?? this.householdEventColor,
      holidaySurface: holidaySurface ?? this.holidaySurface,
      holidayBorder: holidayBorder ?? this.holidayBorder,
      holidayForeground: holidayForeground ?? this.holidayForeground,
    );
  }

  @override
  QuarkTokens lerp(covariant QuarkTokens? other, double t) {
    if (other == null) return this;
    return QuarkTokens(
      background: Color.lerp(background, other.background, t)!,
      card: Color.lerp(card, other.card, t)!,
      sidebar: Color.lerp(sidebar, other.sidebar, t)!,
      border: Color.lerp(border, other.border, t)!,
      outline: Color.lerp(outline, other.outline, t)!,
      input: Color.lerp(input, other.input, t)!,
      mutedForeground: Color.lerp(mutedForeground, other.mutedForeground, t)!,
      secondaryForeground: Color.lerp(
        secondaryForeground,
        other.secondaryForeground,
        t,
      )!,
      foreground: Color.lerp(foreground, other.foreground, t)!,
      cardForeground: Color.lerp(cardForeground, other.cardForeground, t)!,
      primary: Color.lerp(primary, other.primary, t)!,
      primaryForeground: Color.lerp(
        primaryForeground,
        other.primaryForeground,
        t,
      )!,
      focus: Color.lerp(focus, other.focus, t)!,
      chrome: Color.lerp(chrome, other.chrome, t)!,
      chromeBorder: Color.lerp(chromeBorder, other.chromeBorder, t)!,
      chromeForeground: Color.lerp(
        chromeForeground,
        other.chromeForeground,
        t,
      )!,
      chromeSecondaryForeground: Color.lerp(
        chromeSecondaryForeground,
        other.chromeSecondaryForeground,
        t,
      )!,
      chromeMutedForeground: Color.lerp(
        chromeMutedForeground,
        other.chromeMutedForeground,
        t,
      )!,
      chromePrimary: Color.lerp(chromePrimary, other.chromePrimary, t)!,
      error: Color.lerp(error, other.error, t)!,
      errorForeground: Color.lerp(errorForeground, other.errorForeground, t)!,
      warning: Color.lerp(warning, other.warning, t)!,
      success: Color.lerp(success, other.success, t)!,
      radiusSm: lerpDouble(radiusSm, other.radiusSm, t)!,
      radiusMd: lerpDouble(radiusMd, other.radiusMd, t)!,
      radiusLg: lerpDouble(radiusLg, other.radiusLg, t)!,
      spacingXs: lerpDouble(spacingXs, other.spacingXs, t)!,
      spacingSm: lerpDouble(spacingSm, other.spacingSm, t)!,
      spacingMd: lerpDouble(spacingMd, other.spacingMd, t)!,
      spacingLg: lerpDouble(spacingLg, other.spacingLg, t)!,
      spacingXl: lerpDouble(spacingXl, other.spacingXl, t)!,
      focusRingWidth: lerpDouble(focusRingWidth, other.focusRingWidth, t)!,
      // Pairs up by index; a set longer than the other keeps its extras as
      // they are rather than fading them to nothing.
      eventColors: [
        for (var i = 0; i < eventColors.length; i++)
          i < other.eventColors.length
              ? Color.lerp(eventColors[i], other.eventColors[i], t)!
              : eventColors[i],
      ],
      householdEventColor: Color.lerp(
        householdEventColor,
        other.householdEventColor,
        t,
      )!,
      holidaySurface: Color.lerp(holidaySurface, other.holidaySurface, t)!,
      holidayBorder: Color.lerp(holidayBorder, other.holidayBorder, t)!,
      holidayForeground: Color.lerp(
        holidayForeground,
        other.holidayForeground,
        t,
      )!,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is QuarkTokens &&
        other.background == background &&
        other.card == card &&
        other.sidebar == sidebar &&
        other.border == border &&
        other.outline == outline &&
        other.input == input &&
        other.mutedForeground == mutedForeground &&
        other.secondaryForeground == secondaryForeground &&
        other.foreground == foreground &&
        other.cardForeground == cardForeground &&
        other.primary == primary &&
        other.primaryForeground == primaryForeground &&
        other.focus == focus &&
        other.chrome == chrome &&
        other.chromeBorder == chromeBorder &&
        other.chromeForeground == chromeForeground &&
        other.chromeSecondaryForeground == chromeSecondaryForeground &&
        other.chromeMutedForeground == chromeMutedForeground &&
        other.chromePrimary == chromePrimary &&
        other.error == error &&
        other.errorForeground == errorForeground &&
        other.warning == warning &&
        other.success == success &&
        other.radiusSm == radiusSm &&
        other.radiusMd == radiusMd &&
        other.radiusLg == radiusLg &&
        other.spacingXs == spacingXs &&
        other.spacingSm == spacingSm &&
        other.spacingMd == spacingMd &&
        other.spacingLg == spacingLg &&
        other.spacingXl == spacingXl &&
        other.focusRingWidth == focusRingWidth &&
        listEquals(other.eventColors, eventColors) &&
        other.householdEventColor == householdEventColor &&
        other.holidaySurface == holidaySurface &&
        other.holidayBorder == holidayBorder &&
        other.holidayForeground == holidayForeground;
  }

  @override
  int get hashCode => Object.hashAll([
    background,
    card,
    sidebar,
    border,
    outline,
    input,
    mutedForeground,
    secondaryForeground,
    foreground,
    cardForeground,
    primary,
    primaryForeground,
    focus,
    chrome,
    chromeBorder,
    chromeForeground,
    chromeSecondaryForeground,
    chromeMutedForeground,
    chromePrimary,
    error,
    errorForeground,
    warning,
    success,
    radiusSm,
    radiusMd,
    radiusLg,
    spacingXs,
    spacingSm,
    spacingMd,
    spacingLg,
    spacingXl,
    focusRingWidth,
    Object.hashAll(eventColors),
    householdEventColor,
    holidaySurface,
    holidayBorder,
    holidayForeground,
  ]);
}
