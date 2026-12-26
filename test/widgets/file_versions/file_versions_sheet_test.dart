import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_quill/flutter_quill.dart' show QuillEditor;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/file_versions_controller.dart';
import 'package:quark/models/file_node.dart';
import 'package:quark/models/file_version.dart';
import 'package:quark/models/path_grant.dart';
import 'package:quark/pages/file_version_compare_page.dart';
import 'package:quark/pages/file_version_preview_page.dart';
import 'package:quark/pages/pdf_viewer_page.dart';
import 'package:quark/pages/video_viewer_page.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/widgets/file_browser/archive_text_preview.dart';
import 'package:quark/widgets/file_browser/file_browser_view/file_menu.dart';
import 'package:quark/widgets/file_versions/file_versions_sheet.dart';
import 'package:quark/widgets/document_viewer/document_viewer_image.dart';
import 'package:quark/widgets/file_versions/version_document_view.dart';
import 'package:quark/widgets/file_versions/version_qdoc_view.dart';
import 'package:quark/widgets/file_versions/version_qsheet_view.dart';
import 'package:quark/widgets/file_versions/version_qslide_view.dart';
import 'package:quark/widgets/pdf_viewer/pdf_bytes_view.dart';
import 'package:quark_slides/quark_slides.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

import '../../support/fake_video_player_platform.dart';

/// The version history sheet (#2992): it loads on open, asks before a
/// restore, previews read-only, and the file menu offers it only on the
/// internal drive: a file's versions, or a folder's settings.
void main() {
  final old = FileVersion(
    id: 'v1',
    createdAt: DateTime(2026, 10, 9, 8),
    size: 900,
  );
  final backup = FileVersion(
    id: 'v2',
    createdAt: DateTime(2026, 10, 11, 15, 4),
    size: 1200,
    label: 'Before restore',
    authorId: 1,
  );

  Future<List<String>> pumpSheet(
    WidgetTester tester, {
    String name = 'notes.md',
    ListFileVersionsFn? listVersions,
    RestoreFileVersionFn? restoreVersion,
    FileVersionContentFn? loadContent,
    CurrentContentFn? loadCurrent,
    LoadDocumentPreviewFn? loadDocumentPreview,
    LoadSlidesPreviewFn? loadSlidesPreview,
    LoadSheetPreviewFn? loadSheetPreview,
    CreateNamedVersionFn? createNamedVersion,
    DeleteFileVersionFn? deleteVersion,
    FileVersionUrlFn? versionUrl,
    List<FileVersion>? initial,
    int size = 12,
    VoidCallback? onRestored,
  }) async {
    final restored = <String>[];
    var listing = initial ?? [old];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: FileVersionsSheet(
              relPath: 'Docs/$name',
              name: name,
              size: size,
              onRestored: onRestored,
              controller: FileVersionsController(
                path: 'Docs/$name',
                selfUserId: 1,
                listVersions: listVersions ?? (_) async => listing,
                restoreVersion:
                    restoreVersion ??
                    (_, id) async {
                      restored.add(id);
                      listing = [backup, old];
                      return backup;
                    },
                loadContent:
                    loadContent ??
                    (_, _) async => Uint8List.fromList('# old text'.codeUnits),
                loadPrincipals: () async => const SharePrincipals(),
                versionUrl:
                    versionUrl ??
                    (path, id) => Uri.parse(
                      'http://quark.test$apiBasePath/versions/$id/content',
                    ),
                loadCurrent:
                    loadCurrent ??
                    (_) async => Uint8List.fromList('# new text'.codeUnits),
                loadDocumentPreview:
                    loadDocumentPreview ??
                    (_, {serial, version}) async =>
                        throw StateError('no document preview expected'),
                loadSlidesPreview:
                    loadSlidesPreview ??
                    (_, {serial, version}) async =>
                        throw StateError('no slides preview expected'),
                loadSheetPreview:
                    loadSheetPreview ??
                    (_, {serial, version}) async =>
                        throw StateError('no sheet preview expected'),
                createNamedVersion:
                    createNamedVersion ??
                    (_, label) async {
                      restored.add('named $label');
                      final saved = FileVersion(
                        id: 'v3',
                        createdAt: DateTime(2026, 10, 12),
                        size: 12,
                        isNamed: true,
                        label: label,
                      );
                      listing = [saved, ...listing];
                      return saved;
                    },
                deleteVersion:
                    deleteVersion ??
                    (_, id) async {
                      restored.add('deleted $id');
                      listing = [
                        for (final v in listing)
                          if (v.id != id) v,
                      ];
                    },
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return restored;
  }

  testWidgets('loads the history when it opens', (tester) async {
    await pumpSheet(tester);

    expect(find.byKey(const ValueKey('file_version_tile_v1')), findsOneWidget);
    expect(find.byType(QuarkLoader), findsNothing);
    expect(find.byKey(const ValueKey('refresh_button')), findsOneWidget);
  });

  testWidgets('says how much space the versions take (#4713)', (tester) async {
    await pumpSheet(tester, initial: [backup, old]);

    expect(find.text('These versions use 2.1 KB.'), findsOneWidget);
  });

  testWidgets('a failed load reads as a sentence, never the exception', (
    tester,
  ) async {
    await pumpSheet(
      tester,
      listVersions: (_) async => throw const ApiException(500, 'secret'),
    );

    expect(
      find.text(
        Errors.message(const ApiException(500), 'load the version history'),
      ),
      findsOneWidget,
    );
    expect(find.textContaining('ApiException'), findsNothing);
    expect(find.textContaining('No earlier versions'), findsNothing);
  });

  testWidgets('restore asks first, and canceling restores nothing', (
    tester,
  ) async {
    final restored = await pumpSheet(tester);

    await tester.tap(find.byKey(const ValueKey('file_version_restore_v1')));
    await tester.pumpAndSettle();
    expect(find.byType(ConfirmDeleteDialog), findsOneWidget);
    expect(find.text('Restore this version?'), findsOneWidget);
    expect(
      find.textContaining('saved first as "Before restore", so you can undo'),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('file_version_restore_cancel')));
    await tester.pumpAndSettle();

    expect(restored, isEmpty);
    expect(find.text(FileVersionsSheet.restored), findsNothing);
  });

  testWidgets('a confirmed restore reloads the list and says so', (
    tester,
  ) async {
    final restored = await pumpSheet(tester);

    await tester.tap(find.byKey(const ValueKey('file_version_restore_v1')));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('file_version_restore_confirm')),
    );
    await tester.pumpAndSettle();

    expect(restored, ['v1']);
    expect(find.byType(ConfirmDeleteDialog), findsNothing);
    expect(find.text(FileVersionsSheet.restored), findsOneWidget);
    expect(find.byKey(const ValueKey('file_version_tile_v2')), findsOneWidget);
    expect(find.textContaining('Before restore · '), findsOneWidget);
  });

  testWidgets('a landed restore tells the caller holding the file (#4714)', (
    tester,
  ) async {
    var told = 0;
    await pumpSheet(tester, onRestored: () => told++);

    await tester.tap(find.byKey(const ValueKey('file_version_restore_v1')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('file_version_restore_cancel')));
    await tester.pumpAndSettle();
    expect(told, 0);

    await tester.tap(find.byKey(const ValueKey('file_version_restore_v1')));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('file_version_restore_confirm')),
    );
    await tester.pumpAndSettle();
    expect(told, 1);
  });

  testWidgets('a refused restore tells the caller nothing (#4714)', (
    tester,
  ) async {
    var told = 0;
    await pumpSheet(
      tester,
      restoreVersion: (_, _) async => throw const ApiException(403),
      onRestored: () => told++,
    );

    await tester.tap(find.byKey(const ValueKey('file_version_restore_v1')));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('file_version_restore_confirm')),
    );
    await tester.pumpAndSettle();
    expect(told, 0);
  });

  testWidgets('a refused restore reads as a sentence in the sheet', (
    tester,
  ) async {
    await pumpSheet(
      tester,
      restoreVersion: (_, _) async => throw const ApiException(403),
    );

    await tester.tap(find.byKey(const ValueKey('file_version_restore_v1')));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('file_version_restore_confirm')),
    );
    await tester.pumpAndSettle();

    expect(
      find.text(
        Errors.message(const ApiException(403), 'restore that version'),
      ),
      findsOneWidget,
    );
    expect(find.text(FileVersionsSheet.restored), findsNothing);
  });

  testWidgets('previews a text version read-only', (tester) async {
    await pumpSheet(tester);

    await tester.tap(find.byKey(const ValueKey('file_version_preview_v1')));
    await tester.pumpAndSettle();

    expect(find.byType(ArchiveTextPreview), findsOneWidget);
    expect(find.text('# old text'), findsOneWidget);
    expect(find.byType(TextField), findsNothing, reason: 'nothing to edit');
  });

  testWidgets('says so for a kind with no read-only viewer, fetching nothing', (
    tester,
  ) async {
    var fetched = 0;
    await pumpSheet(
      tester,
      name: 'bundle.zip',
      loadContent: (_, _) async {
        fetched++;
        return Uint8List(0);
      },
    );

    await tester.tap(find.byKey(const ValueKey('file_version_preview_v1')));
    await tester.pumpAndSettle();

    expect(find.text(FileVersionsSheet.previewUnavailable), findsOneWidget);
    expect(fetched, 0);
  });

  // #4737: a video streams from its URL rather than downloading whole, so
  // no size stops it, and the player offers nothing that writes.
  testWidgets('streams a video version in a read-only player', (tester) async {
    VideoPlayerPlatform.instance = FakeVideoPlayerPlatform();
    var fetched = 0;
    final asked = <String>[];
    await pumpSheet(
      tester,
      name: 'movie.mp4',
      initial: [
        FileVersion(
          id: 'v1',
          createdAt: DateTime(2026),
          size: FileVersionsSheet.maxPreviewBytes * 40,
        ),
      ],
      loadContent: (_, _) async {
        fetched++;
        return Uint8List(0);
      },
      versionUrl: (path, id) {
        asked.add('$path $id');
        return Uri.parse('http://quark.test$apiBasePath/versions/$id/content');
      },
    );

    await tester.tap(find.byKey(const ValueKey('file_version_preview_v1')));
    // Bounded pumps: the player's progress bar animates.
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }

    final player = tester.widget<VideoViewerPage>(find.byType(VideoViewerPage));
    expect(player.readOnly, isTrue);
    expect(player.url.path, '$apiBasePath/versions/v1/content');
    expect(asked, ['Docs/movie.mp4 v1']);
    expect(fetched, 0);
    expect(find.byKey(const ValueKey('video_viewer_more')), findsNothing);
    expect(find.text(FileVersionsSheet.previewTooLarge), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('will not download a version too large to hold in memory', (
    tester,
  ) async {
    var fetched = 0;
    await pumpSheet(
      tester,
      listVersions: (_) async => [
        FileVersion(
          id: 'v1',
          createdAt: DateTime(2026),
          size: FileVersionsSheet.maxPreviewBytes + 1,
        ),
      ],
      loadContent: (_, _) async {
        fetched++;
        return Uint8List(0);
      },
    );

    await tester.tap(find.byKey(const ValueKey('file_version_preview_v1')));
    await tester.pumpAndSettle();

    expect(find.text(FileVersionsSheet.previewTooLarge), findsOneWidget);
    expect(fetched, 0);
  });

  testWidgets('a preview that fails to load reads as a sentence', (
    tester,
  ) async {
    await pumpSheet(
      tester,
      loadContent: (_, _) async => throw const ApiException(404),
    );

    await tester.tap(find.byKey(const ValueKey('file_version_preview_v1')));
    await tester.pumpAndSettle();

    expect(
      find.text(Errors.message(const ApiException(404), 'load that version')),
      findsOneWidget,
    );
    expect(find.byType(ArchiveTextPreview), findsNothing);
  });

  Uint8List utf8Bytes(String text) => Uint8List.fromList(utf8.encode(text));
  Uint8List qdoc(String text) => utf8Bytes(
    jsonEncode({
      'ops': [
        {'insert': '$text\n'},
      ],
    }),
  );

  // #4715: the Quark's own documents preview as their editors draw them.
  testWidgets('previews a .qdoc on a read-only page', (tester) async {
    await pumpSheet(
      tester,
      name: 'plan.qdoc',
      loadContent: (_, _) async => qdoc('Old plan'),
    );

    await tester.tap(find.byKey(const ValueKey('file_version_preview_v1')));
    await tester.pumpAndSettle();

    expect(find.byType(FileVersionPreviewPage), findsOneWidget);
    expect(find.byType(VersionQdocView), findsOneWidget);
    final editor = tester.widget<QuillEditor>(find.byType(QuillEditor));
    expect(editor.controller.readOnly, isTrue);
    expect(editor.controller.document.toPlainText(), 'Old plan\n');
  });

  testWidgets('previews a .qsheet with its tabs and no way to add one', (
    tester,
  ) async {
    await pumpSheet(
      tester,
      name: 'budget.qsheet',
      loadContent: (_, _) async => utf8Bytes(
        jsonEncode({
          'tabs': [
            {
              'name': 'Budget',
              'data': {
                'rows': [
                  ['Rent', '900'],
                ],
              },
            },
            {'name': 'Notes'},
          ],
        }),
      ),
    );

    await tester.tap(find.byKey(const ValueKey('file_version_preview_v1')));
    await tester.pumpAndSettle();

    expect(find.byType(VersionQsheetView), findsOneWidget);
    expect(find.text('Rent'), findsOneWidget);
    expect(find.byKey(const ValueKey('sheet_tab_1')), findsOneWidget);
    expect(find.byKey(const ValueKey('sheet_tab_add')), findsNothing);
  });

  testWidgets('previews a .qslide as its slides', (tester) async {
    await pumpSheet(
      tester,
      name: 'talk.qslide',
      loadContent: (_, _) async => utf8Bytes(
        QslideCodec.encode(
          Presentation(
            title: 'Talk',
            slides: [
              Slide(id: 's1'),
              Slide(id: 's2'),
            ],
          ),
        ),
      ),
    );

    await tester.tap(find.byKey(const ValueKey('file_version_preview_v1')));
    await tester.pumpAndSettle();

    expect(find.byType(VersionQslideView), findsOneWidget);
    expect(find.byKey(const ValueKey('version_slide_0')), findsOneWidget);
    expect(find.text('Slide 1'), findsOneWidget);
  });

  testWidgets('a .qslide that does not parse reads as a sentence', (
    tester,
  ) async {
    await pumpSheet(
      tester,
      name: 'talk.qslide',
      loadContent: (_, _) async => utf8Bytes('not a deck'),
    );

    await tester.tap(find.byKey(const ValueKey('file_version_preview_v1')));
    await tester.pumpAndSettle();

    expect(find.byType(VersionQslideView), findsNothing);
    expect(
      find.text(Errors.message(const FormatException(), 'load that version')),
      findsOneWidget,
    );
  });

  // #4738: an office document is read by the Quark, from the version.
  QuarkDocument docx(String text) => QuarkDocument.parse(
    '{"type":"meta","version":1,"format":"docx"}\n'
    '${jsonEncode({
      'type': 'paragraph',
      'runs': [
        {'text': text},
      ],
    })}\n'
    '{"type":"image","part":"word/media/a.png","alt":"Chart"}\n'
    '{"type":"end","truncated":false,"words":2,"characters":8,"paragraphs":1}\n',
  );

  testWidgets('previews a .docx version as the Quark read it, pictures and '
      'all from that version', (tester) async {
    final asked = <String?>[];
    var fetched = 0;
    await pumpSheet(
      tester,
      name: 'plan.docx',
      // Streamed by the Quark, so a version too big to hold still previews.
      listVersions: (_) async => [
        FileVersion(
          id: 'v1',
          createdAt: DateTime(2026),
          size: FileVersionsSheet.maxPreviewBytes + 1,
        ),
      ],
      loadContent: (_, _) async {
        fetched++;
        return Uint8List(0);
      },
      loadDocumentPreview: (path, {serial, version}) async {
        asked.add('$path@$version');
        return docx('Old plan');
      },
    );

    await tester.tap(find.byKey(const ValueKey('file_version_preview_v1')));
    await tester.pumpAndSettle();

    expect(asked, ['Docs/plan.docx@v1']);
    expect(fetched, 0);
    expect(find.byType(FileVersionPreviewPage), findsOneWidget);
    expect(find.byType(VersionDocumentView), findsOneWidget);
    expect(find.text('Old plan'), findsOneWidget);
    final image = tester.widget<DocumentViewerImage>(
      find.byType(DocumentViewerImage),
    );
    expect(image.filePath, 'Docs/plan.docx');
    expect(image.version, 'v1');
  });

  testWidgets('previews a .pptx version as its slides, pictures from that '
      'version', (tester) async {
    final asked = <String?>[];
    await pumpSheet(
      tester,
      name: 'talk.pptx',
      loadSlidesPreview: (path, {serial, version}) async {
        asked.add('$path@$version');
        return Presentation(
          title: 'Talk',
          slides: [
            Slide(id: 's1'),
            Slide(id: 's2'),
          ],
        );
      },
    );

    await tester.tap(find.byKey(const ValueKey('file_version_preview_v1')));
    await tester.pumpAndSettle();

    expect(asked, ['Docs/talk.pptx@v1']);
    expect(find.byKey(const ValueKey('version_slide_1')), findsOneWidget);
    final view = tester.widget<VersionQslideView>(
      find.byType(VersionQslideView),
    );
    final url = view.partUrl!('ppt/media/image1.png');
    expect(url.path, '$apiBasePath/previews/part');
    expect(url.queryParameters['filePath'], 'Docs/talk.pptx');
    expect(url.queryParameters['version'], 'v1');
  });

  testWidgets('an office preview the Quark refuses reads as a sentence', (
    tester,
  ) async {
    await pumpSheet(
      tester,
      name: 'plan.docx',
      loadDocumentPreview: (_, {serial, version}) async =>
          throw const ApiException(400),
    );

    await tester.tap(find.byKey(const ValueKey('file_version_preview_v1')));
    await tester.pumpAndSettle();

    expect(find.byType(VersionDocumentView), findsNothing);
    expect(
      find.text(Errors.message(const ApiException(400), 'load that version')),
      findsOneWidget,
    );
  });

  // #4745: an Excel workbook is read by the Quark as the .qsheet its import
  // writes, and drawn in the spreadsheet grid.
  Uint8List qsheet(String cell) => utf8Bytes(
    jsonEncode({
      'tabs': [
        {
          'name': 'Ledger',
          'data': {
            'rows': [
              ['Item'],
              [cell],
            ],
          },
        },
      ],
    }),
  );

  testWidgets('previews an .xlsx version in the sheet grid, read by the '
      'Quark from that version', (tester) async {
    final asked = <String?>[];
    var fetched = 0;
    await pumpSheet(
      tester,
      name: 'budget.xlsx',
      // Streamed by the Quark, so a version too big to hold still previews.
      listVersions: (_) async => [
        FileVersion(
          id: 'v1',
          createdAt: DateTime(2026),
          size: FileVersionsSheet.maxPreviewBytes + 1,
        ),
      ],
      loadContent: (_, _) async {
        fetched++;
        return Uint8List(0);
      },
      loadSheetPreview: (path, {serial, version}) async {
        asked.add('$path@$version');
        return qsheet('Coffee');
      },
    );

    await tester.tap(find.byKey(const ValueKey('file_version_preview_v1')));
    await tester.pumpAndSettle();

    expect(asked, ['Docs/budget.xlsx@v1']);
    expect(fetched, 0);
    expect(find.byType(FileVersionPreviewPage), findsOneWidget);
    expect(find.byType(VersionQsheetView), findsOneWidget);
    expect(find.text('Coffee'), findsOneWidget);
    expect(find.byKey(const ValueKey('sheet_tab_add')), findsNothing);
  });

  testWidgets('a workbook the Quark cut off reads as a sentence', (
    tester,
  ) async {
    await pumpSheet(
      tester,
      name: 'budget.xlsm',
      loadSheetPreview: (_, {serial, version}) async =>
          throw const FormatException(),
    );

    await tester.tap(find.byKey(const ValueKey('file_version_preview_v1')));
    await tester.pumpAndSettle();

    expect(find.byType(VersionQsheetView), findsNothing);
    expect(
      find.text(Errors.message(const FormatException(), 'load that version')),
      findsOneWidget,
    );
  });

  testWidgets('compares the text of an .xlsx version with the file now', (
    tester,
  ) async {
    final asked = <String?>[];
    var fetched = 0;
    await pumpSheet(
      tester,
      name: 'budget.xlsx',
      loadContent: (_, _) async {
        fetched++;
        return Uint8List(0);
      },
      loadCurrent: (_) async {
        fetched++;
        return Uint8List(0);
      },
      loadSheetPreview: (_, {serial, version}) async {
        asked.add(version);
        return qsheet(version == null ? 'Tea' : 'Coffee');
      },
    );

    await tester.tap(find.byKey(const ValueKey('file_version_compare_v1')));
    await tester.pumpAndSettle();

    expect(asked, ['v1', null]);
    expect(fetched, 0);
    final page = tester.widget<FileVersionComparePage>(
      find.byType(FileVersionComparePage),
    );
    expect(
      page.lines!.map((l) => l.text),
      containsAll(['Sheet: Ledger', 'Item', 'Coffee', 'Tea']),
    );
  });

  testWidgets('previews a PDF from its bytes, with nothing to download', (
    tester,
  ) async {
    await pumpSheet(tester, name: 'report.pdf');

    await tester.tap(find.byKey(const ValueKey('file_version_preview_v1')));
    await tester.pump();
    await tester.pump();

    expect(find.byType(PdfViewerPage), findsOneWidget);
    expect(find.byType(PdfBytesView), findsOneWidget);
    expect(find.byKey(const ValueKey('pdf_viewer_download')), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  final named = FileVersion(
    id: 'v4',
    createdAt: DateTime(2026, 10, 10, 9, 30),
    size: 900,
    isNamed: true,
    label: 'Final draft',
  );

  testWidgets('names the current content and lists the new version', (
    tester,
  ) async {
    final calls = await pumpSheet(tester);

    await tester.tap(find.byKey(const ValueKey('file_versions_save_named')));
    await tester.pumpAndSettle();
    expect(find.text('Name this version'), findsOneWidget);
    await tester.enterText(
      find.byKey(const ValueKey('name_dialog_field')),
      '  Final draft  ',
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('name_dialog_submit')));
    await tester.pumpAndSettle();

    expect(calls, ['named Final draft']);
    expect(
      find.text(FileVersionsSheet.savedNamed('Final draft')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('file_version_tile_v3')), findsOneWidget);
  });

  testWidgets('a full history reads as its own sentence', (tester) async {
    await pumpSheet(
      tester,
      createNamedVersion: (_, _) async => throw const ApiException(413),
    );

    await tester.tap(find.byKey(const ValueKey('file_versions_save_named')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('name_dialog_field')),
      'Draft',
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('name_dialog_submit')));
    await tester.pumpAndSettle();

    expect(find.text(Errors.versionHistoryFull), findsOneWidget);
  });

  testWidgets('delete asks first, and canceling deletes nothing', (
    tester,
  ) async {
    final calls = await pumpSheet(tester, initial: [named, old]);

    expect(find.byKey(const ValueKey('file_version_delete_v1')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('file_version_delete_v4')));
    await tester.pumpAndSettle();
    expect(find.text('Delete "Final draft"?'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('file_version_delete_cancel')));
    await tester.pumpAndSettle();

    expect(calls, isEmpty);
    expect(find.byKey(const ValueKey('file_version_tile_v4')), findsOneWidget);
  });

  testWidgets('a confirmed delete reloads the list and says so', (
    tester,
  ) async {
    final calls = await pumpSheet(tester, initial: [named, old]);

    await tester.tap(find.byKey(const ValueKey('file_version_delete_v4')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('file_version_delete_confirm')));
    await tester.pumpAndSettle();

    expect(calls, ['deleted v4']);
    expect(find.text(FileVersionsSheet.deleted), findsOneWidget);
    expect(find.byKey(const ValueKey('file_version_tile_v4')), findsNothing);
  });

  testWidgets('a refused delete reads as a sentence', (tester) async {
    await pumpSheet(
      tester,
      initial: [named],
      deleteVersion: (_, _) async => throw const ApiException(403),
    );

    await tester.tap(find.byKey(const ValueKey('file_version_delete_v4')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('file_version_delete_confirm')));
    await tester.pumpAndSettle();

    expect(
      find.text(Errors.message(const ApiException(403), 'delete that version')),
      findsOneWidget,
    );
  });

  testWidgets('compares a text version with the file now as a line diff', (
    tester,
  ) async {
    await pumpSheet(tester);

    await tester.tap(find.byKey(const ValueKey('file_version_compare_v1')));
    await tester.pumpAndSettle();

    expect(find.byType(FileVersionComparePage), findsOneWidget);
    expect(find.byType(TextDiffView), findsOneWidget);
    expect(find.text('− # old text'), findsOneWidget);
    expect(find.text('+ # new text'), findsOneWidget);
    expect(find.byType(TextField), findsNothing, reason: 'nothing to edit');
  });

  testWidgets('compares two images side by side', (tester) async {
    await pumpSheet(tester, name: 'logo.png');

    await tester.tap(find.byKey(const ValueKey('file_version_compare_v1')));
    await tester.pumpAndSettle();

    expect(find.byType(SideBySideCompare), findsOneWidget);
    expect(find.text(FileVersionComparePage.nowLabel), findsOneWidget);
  });

  testWidgets('compares the text of a .qdoc as a line diff', (tester) async {
    await pumpSheet(
      tester,
      name: 'plan.qdoc',
      loadContent: (_, _) async => qdoc('Old plan'),
      loadCurrent: (_) async => qdoc('New plan'),
    );

    await tester.tap(find.byKey(const ValueKey('file_version_compare_v1')));
    await tester.pumpAndSettle();

    expect(find.byType(TextDiffView), findsOneWidget);
    expect(find.text('− Old plan'), findsOneWidget);
    expect(find.text('+ New plan'), findsOneWidget);
  });

  testWidgets('compares the text of a .docx version with the file now', (
    tester,
  ) async {
    final asked = <String?>[];
    await pumpSheet(
      tester,
      name: 'plan.docx',
      loadDocumentPreview: (_, {serial, version}) async {
        asked.add(version);
        return docx(version == null ? 'New plan' : 'Old plan');
      },
    );

    await tester.tap(find.byKey(const ValueKey('file_version_compare_v1')));
    await tester.pumpAndSettle();

    expect(asked, ['v1', null]);
    final page = tester.widget<FileVersionComparePage>(
      find.byType(FileVersionComparePage),
    );
    expect(
      page.lines!.map((l) => l.text),
      containsAll(['Old plan', 'New plan']),
    );
  });

  testWidgets('compares two PDFs side by side', (tester) async {
    await pumpSheet(tester, name: 'report.pdf');

    await tester.tap(find.byKey(const ValueKey('file_version_compare_v1')));
    await tester.pump();
    await tester.pump();

    expect(find.byType(SideBySideCompare), findsOneWidget);
    expect(find.byType(PdfBytesView), findsNWidgets(2));
    await tester.pumpWidget(const SizedBox());
  });

  for (final (label, name, size, versionSize, sentence) in [
    (
      'a kind with no comparison',
      'movie.mp4',
      12,
      900,
      FileVersionsSheet.compareUnavailable,
    ),
    (
      'a file too large to hold',
      'notes.md',
      FileVersionsSheet.maxCompareBytes + 1,
      900,
      FileVersionsSheet.compareTooLarge,
    ),
    (
      'a version too large to hold',
      'notes.md',
      12,
      FileVersionsSheet.maxCompareBytes + 1,
      FileVersionsSheet.compareTooLarge,
    ),
  ]) {
    testWidgets('says so for $label, fetching nothing', (tester) async {
      var fetched = 0;
      await pumpSheet(
        tester,
        name: name,
        size: size,
        initial: [
          FileVersion(id: 'v1', createdAt: DateTime(2026), size: versionSize),
        ],
        loadContent: (_, _) async {
          fetched++;
          return Uint8List(0);
        },
        loadCurrent: (_) async {
          fetched++;
          return Uint8List(0);
        },
      );

      await tester.tap(find.byKey(const ValueKey('file_version_compare_v1')));
      await tester.pumpAndSettle();

      expect(find.text(sentence), findsOneWidget);
      expect(fetched, 0);
    });
  }

  testWidgets('a comparison that fails to load reads as a sentence', (
    tester,
  ) async {
    await pumpSheet(
      tester,
      loadCurrent: (_) async => throw const ApiException(404),
    );

    await tester.tap(find.byKey(const ValueKey('file_version_compare_v1')));
    await tester.pumpAndSettle();

    expect(
      find.text(
        Errors.message(const ApiException(404), 'compare that version'),
      ),
      findsOneWidget,
    );
    expect(find.byType(FileVersionComparePage), findsNothing);
  });

  group('comparing two saved versions (#3155)', () {
    testWidgets(
      'diffs two saved text versions with the earlier one first, never touching the live file',
      (tester) async {
        var currentLoaded = 0;
        await pumpSheet(
          tester,
          initial: [backup, named, old],
          loadContent: (_, id) async => utf8Bytes(switch (id) {
            'v1' => 'first draft',
            'v4' => 'final draft',
            _ => 'unexpected',
          }),
          loadCurrent: (_) async {
            currentLoaded++;
            return utf8Bytes('live file');
          },
        );

        await tester.tap(
          find.byKey(const ValueKey('file_versions_compare_two')),
        );
        await tester.pumpAndSettle();

        // Pick the newer one first to verify chronological ordering.
        await tester.tap(find.byKey(const ValueKey('file_version_select_v4')));
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('file_version_select_v1')));
        await tester.pump();
        await tester.tap(
          find.byKey(const ValueKey('file_versions_compare_confirm')),
        );
        await tester.pumpAndSettle();

        expect(currentLoaded, 0);
        expect(find.byType(FileVersionComparePage), findsOneWidget);
        expect(find.byType(TextDiffView), findsOneWidget);
        expect(find.text('− first draft'), findsOneWidget);
        expect(find.text('+ final draft'), findsOneWidget);
        expect(find.text('+ ${FileVersionComparePage.nowLabel}'), findsNothing);
        final page = tester.widget<FileVersionComparePage>(
          find.byType(FileVersionComparePage),
        );
        expect(page.afterLabel, startsWith('Final draft · '));
      },
    );

    testWidgets('compares two saved images side by side with both labels', (
      tester,
    ) async {
      var currentLoaded = 0;
      await pumpSheet(
        tester,
        name: 'logo.png',
        initial: [named, old],
        loadCurrent: (_) async {
          currentLoaded++;
          return Uint8List(0);
        },
      );

      await tester.tap(find.byKey(const ValueKey('file_versions_compare_two')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('file_version_select_v1')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('file_version_select_v4')));
      await tester.pump();
      await tester.tap(
        find.byKey(const ValueKey('file_versions_compare_confirm')),
      );
      await tester.pumpAndSettle();

      expect(currentLoaded, 0);
      expect(find.byType(SideBySideCompare), findsOneWidget);
      expect(find.text(FileVersionComparePage.nowLabel), findsNothing);
      expect(find.textContaining('Final draft · '), findsOneWidget);
    });

    testWidgets('compares two saved .docx versions through the preview API', (
      tester,
    ) async {
      final asked = <String?>[];
      await pumpSheet(
        tester,
        name: 'plan.docx',
        initial: [named, old],
        loadDocumentPreview: (_, {serial, version}) async {
          asked.add(version);
          return docx(version == 'v1' ? 'Draft one' : 'Draft two');
        },
      );

      await tester.tap(find.byKey(const ValueKey('file_versions_compare_two')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('file_version_select_v1')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('file_version_select_v4')));
      await tester.pump();
      await tester.tap(
        find.byKey(const ValueKey('file_versions_compare_confirm')),
      );
      await tester.pumpAndSettle();

      expect(asked, ['v1', 'v4']);
      final page = tester.widget<FileVersionComparePage>(
        find.byType(FileVersionComparePage),
      );
      expect(
        page.lines!.map((l) => l.text),
        containsAll(['Draft one', 'Draft two']),
      );
    });

    testWidgets(
      'enforces the size cap on both saved versions without fetching',
      (tester) async {
        var fetched = 0;
        await pumpSheet(
          tester,
          initial: [
            FileVersion(
              id: 'v2',
              createdAt: DateTime(2026, 10, 10),
              size: FileVersionsSheet.maxCompareBytes + 1,
            ),
            old,
          ],
          loadContent: (_, _) async {
            fetched++;
            return Uint8List(0);
          },
        );

        await tester.tap(
          find.byKey(const ValueKey('file_versions_compare_two')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('file_version_select_v1')));
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('file_version_select_v2')));
        await tester.pump();
        await tester.tap(
          find.byKey(const ValueKey('file_versions_compare_confirm')),
        );
        await tester.pumpAndSettle();

        expect(find.text(FileVersionsSheet.compareTooLarge), findsOneWidget);
        expect(fetched, 0);
      },
    );

    testWidgets('reads a failed two-version compare as a sentence', (
      tester,
    ) async {
      await pumpSheet(
        tester,
        initial: [named, old],
        loadContent: (_, id) async =>
            id == 'v4' ? throw const ApiException(500) : utf8Bytes('old'),
      );

      await tester.tap(find.byKey(const ValueKey('file_versions_compare_two')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('file_version_select_v1')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('file_version_select_v4')));
      await tester.pump();
      await tester.tap(
        find.byKey(const ValueKey('file_versions_compare_confirm')),
      );
      await tester.pumpAndSettle();

      expect(
        find.text(
          Errors.message(const ApiException(500), 'compare those versions'),
        ),
        findsOneWidget,
      );
      expect(find.byType(FileVersionComparePage), findsNothing);
    });

    testWidgets('Cancel returns to the normal row actions', (tester) async {
      await pumpSheet(tester, initial: [named, old]);

      await tester.tap(find.byKey(const ValueKey('file_versions_compare_two')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('version_compare_bar')), findsOneWidget);

      await tester.tap(
        find.byKey(const ValueKey('file_versions_compare_cancel')),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('version_compare_bar')), findsNothing);
      expect(
        find.byKey(const ValueKey('file_version_restore_v1')),
        findsOneWidget,
      );
    });
  });

  group('the file menu entry', () {
    FileNode node({bool isDir = false, String serial = ''}) => FileNode(
      name: isDir ? 'Docs' : 'notes.md',
      size: 12,
      isDir: isDir,
      deviceName: 'Drive',
      devicePath: '',
      deviceSerial: serial,
      dirPath: 'Docs',
    );

    Future<List<QuarkMenuEntry>> entries(
      WidgetTester tester,
      FileNode item, {
      bool inArchive = false,
      void Function(FileNode)? onVersionHistory,
    }) async {
      late List<QuarkMenuEntry> result;
      await tester.pumpWidget(
        Builder(
          builder: (context) {
            result = FileMenu(
              item: item,
              menuActions: const {},
              extractingPaths: const {},
              inArchive: inArchive,
              isSearchMode: false,
              onDispatchMenuAction: (_, _, _) {},
              onVersionHistory: onVersionHistory,
            ).entries(context);
            return const SizedBox();
          },
        ),
      );
      return result;
    }

    const key = ValueKey('file_version_history');

    testWidgets('is offered on an internal file and hands the file back', (
      tester,
    ) async {
      final opened = <FileNode>[];
      final file = node();
      final offered = await entries(tester, file, onVersionHistory: opened.add);

      expect(offered.single.key, key);
      expect(offered.single.label, 'Version history');
      offered.single.onSelected!();
      expect(opened, [file]);
    });

    testWidgets('is offered on an internal folder for its settings (#4713)', (
      tester,
    ) async {
      final opened = <FileNode>[];
      final folder = node(isDir: true);
      final offered = await entries(
        tester,
        folder,
        onVersionHistory: opened.add,
      );

      expect(offered.single.key, key);
      offered.single.onSelected!();
      expect(opened, [folder]);
    });

    testWidgets('is left off a USB drive, an archive, and a caller that does '
        'not offer it', (tester) async {
      void open(FileNode _) {}

      expect(
        await entries(tester, node(serial: 'USB1'), onVersionHistory: open),
        isEmpty,
      );
      expect(
        await entries(tester, node(), inArchive: true, onVersionHistory: open),
        isEmpty,
      );
      expect(await entries(tester, node()), isEmpty);
    });
  });
}
