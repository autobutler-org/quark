import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// Correcting where a photo was taken (#4175). The parts worth guarding are
/// that only a position a map can place is ever handed out, and that remove
/// and revert appear only when the caller offers them.
void main() {
  Future<List<String>> pumpDialog(
    WidgetTester tester, {
    Size size = wideViewport,
    double? latitude,
    double? longitude,
    bool canRemove = true,
    bool canRevert = true,
    bool isSubmitting = false,
    String? error,
  }) async {
    final events = <String>[];
    await pumpAt(
      tester,
      PhotoLocationDialog(
        title: 'Location of 3 photos',
        latitude: latitude,
        longitude: longitude,
        isSubmitting: isSubmitting,
        error: error,
        onSet: (p) => events.add('set ${p.latitude}, ${p.longitude}'),
        onRemove: canRemove ? () => events.add('remove') : null,
        onRevert: canRevert ? () => events.add('revert') : null,
        onCancel: () => events.add('cancel'),
      ),
      size: size,
    );
    return events;
  }

  Finder key(String name) =>
      find.byKey(ValueKey('photo_location_dialog_$name'));

  VoidCallback? onPressed(WidgetTester tester, String name) =>
      tester.widget<ButtonStyleButton>(key(name)).onPressed;

  testBothViewports('saves a typed position and fits', (tester, size) async {
    final events = await pumpDialog(tester, size: size);

    await tester.enterText(key('field'), ' -33.8568,151.2153 ');
    await tester.pump();
    await tester.tap(key('save'));
    await tester.pump();

    expect(events, ['set -33.8568, 151.2153']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('starts from the position it is given', (tester) async {
    final events = await pumpDialog(
      tester,
      latitude: 51.5007,
      longitude: -0.1246,
    );

    expect(find.text('51.5007, -0.1246'), findsOneWidget);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    expect(events, ['set 51.5007, -0.1246']);
  });

  testWidgets('holds Save until the field is a position', (tester) async {
    final events = await pumpDialog(tester);

    for (final text in [
      '',
      '48.85',
      'north, east',
      '91, 2',
      '1, 181',
      '0, 0',
    ]) {
      await tester.enterText(key('field'), text);
      await tester.pump();
      expect(onPressed(tester, 'save'), isNull, reason: text);
    }
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    expect(events, isEmpty);
  });

  testWidgets('remove, revert and cancel reach their callbacks', (
    tester,
  ) async {
    final events = await pumpDialog(tester);

    for (final name in ['remove', 'revert', 'cancel']) {
      await tester.tap(key(name));
      await tester.pump();
    }
    expect(events, ['remove', 'revert', 'cancel']);
  });

  testWidgets('leaves out remove and revert when not offered', (tester) async {
    await pumpDialog(tester, canRemove: false, canRevert: false);

    expect(key('remove'), findsNothing);
    expect(key('revert'), findsNothing);
  });

  testWidgets('while submitting every button is off and the error shows', (
    tester,
  ) async {
    await pumpDialog(
      tester,
      latitude: 1,
      longitude: 2,
      isSubmitting: true,
      error: "Couldn't change the location.",
    );

    for (final name in ['save', 'remove', 'revert', 'cancel']) {
      expect(onPressed(tester, name), isNull, reason: name);
    }
    expect(find.text("Couldn't change the location."), findsOneWidget);
  });

  test('parse reads two numbers a map can place', () {
    expect(PhotoLocationDialog.parse('55.95 -3.19'), (
      latitude: 55.95,
      longitude: -3.19,
    ));
    expect(PhotoLocationDialog.parse('90, -180'), (
      latitude: 90.0,
      longitude: -180.0,
    ));
    for (final text in ['', '1', '1, 2, 3', 'a, b', 'NaN, 1', '-90.1, 0']) {
      expect(PhotoLocationDialog.parse(text), isNull, reason: text);
    }
  });
}
