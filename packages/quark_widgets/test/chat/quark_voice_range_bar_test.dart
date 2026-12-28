import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// The bar that saves a range of voice messages as one file (#5839).
void main() {
  Finder key(String value) => find.byKey(ValueKey(value));

  Future<List<String>> pumpBar(
    WidgetTester tester, {
    Size size = wideViewport,
    bool isSaving = false,
    double? progress,
    bool hasFiles = true,
    bool canCancel = true,
  }) async {
    final events = <String>[];
    await pumpAt(
      tester,
      QuarkVoiceRangeBar(
        count: 14,
        duration: const Duration(hours: 1, minutes: 5),
        isSaving: isSaving,
        progress: progress,
        onSaveToDevice: () => events.add('device'),
        onSaveToFiles: hasFiles ? () => events.add('files') : null,
        onCancel: canCancel ? () => events.add('cancel') : null,
      ),
      size: size,
    );
    return events;
  }

  testBothViewports('says what is picked and saves it', (tester, size) async {
    final events = await pumpBar(tester, size: size);
    expect(find.text('14 voice messages, 1 h 5 min'), findsOneWidget);
    expect(find.text(QuarkVoiceRangeBar.hint), findsOneWidget);
    await tester.tap(key('voice_range_device'));
    await tester.tap(key('voice_range_files'));
    await tester.tap(key('voice_range_cancel'));
    expect(events, ['device', 'files', 'cancel']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('an account without files saves to the device', (tester) async {
    await pumpBar(tester, hasFiles: false);
    expect(key('voice_range_files'), findsNothing);
  });

  testBothViewports('shows how far a save is, with Cancel', (
    tester,
    size,
  ) async {
    final events = await pumpBar(
      tester,
      size: size,
      isSaving: true,
      progress: 0.4,
    );
    expect(find.text('Saving, 40%'), findsOneWidget);
    expect(key('voice_range_device'), findsNothing);
    await tester.tap(key('voice_range_cancel'));
    expect(events, ['cancel']);
  });

  testWidgets('finishing may be too late to cancel', (tester) async {
    await pumpBar(tester, isSaving: true, canCancel: false);
    expect(find.text('Finishing'), findsOneWidget);
    expect(
      tester.widget<TextButton>(key('voice_range_cancel')).onPressed,
      isNull,
    );
  });

  test('lengths read in short', () {
    expect(ChatVoiceItem.brief(const Duration(seconds: 42)), '42 s');
    expect(
      QuarkVoiceRangeBar.titleFor(1, const Duration(minutes: 5, seconds: 3)),
      '1 voice message, 5 min',
    );
    expect(ChatVoiceItem.brief(const Duration(hours: 2)), '2 h');
  });
}
