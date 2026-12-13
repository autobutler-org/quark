import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/photo_dates_controller.dart';
import 'package:quark/models/photo_date.dart';
import 'package:quark/utils/error_text.dart';

/// #4174: a photo's date is corrected on the Quark, a selection in as few
/// requests as the Quark's limit allows, and Undo puts back exactly what
/// was there.
typedef Call = ({
  List<({String serial, String relPath})> photos,
  PhotoDateAction action,
});

void main() {
  List<({String serial, String relPath})> photos(int n) => [
    for (var i = 0; i < n; i++) (serial: '', relPath: 'p$i.jpg'),
  ];

  PhotoDatesResult changedAll(List<({String serial, String relPath})> ps) =>
      PhotoDatesResult(
        changed: ps.length,
        previous: [
          for (final p in ps)
            PhotoDateEdit(serial: p.serial, relPath: p.relPath),
        ],
      );

  test('a shift is one request and its result is kept for Undo', () async {
    final calls = <Call>[];
    final controller = PhotoDatesController(
      adjust: (ps, action) async {
        calls.add((photos: ps, action: action));
        return changedAll(ps);
      },
    );

    final result = await controller.apply(
      photos(200),
      const PhotoDateAction.shift(Duration(hours: 1)),
    );

    expect(calls, hasLength(1));
    expect(calls.single.photos, hasLength(200));
    expect(calls.single.action.shift, const Duration(hours: 1));
    expect(result?.changed, 200);
    expect(controller.canUndo, isTrue);
    expect(controller.busy, isFalse);
  });

  test('a selection past the limit goes in parts, and Undo restores every '
      'part', () async {
    final calls = <Call>[];
    final controller = PhotoDatesController(
      maxPerRequest: 2,
      adjust: (ps, action) async {
        calls.add((photos: ps, action: action));
        return action.kind == PhotoDateActionKind.restore
            ? PhotoDatesResult(changed: action.previous.length)
            : changedAll(ps);
      },
    );

    final result = await controller.apply(
      photos(5),
      const PhotoDateAction.zone(60),
    );
    expect(calls.map((c) => c.photos.length), [2, 2, 1]);
    expect(result?.changed, 5);
    expect(result?.previous, hasLength(5));

    calls.clear();
    final undone = await controller.undo();
    expect(
      calls.map((c) => c.action.kind),
      everyElement(PhotoDateActionKind.restore),
    );
    expect(calls.map((c) => c.action.previous.length), [2, 2, 1]);
    expect(undone?.changed, 5);
    expect(controller.canUndo, isFalse);
  });

  test('a refusal is kept in error and leaves nothing to undo', () async {
    final controller = PhotoDatesController(
      adjust: (_, _) async => throw const ApiException(403, 'read only'),
    );

    final result = await controller.apply(
      photos(1),
      const PhotoDateAction.revert(),
    );

    expect(result, isNull);
    expect(controller.error, isA<ApiException>());
    expect(controller.canUndo, isFalse);
    expect(controller.busy, isFalse);
  });

  test('nothing selected sends nothing', () async {
    var called = false;
    final controller = PhotoDatesController(
      adjust: (_, _) async {
        called = true;
        return const PhotoDatesResult();
      },
    );
    expect(
      await controller.apply(const [], const PhotoDateAction.revert()),
      isNull,
    );
    expect(called, isFalse);
  });
}
