import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

void main() {
  bool enabled(WidgetTester tester, String key) =>
      tester.widget<ButtonStyleButton>(find.byKey(ValueKey(key))).enabled;

  testWidgets('reports each choice, the strength and the history steps', (
    tester,
  ) async {
    final events = <String>[];
    await pumpAt(
      tester,
      SingleChildScrollView(
        child: PhotoRetouchControls(
          effect: PhotoRetouchEffect.blur,
          shape: PhotoRetouchShape.rectangle,
          strength: 0,
          onEffectChanged: (e) => events.add(e.name),
          onShapeChanged: (s) => events.add(s.name),
          onStrengthChanged: (_) => events.add('strength'),
          onUndo: () => events.add('undo'),
          onRedo: () => events.add('redo'),
          onRemoveSelected: () => events.add('remove'),
        ),
      ),
    );

    await tester.tap(
      find.byKey(const ValueKey('photo_retouch_effect_pixelate')),
    );
    await tester.tap(
      find.byKey(const ValueKey('photo_retouch_shape_freehand')),
    );
    await tester.tap(find.byKey(const ValueKey('photo_retouch_strength')));
    await tester.tap(find.byKey(const ValueKey('photo_retouch_undo')));
    await tester.tap(find.byKey(const ValueKey('photo_retouch_redo')));
    await tester.tap(find.byKey(const ValueKey('photo_retouch_remove')));

    expect(events, [
      'pixelate',
      'freehand',
      'strength',
      'undo',
      'redo',
      'remove',
    ]);
  });

  testWidgets('disables the steps it was given nothing for', (tester) async {
    await pumpAt(
      tester,
      SingleChildScrollView(
        child: PhotoRetouchControls(
          effect: PhotoRetouchEffect.pixelate,
          shape: PhotoRetouchShape.ellipse,
          strength: 0.5,
          onEffectChanged: (_) {},
          onShapeChanged: (_) {},
          onStrengthChanged: (_) {},
        ),
      ),
    );
    expect(enabled(tester, 'photo_retouch_undo'), isFalse);
    expect(enabled(tester, 'photo_retouch_redo'), isFalse);
    expect(enabled(tester, 'photo_retouch_remove'), isFalse);
  });

  testBothViewports('red eye locks the shape to ellipse and hides strength', (
    tester,
    size,
  ) async {
    final shapes = <PhotoRetouchShape>[];
    await pumpAt(
      tester,
      SingleChildScrollView(
        child: PhotoRetouchControls(
          effect: PhotoRetouchEffect.redEye,
          shape: PhotoRetouchShape.freehand,
          strength: 0.5,
          onEffectChanged: (_) {},
          onShapeChanged: shapes.add,
          onStrengthChanged: (_) {},
        ),
      ),
      size: size,
    );
    final choice = tester.widget<SegmentedButton<PhotoRetouchShape>>(
      find.byType(SegmentedButton<PhotoRetouchShape>),
    );
    expect(choice.selected, {PhotoRetouchShape.ellipse});
    expect(
      {
        for (final s in choice.segments)
          if (s.enabled) s.value,
      },
      {PhotoRetouchShape.ellipse},
    );
    await tester.tap(
      find.byKey(const ValueKey('photo_retouch_shape_freehand')),
    );
    expect(shapes, isEmpty);
    expect(find.byKey(const ValueKey('photo_retouch_strength')), findsNothing);
    expect(find.text('Red eye'), findsOneWidget);
    expect(find.textContaining('around each red eye'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testBothViewports('fits, and warns about sharing the original', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      SingleChildScrollView(
        child: PhotoRetouchControls(
          effect: PhotoRetouchEffect.blur,
          shape: PhotoRetouchShape.freehand,
          strength: 1,
          onEffectChanged: (_) {},
          onShapeChanged: (_) {},
          onStrengthChanged: (_) {},
          onUndo: () {},
        ),
      ),
      size: size,
    );
    expect(find.byKey(const ValueKey('photo_retouch_warning')), findsOneWidget);
    expect(find.textContaining('Download original'), findsOneWidget);
    expect(find.text('Rectangle'), findsOneWidget);
    expect(find.text('Freehand'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
