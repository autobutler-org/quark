import 'package:flutter_test/flutter_test.dart';
import 'package:quark/utils/file_kind.dart';

void main() {
  test('fileKindForName classifies by lowercase extension', () {
    expect(fileKindForName('logo.svg'), FileKind.svg);
    expect(fileKindForName('clip.ts'), FileKind.video, reason: 'MPEG-TS');
    expect(fileKindForName('app.tsx'), FileKind.code);
    expect(fileKindForName('BEACH.JPG'), FileKind.image);
    expect(fileKindForName('budget.xlsm'), FileKind.xlsx);
    expect(fileKindForName('calc.ods'), FileKind.xlsx);
    expect(fileKindForName('LEGACY.XLS'), FileKind.xlsx);
    expect(fileKindForName('notes.qdoc'), FileKind.qdoc);
    expect(fileKindForName('deck.odp'), FileKind.slideshow);
    expect(fileKindForName('DECK.ODP'), FileKind.slideshow);
    expect(fileKindForName('novel.epub'), FileKind.epub);
    expect(fileKindForName('novel.mobi'), FileKind.epub);
    expect(fileKindForName('novel.azw3'), FileKind.epub);
    expect(fileKindForName('NOVEL.AZW'), FileKind.epub);
    expect(fileKindForName('backup.tar.gz'), FileKind.archive);
    expect(fileKindForName('Makefile'), FileKind.generic);
  });

  test('only natively decoded formats preview without the server', () {
    expect(clientDecodedImageExtensions, contains(fileExtension('A.PNG')));
    for (final name in ['a.heic', 'a.raf', 'a.avif', 'a.bmp']) {
      expect(
        clientDecodedImageExtensions,
        isNot(contains(fileExtension(name))),
      );
    }
  });

  test('only prose files are spell checked', () {
    for (final name in ['notes.txt', 'README.md', 'guide.markdown', 'a.RST']) {
      expect(isProseFile(name), isTrue, reason: name);
    }
    // Text, but not prose: underlining its tokens would be noise.
    for (final name in ['server.log', '.env', 'main.go', 'app.json', 'x']) {
      expect(isProseFile(name), isFalse, reason: name);
    }
  });

  test('every archive extension the server reads is an archive (#3232)', () {
    for (final name in [
      'a.tar.zst',
      'a.tzst',
      'a.tar.xz',
      'a.txz',
      'a.tar.bz2',
      'a.tbz2',
      'a.tbz',
      'a.zst',
      'a.xz',
      'a.bz2',
      'a.jar',
      'a.apk',
      'a.whl',
    ]) {
      expect(fileKindForName(name), FileKind.archive, reason: name);
    }
    for (final name in [
      'a.cbz',
      'A.CBZ',
      'a.cbr',
      'A.CBR',
      'a.cb7',
      'A.CB7',
      'a.cbt',
      'A.CBT',
    ]) {
      expect(fileKindForName(name), FileKind.cbz, reason: name);
      expect(fileKindLabel(fileKindForName(name)), 'Comic', reason: name);
    }
  });

  test('TIFF and BMP get a server thumbnail (#4199)', () {
    for (final ext in ['.tif', '.tiff', '.bmp']) {
      expect(thumbnailImageExtensions, contains(ext), reason: ext);
    }
  });

  test('every camera RAW gets a server thumbnail (#4198)', () {
    expect(thumbnailImageExtensions, contains('.cr2'));
    expect(thumbnailImageExtensions, containsAll(rawImageExtensions));
  });

  // #4200: the extension lists disagreed, so a RAW format could be an image
  // the viewer never asked the Quark to convert.
  test('every image extension has exactly one way to be shown (#4200)', () {
    final groups = [
      clientDecodedImageExtensions,
      heicImageExtensions,
      serverConvertedImageExtensions,
      undecodedImageExtensions,
    ];
    for (final extension in knownFileExtensions) {
      if (fileKindForName('a$extension') != FileKind.image) continue;
      expect(
        groups.where((group) => group.contains(extension)),
        hasLength(1),
        reason: extension,
      );
    }
    for (final extension in groups.expand((group) => group)) {
      expect(fileKindForName('a$extension'), FileKind.image, reason: extension);
    }
    expect(undecodedImageExtensions, isEmpty);
  });

  test('every camera RAW format and JPEG XL is an image (#4200)', () {
    for (final extension in [
      '.raf',
      '.pef',
      '.3fr',
      '.iiq',
      '.erf',
      '.mrw',
      '.srw',
      '.kdc',
      '.dcr',
      '.mos',
      '.jxl',
    ]) {
      expect(fileKindForName('a$extension'), FileKind.image, reason: extension);
      expect(
        fileKindForName('A${extension.toUpperCase()}'),
        FileKind.image,
        reason: extension,
      );
    }
    expect(rawImageExtensions, hasLength(23));
    for (final extension in rawImageExtensions) {
      expect(fileKindForName('a$extension'), FileKind.image, reason: extension);
      expect(serverConvertedImageExtensions, contains(extension));
    }
  });

  test('AVIF gets a server thumbnail and a server JPEG (#4201)', () {
    expect(thumbnailImageExtensions, contains('.avif'));
    expect(serverConvertedImageExtensions, contains('.avif'));
    expect(undecodedImageExtensions, isNot(contains('.avif')));
  });

  test('JPEG XL gets a server thumbnail and a server JPEG (#4653)', () {
    expect(thumbnailImageExtensions, contains('.jxl'));
    expect(serverConvertedImageExtensions, contains('.jxl'));
    expect(undecodedImageExtensions, isNot(contains('.jxl')));
  });
}
