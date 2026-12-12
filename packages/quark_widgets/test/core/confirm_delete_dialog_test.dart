import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// The confirmation in front of a delete. Generic, so its keys come from the
/// caller's prefix (#1909).
void main() {
  Widget dialog(List<String> events, {String confirmLabel = 'Delete'}) =>
      ConfirmDeleteDialog(
        title: 'Delete bob?',
        body: 'Their files stay on this Quark and become yours.',
        keyPrefix: 'delete_user',
        confirmLabel: confirmLabel,
        onConfirm: () => events.add('confirm'),
        onCancel: () => events.add('cancel'),
      );

  testBothViewports('shows the caller copy', (tester, size) async {
    await pumpAt(tester, dialog([], confirmLabel: 'Delete group'), size: size);

    expect(find.text('Delete bob?'), findsOneWidget);
    expect(
      find.text('Their files stay on this Quark and become yours.'),
      findsOneWidget,
    );
    expect(find.text('Delete group'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('confirms and cancels through the prefixed keys', (tester) async {
    final events = <String>[];
    await pumpAt(tester, dialog(events));

    await tester.tap(find.byKey(const ValueKey('delete_user_cancel')));
    await tester.tap(find.byKey(const ValueKey('delete_user_confirm')));
    await tester.pump();

    expect(events, ['cancel', 'confirm']);
  });

  testWidgets('words the cancel button as the caller asks', (tester) async {
    await pumpAt(
      tester,
      ConfirmDeleteDialog(
        title: 'Discard your change?',
        body: 'The photo keeps the key photo it had.',
        keyPrefix: 'discard',
        confirmLabel: 'Discard',
        cancelLabel: 'Keep editing',
        onConfirm: () {},
        onCancel: () {},
      ),
    );
    expect(find.text('Keep editing'), findsOneWidget);
    expect(find.text('Cancel'), findsNothing);
  });

  testBothViewports('survives long copy', (tester, size) async {
    await pumpAt(
      tester,
      ConfirmDeleteDialog(
        title: 'Delete ${'a very long name ' * 6}?',
        body: 'Their files stay on this Quark. ' * 12,
        keyPrefix: 'delete_user',
        onConfirm: () {},
        onCancel: () {},
      ),
      size: size,
    );

    expect(tester.takeException(), isNull);
  });

  // #2483: on a short window or with larger text, the copy pushed the
  // buttons off the bottom, so Delete could not be reached without zooming.
  testBothViewports('keeps its buttons reachable at large text', (
    tester,
    size,
  ) async {
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final events = <String>[];
    await pumpAt(
      tester,
      ConfirmDeleteDialog(
        title: 'Delete margaret_hamilton_of_the_lab?',
        body:
            "margaret_hamilton_of_the_lab won't be able to sign in again. The "
            'files they own stay on this Quark and become yours.',
        keyPrefix: 'delete_user',
        onConfirm: () => events.add('confirm'),
        onCancel: () {},
      ),
      size: Size(size.width, size.height / 2),
    );

    expect(tester.takeException(), isNull);
    final confirm = find.byKey(const ValueKey('delete_user_confirm'));
    await tester.ensureVisible(confirm);
    await tester.pumpAndSettle();
    await tester.tap(confirm);
    expect(events, ['confirm']);
  });

  for (final (label, brightness, tokens) in [
    ('dark', Brightness.dark, QuarkTokens.dark),
    ('light', Brightness.light, QuarkTokens.light),
  ]) {
    testWidgets('$label: the confirm button wears the error color', (
      tester,
    ) async {
      await pumpAt(tester, dialog([]), brightness: brightness);

      expect(tester.takeException(), isNull);
      final button = tester.widget<FilledButton>(
        find.byKey(const ValueKey('delete_user_confirm')),
      );
      expect(
        button.style?.backgroundColor?.resolve(const <WidgetState>{}),
        tokens.error,
      );
    });
  }

  testBothViewports('shows caller content in place of a sentence', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      ConfirmDeleteDialog(
        title: 'Move 2 photos to Trash?',
        content: const Column(
          mainAxisSize: MainAxisSize.min,
          children: [Text('IMG_1.jpg'), Text('IMG_2.jpg')],
        ),
        keyPrefix: 'duplicates_delete',
        confirmLabel: 'Move to Trash',
        onConfirm: () {},
        onCancel: () {},
      ),
      size: size,
    );

    expect(find.text('IMG_1.jpg'), findsOneWidget);
    expect(find.text('IMG_2.jpg'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('duplicates_delete_confirm')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('a step that loses nothing draws a plain button', (tester) async {
    await pumpAt(
      tester,
      ConfirmDeleteDialog(
        title: 'Restore this version?',
        body: 'What it holds now is saved first.',
        keyPrefix: 'file_version_restore',
        confirmLabel: 'Restore',
        destructive: false,
        onConfirm: () {},
        onCancel: () {},
      ),
    );

    final button = tester.widget<FilledButton>(
      find.byKey(const ValueKey('file_version_restore_confirm')),
    );
    expect(button.style, isNull);
    expect(find.text('Restore'), findsOneWidget);
  });
}
