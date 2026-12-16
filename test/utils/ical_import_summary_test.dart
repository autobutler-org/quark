import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/ical_import_result.dart';
import 'package:quark/utils/ical_import_summary.dart';

/// The words of an iCalendar import's summary (#4878, #4880).
void main() {
  test('says what was added, updated and already here', () {
    expect(
      icalImportSummary(
        const ICalImportResult(imported: 12, updated: 3, unchanged: 40),
      ),
      '12 added, 3 updated, 40 already here',
    );
  });

  test('leaves out what did not happen but always says what was added', () {
    expect(
      icalImportSummary(const ICalImportResult(unchanged: 5)),
      '0 added, 5 already here',
    );
    expect(
      icalImportSummary(const ICalImportResult(imported: 1, removed: 2)),
      '1 added, 2 removed',
    );
  });

  test('says each reason events were left out, singular and plural', () {
    expect(
      icalSkipSentences(
        const ICalImportResult(
          skippedBy: {
            ICalSkipReason.repeat: 9,
            ICalSkipReason.cancelled: 1,
            ICalSkipReason.unreadable: 2,
          },
        ),
      ),
      [
        "9 repeat in a way Quark can't show yet.",
        '1 was cancelled in the file.',
        "2 couldn't be read.",
      ],
    );
    expect(
      icalSkipSentences(
        const ICalImportResult(
          skippedBy: {
            ICalSkipReason.repeat: 1,
            ICalSkipReason.cancelled: 3,
            ICalSkipReason.unreadable: 0,
          },
        ),
      ),
      [
        "1 repeats in a way Quark can't show yet.",
        '3 were cancelled in the file.',
      ],
    );
    expect(icalSkipSentences(const ICalImportResult(imported: 4)), isEmpty);
  });

  test('names a left-out event by title and date', () {
    expect(
      icalLeftOutLine(
        ICalLeftOutEvent(
          reason: ICalSkipReason.repeat,
          title: 'Birthday',
          start: DateTime.utc(2026, 10, 15),
          allDay: true,
        ),
      ),
      'Birthday · Oct 15, 2026',
    );
    expect(
      icalLeftOutLine(
        const ICalLeftOutEvent(reason: ICalSkipReason.unreadable, title: ''),
      ),
      'Untitled event · no date',
    );
  });
}
