import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../layout/quark_bar_icon_button.dart';
import '../theme/quark_tokens.dart';

/// Previous and next buttons and the name of the span on show: the lead of the
/// calendar's `QuarkAppBarBottom` row.
///
/// The caller words [title] ("September 2026", "Tue, Sep 29") and the two
/// tooltips ("Previous month", "Next week"), because only it knows which view
/// is on screen. A title too long for the row is clipped with an ellipsis.
///
/// With [onTitleTap] the title is a button too, with a small chevron beside it
/// and the tooltip [titleTooltip]: the calendar opens a date picker from it
/// (#4865). It answers taps across at least 48dp of height (#2939).
///
/// Key prefixes: `calendar_prev` and `calendar_next` on the buttons, and
/// `calendar_jump_to_date` on the title when it is a button.
///
/// ```dart
/// CalendarPeriodHeader(
///   title: 'September 2026',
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
    this.previousTooltip = 'Previous',
    this.nextTooltip = 'Next',
    this.onTitleTap,
    this.titleTooltip = 'Go to a date',
    super.key,
  });

  /// The span on show, already worded.
  final String title;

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

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final text = Text(
      title,
      maxLines: 1,
      softWrap: false,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        fontSize: 17,
        fontWeight: FontWeight.w600,
        letterSpacing: -0.1,
        color: tokens.foreground,
      ),
    );
    return Row(
      spacing: tokens.spacingSm,
      children: [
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
        Flexible(
          child: onTitleTap == null
              ? Semantics(header: true, child: text)
              : Tooltip(
                  message: titleTooltip,
                  child: InkWell(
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
}
