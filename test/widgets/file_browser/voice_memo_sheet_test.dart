import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/voice_memo_controller.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/widgets/file_browser/voice_memo_sheet.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../../support/fake_voice_memo_recorder.dart';

/// #4930: the recorder sheet starts recording as it opens, closes with where
/// the memo landed on Stop and save, and explains a refused microphone.
void main() {
  late FakeRecorder recorder;

  setUp(() => recorder = FakeRecorder());

  Future<List<String?>> open(WidgetTester tester) async {
    final results = <String?>[];
    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.dark(themeColor: QuarkThemeColor.classic),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                results.add(
                  await showQuarkSheet<String>(
                    context,
                    title: 'Record a voice memo',
                    builder: (_) => VoiceMemoSheet(
                      folder: '/Memos',
                      controllerBuilder: (folder) => VoiceMemoController(
                        folder: folder,
                        recorder: recorder,
                        extension: 'm4a',
                        web: false,
                        // No ticks, so the sheet settles.
                        tick: const Duration(days: 1),
                        upload: (folder, files, {keepBoth = false}) async => [
                          'Memos/${files.single.filename}',
                        ],
                      ),
                    ),
                  ),
                );
              },
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    return results;
  }

  testWidgets('records as it opens and closes with the saved memo', (
    tester,
  ) async {
    final results = await open(tester);

    expect(find.byKey(const ValueKey('voice_memo_stop')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('voice_memo_stop')));
    await tester.pumpAndSettle();

    expect(results, hasLength(1));
    expect(results.single, startsWith('Memos/Voice memo '));
    expect(results.single, endsWith('.m4a'));
    expect(find.byType(VoiceMemoSheet), findsNothing);
  });

  testWidgets('Discard closes with nothing saved', (tester) async {
    final results = await open(tester);

    await tester.tap(find.byKey(const ValueKey('voice_memo_discard')));
    await tester.pumpAndSettle();

    expect(results, [null]);
    expect(recorder.calls, contains('cancel'));
  });

  testWidgets('a refused microphone explains, and Try again records', (
    tester,
  ) async {
    recorder.granted = false;
    await open(tester);

    expect(find.text(Errors.microphoneDenied(web: false)), findsOneWidget);
    recorder.granted = true;
    await tester.tap(find.byKey(const ValueKey('voice_memo_retry')));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('voice_memo_stop')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('voice_memo_discard')));
    await tester.pumpAndSettle();
  });
}
