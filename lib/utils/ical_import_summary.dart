/// What an iCalendar import did with each event in the file (#4878):
/// [imported] added, [updated] already on the calendar and changed to the
/// file's copy, [unchanged] already there as the file has it, [removed]
/// deleted because the file cancels it, and [skipped] left out because the
/// calendar cannot hold it.
typedef ICalImportResult = ({
  int imported,
  int updated,
  int unchanged,
  int removed,
  int skipped,
});

/// The one-line result of an iCalendar import, shown in a snack bar:
/// "12 added, 3 updated, 40 already here". The added count is always said;
/// the rest only when something happened.
String icalImportSummary(ICalImportResult result) => [
  '${result.imported} added',
  if (result.updated > 0) '${result.updated} updated',
  if (result.unchanged > 0) '${result.unchanged} already here',
  if (result.removed > 0) '${result.removed} removed',
  if (result.skipped > 0) '${result.skipped} skipped',
].join(', ');
