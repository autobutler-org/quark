import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/photo_adjust_controller.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// A preview service that answers each request when the test says.
class FakePreviews {
  final requests = <Map<String, double>>[];
  final _pending = <Completer<Uint8List>>[];

  Future<Uint8List> call(
    String relPath,
    Map<String, double> adjustments, {
    String? serial,
    int maxSide = 0,
  }) {
    requests.add(adjustments);
    final c = Completer<Uint8List>();
    _pending.add(c);
    return c.future;
  }

  /// Answers the oldest request with a one-byte "preview" [marker].
  Future<void> answer(int marker) async {
    _pending.removeAt(0).complete(Uint8List.fromList([marker]));
    await pumpEventQueue();
  }

  Future<void> fail() async {
    _pending.removeAt(0).completeError(Exception('boom'));
    await pumpEventQueue();
  }
}

void main() {
  PhotoAdjustController controller(
    FakePreviews previews, {
    String relPath = 'Trip/a.jpg',
  }) => PhotoAdjustController(
    relPath: relPath,
    loadPreview: previews.call,
    saveAdjustments:
        (relPath, adjustments, {String? serial, bool asCopy = false}) async =>
            asCopy ? 'Trip/a (edited).jpg' : relPath,
    debounce: Duration.zero,
  );

  final lifted = const PhotoAdjustments().withValue(
    PhotoAdjustment.shadows,
    0.5,
  );

  test('loads the unadjusted photo, then previews each setting', () async {
    final previews = FakePreviews();
    final c = controller(previews);
    unawaited(c.load());
    await pumpEventQueue();
    expect(c.isPreviewing, isTrue);
    expect(previews.requests.single['shadows'], 0);
    await previews.answer(1);
    expect(c.preview, [1]);
    expect(c.hasChanges, isFalse);

    c.setAdjustments(lifted);
    await pumpEventQueue();
    expect(c.hasChanges, isTrue);
    expect(previews.requests.last['shadows'], 0.5);
    await previews.answer(2);
    expect(c.preview, [2]);
    expect(c.isPreviewing, isFalse);
  });

  test('keeps one preview in flight and catches up after it', () async {
    final previews = FakePreviews();
    final c = controller(previews);
    unawaited(c.load());
    await pumpEventQueue();

    c.setAdjustments(lifted);
    c.setAdjustments(lifted.withValue(PhotoAdjustment.tint, 0.2));
    await pumpEventQueue();
    expect(previews.requests, hasLength(1), reason: 'one at a time');

    await previews.answer(1);
    expect(previews.requests, hasLength(2));
    expect(previews.requests.last['tint'], 0.2);
    await previews.answer(2);
    expect(c.preview, [2]);
    expect(previews.requests, hasLength(2), reason: 'nothing left to draw');
  });

  test('keeps the last preview when a newer one fails', () async {
    final previews = FakePreviews();
    final c = controller(previews);
    unawaited(c.load());
    await pumpEventQueue();
    await previews.answer(1);

    c.setAdjustments(lifted);
    await pumpEventQueue();
    await previews.fail();
    expect(c.preview, [1]);
    expect(c.previewError, isNotNull);
    expect(c.isPreviewing, isFalse);
  });

  test('saves over a JPEG or as a copy, and only copies a HEIC', () async {
    final c = controller(FakePreviews())..setAdjustments(lifted);
    expect(c.canSaveOver, isTrue);
    expect(await c.save(asCopy: false), 'Trip/a.jpg');
    expect(await c.save(asCopy: true), 'Trip/a (edited).jpg');
    expect(c.isSaving, isFalse);

    expect(controller(FakePreviews(), relPath: 'b.HEIC').canSaveOver, isFalse);
  });
}
