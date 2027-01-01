import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/utils/clipboard_utils.dart';
import 'package:quark/utils/error_text.dart';

/// #6081: in a browser, Paste in Flutter's own text menu reads the clipboard
/// through `navigator.clipboard`, which a plain-http page or an older browser
/// does not have. The browser's own menu stays on there, and a Paste that
/// still fails says to press Ctrl+V instead of doing nothing.
void main() {
  group('keepBrowserMenuUnlessPasteWorks', () {
    test(
      'turns the browser menu off when the page can read the clipboard',
      () async {
        var disabled = 0;
        await keepBrowserMenuUnlessPasteWorks(
          canReadText: true,
          disable: () async => disabled++,
        );
        expect(disabled, 1);
      },
    );

    test(
      'leaves the browser menu on when the page cannot read the clipboard',
      () async {
        var disabled = 0;
        await keepBrowserMenuUnlessPasteWorks(
          canReadText: false,
          disable: () async => disabled++,
        );
        expect(disabled, 0);
      },
    );
  });

  test('the message names the keys for the platform', () {
    expect(Errors.pasteFromMenu(TargetPlatform.windows), contains('Ctrl+V'));
    expect(Errors.pasteFromMenu(TargetPlatform.linux), contains('Ctrl+V'));
    expect(Errors.pasteFromMenu(TargetPlatform.macOS), contains('Cmd+V'));
  });

  group('reportFailedPastes', () {
    late void Function(FlutterErrorDetails)? before;
    setUp(() => before = FlutterError.onError);
    tearDown(() {
      FlutterError.onError = before;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null);
    });

    testWidgets('a Paste the clipboard refuses shows the Ctrl+V message', (
      tester,
    ) async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
            if (call.method == 'Clipboard.getData') {
              // What the web engine answers when `navigator.clipboard` is
              // missing or `readText` is refused.
              throw PlatformException(
                code: 'paste_fail',
                message: 'Clipboard is not available in the context.',
              );
            }
            return null;
          });
      final messages = <String>[];
      reportFailedPastes(messages.add);

      final controller = TextEditingController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: TextField(controller: controller)),
        ),
      );
      await tester.tap(find.byType(TextField));
      await tester.pump();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();

      expect(tester.takeException(), isA<PlatformException>());
      expect(messages, [Errors.pasteFromMenu()]);
      expect(controller.text, isEmpty);
    });

    test('other errors show nothing', () {
      final messages = <String>[];
      FlutterError.onError = (_) {};
      reportFailedPastes(messages.add);
      FlutterError.reportError(
        FlutterErrorDetails(
          exception: StateError('unrelated'),
          context: ErrorDescription('while building a page'),
        ),
      );
      expect(messages, isEmpty);
    });
  });
}
