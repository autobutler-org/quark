import 'dart:ui' show Tristate;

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

  testWidgets('hides motion look without a callback or while viewing flat', (
    tester,
  ) async {
    await pumpAt(
      tester,
      PanoramaBadge(kind: PanoramaKind.sphere, onViewFlatChanged: (_) {}),
    );
    expect(
      find.byKey(const ValueKey('panorama_badge_motion_look')),
      findsNothing,
    );

    await pumpAt(
      tester,
      PanoramaBadge(
        kind: PanoramaKind.sphere,
        viewFlat: true,
        onViewFlatChanged: (_) {},
        onMotionLookChanged: (_) {},
      ),
    );
    expect(
      find.byKey(const ValueKey('panorama_badge_motion_look')),
      findsNothing,
    );
  });

  testWidgets('offers Move phone to look around toggle and reports state', (
    tester,
  ) async {
    final changes = <bool>[];
    final semantics = tester.ensureSemantics();
    try {
      await pumpAt(
        tester,
        PanoramaBadge(
          kind: PanoramaKind.sphere,
          motionLook: false,
          onViewFlatChanged: (_) {},
          onMotionLookChanged: changes.add,
        ),
      );

      final toggle = find.byKey(const ValueKey('panorama_badge_motion_look'));
      expect(toggle, findsOneWidget);
      expect(find.byTooltip('Move phone to look around'), findsOneWidget);
      expect(
        tester.getSemantics(toggle).flagsCollection.isToggled,
        Tristate.isFalse,
      );

      await tester.tap(toggle);
      expect(changes, [true]);

      await pumpAt(
        tester,
        PanoramaBadge(
          kind: PanoramaKind.sphere,
          motionLook: true,
          onViewFlatChanged: (_) {},
          onMotionLookChanged: changes.add,
        ),
      );
      expect(
        tester.getSemantics(toggle).flagsCollection.isToggled,
        Tristate.isTrue,
      );
      await tester.tap(toggle);
      expect(changes, [true, false]);
    } finally {
      semantics.dispose();
    }
  });

  testBothViewports('fits with motion look toggle without overflow', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      Align(
        alignment: Alignment.topRight,
        child: PanoramaBadge(
          kind: PanoramaKind.sphere,
          onViewFlatChanged: (_) {},
          onMotionLookChanged: (_) {},
        ),
      ),
      size: size,
    );

    expect(
      find.byKey(const ValueKey('panorama_badge_motion_look')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('panorama_badge_view_flat')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });
}
