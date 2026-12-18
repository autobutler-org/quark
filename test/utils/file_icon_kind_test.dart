import 'package:flutter_test/flutter_test.dart';
import 'package:quark/utils/file_kind.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// #3730: a file's icon follows its [FileKind], so a viewer-backed file never
/// falls back to the generic glyph.
void main() {
  const genericKinds = {
    FileKind.text,
    FileKind.code,
    FileKind.epub,
    FileKind.cbz,
    FileKind.generic,
  };

  test('every viewer-backed extension maps to a non-generic glyph', () {
    for (final ext in knownFileExtensions) {
      final name = 'file$ext';
      final kind = fileKindForName(name);
      final glyph = QuarkFileIcon.iconFor(fileIconKindForName(name));
      if (genericKinds.contains(kind)) continue;
      expect(
        glyph,
        isNot(QuarkIcons.insert_drive_file_outlined),
        reason: '$ext ($kind) should not use the generic file glyph',
      );
    }
  });

  test('a folder is a folder whatever its name', () {
    expect(
      fileIconKindForName('backup.zip', isDir: true),
      QuarkFileKind.folder,
    );
  });

  test('FB2 variants classify as books, including compound .fb2.zip', () {
    for (final name in [
      'novel.fb2',
      'novel.fbz',
      'novel.fb2.zip',
      'NOVEL.FB2.ZIP',
    ]) {
      expect(fileKindForName(name), FileKind.epub, reason: name);
      expect(fileKindLabel(fileKindForName(name)), 'Book', reason: name);
    }
    expect(fileKindForName('plain.zip'), FileKind.archive);
  });
}
