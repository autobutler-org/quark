import 'dart:ui' show SemanticsHitTestBehavior;

import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../models/calendar_event_item.dart';
import '../../theme/quark_tokens.dart';
import '../calendar_event_chip.dart';
import '../calendar_event_people.dart';
import '../calendar_labels.dart';
import 'time_grid_event_semantics.dart';

/// One timed event drawn as a block on `CalendarTimeGrid`'s timeline.
///
/// What it shows depends on the room it has: a short block is one line (title
/// and time side by side), a tall one adds the location, and a [narrow] one
/// (a week column on a phone) has room for its title alone. A block with room
/// for a third line shows whose the event is as avatars (#4835). The accessible
/// label always carries the title, the times, and the location.
///
/// A [preview] block is the one a drag in flight draws where the event would
/// land: lifted off the timeline, and keyed apart from the event itself.
///
/// Key prefixes: `calendar_event_<item.key>` on the block,
/// `calendar_private_<item.key>` on a private event's lock icon (#4840), or
/// `calendar_drag_preview` on a [preview].
class TimeGridEventBlock extends StatelessWidget {
  /// Creates the block for [item], [height] pixels tall.
  const TimeGridEventBlock({
    required this.item,
    required this.height,
    this.narrow = false,
    this.autofocus = false,
    this.preview = false,
    this.onTap,
    super.key,
  });

  /// The occurrence to draw.
  final CalendarEventItem item;

  /// The block's height, from its duration.
  final double height;

  /// Whether the block is too narrow for anything but its title.
  final bool narrow;

  /// Whether the block takes the focus when it first shows, if nothing else
  /// has it: how a block moved from the keyboard keeps the focus when the
  /// move lands it in another column.
  final bool autofocus;

  /// Whether this is a drag's preview rather than the event itself.
  final bool preview;

  /// Called when the block is tapped.
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final color = eventColor(tokens, item.colorIndex);
    final use24Hour = MediaQuery.alwaysUse24HourFormatOf(context);
    final range = CalendarLabels.timeRange(
      item.start,
      item.end,
      use24Hour: use24Hour,
    );
    final radius = BorderRadius.circular(tokens.radiusMd);
    final oneLine = height < 40 && !narrow;
    final showLocation = !narrow && item.location.isNotEmpty && height >= 64;
    final showPeople = !narrow && item.people.isNotEmpty && height >= 56;
    final forWhom = CalendarLabels.forPeople(
      item.people,
      household: item.household,
    );
    final showReminder = !narrow && oneLine && item.reminderMinutes != null;

    final reader = TimeGridEventSemantics.maybeOf(context);
    final title = Text(
      item.title,
      maxLines: narrow ? 3 : 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        fontSize: narrow ? 11 : 13,
        fontWeight: FontWeight.w600,
        height: 1.25,
        color: tokens.foreground,
      ),
    );
    final meta = TextStyle(fontSize: 12, color: tokens.secondaryForeground);

    return Semantics(
      button: onTap != null,
      label: [
        item.title,
        range,
        if (item.location.isNotEmpty) item.location,
        if (forWhom.isNotEmpty) forWhom,
        if (item.isPrivate) 'only you can see this',
      ].join(', '),
      hint: reader?.hint,
      customSemanticsActions: reader?.actions,
      excludeSemantics: true,
      // Excluding the child's semantics drops its tap too, so the node
      // carries its own, or a screen reader cannot press it (#2603).
      onTap: onTap,
      // Same as an empty hour: a tap target that also takes the pointer
      // turns a flick into Edit event on the web (#3251).
      hitTestBehavior: SemanticsHitTestBehavior.transparent,
      child: Material(
        color: Color.alphaBlend(color.withValues(alpha: 0.2), tokens.card),
        shape: RoundedRectangleBorder(
          borderRadius: radius,
          side: BorderSide(color: color.withValues(alpha: 0.5)),
        ),
        clipBehavior: Clip.antiAlias,
        elevation: preview ? 4 : 0,
        child: InkWell(
          mouseCursor: WidgetStateMouseCursor.clickable,
          key: ValueKey(
            preview ? 'calendar_drag_preview' : 'calendar_event_${item.key}',
          ),
          autofocus: autofocus,
          onTap: onTap,
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: narrow ? 4 : 10,
              vertical: oneLine ? 0 : (narrow ? 3 : 5),
            ),
            child: oneLine
                ? Row(
                    spacing: tokens.spacingSm,
                    children: [
                      if (item.isPrivate)
                        Icon(
                          QuarkIcons.lock_outline,
                          key: ValueKey('calendar_private_${item.key}'),
                          size: 13,
                          color: tokens.secondaryForeground,
                        ),
                      Flexible(child: title),
                      Flexible(
                        child: Text(
                          range,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: meta,
                        ),
                      ),
                      if (showReminder) ...[
                        const Spacer(),
                        Icon(
                          QuarkIcons.notifications_outlined,
                          size: 13,
                          color: tokens.secondaryForeground,
                        ),
                      ],
                    ],
                  )
                // A block shorter than its lines clips them rather than
                // overflowing: the label above still reads them all.
                : OverflowBox(
                    alignment: Alignment.topLeft,
                    minHeight: 0,
                    maxHeight: double.infinity,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: 1,
                      children: [
                        if (item.isPrivate)
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            spacing: narrow ? 2 : 4,
                            children: [
                              Padding(
                                padding: const EdgeInsets.only(top: 1.5),
                                child: Icon(
                                  QuarkIcons.lock_outline,
                                  key: ValueKey('calendar_private_${item.key}'),
                                  size: narrow ? 11 : 13,
                                  color: tokens.secondaryForeground,
                                ),
                              ),
                              Flexible(child: title),
                            ],
                          )
                        else
                          title,
                        if (!narrow)
                          Text(
                            range,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: meta,
                          ),
                        if (showLocation)
                          Row(
                            spacing: 4,
                            children: [
                              Icon(
                                QuarkIcons.location_on_outlined,
                                size: 13,
                                color: tokens.secondaryForeground,
                              ),
                              Flexible(
                                child: Text(
                                  item.location,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: meta,
                                ),
                              ),
                            ],
                          ),
                        if (showPeople)
                          Padding(
                            padding: const EdgeInsets.only(top: 2),
                            child: CalendarEventPeople(
                              people: item.people,
                              size: 18,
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
