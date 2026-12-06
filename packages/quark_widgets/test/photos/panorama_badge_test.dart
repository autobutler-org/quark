import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

void main() {
  testWidgets('labels a panorama PANO and a 360 photo 360°', (tester) async {
    await pumpAt(
      tester,
      const Column(
        children: [
          PanoramaBadge(kind: PanoramaKind.panorama),
          PanoramaBadge(kind: PanoramaKind.sphere),
        ],
      ),
    );

    expect(find.text('PANO'), findsOneWidget);
    expect(find.text('360°'), findsOneWidget);
  });

  testBothViewports('the compact chip fits a thumbnail corner', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      const Align(
        alignment: Alignment.topLeft,
        child: PanoramaBadge(kind: PanoramaKind.sphere),
      ),
      size: size,
    );

    expect(tester.getSize(find.byType(PanoramaBadge)).height, lessThan(24));
    expect(
      find.byKey(const ValueKey('panorama_badge_view_flat')),
      findsNothing,
    );
  });

  testWidgets('keeps its scrim and white text in the light theme', (
    tester,
  ) async {
    await pumpAt(
      tester,
      const PanoramaBadge(kind: PanoramaKind.panorama),
      brightness: Brightness.light,
    );

    expect(tester.widget<Text>(find.text('PANO')).style?.color, Colors.white);
  });

  testWidgets('offers View flat while looking around, and reports it', (
    tester,
  ) async {
    final changes = <bool>[];
    await pumpAt(
      tester,
      PanoramaBadge(kind: PanoramaKind.sphere, onViewFlatChanged: changes.add),
    );

    expect(find.text('View flat'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('panorama_badge_view_flat')));
    expect(changes, [true]);
  });

  testWidgets('offers Look around once flat, and reports it', (tester) async {
    final changes = <bool>[];
    await pumpAt(
      tester,
      PanoramaBadge(
        kind: PanoramaKind.panorama,
        viewFlat: true,
        onViewFlatChanged: changes.add,
      ),
    );

    expect(find.text('Look around'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('panorama_badge_view_flat')));
    expect(changes, [false]);
  });
}
