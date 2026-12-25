import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/presentation_viewer_controller.dart';
import 'package:quark/services/previews_service.dart';
import 'package:quark/services/slides_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_slides/quark_slides.dart';

/// State behind the read-only presentation viewer (#3268): loading slides and
/// warnings, navigating slides, toggling notes, dismissing warnings, resolving
/// package-part images, and importing as Quark slides.
void main() {
  final sample = Presentation(
    title: 'Deck',
    slides: [
      Slide(id: 's1', notes: 'Opening note'),
      Slide(id: 's2', notes: ''),
      Slide(id: 's3', notes: 'Closing note'),
    ],
  );

  LoadPresentationPreviewFn loaderOf(
    Presentation deck, {
    int warnings = 0,
    List<String>? asked,
  }) => (path, {serial}) async {
    asked?.add('$path@$serial');
    return (presentation: deck, warningCount: warnings);
  };

  Future<PowerPointImport> neverImports(String path, {String? serial}) =>
      fail('nothing should import');

  test('load fetches the deck, warning count, and clamps startIndex', () async {
    final asked = <String>[];
    final controller = PresentationViewerController(
      path: 'talks/q1.pptx',
      serial: 'usb1',
      startIndex: 1,
      loadSlides: loaderOf(sample, warnings: 2, asked: asked),
      importPowerPoint: neverImports,
    );
    addTearDown(controller.dispose);
    expect(controller.isLoading, isTrue);
    expect(controller.canPresent, isFalse);
    expect(controller.canImport, isFalse);

    await controller.load();

    expect(asked, ['talks/q1.pptx@usb1']);
    expect(controller.isLoading, isFalse);
    expect(controller.error, isNull);
    expect(controller.slides, hasLength(3));
    expect(controller.index, 1);
    expect(controller.warningCount, 2);
    expect(controller.warningsDismissed, isFalse);
    expect(controller.canPresent, isTrue);
    expect(controller.canImport, isTrue);
  });

  test('navigation clamps cleanly and updates speaker notes', () async {
    final controller = PresentationViewerController(
      path: 'talks/q1.pptx',
      loadSlides: loaderOf(sample),
      importPowerPoint: neverImports,
    );
    addTearDown(controller.dispose);
    await controller.load();

    expect(controller.isFirst, isTrue);
    expect(controller.isLast, isFalse);
    expect(controller.speakerNotes, 'Opening note');

    controller.previous();
    expect(controller.index, 0);

    controller.next();
    expect(controller.index, 1);
    expect(controller.speakerNotes, '');

    controller.goTo(99);
    expect(controller.index, 2);
    expect(controller.isLast, isTrue);
    expect(controller.speakerNotes, 'Closing note');

    controller.toggleNotes();
    expect(controller.notesOpen, isTrue);
    controller.toggleNotes();
    expect(controller.notesOpen, isFalse);
  });

  test('dismissWarnings hides the banner until a reload', () async {
    final controller = PresentationViewerController(
      path: 'talks/q1.pptx',
      loadSlides: loaderOf(sample, warnings: 1),
      importPowerPoint: neverImports,
    );
    addTearDown(controller.dispose);
    await controller.load();

    controller.dismissWarnings();
    expect(controller.warningsDismissed, isTrue);

    await controller.load();
    expect(controller.warningsDismissed, isFalse);
  });

  test('a failed load stores the error and retry recovers', () async {
    var fail = true;
    final controller = PresentationViewerController(
      path: 'talks/q1.pptx',
      loadSlides: (path, {serial}) async => fail
          ? throw const ApiException(400, 'not a presentation')
          : (presentation: sample, warningCount: 0),
      importPowerPoint: neverImports,
    );
    addTearDown(controller.dispose);

    await controller.load();
    expect(controller.error, isA<ApiException>());
    expect(controller.canPresent, isFalse);
    expect(controller.canImport, isFalse);

    fail = false;
    await controller.load();
    expect(controller.error, isNull);
    expect(controller.canPresent, isTrue);
  });

  test('a slow first load does not overwrite a newer reload', () async {
    final first = Completer<SlidesPreview>();
    var calls = 0;
    final controller = PresentationViewerController(
      path: 'talks/q1.pptx',
      loadSlides: (path, {serial}) => calls++ == 0
          ? first.future
          : Future.value((presentation: sample, warningCount: 0)),
      importPowerPoint: neverImports,
    );
    addTearDown(controller.dispose);

    final slow = controller.load();
    await controller.load();
    first.complete((
      presentation: Presentation(title: 'Stale', slides: const []),
      warningCount: 9,
    ));
    await slow;

    expect(controller.slides, hasLength(3));
    expect(controller.warningCount, 0);
  });

  test('imageUrl resolves package parts via partUrl and files via mediaUrl', () {
    final controller = PresentationViewerController(
      path: 'talks/q1.pptx',
      serial: 'usb1',
      loadSlides: loaderOf(sample),
      importPowerPoint: neverImports,
      partUrl: (part, {required filePath, String? serial}) =>
          Uri.parse('https://quark.local/part?p=$part&f=$filePath&s=$serial'),
      mediaUrl: (path, {String? serial}) =>
          Uri.parse('https://quark.local/media/$path?s=$serial'),
    );
    addTearDown(controller.dispose);

    expect(
      controller.imageUrl('part:ppt/media/image3.png').toString(),
      'https://quark.local/part?p=ppt/media/image3.png&f=talks/q1.pptx&s=usb1',
    );
    expect(
      controller.imageUrl('part:Pictures/100001.png').toString(),
      'https://quark.local/part?p=Pictures/100001.png&f=talks/q1.pptx&s=usb1',
    );
    expect(
      controller.imageUrl('/photos/pic.jpg').toString(),
      'https://quark.local/media/photos/pic.jpg?s=usb1',
    );
  });

  test('importAsSlides tracks in-flight state and returns result', () async {
    final pending = Completer<PowerPointImport>();
    final asked = <String>[];
    final controller = PresentationViewerController(
      path: 'talks/q1.pptx',
      serial: 'usb1',
      loadSlides: loaderOf(sample),
      importPowerPoint: (path, {serial}) {
        asked.add('$path@$serial');
        return pending.future;
      },
    );
    addTearDown(controller.dispose);
    await controller.load();

    final future = controller.importAsSlides();
    expect(controller.isImporting, isTrue);
    expect(controller.canImport, isFalse);

    pending.complete((
      path: 'talks/q1.qslide',
      slides: 3,
      warnings: const [(slide: 2, message: 'SmartArt not shown')],
    ));
    final result = await future;

    expect(asked, ['talks/q1.pptx@usb1']);
    expect(result.path, 'talks/q1.qslide');
    expect(result.warnings, hasLength(1));
    expect(controller.isImporting, isFalse);
    expect(controller.canImport, isTrue);
  });
}
