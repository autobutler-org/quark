import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../layout/quark_bar_icon_button.dart';
import '../theme/quark_tokens.dart';

/// Previous and next buttons and the name of the span on show: the lead of the
/// calendar's `QuarkAppBarBottom` row.
///
/// The caller words [title] ("September 2026", "Tue, Sep 29") and the two
/// tooltips ("Previous month", "Next week"), because only it knows which view
/// is on screen. Where [title] does not fit the row, as at a large text size,
/// it gives way to [shortTitle] ("Sep 2026") rather than wrap; one that still
/// does not fit ends in an ellipsis (#4869).
///
/// With [onTitleTap] the title is a button too, with a small chevron beside it
/// and the tooltip [titleTooltip]: the calendar opens a date picker from it
/// (#4865). It answers taps across at least 48dp of height (#2939).
///
/// [showArrows] false leaves the previous and next buttons out, for a caller
/// that offers them in a menu instead.
///
/// Key prefixes: `calendar_prev` and `calendar_next` on the buttons, and
/// `calendar_jump_to_date` on the title when it is a button.
///
/// ```dart
/// CalendarPeriodHeader(
///   title: 'September 2026',
///   shortTitle: 'Sep 2026',
///   previousTooltip: 'Previous month',
///   nextTooltip: 'Next month',
///   onPrevious: controller.previous,
///   onNext: controller.next,
///   onTitleTap: pickDate,
/// );
/// ```
class CalendarPeriodHeader extends StatelessWidget {
  /// Creates a header titled [title].
  const CalendarPeriodHeader({
    required this.title,
    required this.onPrevious,
    required this.onNext,
    this.shortTitle,
    this.previousTooltip = 'Previous',
    this.nextTooltip = 'Next',
    this.onTitleTap,
    this.titleTooltip = 'Go to a date',
    this.showArrows = true,
    super.key,
  });

  /// The span on show, already worded.
  final String title;

  /// A shorter wording of [title], shown where [title] does not fit. Null
  /// keeps [title].
  final String? shortTitle;

  /// Called by the previous button.
  final VoidCallback? onPrevious;

  /// Called by the next button.
  final VoidCallback? onNext;

  /// The previous button's tooltip and accessible name.
  final String previousTooltip;

  /// The next button's tooltip and accessible name.
  final String nextTooltip;

  /// Called when the title is tapped. Null leaves the title plain text.
  final VoidCallback? onTitleTap;

  /// The title button's tooltip, shown only with [onTitleTap].
  final String titleTooltip;

  /// Whether the previous and next buttons show. False leaves the row to the
  /// title, for a caller that offers them elsewhere: a phone's menu at a
  /// large text size, where the row has no room for both (#4869).
  final bool showArrows;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final text = LayoutBuilder(
      builder: (context, constraints) {
        final style = DefaultTextStyle.of(context).style.merge(
          TextStyle(
            fontSize: 17,
            fontWeight: FontWeight.w600,
            letterSpacing: -0.1,
            color: tokens.foreground,
          ),
        );
        final short = shortTitle;
        return Text(
          short == null || _fits(context, title, style, constraints.maxWidth)
              ? title
              : short,
          maxLines: 1,
          softWrap: false,
          overflow: TextOverflow.ellipsis,
          style: style,
        );
      },
    );
    return Row(
      spacing: tokens.spacingSm,
      children: [
        if (showArrows) ...[
          QuarkBarIconButton(
            key: const ValueKey('calendar_prev'),
            icon: QuarkIcons.chevron_left,
            tooltip: previousTooltip,
            onPressed: onPrevious,
          ),
          QuarkBarIconButton(
            key: const ValueKey('calendar_next'),
            icon: QuarkIcons.chevron_right,
            tooltip: nextTooltip,
            onPressed: onNext,
          ),
        ],
        Flexible(
          child: onTitleTap == null
              ? Semantics(header: true, child: text)
              : Tooltip(
                  message: titleTooltip,
                  child: InkWell(
                    mouseCursor: WidgetStateMouseCursor.clickable,
                    key: const ValueKey('calendar_jump_to_date'),
                    onTap: onTitleTap,
                    borderRadius: BorderRadius.circular(tokens.radiusMd),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(
                        minHeight: kMinInteractiveDimension,
                      ),
                      child: Padding(
                        padding: EdgeInsets.symmetric(
                          horizontal: tokens.spacingSm,
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          spacing: tokens.spacingXs,
                          children: [
                            Flexible(
                              child: Semantics(
                                header: true,
                                button: true,
                                child: text,
                              ),
                            ),
                            Icon(
                              QuarkIcons.expand_more,
                              size: 20,
                              color: tokens.mutedForeground,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
        ),
      ],
    );
  }

  /// Whether [text] in [style] fits on one line [width] wide.
  static bool _fits(
    BuildContext context,
    String text,
    TextStyle style,
    double width,
  ) {
    final painter = TextPainter(
      text: TextSpan(text: text, style: style),
      textScaler: MediaQuery.textScalerOf(context),
      textDirection: Directionality.of(context),
      maxLines: 1,
    )..layout();
    final fits = painter.width <= width;
    painter.dispose();
    return fits;
  }
}
