import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/models/feed.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/widgets/feeds/feed_opml_import_dialog.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../../support/tap_target_guidelines.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<OpmlImportResult?> openDialog(
    WidgetTester tester, {
    required Size viewport,
    required Future<PickedOpmlFile?> Function() onPickFile,
    required Future<OpmlPreviewResult> Function(Uint8List bytes) onPreview,
    required Future<OpmlImportResult> Function(Uint8List bytes) onImport,
  }) async {
    setViewport(tester, viewport);
    OpmlImportResult? dialogResult;
    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: FilledButton(
                key: const ValueKey('open_dialog'),
                onPressed: () async {
                  dialogResult = await showFeedOpmlImportDialog(
                    context,
                    onPickFile: onPickFile,
                    onPreview: onPreview,
                    onImport: onImport,
                  );
                },
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('open_dialog')));
    await tester.pumpAndSettle();
    return dialogResult;
  }

  for (final entry in <String, Size>{
    'wide': wideViewport,
    'narrow': narrowViewport,
  }.entries) {
    testWidgets(
      'picks OPML, previews grouped outlines and partial failures, imports, and meets tap target guidelines (${entry.key})',
      (tester) async {
        final sampleBytes = Uint8List.fromList(
          utf8.encode('<opml version="2.0"><body/></opml>'),
        );
        var importCalls = 0;

        await openDialog(
          tester,
          viewport: entry.value,
          onPickFile: () async =>
              (name: 'subscriptions.opml', bytes: sampleBytes),
          onPreview: (_) async => const OpmlPreviewResult(
            total: 4,
            toAdd: 2,
            duplicates: 1,
            failed: 1,
            items: [
              OpmlImportItem(
                title: 'Go Blog',
                url: 'https://go.dev/blog/feed.atom',
                folder: 'Engineering/Go',
                status: OpmlImportItemStatus.add,
              ),
              OpmlImportItem(
                title: 'Indie Essay',
                url: 'https://indie.example/rss.xml',
                folder: '',
                status: OpmlImportItemStatus.add,
              ),
              OpmlImportItem(
                title: 'Existing News',
                url: 'https://news.example/rss.xml',
                folder: 'News',
                status: OpmlImportItemStatus.duplicate,
                reason: 'already subscribed',
              ),
              OpmlImportItem(
                title: 'Local Feed',
                url: 'http://127.0.0.1/feed.xml',
                folder: '',
                status: OpmlImportItemStatus.failed,
                reason: 'that address is not allowed',
              ),
            ],
          ),
          onImport: (_) async {
            importCalls++;
            return const OpmlImportResult(
              total: 4,
              added: 2,
              duplicates: 1,
              failed: 1,
              items: [
                OpmlImportItem(
                  title: 'Go Blog',
                  url: 'https://go.dev/blog/feed.atom',
                  folder: 'Engineering/Go',
                  status: OpmlImportItemStatus.added,
                  feedId: 101,
                ),
                OpmlImportItem(
                  title: 'Indie Essay',
                  url: 'https://indie.example/rss.xml',
                  folder: '',
                  status: OpmlImportItemStatus.added,
                  feedId: 102,
                ),
                OpmlImportItem(
                  title: 'Existing News',
                  url: 'https://news.example/rss.xml',
                  folder: 'News',
                  status: OpmlImportItemStatus.duplicate,
                  reason: 'already subscribed',
                ),
                OpmlImportItem(
                  title: 'Local Feed',
                  url: 'http://127.0.0.1/feed.xml',
                  folder: '',
                  status: OpmlImportItemStatus.failed,
                  reason: 'that address is not allowed',
                ),
              ],
            );
          },
        );

        await expectTapTargetGuidelines(tester);
        await tester.tap(find.byKey(const ValueKey('feed_opml_pick_file')));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('feed_opml_preview_summary')),
          findsOneWidget,
        );
        expect(find.text('Will add: 2'), findsOneWidget);
        expect(find.text('Duplicates (skipped): 1'), findsOneWidget);
        expect(find.text('Invalid / failed: 1'), findsOneWidget);
        expect(find.text('Engineering/Go'), findsOneWidget);
        expect(find.text('Go Blog'), findsOneWidget);
        final outlineScrollable = find.descendant(
          of: find.byKey(const ValueKey('feed_opml_outline_list')),
          matching: find.byType(Scrollable),
        );
        await tester.scrollUntilVisible(
          find.text('Unfiled'),
          100,
          scrollable: outlineScrollable,
        );
        expect(find.text('Unfiled'), findsOneWidget);
        await tester.scrollUntilVisible(
          find.text('that address is not allowed'),
          100,
          scrollable: outlineScrollable,
        );
        expect(find.text('that address is not allowed'), findsOneWidget);
        await expectTapTargetGuidelines(tester);

        await tester.tap(find.byKey(const ValueKey('feed_opml_confirm')));
        await tester.pumpAndSettle();
        expect(importCalls, 1);

        expect(
          find.byKey(const ValueKey('feed_opml_result_summary')),
          findsOneWidget,
        );
        expect(find.text('Added: 2'), findsOneWidget);
        expect(find.text('Duplicates skipped: 1'), findsOneWidget);
        expect(find.text('Failed: 1'), findsOneWidget);
        await expectTapTargetGuidelines(tester);

        await tester.tap(find.byKey(const ValueKey('feed_opml_done')));
        await tester.pumpAndSettle();
        expect(find.byType(FeedOpmlImportDialog), findsNothing);
      },
    );
  }

  testWidgets(
    'handles canceled picker, empty OPML, and preview errors cleanly',
    (tester) async {
      var shouldCancel = true;
      var shouldThrow = false;
      await openDialog(
        tester,
        viewport: wideViewport,
        onPickFile: () async => shouldCancel
            ? null
            : (
                name: 'empty.opml',
                bytes: Uint8List.fromList(utf8.encode('<opml/>')),
              ),
        onPreview: (_) async {
          if (shouldThrow) {
            throw const MessageException(
              'the file is not a valid OPML document',
            );
          }
          return const OpmlPreviewResult();
        },
        onImport: (_) async => const OpmlImportResult(),
      );

      // Cancel picker leaves dialog on step 1 without error.
      await tester.tap(find.byKey(const ValueKey('feed_opml_pick_file')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('feed_opml_error')), findsNothing);
      expect(find.byKey(const ValueKey('feed_opml_pick_file')), findsOneWidget);

      // Preview error surfaces sanitized MessageException copy.
      shouldCancel = false;
      shouldThrow = true;
      await tester.tap(find.byKey(const ValueKey('feed_opml_pick_file')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('feed_opml_error')), findsOneWidget);
      expect(
        find.text('The file is not a valid OPML document.'),
        findsOneWidget,
      );

      // Empty OPML disables Import (0) button.
      shouldThrow = false;
      await tester.tap(find.byKey(const ValueKey('feed_opml_pick_file')));
      await tester.pumpAndSettle();
      expect(
        find.text('No feed subscriptions were found in this OPML file.'),
        findsOneWidget,
      );
      final confirmButton = tester.widget<FilledButton>(
        find.byKey(const ValueKey('feed_opml_confirm')),
      );
      expect(confirmButton.onPressed, isNull);
    },
  );
}
