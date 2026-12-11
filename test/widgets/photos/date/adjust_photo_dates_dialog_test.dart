import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/models/photo_date.dart';
import 'package:quark/widgets/photos/date/adjust_photo_dates_dialog.dart';
import 'package:quark/widgets/photos/date/photo_date_edit_dialog.dart';
import 'package:quark/models/photo_metadata.dart';

import '../../../support/tap_target_guidelines.dart'
    show narrowViewport, setViewport, wideViewport;

/// #4174: Adjust date answers with the change chosen, and Edit date and
/// time offers Revert only for a corrected photo.
void main() {
  /// Opens [show] from a button and answers with a getter for its result.
  /// A getter, not the future itself: an async function returning a future
  /// would wait for the dialog to close.
  Future<Future<PhotoDateAction?> Function()> open(
    WidgetTester tester,
    Future<PhotoDateAction?> Function(BuildContext) show, {
    Size size = wideViewport,
  }) async {
    setViewport(tester, size);
    Future<PhotoDateAction?>? result;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => result = show(context),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    return () => result!;
  }

  for (final size in [narrowViewport, wideViewport]) {
    testWidgets('a shift of two hours earlier ($size)', (tester) async {
      final result = await open(
        tester,
        (context) => AdjustPhotoDatesDialog.show(context, count: 37),
        size: size,
      );
      expect(find.text('Shift 37 photos'), findsOneWidget);

      await tester.enterText(
        find.byKey(const ValueKey('adjust_dates_amount')),
        '2',
      );
      await tester.tap(find.byKey(const ValueKey('adjust_dates_direction')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Earlier').last);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('adjust_dates_apply')));
      await tester.pumpAndSettle();

      final action = await result();
      expect(action?.kind, PhotoDateActionKind.shift);
      expect(action?.shift, const Duration(hours: -2));
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('a shift of nothing cannot be applied', (tester) async {
    await open(
      tester,
      (context) => AdjustPhotoDatesDialog.show(context, count: 1),
    );
    await tester.enterText(
      find.byKey(const ValueKey('adjust_dates_amount')),
      '0',
    );
    await tester.pump();
    expect(
      tester
          .widget<FilledButton>(
            find.byKey(const ValueKey('adjust_dates_apply')),
          )
          .onPressed,
      isNull,
    );
  });

  testWidgets('the time zone mode keeps the moment', (tester) async {
    final result = await open(
      tester,
      (context) => AdjustPhotoDatesDialog.show(context, count: 3),
    );
    await tester.tap(find.text('Time zone'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('adjust_dates_apply')));
    await tester.pumpAndSettle();
    expect((await result())?.kind, PhotoDateActionKind.zone);
  });

  testWidgets('Revert shows only for a corrected date', (tester) async {
    final value = PhotoDateValue(
      takenAt: DateTime.utc(2024, 5, 14, 12),
      offsetMinutes: 60,
    );
    await open(
      tester,
      (context) => PhotoDateEditDialog.show(
        context,
        date: PhotoTakenDate(current: value),
        fallback: DateTime(2024),
      ),
    );
    expect(
      find.byKey(const ValueKey('photo_date_dialog_revert')),
      findsNothing,
    );
    await tester.tap(find.byKey(const ValueKey('photo_date_dialog_cancel')));
    await tester.pumpAndSettle();

    final result = await open(
      tester,
      (context) => PhotoDateEditDialog.show(
        context,
        date: PhotoTakenDate(current: value, edited: true),
        fallback: DateTime(2024),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('photo_date_dialog_revert')));
    await tester.pumpAndSettle();
    expect((await result())?.kind, PhotoDateActionKind.revert);
  });

  testWidgets('Save keeps the photo\'s own clock and zone', (tester) async {
    final result = await open(
      tester,
      (context) => PhotoDateEditDialog.show(
        context,
        date: PhotoTakenDate(
          current: PhotoDateValue(
            takenAt: DateTime.utc(2024, 5, 14, 12, 2),
            offsetMinutes: 120,
          ),
        ),
        fallback: DateTime(2024),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('photo_date_dialog_save')));
    await tester.pumpAndSettle();
    final action = await result();
    expect(action?.kind, PhotoDateActionKind.set);
    expect(action?.offsetMinutes, 120);
    expect(action?.wallClock?.hour, 14);
  });
}
