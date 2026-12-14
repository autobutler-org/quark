import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// Turning auto-delete on or shortening it (#4361) is permanent, so the
/// warning says what goes, that it can't be undone, and what it can't reach.
void main() {
  Future<List<String>> pumpDialog(
    WidgetTester tester, {
    Size size = wideViewport,
    bool isSubmitting = false,
    String? error,
  }) async {
    final events = <String>[];
    await pumpAt(
      tester,
      QuarkRetentionWarningDialog(
        days: 30,
        isSubmitting: isSubmitting,
        error: error,
        onConfirm: () => events.add('confirm'),
        onCancel: () => events.add('cancel'),
      ),
      size: size,
    );
    return events;
  }

  Finder key(String k) => find.byKey(ValueKey(k));

  testBothViewports('says what is deleted and what is not reached', (
    tester,
    size,
  ) async {
    final events = await pumpDialog(tester, size: size);

    expect(find.text('Delete messages after 30 days?'), findsOneWidget);
    expect(find.textContaining('older than 30 days'), findsOneWidget);
    expect(
      find.textContaining('including the ones already here'),
      findsOneWidget,
    );
    expect(find.textContaining('Photos and files'), findsOneWidget);
    expect(find.text("This can't be undone."), findsOneWidget);
    expect(find.textContaining('backup drive'), findsOneWidget);

    await tester.tap(key('retention_warning_confirm'));
    await tester.tap(key('retention_warning_cancel'));
    expect(events, ['confirm', 'cancel']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('shows a refusal and waits while saving', (tester) async {
    final events = await pumpDialog(
      tester,
      isSubmitting: true,
      error: "Couldn't save it.",
    );

    expect(find.text("Couldn't save it."), findsOneWidget);
    await tester.tap(key('retention_warning_confirm'));
    await tester.tap(key('retention_warning_cancel'));
    expect(events, isEmpty);
  });
}
