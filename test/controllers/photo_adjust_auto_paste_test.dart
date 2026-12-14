import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/photo_adjust_controller.dart';
import 'package:quark/controllers/photo_edit_clipboard.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The editor's time-savers (#4197): Auto, and Copy edits and Paste edits.
void main() {
  // Auto's levels for a dim photo with a blue cast, as the Quark answers.
  final auto = const PhotoAdjustments()
      .withLevel(
        PhotoChannel.rgb,
        const PhotoLevel(black: 0.2, white: 0.75, gamma: 1.222),
      )
      .withLevel(PhotoChannel.blue, const PhotoLevel(gamma: 0.82));

  late int autoCalls;
  late PhotoEditClipboard clipboard;

  PhotoAdjustController controller({
    String relPath = 'Trip/a.jpg',
    PhotoAdjustments? answer,
    Object? failure,
  }) => PhotoAdjustController(
    relPath: relPath,
    loadPreview:
        (relPath, adjustments, {String? serial, int maxSide = 0}) async =>
            Uint8List(1),
    saveAdjustments:
        (relPath, adjustments, {String? serial, bool asCopy = false}) async =>
            relPath,
    debounce: Duration.zero,
    listPresets: () async => const [],
    autoAdjust: (relPath, {String? serial}) async {
      autoCalls++;
      if (failure != null) throw failure;
      return answer ?? auto;
    },
    clipboard: clipboard,
  );

  setUp(() {
    autoCalls = 0;
    clipboard = PhotoEditClipboard();
  });

  group('Auto', () {
    test('sets the levels as one step and keeps the sliders', () async {
      final c = controller();
      c.setAdjustments(
        const PhotoAdjustments().withValue(PhotoAdjustment.vibrance, 0.2),
      );
      c.endAdjusting();

      expect(await c.toggleAuto(), isTrue);

      expect(c.isAutoOn, isTrue);
      expect(c.adjustments[PhotoAdjustment.vibrance], 0.2);
      expect(
        c.adjustments.level(PhotoChannel.rgb),
        auto.level(PhotoChannel.rgb),
      );
      expect(c.adjustments.level(PhotoChannel.blue).gamma, 0.82);
      expect(c.autoValues, auto);
      expect(c.historyLabels.last, 'Auto');
    });

    test('pressed again, it puts back what it replaced', () async {
      final c = controller();
      final before = const PhotoAdjustments().withLevel(
        PhotoChannel.red,
        const PhotoLevel(gamma: 1.5),
      );
      c.setAdjustments(before);
      c.endAdjusting();
      await c.toggleAuto();
      expect(c.adjustments.level(PhotoChannel.red), const PhotoLevel());

      expect(await c.toggleAuto(), isTrue);

      expect(c.isAutoOn, isFalse);
      expect(c.autoValues, isNull);
      expect(c.adjustments, before);
      expect(c.historyLabels.last, 'Auto off');
      // Undo goes back to Auto, which reads as on again.
      c.undo();
      expect(c.isAutoOn, isTrue);
    });

    test('moving a level after Auto turns it off but keeps the move', () async {
      final c = controller();
      await c.toggleAuto();
      c.setAdjustments(
        c.adjustments.withLevel(
          PhotoChannel.rgb,
          const PhotoLevel(black: 0.1, white: 0.75, gamma: 1.222),
        ),
      );
      expect(c.isAutoOn, isFalse);
      expect(c.adjustments.level(PhotoChannel.rgb).black, 0.1);
    });

    test('asks the Quark once per session', () async {
      final c = controller();
      await c.toggleAuto();
      await c.toggleAuto();
      await c.toggleAuto();
      expect(autoCalls, 1);
      expect(c.isAutoOn, isTrue);
    });

    test('a photo already balanced changes nothing and says so', () async {
      final c = controller(answer: const PhotoAdjustments());
      expect(await c.toggleAuto(), isFalse);
      expect(c.isAutoOn, isFalse);
      expect(c.historyLabels, [PhotoAdjustController.startLabel]);
    });

    test('a failure is rethrown and leaves the photo alone', () async {
      final c = controller(failure: const ApiException(500));
      await expectLater(c.toggleAuto(), throwsA(isA<ApiException>()));
      expect(c.isAutoLoading, isFalse);
      expect(c.adjustments.isIdentity, isTrue);
    });
  });

  group('Copy edits and Paste edits', () {
    test('copy carries the adjustments to another photo as one step', () {
      final edited = const PhotoAdjustments()
          .withValue(PhotoAdjustment.shadows, 0.3)
          .withCurve(
            PhotoChannel.rgb,
            PhotoCurve(const [Offset(0, 0.1), Offset(1, 1)]),
          );
      final first = controller();
      expect(first.canCopyEdits, isFalse);
      first.setAdjustments(edited);
      expect(first.canCopyEdits, isTrue);
      expect(first.canPasteEdits, isFalse);
      first.copyEdits();
      expect(clipboard.value, edited);
      // What is already showing is nothing to paste.
      expect(first.canPasteEdits, isFalse);

      final second = controller(relPath: 'Trip/b.jpg');
      expect(second.canPasteEdits, isTrue);
      second.pasteEdits();
      expect(second.adjustments, edited);
      expect(second.historyLabels.last, 'Paste edits');
      second.undo();
      expect(second.adjustments.isIdentity, isTrue);
    });

    test('a copy in one editor tells the others', () {
      final open = controller(relPath: 'Trip/b.jpg');
      var told = 0;
      open.addListener(() => told++);
      clipboard.copy(
        const PhotoAdjustments().withValue(PhotoAdjustment.tint, 0.1),
      );
      expect(told, greaterThan(0));
      expect(open.canPasteEdits, isTrue);
      open.dispose();
    });

    test('copying nothing empties the clipboard', () {
      clipboard.copy(
        const PhotoAdjustments().withValue(PhotoAdjustment.tint, 0.1),
      );
      controller().copyEdits();
      expect(clipboard.value, isNull);
    });
  });
}
