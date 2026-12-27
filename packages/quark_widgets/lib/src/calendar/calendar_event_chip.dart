import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../models/calendar_event_item.dart';
import '../theme/quark_tokens.dart';
import 'calendar_labels.dart';
import 'calendar_text_metrics.dart';

/// One event on a line: how the month grid and the all-day row list events.
///
/// An all-day event is a filled bar and a timed one a colored dot before its
/// start time, so the two differ in shape as well as color. [dense] is the
/// phone size: smaller type, and no time, which a narrow cell has no room for.
/// The color is `QuarkTokens.eventColors[item.colorIndex]`, or
/// `QuarkTokens.householdEventColor` when the index is null.
///
/// A chip that takes taps is a 48dp-tall target on a touch platform (see
/// [wantsTouchTargets]): the bar keeps its height and the space around it
/// answers too (#2939). A list too tight for that, a month cell, passes no
/// [onTap] there and takes the tap itself.
///
/// At a large text size the bar grows to hold its line rather than clip it
/// ([barHeightOf]); a list that stacks chips sizes its rows by the same.
///
/// Key prefixes: `calendar_event_<item.key>` on the chip, for example
/// `calendar_event_7_2026-09-29`, and `calendar_private_<item.key>` on the
/// lock icon of a private event (#4840).
///
/// ```dart
/// CalendarEventChip(
///   item: occurrence,
///   onTap: () => openEditor(occurrence.eventId),
/// );
/// ```
class CalendarEventChip extends StatelessWidget {
  /// Creates a chip for [item].
  const CalendarEventChip({
    required this.item,
    this.dense = false,
    this.onTap,
    super.key,
  });

  /// The occurrence to show.
  final CalendarEventItem item;

  /// Whether to draw the smaller, time-less phone chip.
  final bool dense;

  /// Called when the chip is tapped. Null leaves it inert.
  final VoidCallback? onTap;

  /// The chip's height at the regular size.
  static const double height = 22;

  /// The chip's height when [dense].
  static const double denseHeight = 18;

  /// The chip's bar height in [context]: [height], or [denseHeight] when
  /// [dense], grown to hold its line at a large text size (#4869).
  static double barHeightOf(BuildContext context, {bool dense = false}) =>
      math.max(
        dense ? denseHeight : height,
        calendarLineHeight(context, dense ? _denseFontSize : _fontSize) + 2,
      );

  static const double _fontSize = 12;
  static const double _denseFontSize = 10.5;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final color = eventColor(tokens, item.colorIndex);
    final use24Hour = MediaQuery.alwaysUse24HourFormatOf(context);
    final fontSize = dense ? _denseFontSize : _fontSize;
    final radius = BorderRadius.circular(tokens.radiusSm);
    final barHeight = barHeightOf(context, dense: dense);
    final margin = onTap != null && wantsTouchTargets(context)
        ? math.max(0.0, (kMinInteractiveDimension - barHeight) / 2)
        : 0.0;
    final time = CalendarLabels.time(
      item.start,
      use24Hour: use24Hour,
      compact: true,
    );

    return Semantics(
      button: onTap != null,
      label: [
        item.title,
        if (item.allDay) 'all day' else time,
        if (item.isPrivate) 'only you can see this',
      ].join(', '),
      excludeSemantics: true,
      // Excluding the child's semantics drops its tap too, so the node
      // carries its own, or a screen reader cannot press it (#2603).
      onTap: onTap,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          mouseCursor: WidgetStateMouseCursor.clickable,
          key: ValueKey('calendar_event_${item.key}'),
          onTap: onTap,
          borderRadius: radius,
          child: Padding(
            padding: EdgeInsets.symmetric(vertical: margin),
            child: Ink(
              height: barHeight,
              decoration: BoxDecoration(
                color: item.allDay ? color.withValues(alpha: 0.24) : null,
                borderRadius: radius,
              ),
              padding: EdgeInsets.symmetric(horizontal: dense ? 3 : 6),
              child: Row(
                children: [
                  if (!item.allDay) ...[
                    Container(
                      width: dense ? 5 : 7,
                      height: dense ? 5 : 7,
                      decoration: BoxDecoration(
                        color: color,
                        shape: BoxShape.circle,
                      ),
                    ),
                    SizedBox(width: dense ? 3 : 6),
                  ],
                  if (!item.allDay && !dense) ...[
                    Text(
                      time,
                      style: TextStyle(
                        fontSize: fontSize,
                        color: tokens.secondaryForeground,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                    const SizedBox(width: 6),
                  ],
                  if (item.isPrivate) ...[
                    Icon(
                      QuarkIcons.lock_outline,
                      key: ValueKey('calendar_private_${item.key}'),
                      size: dense ? 11 : 13,
                      color: tokens.secondaryForeground,
                    ),
                    SizedBox(width: dense ? 2 : 4),
                  ],
                  Expanded(
                    child: Text(
                      item.title,
                      maxLines: 1,
                      softWrap: false,
                      overflow: dense
                          ? TextOverflow.clip
                          : TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: fontSize,
                        fontWeight: item.allDay
                            ? FontWeight.w500
                            : FontWeight.w400,
                        color: tokens.foreground,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Whether the platform wants 48dp touch targets: the theme's platform is
/// Android, iOS or Fuchsia, and not a desktop, where a mouse does the pointing.
///
/// The calendar's dense parts ask this rather than always growing, so a
/// desktop month keeps its rows (#2939). It asks the platform and not
/// `materialTapTargetSize`, which `QuarkTheme` pads on every platform for
/// stock buttons.
bool wantsTouchTargets(BuildContext context) =>
    switch (Theme.of(context).platform) {
      TargetPlatform.android ||
      TargetPlatform.iOS ||
      TargetPlatform.fuchsia => true,
      TargetPlatform.linux ||
      TargetPlatform.macOS ||
      TargetPlatform.windows => false,
    };

/// The color an event with [colorIndex] is drawn in: one of
/// `QuarkTokens.eventColors`, or the first for an index the tokens lack. A
/// null index is the household's neutral `QuarkTokens.householdEventColor`,
/// for an event that is for several people or for everyone (#4838).
Color eventColor(QuarkTokens tokens, int? colorIndex) {
  if (colorIndex == null) return tokens.householdEventColor;
  final colors = tokens.eventColors;
  if (colors.isEmpty) return tokens.primary;
  return colorIndex >= 0 && colorIndex < colors.length
      ? colors[colorIndex]
      : colors.first;
}
