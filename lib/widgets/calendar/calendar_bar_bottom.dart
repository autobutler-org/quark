import 'package:material_ui/material_ui.dart';
import 'package:quark/models/calendar_view.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The Calendar page's second bar row: the span on show with previous and
/// next, then Today and the view switch.
///
/// Below `QuarkAppBarBottom.collapseBreakpoint` the switch and Today fold into
/// one chip labeled with the view on show, whose menu offers Today and the
/// views. A title that does not fit, on a phone or at a large text size,
/// shortens before it would clip: "Sep 2026", "Tue, Sep 29" (#4869).
/// Upcoming always starts today and runs as far as it has to, so it is
/// titled "Coming up" without arrows (#4860). List
/// steps a week at a time under the month's name.
///
/// On a phone at a text size above the regular one, previous and next move
/// from the row into the menu, so the title keeps the row (#4869).
///
/// On a phone, below `QuarkAppBar.compactBreakpoint`, the menu offers only
/// [phoneOrder] and also holds whose events to show, which a wider page keeps
/// in a row of its own (#4231): Everyone, My events, and each of [people]
/// (#4835). Without [onEveryone] and [onMine], as with one account on the
/// Quark, it holds only the views.
///
/// Outside Upcoming the title is a button, `calendar_jump_to_date`, that calls
/// [onTitleTap] so the page can ask for a date to go to (#4865).
///
/// Key prefixes: `calendar_prev`, `calendar_next`, `calendar_today`,
/// `bar_segment_<view>`, `app_bar_bottom_menu`, `calendar_menu_today`,
/// `calendar_menu_prev`, `calendar_menu_next`,
/// `calendar_menu_<view>`, and on a phone `calendar_filter_everyone`,
/// `calendar_filter_mine` and `calendar_filter_person_<name>`.
class CalendarBarBottom extends StatelessWidget implements PreferredSizeWidget {
  /// Creates the row for [view] around [anchor].
  const CalendarBarBottom({
    required this.view,
    required this.anchor,
    required this.days,
    required this.onPrevious,
    required this.onNext,
    required this.onToday,
    required this.onViewSelected,
    this.onTitleTap,
    this.mine = false,
    this.onEveryone,
    this.onMine,
    this.person,
    this.people = const [],
    this.onPerson,
    this.colors = const {},
    this.myColor,
    super.key,
  });

  /// The view on show.
  final CalendarView view;

  /// The date the view is built around.
  final DateTime anchor;

  /// The dates the view spans, for the week's title.
  final List<DateTime> days;

  /// Steps one span back.
  final VoidCallback onPrevious;

  /// Steps one span forward.
  final VoidCallback onNext;

  /// Returns to today, in the same view.
  final VoidCallback onToday;

  /// Switches the view, keeping the date.
  final ValueChanged<CalendarView> onViewSelected;

  /// Asks for a date to go to; the title is a button while it is set.
  final VoidCallback? onTitleTap;

  /// Whether only the signed-in person's events are shown.
  final bool mine;

  /// The one person whose events are shown, or null. Ignored while [mine].
  final String? person;

  /// The household's usernames, whom the calendar can be narrowed to.
  final List<String> people;

  /// Shows everyone's events. With [onMine], puts the filter in a phone's
  /// menu; null leaves it out.
  final VoidCallback? onEveryone;

  /// Shows only the signed-in person's events.
  final VoidCallback? onMine;

  /// Shows only the named person's events.
  final ValueChanged<String>? onPerson;

  /// Each person's calendar color by name (#4838), worn by their name in a
  /// phone's menu so it doubles as the legend, as the wide filter row does.
  final Map<String, int> colors;

  /// The signed-in person's calendar color, worn by **My events**.
  final int? myColor;

  /// The views in the order the switch shows them.
  static const List<CalendarView> order = [
    CalendarView.list,
    CalendarView.day,
    CalendarView.week,
    CalendarView.month,
    CalendarView.upcoming,
  ];

  /// The views a phone's menu offers: the ones that read at its width.
  static const List<CalendarView> phoneOrder = [
    CalendarView.list,
    CalendarView.week,
    CalendarView.month,
  ];

  /// The name [view] goes by, in the switch and in Settings.
  static String label(CalendarView view) => switch (view) {
    CalendarView.day => 'Day',
    CalendarView.week => 'Week',
    CalendarView.month => 'Month',
    CalendarView.upcoming => 'Upcoming',
    CalendarView.list => 'List',
  };

  static IconData _icon(CalendarView view) => switch (view) {
    CalendarView.day => QuarkIcons.view_day_outlined,
    CalendarView.week => QuarkIcons.view_week_outlined,
    CalendarView.month => QuarkIcons.calendar_month_outlined,
    CalendarView.upcoming => QuarkIcons.view_agenda_outlined,
    CalendarView.list => QuarkIcons.view_list_rounded,
  };

  static String _unit(CalendarView view) => switch (view) {
    CalendarView.day => 'day',
    CalendarView.week => 'week',
    CalendarView.month => 'month',
    CalendarView.upcoming || CalendarView.list => 'week',
  };

  @override
  Size get preferredSize => const Size.fromHeight(QuarkAppBarBottom.height);

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final phone = QuarkAppBar.isCompact(context);
    // A phone's row at a large text size has no room for the arrows beside
    // the title and the menu, so they join the menu (#4869).
    final arrowsInMenu =
        phone &&
        view != CalendarView.upcoming &&
        MediaQuery.textScalerOf(context).scale(1) > 1;
    final chosen = mine ? null : person;
    final onPerson = this.onPerson;
    final onEveryone = this.onEveryone;
    final onMine = this.onMine;
    final (title, shortTitle) = switch (view) {
      CalendarView.day => (
        CalendarLabels.dayTitle(anchor),
        CalendarLabels.dayTitleShort(anchor),
      ),
      CalendarView.week => (
        CalendarLabels.range(days.first, days.last),
        CalendarLabels.range(days.first, days.last, short: true),
      ),
      CalendarView.month || CalendarView.list => (
        CalendarLabels.monthTitle(anchor),
        CalendarLabels.monthTitleShort(anchor),
      ),
      CalendarView.upcoming => ('Coming up', null),
    };

    return QuarkAppBarBottom(
      lead: view == CalendarView.upcoming
          ? Align(
              alignment: Alignment.centerLeft,
              child: Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w600,
                  color: tokens.foreground,
                ),
              ),
            )
          : CalendarPeriodHeader(
              title: title,
              shortTitle: shortTitle,
              previousTooltip: 'Previous ${_unit(view)}',
              nextTooltip: 'Next ${_unit(view)}',
              onPrevious: onPrevious,
              onNext: onNext,
              onTitleTap: onTitleTap,
              showArrows: !arrowsInMenu,
            ),
      actions: [
        if (view != CalendarView.upcoming)
          QuarkBarChip(
            key: const ValueKey('calendar_today'),
            icon: QuarkIcons.today_outlined,
            label: 'Today',
            keepLabel: true,
            onPressed: onToday,
          ),
        QuarkBarSegmentedToggle(
          segments: [
            for (final v in order)
              QuarkBarSegment(id: v.slug, icon: _icon(v), label: label(v)),
          ],
          selectedId: view.slug,
          onSelected: (slug) => onViewSelected(
            CalendarView.values.firstWhere((v) => v.slug == slug),
          ),
        ),
      ],
      menuLabel: label(view),
      menuIcon: _icon(view),
      menuChildren: [
        if (view != CalendarView.upcoming)
          MenuItemButton(
            key: const ValueKey('calendar_menu_today'),
            onPressed: onToday,
            child: quarkMenuLabel(
              leading: const Icon(QuarkIcons.today_outlined),
              label: const Text('Today'),
            ),
          ),
        if (arrowsInMenu)
          for (final (key, icon, text, onPressed) in [
            (
              'prev',
              QuarkIcons.chevron_left,
              'Previous ${_unit(view)}',
              onPrevious,
            ),
            ('next', QuarkIcons.chevron_right, 'Next ${_unit(view)}', onNext),
          ])
            MenuItemButton(
              key: ValueKey('calendar_menu_$key'),
              onPressed: onPressed,
              child: quarkMenuLabel(leading: Icon(icon), label: Text(text)),
            ),
        for (final v in phone ? phoneOrder : order)
          MenuItemButton(
            key: ValueKey('calendar_menu_${v.slug}'),
            onPressed: v == view ? null : () => onViewSelected(v),
            child: quarkMenuLabel(
              leading: Icon(v == view ? QuarkIcons.check : _icon(v)),
              label: Text(label(v)),
            ),
          ),
        if (phone && onEveryone != null && onMine != null) ...[
          const Divider(height: 1),
          for (final (key, icon, text, on, onPressed, color) in [
            (
              'everyone',
              QuarkIcons.group_outlined,
              'Everyone',
              !mine && chosen == null,
              onEveryone,
              null,
            ),
            (
              'mine',
              QuarkIcons.person_outline,
              'My events',
              mine,
              onMine,
              myColor,
            ),
            if (onPerson != null)
              for (final name in people)
                (
                  'person_$name',
                  QuarkIcons.person_outline,
                  name,
                  name == chosen,
                  () => onPerson(name),
                  colors[name],
                ),
          ])
            MenuItemButton(
              key: ValueKey('calendar_filter_$key'),
              onPressed: on ? null : onPressed,
              child: quarkMenuLabel(
                leading: Icon(
                  on ? QuarkIcons.check : icon,
                  color: color == null ? null : eventColor(tokens, color),
                ),
                label: Text(text),
              ),
            ),
        ],
      ],
    );
  }
}
