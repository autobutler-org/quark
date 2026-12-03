import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/utils/photo_edit_dialogs.dart';

/// #4163: canceling an edit with unsaved changes asks before dropping them.
void main() {
  Future<Future<bool>> ask(WidgetTester tester) async {
    late Future<bool> answer;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => answer = confirmDiscardPhotoEdit(context),
            child: const Text('cancel edit'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('cancel edit'));
    await tester.pumpAndSettle();
    expect(find.text('Discard your changes?'), findsOneWidget);
    return answer;
  }

  testWidgets('Discard confirms', (tester) async {
    final answer = await ask(tester);
    await tester.tap(find.byKey(const ValueKey('photo_edit_discard_confirm')));
    await tester.pumpAndSettle();
    expect(await answer, isTrue);
  });

  testWidgets('Cancel keeps the changes', (tester) async {
    final answer = await ask(tester);
    await tester.tap(find.byKey(const ValueKey('photo_edit_discard_cancel')));
    await tester.pumpAndSettle();
    expect(await answer, isFalse);
  });
}
