import 'package:flutter_test/flutter_test.dart';
import 'package:quark/utils/ical_import_summary.dart';

/// The snack bar line after an iCalendar import (#4878).
void main() {
  test('says what was added, updated and already here', () {
    expect(
      icalImportSummary((
        imported: 12,
        updated: 3,
        unchanged: 40,
        removed: 0,
        skipped: 0,
      )),
      '12 added, 3 updated, 40 already here',
    );
  });

  test('leaves out what did not happen but always says what was added', () {
    expect(
      icalImportSummary((
        imported: 0,
        updated: 0,
        unchanged: 5,
        removed: 0,
        skipped: 0,
      )),
      '0 added, 5 already here',
    );
  });

  test('mentions removed and skipped events', () {
    expect(
      icalImportSummary((
        imported: 1,
        updated: 0,
        unchanged: 0,
        removed: 2,
        skipped: 3,
      )),
      '1 added, 2 removed, 3 skipped',
    );
  });
}
