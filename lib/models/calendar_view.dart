import 'package:quark/router.dart' show RouteTab;

/// The Calendar page's views, each at `/calendar/<slug>` (#1144).
///
/// A bare `/calendar` lands on the view chosen in Settings (#2521), held in
/// `AppSettings.defaultCalendarView`; until one is chosen, that is [list] on
/// a phone (#4231) and [week] on anything wider (#2519). Week comes first
/// because the first tab is where an unknown view lands. The page's view
/// switch lists them in its own order: List, Day, Week, Month, Upcoming.
enum CalendarView implements RouteTab {
  week('week'),
  day('day'),
  month('month'),
  upcoming('upcoming'),

  /// A week as a list by day under a strip of its dates (#4231).
  list('list');

  const CalendarView(this.slug);

  @override
  final String slug;

  /// Where a bare `/calendar` lands: [chosen] from Settings, or with none
  /// chosen, [list] on a [phone] and [week] otherwise.
  static CalendarView opening(CalendarView? chosen, {required bool phone}) =>
      chosen ?? (phone ? list : week);
}
