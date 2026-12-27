import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

// The gallery's registry is the one place every exported widget is built
// with data. Its package depends on this one, so reaching it by path is what
// avoids a dependency cycle.
// ignore: avoid_relative_lib_imports
import '../examples/widget_gallery/lib/registry.dart';
import 'support/cursor.dart';
import 'support/pump.dart';

/// Hovers everything that answers a tap in every gallery entry, on macOS, and
/// expects the pointing hand (#5717).
///
/// Material shows the hand over its own buttons on the web only, and a bare
/// `GestureDetector` never does, so a control that forgets its cursor looks
/// inert in the desktop apps. When this fails, give the control one:
/// `WidgetStateMouseCursor.clickable` on an `InkWell`, or a `QuarkTappable` in
/// place of a `GestureDetector`.
void main() {
  /// Entries with a surface that answers a tap without being a control, each
  /// with the reason it keeps the arrow.
  const exempt = {
    // A tap shows the full name, as resting on it already does.
    'DeviceTag',
    // The switch in its sheet is disabled, and still holds a recognizer.
    'FileSortViewSheet',
    // Drawing and dragging surfaces.
    'PhotoAdjustControls',
    'PhotoCurveEditor',
    'PhotoMarkupCanvas',
    'PhotoSignaturePad',
    // The page itself: a tap turns it, or brings the controls back.
    'QuarkComicView',
    'SlideshowView',
  };

  for (final entry in registry) {
    if (exempt.contains(entry.name)) continue;
    testWidgets('${entry.name} shows the hand over what it lets you click', (
      tester,
    ) async {
      await pumpAt(
        tester,
        SingleChildScrollView(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Builder(builder: (context) => entry.build(context, (_) {})),
          ),
        ),
        size: const Size(1280, 2400),
      );
      final tappable = find
          .byWidgetPredicate(
            (w) => switch (w) {
              GestureDetector() =>
                w.onTap != null || w.onTapUp != null || w.onTapDown != null,
              InkResponse() => w.onTap != null,
              _ => false,
            },
          )
          .hitTestable();
      // Found first, hovered after: a hover can rebuild what it is over.
      final centers = {
        for (final e in tappable.evaluate())
          (e.renderObject! as RenderBox).localToGlobal(
            e.size!.center(Offset.zero),
          ): e.widget,
      };
      for (final MapEntry(key: position, value: widget) in centers.entries) {
        expect(
          await cursorAt(tester, position),
          SystemMouseCursors.click,
          reason: '$widget at $position',
        );
      }
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));
  }
}
