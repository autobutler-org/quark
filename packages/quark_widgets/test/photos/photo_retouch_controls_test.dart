import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

void main() {
  bool enabled(WidgetTester tester, String key) =>
      tester.widget<QuarkBarIconButton>(find.byKey(ValueKey(key))).onPressed !=
      null;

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

  testBothViewports('red eye has no shape to choose and no strength', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      SingleChildScrollView(
        child: PhotoRetouchControls(
          effect: PhotoRetouchEffect.redEye,
          shape: PhotoRetouchShape.freehand,
          strength: 0.5,
          onEffectChanged: (_) {},
          onShapeChanged: (_) {},
          onStrengthChanged: (_) {},
        ),
      ),
      size: size,
    );
    expect(find.byType(SegmentedButton<PhotoRetouchShape>), findsNothing);
    expect(find.byKey(const ValueKey('photo_retouch_strength')), findsNothing);
    expect(find.text('Red eye'), findsOneWidget);
    expect(find.textContaining('around each red eye'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testBothViewports('keeps the effects, the shapes and the footer to one line '
      'each', (tester, size) async {
    await pumpAt(
      tester,
      SingleChildScrollView(
        child: PhotoRetouchControls(
          effect: PhotoRetouchEffect.blur,
          shape: PhotoRetouchShape.rectangle,
          strength: 0.5,
          onEffectChanged: (_) {},
          onShapeChanged: (_) {},
          onStrengthChanged: (_) {},
          onUndo: () {},
        ),
      ),
      size: size,
    );
    double top(String key) => tester.getTopLeft(find.byKey(ValueKey(key))).dy;
    final effects = {
      for (final e in PhotoRetouchEffect.values)
        top('photo_retouch_effect_${e.name}'),
    };
    expect(effects, hasLength(1));
    final shapes = {
      for (final s in ['rectangle', 'ellipse', 'freehand'])
        top('photo_retouch_shape_$s'),
    };
    expect(shapes, hasLength(1));
    expect(
      tester.getCenter(find.text('Shape')).dy,
      closeTo(shapes.single + 8, 12),
    );
    expect(top('photo_retouch_undo'), top('photo_retouch_redo'));
    expect(top('photo_retouch_redo'), top('photo_retouch_remove'));
    expect(
      tester
          .getBottomRight(find.byKey(const ValueKey('photo_retouch_remove')))
          .dx,
      lessThanOrEqualTo(size.width),
    );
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

  testBothViewports(
    'clone shows the brush and the source button instead of shapes',
    (tester, size) async {
      final events = <Object>[];
      Widget controls({required bool picking}) => SingleChildScrollView(
        child: PhotoRetouchControls(
          effect: PhotoRetouchEffect.clone,
          shape: PhotoRetouchShape.stroke,
          strength: 0.5,
          onEffectChanged: (_) {},
          onShapeChanged: (_) {},
          onStrengthChanged: (_) {},
          brush: const PhotoRetouchBrush(size: 0.1, hardness: 0.5, opacity: 1),
          onBrushChanged: events.add,
          pickingSource: picking,
          onPickSource: () => events.add('pick'),
        ),
      );
      await pumpAt(tester, controls(picking: true), size: size);
      expect(find.byType(SegmentedButton<PhotoRetouchShape>), findsNothing);
      expect(
        find.byKey(const ValueKey('photo_retouch_strength')),
        findsNothing,
      );
      expect(find.text('Tap the photo where to copy from.'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('photo_retouch_pick_source')));
      for (final key in ['size', 'hardness', 'opacity']) {
        final slider = find.byKey(ValueKey('photo_retouch_brush_$key'));
        await tester.ensureVisible(slider);
        await tester.tapAt(tester.getTopLeft(slider) + const Offset(30, 20));
      }
      expect(events.first, 'pick');
      final brushes = events.skip(1).cast<PhotoRetouchBrush>().toList();
      expect(brushes, hasLength(3));
      expect(brushes[0].size, lessThan(0.1));
      expect(brushes[0].hardness, 0.5);
      expect(brushes[1].hardness, lessThan(0.5));
      expect(brushes[1].size, 0.1);
      expect(brushes[2].opacity, lessThan(1));

      await pumpAt(tester, controls(picking: false), size: size);
      expect(find.textContaining('Paint over what to cover'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testBothViewports('heal shows the brush and no source button', (
    tester,
    size,
  ) async {
    final picked = <PhotoRetouchEffect>[];
    await pumpAt(
      tester,
      SingleChildScrollView(
        child: PhotoRetouchControls(
          effect: PhotoRetouchEffect.heal,
          shape: PhotoRetouchShape.stroke,
          strength: 0.5,
          onEffectChanged: picked.add,
          onShapeChanged: (_) {},
          onStrengthChanged: (_) {},
          brush: const PhotoRetouchBrush(),
          onBrushChanged: (_) {},
          onPickSource: () {},
        ),
      ),
      size: size,
    );
    expect(
      find.byKey(const ValueKey('photo_retouch_pick_source')),
      findsNothing,
    );
    expect(find.byType(SegmentedButton<PhotoRetouchShape>), findsNothing);
    for (final key in ['size', 'hardness', 'opacity']) {
      expect(find.byKey(ValueKey('photo_retouch_brush_$key')), findsOneWidget);
    }
    expect(find.textContaining('Brush over a spot to heal it'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('photo_retouch_effect_clone')));
    expect(picked, [PhotoRetouchEffect.clone]);
    expect(tester.takeException(), isNull);
  });
}
