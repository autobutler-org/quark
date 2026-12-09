import 'package:quark_widgets/quark_widgets.dart';

/// Splits photos, given as their dates in grid order, into runs of the same
/// month and year, each headed like "March 2025" (#979).
///
/// Runs follow the order the dates arrive in and never reorder anything, so a
/// list that is not sorted by date simply gets more, shorter runs. A null date
/// joins a run headed "Unknown date". Dates are read in local time, the
/// calendar the user thinks in.
List<PhotoGridSection> photoMonthSections(Iterable<DateTime?> dates) => _runs([
  for (final date in dates)
    switch (date?.toLocal()) {
      null => _unknown,
      final local => (
        key: '${local.year}-${local.month}',
        label: CalendarLabels.monthTitle(local),
      ),
    },
]);

/// Where one tile of the grid falls for [photoDaySections]: the photo's own
/// date, or, for a slot whose photo has not loaded, the [year] and [month]
/// the library's timeline puts it in (#4494).
typedef PhotoDayEntry = ({DateTime? date, int? year, int? month});

/// Splits the grid's tiles, in order, into runs of the same day, each headed
/// like "Saturday, March 15, 2025": the Days zoom level (#4173, #4494).
///
/// A slot not loaded yet has no day, only its month, so a run of them is
/// headed by the month ("March 2025") until their page arrives and they
/// split into days. An entry with neither joins a run headed "Unknown date".
/// Like [photoMonthSections], runs follow the order given and dates are
/// read in local time.
List<PhotoGridSection> photoDaySections(Iterable<PhotoDayEntry> entries) =>
    _runs([
      for (final (:date, :year, :month) in entries)
        switch ((date?.toLocal(), year, month)) {
          (final DateTime local, _, _) => (
            key: '${local.year}-${local.month}-${local.day}',
            label: '${CalendarLabels.dayTitle(local)}, ${local.year}',
          ),
          (null, final int year, final int month) => (
            key: '$year-$month',
            label: '${CalendarLabels.month(month)} $year',
          ),
          _ => _unknown,
        },
    ]);

const _unknown = (key: 'unknown', label: 'Unknown date');

/// One section per run of consecutive entries with the same key, headed by
/// the run's label.
List<PhotoGridSection> _runs(List<({String key, String label})> entries) {
  final sections = <PhotoGridSection>[];
  for (var start = 0; start < entries.length;) {
    final (:key, :label) = entries[start];
    var end = start + 1;
    while (end < entries.length && entries[end].key == key) {
      end++;
    }
    // The run index keeps ids unique when a key comes around twice.
    sections.add(
      PhotoGridSection(
        id: '$key-${sections.length}',
        label: label,
        count: end - start,
      ),
    );
    start = end;
  }
  return sections;
}

/// The one section a grid of [count] photos shows while the Quark is still
/// reading capture dates (#3356). Photos it has not read yet sort by when
/// they were added, so month runs would file a whole fresh upload under this
/// month; one honest header stands in until every date is known.
List<PhotoGridSection> organizingDatesSections(int count) => [
  if (count > 0)
    PhotoGridSection(
      id: 'organizing-dates',
      label: 'Organizing dates…',
      count: count,
    ),
];
