import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// Auto's levels for a dim photo with a blue cast.
final _auto = const PhotoAdjustments()
    .withLevel(
      PhotoChannel.rgb,
      const PhotoLevel(black: 0.2, white: 0.75, gamma: 1.222),
    )
    .withLevel(PhotoChannel.blue, const PhotoLevel(gamma: 0.82));

void main() {
  testBothViewports('shows Auto, Copy edits and Paste edits, and fits', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      PhotoAdjustQuickActions(
        autoOn: true,
        autoValues: _auto,
        onAuto: () {},
        onCopy: () {},
        onPaste: () {},
      ),
      size: size,
    );
    for (final key in [
      'photo_adjust_auto',
      'photo_adjust_copy_edits',
      'photo_adjust_paste_edits',
      'photo_adjust_auto_values',
    ]) {
      expect(find.byKey(ValueKey(key)), findsOneWidget);
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('writes out the levels Auto chose only while it is on', (
    tester,
  ) async {
    Widget row({required bool on}) => PhotoAdjustQuickActions(
      autoOn: on,
      autoValues: _auto,
      onAuto: () {},
      onCopy: null,
      onPaste: null,
    );
    await pumpAt(tester, row(on: true));
    expect(
      find.text(
        'Auto set RGB black 51, white 191, gamma 1.22 · Blue gamma 0.82',
      ),
      findsOneWidget,
    );
    expect(
      tester
          .widget<FilterChip>(find.byKey(const ValueKey('photo_adjust_auto')))
          .selected,
      isTrue,
    );

    await pumpAt(tester, row(on: false));
    expect(
      find.byKey(const ValueKey('photo_adjust_auto_values')),
      findsNothing,
    );
  });

  testWidgets('each action calls back, and a null one is disabled', (
    tester,
  ) async {
    final events = <String>[];
    await pumpAt(
      tester,
      PhotoAdjustQuickActions(
        autoOn: false,
        onAuto: () => events.add('auto'),
        onCopy: () => events.add('copy'),
        onPaste: null,
      ),
    );
    await tester.tap(find.byKey(const ValueKey('photo_adjust_auto')));
    await tester.tap(find.byKey(const ValueKey('photo_adjust_copy_edits')));
    await tester.tap(find.byKey(const ValueKey('photo_adjust_paste_edits')));
    expect(events, ['auto', 'copy']);
  });

  testWidgets('a loading Auto shows a loader and cannot be pressed', (
    tester,
  ) async {
    var pressed = 0;
    await pumpAt(
      tester,
      PhotoAdjustQuickActions(
        autoOn: false,
        autoLoading: true,
        onAuto: () => pressed++,
        onCopy: null,
        onPaste: null,
      ),
    );
    expect(find.byType(QuarkLoader), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('photo_adjust_auto')));
    expect(pressed, 0);
  });
}
