import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// The plain-words preview shown before the app logs leave the app
/// (#1822, #4927).
void main() {
  const log =
      '2026-12-15T09:00:00.000Z INFO App started\n'
      '2026-12-15T09:00:02.000Z ERROR Uncaught error in quark\n'
      'ApiException(500): load photos\n';

  testBothViewports(
    'says what is and is not in the logs, where they go, then each line',
    (tester, size) async {
      await pumpAt(
        tester,
        AppLogPreviewDialog(
          text: log,
          supportAddress: 'support@autobutler.org',
          onSend: (_) {},
          onSave: () {},
          onCopy: (_) async {},
          onClose: () {},
        ),
        size: size,
      );
      expect(tester.takeException(), isNull);
      expect(find.text('• Passwords or sign-in codes'), findsOneWidget);
      expect(
        find.text('• The names of your files and folders'),
        findsOneWidget,
      );
      expect(find.text('Where they go'), findsOneWidget);
      expect(
        find.textContaining('Nothing is sent until you choose'),
        findsOneWidget,
      );
      expect(find.textContaining('support@autobutler.org'), findsOneWidget);
      expect(
        find.textContaining('Only the people you send it to can read it'),
        findsOneWidget,
      );
      expect(find.textContaining('less than 1 KB'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('app_log_preview_send')),
        findsOneWidget,
      );
      expect(find.text('ApiException(500): load photos'), findsNothing);

      await tester.ensureVisible(
        find.byKey(const ValueKey('app_log_preview_details')),
      );
      await tester.tap(find.byKey(const ValueKey('app_log_preview_details')));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(
        find.byKey(const ValueKey('app_log_preview_lines')),
        findsOneWidget,
      );
      expect(find.text('ApiException(500): load photos'), findsOneWidget);
    },
  );

  testBothViewports(
    'hides Send to support and points at Save and Copy when onSend is null',
    (tester, size) async {
      await pumpAt(
        tester,
        AppLogPreviewDialog(
          text: log,
          supportAddress: 'support@autobutler.org',
          onSave: () {},
          onCopy: (_) async {},
          onClose: () {},
        ),
        size: size,
      );
      expect(tester.takeException(), isNull);
      expect(find.byKey(const ValueKey('app_log_preview_send')), findsNothing);
      expect(find.textContaining('Nothing is sent anywhere'), findsOneWidget);
      expect(
        find.textContaining('Use Save to a file or Copy below'),
        findsOneWidget,
      );
      expect(find.textContaining('support@autobutler.org'), findsOneWidget);
    },
  );

  testWidgets('hands out exactly the text it showed and button bounds', (
    tester,
  ) async {
    final copied = <String>[];
    final sendOrigins = <Rect>[];
    var saves = 0;
    var closes = 0;
    await pumpAt(
      tester,
      AppLogPreviewDialog(
        text: log,
        onSend: sendOrigins.add,
        onSave: () => saves++,
        onCopy: (text) async => copied.add(text),
        onClose: () => closes++,
      ),
    );

    await tester.tap(find.byKey(const ValueKey('copy_button')));
    await tester.tap(find.byKey(const ValueKey('app_log_preview_save')));
    await tester.tap(find.byKey(const ValueKey('app_log_preview_send')));
    await tester.tap(find.byKey(const ValueKey('app_log_preview_close')));

    expect(copied, [log]);
    expect(saves, 1);
    expect(sendOrigins, hasLength(1));
    expect(sendOrigins.single.isEmpty, isFalse);
    expect(closes, 1);
  });

  testWidgets('offers nothing to send, save or copy when the log is empty', (
    tester,
  ) async {
    var saves = 0;
    var sends = 0;
    final copied = <String>[];
    await pumpAt(
      tester,
      AppLogPreviewDialog(
        text: '',
        onSend: (_) => sends++,
        onSave: () => saves++,
        onCopy: (text) async => copied.add(text),
        onClose: () {},
      ),
    );

    expect(find.text('There is nothing in the app logs yet.'), findsOneWidget);
    expect(find.byKey(const ValueKey('app_log_preview_details')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('copy_button')));
    await tester.tap(find.byKey(const ValueKey('app_log_preview_save')));
    await tester.tap(find.byKey(const ValueKey('app_log_preview_send')));
    expect(saves, 0);
    expect(sends, 0);
    expect(copied, isEmpty);
  });

  testLargeText('survives large text', (tester, size) async {
    await pumpAt(
      tester,
      AppLogPreviewDialog(
        text: log,
        supportAddress: 'support@autobutler.org',
        onSend: (_) {},
        onSave: () {},
        onCopy: (_) async {},
        onClose: () {},
      ),
      size: size,
    );
    expect(tester.takeException(), isNull);
  });
}
