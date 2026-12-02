import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/widgets/image_viewer/current_photo.dart';

/// #4200: a JPEG XL is listed as a photo, and nothing decodes it yet. The
/// viewer has its bytes and must say it cannot show them, not go blank or
/// throw.
void main() {
  testWidgets('a photo that will not decode says so', (tester) async {
    // The JPEG XL codestream signature, then nothing a decoder here reads.
    final jxl = Uint8List.fromList([0xFF, 0x0A, 0, 1, 2, 3, 4, 5]);
    final zoom = TransformationController();
    addTearDown(zoom.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: CurrentPhoto(
              bytes: jxl,
              rotation: const AlwaysStoppedAnimation(0),
              zoomController: zoom,
              zoomedIn: false,
              liveVideoPlaying: false,
              liveVideoController: null,
              onDoubleTapDown: (_) {},
              onDoubleTap: () {},
            ),
          ),
        ),
      ),
    );
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await tester.pump();
    }

    expect(find.byKey(const ValueKey('current_photo_unshowable')), findsOne);
    expect(find.text(Errors.photoUnshowable), findsOne);
    expect(tester.takeException(), isNull);
  });
}
