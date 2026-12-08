import 'package:flutter/gestures.dart' show kLongPressTimeout;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

void main() {
  const colors = [
    Color(0xFFE53935),
    Color(0xFF43A047),
    Color(0xFF1E88E5),
    Color(0xFFFDD835),
  ];
  final layout = CollageLayout.all.firstWhere((l) => l.id == 'four_grid');

  Widget canvas({
    void Function(int, CollageCrop)? onCrop,
    void Function(int, int)? onSwap,
  }) => SizedBox(
    width: 300,
    height: 300,
    child: CollageCanvas(
      aspect: 1,
      layout: layout,
      photoAspects: const [1, 4 / 3, 3 / 4, 1],
      crops: List.filled(4, CollageCrop.cover),
      borderFraction: .02,
      borderColor: Colors.white,
      imageBuilder: (context, i) => ColoredBox(color: colors[i]),
      onCropChanged: onCrop ?? (_, _) {},
      onSwap: onSwap ?? (_, _) {},
    ),
  );

  testBothViewports('lays every tile out inside the canvas', (
    tester,
    size,
  ) async {
    await pumpAt(tester, canvas(), size: size);
    for (var i = 0; i < 4; i++) {
      expect(find.byKey(ValueKey('collage_tile_$i')), findsOneWidget);
    }
    final first = tester.getRect(find.byKey(const ValueKey('collage_tile_0')));
    final last = tester.getRect(find.byKey(const ValueKey('collage_tile_3')));
    expect(first.width, closeTo(last.width, 0.01));
    expect(first.right, lessThan(last.left));
    expect(tester.takeException(), isNull);
  });

  testWidgets('a drag pans the photo in its tile', (tester) async {
    final crops = <int, CollageCrop>{};
    await pumpAt(tester, canvas(onCrop: (i, c) => crops[i] = c));
    // A 4:3 photo in a square tile has room to move sideways.
    await tester.drag(
      find.byKey(const ValueKey('collage_tile_1')),
      const Offset(-40, 0),
    );
    await tester.pump();
    expect(crops.keys, [1]);
    expect(crops[1]!.center.dx, greaterThan(.5));
  });

  testWidgets('a long press drops one tile on another to swap them', (
    tester,
  ) async {
    final swaps = <(int, int)>[];
    await pumpAt(tester, canvas(onSwap: (a, b) => swaps.add((a, b))));
    final from = tester.getCenter(find.byKey(const ValueKey('collage_tile_0')));
    final to = tester.getCenter(find.byKey(const ValueKey('collage_tile_3')));
    final gesture = await tester.startGesture(from);
    await tester.pump(kLongPressTimeout + const Duration(milliseconds: 50));
    await gesture.moveTo(to);
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();
    expect(swaps, [(0, 3)]);
  });

  testWidgets('renders cleanly when constrained to zero size', (tester) async {
    await pumpAt(
      tester,
      SizedBox.shrink(
        child: CollageCanvas(
          aspect: 1,
          layout: layout,
          photoAspects: const [1, 4 / 3, 3 / 4, 1],
          crops: List.filled(4, CollageCrop.cover),
          borderFraction: .02,
          borderColor: Colors.white,
          imageBuilder: (context, i) => ColoredBox(color: colors[i]),
          onCropChanged: (_, _) {},
          onSwap: (_, _) {},
        ),
      ),
    );
    expect(tester.takeException(), isNull);
  });
}
