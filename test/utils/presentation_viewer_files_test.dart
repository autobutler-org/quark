import 'package:flutter_test/flutter_test.dart';
import 'package:quark/utils/file_kind.dart';
import 'package:quark/utils/presentation_viewer_files.dart';

/// Which files the read-only presentation viewer claims (#3268).
void main() {
  test('the viewer opens OOXML PowerPoint presentations', () {
    for (final name in ['talk.pptx', 'talk.pptm', 'show.ppsx', 'DECK.PPTX']) {
      expect(opensInPresentationViewer(name), isTrue, reason: name);
    }
    for (final name in ['old.ppt', 'deck.qslide', 'deck.odp', 'pptx']) {
      expect(opensInPresentationViewer(name), isFalse, reason: name);
    }
  });

  test('every extension the viewer opens is a Presentation in file_kind', () {
    for (final extension in presentationViewerExtensions) {
      expect(
        fileKindForName('a$extension'),
        FileKind.slideshow,
        reason: extension,
      );
    }
  });

  test('legacy binary .ppt stays generic', () {
    expect(fileKindForName('legacy.ppt'), FileKind.generic);
  });
}
