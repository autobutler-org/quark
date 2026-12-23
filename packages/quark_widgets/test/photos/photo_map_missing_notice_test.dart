import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// The Locations notice when no offline map pack is installed (#5265).
void main() {
  final notice = find.byKey(const ValueKey('photo_map_missing_notice'));
  final settingsButton = find.byKey(
    const ValueKey('photo_map_missing_settings'),
  );

  testBothViewports('admin sees the status line and settings button', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      Column(children: [PhotoMapMissingNotice(onOpenSettings: () {})]),
      size: size,
    );

    expect(notice, findsOneWidget);
    expect(find.text('No map is installed on your Quark yet.'), findsOneWidget);
    expect(settingsButton, findsOneWidget);
    expect(find.text('Offline map settings'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testBothViewports(
    'non-admin sees the ask-your-manager message and no button',
    (tester, size) async {
      await pumpAt(
        tester,
        const Column(children: [PhotoMapMissingNotice()]),
        size: size,
      );

      expect(notice, findsOneWidget);
      expect(
        find.textContaining('No map is installed on your Quark yet.'),
        findsOneWidget,
      );
      expect(
        find.textContaining('Ask the person who manages your Quark'),
        findsOneWidget,
      );
      expect(settingsButton, findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('tapping the settings button calls onOpenSettings', (
    tester,
  ) async {
    var taps = 0;
    await pumpAt(
      tester,
      Column(children: [PhotoMapMissingNotice(onOpenSettings: () => taps++)]),
    );

    await tester.tap(settingsButton);
    expect(taps, 1);
  });
}
