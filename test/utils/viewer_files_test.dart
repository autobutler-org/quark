// cspell:ignore bgcode gcode toolpath
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/router.dart';
import 'package:quark/utils/code_viewer_files.dart';
import 'package:quark/utils/document_viewer_files.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/file_kind.dart';
import 'package:quark/utils/gcode_viewer_files.dart';
import 'package:quark/utils/markdown_viewer_files.dart';
import 'package:quark/utils/model_viewer_files.dart';
import 'package:quark/utils/presentation_viewer_files.dart';
import 'package:quark/utils/workbook_viewer_files.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Which files each read-only viewer claims, where `/view` redirects them,
/// sibling conversion paths, and link resolution.
void main() {
  group('code viewer (#2991)', () {
    test('matches source, config, log and plain text files only', () {
      for (final name in [
        'main.go',
        'config.YAML',
        'data.json',
        'server.log',
        'Dockerfile',
        'src/Makefile',
        'deploy/run.sh',
        // Plain text reads like any other text file, with Edit a tap away
        // (#3186).
        'notes.txt',
        'makefile/notes.txt',
        'docs/guide.rst',
      ]) {
        expect(opensInCodeViewer(name), isTrue, reason: name);
      }
      for (final name in [
        'README.md',
        'notes/trip.markdown',
        'report.qdoc',
        'photo.jpg',
        'data.csv',
        'archive.zip',
        'LICENSE',
      ]) {
        expect(opensInCodeViewer(name), isFalse, reason: name);
      }
    });
  });

  group('document viewer (#3265)', () {
    test('opens Word, OpenDocument and RTF documents only', () {
      for (final name in ['a.docx', 'a.docm', 'a.odt', 'a.rtf', 'A.DOCX']) {
        expect(opensInDocumentViewer(name), isTrue, reason: name);
      }
      for (final name in ['a.qdoc', 'a.doc', 'a.pdf', 'a.pptx', 'docx']) {
        expect(opensInDocumentViewer(name), isFalse, reason: name);
      }
      for (final extension in documentViewerExtensions) {
        expect(
          fileKindForName('a$extension'),
          FileKind.docx,
          reason: extension,
        );
      }
    });

    test('places the converted .qdoc beside the document', () {
      expect(siblingQdocPath('resume.docx'), 'resume.qdoc');
      expect(
        siblingQdocPath('papers/my cv.final.odt'),
        'papers/my cv.final.qdoc',
      );
      expect(siblingQdocPath('v1.2/notes.rtf'), 'v1.2/notes.qdoc');
    });
  });

  group('gcode viewer (#3229)', () {
    test('claims G-code extensions and redirects /view links', () {
      for (final name in ['cup.gcode', 'prints/Cup.GCODE', 'a.gco', 'b.g']) {
        expect(opensInGcodeViewer(name), isTrue, reason: name);
      }
      for (final name in ['part.stl', 'gcode', 'a.nc', 'a.bgcode', 'a.txt']) {
        expect(opensInGcodeViewer(name), isFalse, reason: name);
      }
      expect(
        viewFileRedirect('prints/cup.gcode', null),
        '/gcode/prints/cup.gcode',
      );
      expect(
        viewerRouteFor('prints/cup.gco', serial: 's1'),
        '/gcode/prints/cup.gco?serial=s1',
      );
    });
  });

  group('markdown viewer (#2987)', () {
    test('claims Markdown files and redirects /view links', () {
      expect(opensInMarkdownViewer('README.md'), isTrue);
      expect(opensInMarkdownViewer('notes/Guide.MARKDOWN'), isTrue);
      expect(opensInMarkdownViewer('todo.txt'), isFalse);
      expect(opensInMarkdownViewer('main.go'), isFalse);
      expect(opensInMarkdownViewer('md'), isFalse);
      expect(
        viewFileRedirect('notes/readme.md', null),
        '/markdown/notes/readme.md',
      );
      expect(
        viewFileRedirect('notes/readme.markdown', 's1'),
        '/markdown/notes/readme.markdown?serial=s1',
      );
      expect(viewFileRedirect('notes/todo.txt', null), '/code/notes/todo.txt');
    });

    group('resolveMarkdownLink', () {
      ({MarkdownLinkKind kind, String value}) at(String href) =>
          resolveMarkdownLink('docs/guide/readme.md', href);

      test('resolves relative, root, percent-encoded and remote addresses', () {
        expect(at('img/a.png'), (
          kind: MarkdownLinkKind.file,
          value: 'docs/guide/img/a.png',
        ));
        expect(at('./other.md#section'), (
          kind: MarkdownLinkKind.file,
          value: 'docs/guide/other.md',
        ));
        expect(at('../shared/b%20c.png?raw=1'), (
          kind: MarkdownLinkKind.file,
          value: 'docs/shared/b c.png',
        ));
        expect(at('/top.png'), (kind: MarkdownLinkKind.file, value: 'top.png'));
        expect(at('../../../../etc/passwd'), (
          kind: MarkdownLinkKind.file,
          value: 'etc/passwd',
        ));
        expect(resolveMarkdownLink('my notes/100%/a.md', 'b.png'), (
          kind: MarkdownLinkKind.file,
          value: 'my notes/100%/b.png',
        ));
        expect(at('https://example.com/a.png'), (
          kind: MarkdownLinkKind.remote,
          value: 'https://example.com/a.png',
        ));
        expect(at('HTTP://example.com').kind, MarkdownLinkKind.remote);
      });

      test('leaves anchors, other schemes and junk alone', () {
        for (final href in [
          '#heading',
          '',
          'javascript:alert(1)',
          'data:image/png;base64,AAAA',
          'file:///etc/passwd',
          'mailto:a@example.com',
          '//example.com/a.png',
          'https:///nohost',
          'http://[bad',
        ]) {
          expect(at(href).kind, MarkdownLinkKind.other, reason: href);
        }
      });
    });
  });

  group('model viewer (#2988)', () {
    test('claims STL, OBJ, PLY, glTF and 3MF and redirects /view links', () {
      expect(modelFormatForName('prints/Part.STL'), QuarkModelFormat.stl);
      expect(modelFormatForName('scan.obj'), QuarkModelFormat.obj);
      expect(modelFormatForName('bunny.ply'), QuarkModelFormat.ply);
      expect(modelFormatForName('car.gltf'), QuarkModelFormat.gltf);
      expect(modelFormatForName('Car.GLB'), QuarkModelFormat.gltf);
      expect(modelFormatForName('plate.3MF'), QuarkModelFormat.threeMf);
      for (final name in ['part.fbx', 'part.step', 'stl', 'a.bin', 'a.txt']) {
        expect(opensInModelViewer(name), isFalse, reason: name);
      }
      expect(
        viewFileRedirect('prints/part.stl', null),
        '/model/prints/part.stl',
      );
      expect(
        viewFileRedirect('scans/bunny.ply', 's1'),
        '/model/scans/bunny.ply?serial=s1',
      );
      expect(viewFileRedirect('models/car.glb', null), '/model/models/car.glb');
      expect(
        viewFileRedirect('prints/plate.3mf', null),
        '/model/prints/plate.3mf',
      );
      expect(viewFileRedirect('models/part.fbx', null), isNull);
    });

    test('gives every fallback reason its own sentence', () {
      final sentences = {
        for (final issue in QuarkModelParseIssue.values)
          Errors.modelPreview(issue),
      };
      expect(sentences, hasLength(QuarkModelParseIssue.values.length));
      for (final sentence in sentences) {
        expect(sentence, endsWith('.'));
      }
    });
  });

  group('presentation viewer (#3268, #3274)', () {
    test('opens OOXML PowerPoint and OpenDocument presentations only', () {
      for (final name in [
        'talk.pptx',
        'talk.pptm',
        'show.ppsx',
        'DECK.PPTX',
        'deck.odp',
        'DECK.ODP',
      ]) {
        expect(opensInPresentationViewer(name), isTrue, reason: name);
      }
      for (final name in [
        'old.ppt',
        'deck.qslide',
        'deck.otp',
        'pptx',
        'odp',
      ]) {
        expect(opensInPresentationViewer(name), isFalse, reason: name);
      }
      for (final extension in presentationViewerExtensions) {
        expect(
          fileKindForName('a$extension'),
          FileKind.slideshow,
          reason: extension,
        );
      }
      expect(fileKindForName('legacy.ppt'), FileKind.generic);
    });
  });

  group('workbook viewer', () {
    test('matches workbook extensions case-insensitively', () {
      for (final name in [
        'budget.xlsx',
        'BUDGET.XLSX',
        'finances/macros.xlsm',
        'Finances/Macros.XlSm',
        'calc.ods',
        'finances/LEGACY.XLS',
      ]) {
        expect(opensInWorkbookViewer(name), isTrue, reason: name);
      }
      for (final name in [
        'budget.qsheet',
        'table.csv',
        'template.ots',
        'report.docx',
        'notes.txt',
        'README',
      ]) {
        expect(opensInWorkbookViewer(name), isFalse, reason: name);
      }
    });

    test('places the converted .qsheet beside the workbook', () {
      expect(siblingQsheetPath('budget.xlsx'), 'budget.qsheet');
      expect(
        siblingQsheetPath('finances/2026/budget.xlsm'),
        'finances/2026/budget.qsheet',
      );
      expect(siblingQsheetPath('v1.2/my.budget.xlsx'), 'v1.2/my.budget.qsheet');
      expect(siblingQsheetPath('finances/calc.ods'), 'finances/calc.qsheet');
      expect(siblingQsheetPath('legacy.xls'), 'legacy.qsheet');
      expect(siblingQsheetPath('v1.2/budget'), 'v1.2/budget.qsheet');
      expect(siblingQsheetPath('budget'), 'budget.qsheet');
    });
  });
}
