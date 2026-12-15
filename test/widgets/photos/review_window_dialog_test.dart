import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/widgets/photos/review_window_dialog.dart';

void main() {
  /// Opens the dialog over [days] and records what it pops with in [results].
  Future<void> open(WidgetTester tester, int days, List<int?> results) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async => results.add(
                await ReviewWindowDialog.show(context, days: days),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  for (final size in const [Size(360, 640), Size(1280, 800)]) {
    testWidgets('picks a window and saves it (${size.width.toInt()} wide)', (
      tester,
    ) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final results = <int?>[];
      await open(tester, 30, results);

      expect(tester.takeException(), isNull);
      expect(find.text('How long photos stay in To-Do'), findsOneWidget);
      expect(find.byKey(const ValueKey('review_window_off')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('review_window_7')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('review_window_save')));
      await tester.pumpAndSettle();
      expect(results, [7]);
    });
  }

  testWidgets('cancel answers null', (tester) async {
    final results = <int?>[];
    await open(tester, 0, results);
    await tester.tap(find.byKey(const ValueKey('review_window_cancel')));
    await tester.pumpAndSettle();
    expect(results, [null]);
  });
}
