import 'package:flutter_test/flutter_test.dart';
import 'package:quark/utils/photo_month_sections.dart';

/// #979: the photo grid's month headers come from runs of consecutive dates,
/// so the headers follow whatever order the grid is in.
void main() {
  List<(String, int)> runs(List<DateTime?> dates) => [
    for (final s in photoMonthSections(dates)) (s.label, s.count),
  ];

  test('photoMonthSections groups consecutive runs', () {
    final cases = <(String, List<DateTime?>, List<(String, int)>)>[
      ('empty input', const [], const []),
      (
        'descending runs',
        [
          DateTime(2025, 3, 30),
          DateTime(2025, 3, 1),
          DateTime(2025, 2, 14),
          DateTime(2024, 12, 25),
          DateTime(2024, 12, 1),
        ],
        [('March 2025', 2), ('February 2025', 1), ('December 2024', 2)],
      ),
      (
        'same month across years',
        [DateTime(2025, 3), DateTime(2024, 3)],
        [('March 2025', 1), ('March 2024', 1)],
      ),
      (
        'ascending runs',
        [DateTime(2024, 1, 2), DateTime(2024, 1, 9), DateTime(2024, 2)],
        [('January 2024', 2), ('February 2024', 1)],
      ),
      (
        'null dates become Unknown date',
        [DateTime(2025, 3), null, null],
        [('March 2025', 1), ('Unknown date', 2)],
      ),
      (
        'three months (#3356)',
        [
          DateTime(2024, 5, 3),
          DateTime(2023, 1, 9),
          DateTime(2023, 1, 2),
          DateTime(2022, 9, 22),
        ],
        [('May 2024', 1), ('January 2023', 2), ('September 2022', 1)],
      ),
    ];

    for (final (label, dates, expected) in cases) {
      expect(runs(dates), expected, reason: label);
    }

    final repeated = photoMonthSections([
      DateTime(2025, 3),
      DateTime(2025, 2),
      DateTime(2025, 3),
    ]);
    expect(repeated.map((s) => s.label), [
      'March 2025',
      'February 2025',
      'March 2025',
    ]);
    expect(repeated.map((s) => s.id).toSet(), hasLength(3));
  });

  test('organizingDatesSections (#3356)', () {
    expect(organizingDatesSections(364).map((s) => (s.label, s.count)), [
      ('Organizing dates\u2026', 364),
    ]);
    expect(organizingDatesSections(0), isEmpty);
  });

  group('photoDaySections (#4494)', () {
    List<(String, int)> days(List<PhotoDayEntry> entries) => [
      for (final s in photoDaySections(entries)) (s.label, s.count),
    ];
    PhotoDayEntry loaded(DateTime date) =>
        (date: date, year: null, month: null);
    PhotoDayEntry slot(int year, int month) =>
        (date: null, year: year, month: month);

    test('heads each day, unloaded month slot, and unknown entry', () {
      expect(
        days([
          loaded(DateTime(2025, 3, 15, 18)),
          loaded(DateTime(2025, 3, 15, 9)),
          loaded(DateTime(2025, 3, 14)),
          slot(2025, 3),
          slot(2025, 3),
          slot(2025, 2),
          loaded(DateTime(2025, 2, 1)),
        ]),
        [
          ('Saturday, March 15, 2025', 2),
          ('Friday, March 14, 2025', 1),
          ('March 2025', 2),
          ('February 2025', 1),
          ('Saturday, February 1, 2025', 1),
        ],
      );
      expect(days([(date: null, year: null, month: null)]), [
        ('Unknown date', 1),
      ]);
      final repeated = photoDaySections([
        loaded(DateTime(2025, 3, 15)),
        slot(2025, 3),
        loaded(DateTime(2025, 3, 15)),
      ]);
      expect(repeated.map((s) => s.id).toSet(), hasLength(3));
    });
  });
}
