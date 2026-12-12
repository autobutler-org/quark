import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/widgets/image_viewer/key_photo_layer.dart';

/// A 1 × 1 PNG standing in for the key photo.
final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=',
);

/// #4159: a Live Photo's key photo drawn over its still.
void main() {
  Widget layer(ImageProvider? image, {bool reduceMotion = false}) =>
      MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(disableAnimations: reduceMotion),
          child: SizedBox(
            width: 200,
            height: 150,
            child: KeyPhotoLayer(image: image),
          ),
        ),
      );

  testWidgets('no key photo draws nothing over the still', (tester) async {
    await tester.pumpWidget(layer(null));
    expect(find.byType(Image), findsNothing);
  });

  testWidgets('a key photo covers the box and takes no touches', (
    tester,
  ) async {
    final image = MemoryImage(_png);
    await tester.pumpWidget(layer(image));
    await tester.pumpAndSettle();

    final drawn = tester.widget<Image>(find.byType(Image));
    expect(drawn.image, image);
    expect(drawn.fit, BoxFit.cover);
    expect(
      find.ancestor(
        of: find.byType(Image),
        matching: find.byType(IgnorePointer),
      ),
      findsWidgets,
    );
  });

  testWidgets('resetting fades back to the still, at once under reduced '
      'motion', (tester) async {
    await tester.pumpWidget(layer(MemoryImage(_png), reduceMotion: true));
    await tester.pumpAndSettle();
    await tester.pumpWidget(layer(null, reduceMotion: true));
    await tester.pump();

    expect(find.byType(Image), findsNothing);
  });
}
