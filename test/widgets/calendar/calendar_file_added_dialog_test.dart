import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/models/ical_import_result.dart';
import 'package:quark/widgets/calendar/show_calendar_file_added_dialog.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The dialog Files shows once a calendar file was added (#5451): the file's
/// name, the import summary, and whether the person asked for the calendar.
void main() {
  for (final (size, name) in [
    (const Size(360, 640), 'narrow'),
    (const Size(1280, 800), 'wide'),
  ]) {
    testWidgets('answers which button closed it ($name)', (tester) async {
      await tester.binding.setSurfaceSize(size);
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final answers = <bool>[];
      await tester.pumpWidget(
        MaterialApp(
          theme: QuarkTheme.light(themeColor: QuarkThemeColor.classic),
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () async => answers.add(
                await showCalendarFileAddedDialog(
                  context,
                  fileName:
                      'A very long calendar file name from the school office '
                      'for the spring term.ics',
                  result: const ICalImportResult(
                    imported: 12,
                    updated: 3,
                    skippedBy: {ICalSkipReason.repeat: 1},
                  ),
                ),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      );

      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.text('12 added, 3 updated.'), findsOneWidget);
      expect(
        find.text("1 repeats in a way Quark can't show yet."),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
      await tester.tap(find.byKey(const ValueKey('calendar_file_added_open')));
      await tester.pumpAndSettle();

      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('calendar_file_added_done')));
      await tester.pumpAndSettle();

      expect(answers, [true, false]);
    });
  }
}
