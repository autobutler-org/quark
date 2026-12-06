import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// A 1 × 1 transparent PNG.
final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=',
);

void main() {
  const preview = ValueKey('photo_adjust_preview');
  const updating = ValueKey('photo_adjust_preview_updating');
  const error = ValueKey('photo_adjust_preview_error');

  testBothViewports('waits, then shows the preview, and keeps it updating', (
    tester,
    size,
  ) async {
    await pumpAt(tester, const PhotoAdjustPreview(image: null), size: size);
    expect(find.byType(QuarkLoader), findsOneWidget);
    expect(find.byKey(preview), findsNothing);

    await pumpAt(
      tester,
      PhotoAdjustPreview(image: _png, isUpdating: true),
      size: size,
    );
    expect(find.byKey(preview), findsOneWidget);
    expect(find.byKey(updating), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testBothViewports('words a failure, with or without a preview', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      const PhotoAdjustPreview(image: null, error: "Couldn't show the photo."),
      size: size,
    );
    expect(find.byKey(error), findsOneWidget);
    expect(find.byType(QuarkLoader), findsNothing);

    await pumpAt(
      tester,
      PhotoAdjustPreview(image: _png, error: "Couldn't show the photo."),
      size: size,
    );
    expect(find.byKey(preview), findsOneWidget);
    expect(find.byKey(error), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
