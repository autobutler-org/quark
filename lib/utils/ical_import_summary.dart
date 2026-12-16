import 'package:quark/models/ical_import_result.dart';
import 'package:quark/utils/list_date_label.dart';

/// The headline of an iCalendar import's summary: "12 added, 3 updated, 40
/// already here". The added count is always said; the rest only when
/// something happened. What was left out has its own sentences,
/// [icalSkipSentences].
String icalImportSummary(ICalImportResult result) => [
  '${result.imported} added',
  if (result.updated > 0) '${result.updated} updated',
  if (result.unchanged > 0) '${result.unchanged} already here',
  if (result.removed > 0) '${result.removed} removed',
].join(', ');

/// One sentence for each reason the import left events out (#4880), in a
/// fixed order: "9 repeat in a way Quark can't show yet."
List<String> icalSkipSentences(ICalImportResult result) => [
  for (final reason in ICalSkipReason.values)
    if (result.skipped(reason) case final n when n > 0)
      '$n ${_skipVerb(reason, n)}.',
];

String _skipVerb(ICalSkipReason reason, int n) => switch (reason) {
  ICalSkipReason.repeat =>
    n == 1
        ? "repeats in a way Quark can't show yet"
        : "repeat in a way Quark can't show yet",
  ICalSkipReason.cancelled =>
    n == 1 ? 'was cancelled in the file' : 'were cancelled in the file',
  ICalSkipReason.unreadable => "couldn't be read",
};

/// The line naming a left-out event: its title, or "Untitled event", then
/// its date, "Birthday · Oct 15, 2026". A timed start is read in local time;
/// an all-day date is the file's date.
String icalLeftOutLine(ICalLeftOutEvent event) {
  final title = event.title.isEmpty ? 'Untitled event' : event.title;
  final start = event.start;
  if (start == null) return '$title · no date';
  final day = event.allDay ? start.toUtc() : start.toLocal();
  return '$title · ${shortMonthNames[day.month - 1]} ${day.day}, ${day.year}';
}

/// The heading over the left-out events of [reason] an import names.
String icalLeftOutHeading(ICalSkipReason reason) => switch (reason) {
  ICalSkipReason.repeat => "Repeats Quark can't show yet",
  ICalSkipReason.cancelled => 'Cancelled in the file',
  ICalSkipReason.unreadable => "Couldn't be read",
};
