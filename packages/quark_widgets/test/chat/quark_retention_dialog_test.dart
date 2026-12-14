import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// Choosing how long a conversation keeps its messages (#4361): Off and
/// three presets, or a custom number of days within bounds, saved only once
/// something new is chosen.
void main() {
  Future<List<String>> pumpDialog(
    WidgetTester tester, {
    Size size = wideViewport,
    int currentDays = 0,
    int startDays = 0,
    bool startCustom = false,
    bool isSubmitting = false,
    String? error,
  }) async {
    final events = <String>[];
    var days = startDays;
    var custom = startCustom;
    await pumpAt(
      tester,
      StatefulBuilder(
        builder: (context, setState) => QuarkRetentionDialog(
          currentDays: currentDays,
          selectedDays: days,
          isCustom: custom,
          isSubmitting: isSubmitting,
          error: error,
          onChanged: (value, {required isCustom}) {
            events.add('changed $value ${isCustom ? 'custom' : 'preset'}');
            setState(() {
              days = value;
              custom = isCustom;
            });
          },
          onSave: () => events.add('save $days'),
          onCancel: () => events.add('cancel'),
        ),
      ),
      size: size,
    );
    return events;
  }

  Finder key(String k) => find.byKey(ValueKey(k));

  FilledButton save(WidgetTester tester) =>
      tester.widget<FilledButton>(key('retention_save'));

  testBothViewports('offers off, the presets and custom', (tester, size) async {
    await pumpDialog(tester, size: size);

    expect(find.text('Auto-delete messages'), findsOneWidget);
    for (final label in [
      'Off: keep messages',
      'After 7 days',
      'After 30 days',
      'After 90 days',
      'Custom',
    ]) {
      expect(find.text(label), findsOneWidget);
    }
    expect(save(tester).onPressed, isNull, reason: 'nothing changed yet');
    expect(tester.takeException(), isNull);
  });

  testWidgets('saves a preset', (tester) async {
    final events = await pumpDialog(tester);

    await tester.tap(key('retention_option_30'));
    await tester.pump();
    await tester.tap(key('retention_save'));
    expect(events, ['changed 30 preset', 'save 30']);
  });

  testBothViewports('takes a custom number of days within bounds', (
    tester,
    size,
  ) async {
    final events = await pumpDialog(tester, size: size);

    await tester.ensureVisible(key('retention_option_custom'));
    await tester.tap(key('retention_option_custom'));
    await tester.pump();
    expect(key('retention_custom_field'), findsOneWidget);
    expect(save(tester).onPressed, isNull, reason: 'no number yet');

    await tester.enterText(key('retention_custom_field'), '3651');
    await tester.pump();
    expect(save(tester).onPressed, isNull);
    expect(find.textContaining('Type a whole number'), findsOneWidget);

    await tester.enterText(key('retention_custom_field'), '14');
    await tester.pump();
    await tester.ensureVisible(key('retention_save'));
    await tester.tap(key('retention_save'));
    expect(events.last, 'save 14');
    expect(events, contains('changed 14 custom'));
    expect(tester.takeException(), isNull);
  });

  testWidgets('cancels, shows a refusal, and waits while saving', (
    tester,
  ) async {
    final events = await pumpDialog(
      tester,
      currentDays: 30,
      startDays: 7,
      isSubmitting: true,
      error: "Couldn't save it.",
    );

    expect(find.text("Couldn't save it."), findsOneWidget);
    expect(save(tester).onPressed, isNull);
    expect(
      tester.widget<TextButton>(key('retention_cancel')).onPressed,
      isNull,
    );
    expect(events, isEmpty);
  });

  test('warns only when more is deleted than before', () {
    expect(QuarkRetentionDialog.needsWarning(0, 30), isTrue);
    expect(QuarkRetentionDialog.needsWarning(90, 30), isTrue);
    expect(QuarkRetentionDialog.needsWarning(30, 90), isFalse);
    expect(QuarkRetentionDialog.needsWarning(30, 0), isFalse);
    expect(
      QuarkRetentionDialog.notice(1),
      'Messages here are deleted after 1 day',
    );
  });
}
