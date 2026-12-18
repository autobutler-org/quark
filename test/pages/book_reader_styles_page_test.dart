import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/book_reader_controller.dart';
import 'package:quark/models/book_manifest.dart';
import 'package:quark/models/reader_settings.dart';
import 'package:quark/models/reader_style.dart';
import 'package:quark/models/reading_state.dart';
import 'package:quark/pages/book_reader_page.dart';
import 'package:quark/router.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/tap_target_guidelines.dart' show setViewport;

/// End-to-end widget tests for reading styles inside `BookReaderPage` (#4863):
/// applying a built-in, saving a new style, editing + Update style, renaming,
/// and deleting.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  const book = BookManifest(title: 'Treasure Island', chapterSizes: [100]);

  Future<BookReaderController> pumpReaderWithStyles(
    WidgetTester tester, {
    required List<ReaderStyle> accountStyles,
    List<ReaderSettings?>? localSaved,
  }) async {
    setViewport(tester, const Size(1280, 800));
    var idCounter = 0;
    const path = 'books/treasure-island.epub';
    final controller = BookReaderController(
      path: path,
      onReachable: const Stream<void>.empty(),
      loadDeviceName: () async => 'Pixel 8',
      loadDeviceId: () async => 'dev-1',
      loadLocalPlace: (_, {serial}) async => null,
      saveLocalPlace: (_, _, {serial}) async {},
      deleteLocalPlace: (_, {serial}) async {},
      loadManifest: (_, {serial}) async => book,
      loadChapter: (_, _, {serial}) async => const [
        QuarkDocumentParagraph(
          runs: [
            QuarkDocumentRun(text: 'The doctor asked me to write the story.'),
          ],
          characters: 39,
        ),
      ],
      loadReadingState: (_, {serial}) async => const ReadingState(),
      saveReadingState:
          (
            _, {
            serial,
            required locator,
            required progress,
            deviceName,
          }) async => const ReadingState(),
      loadReaderSettings: () => null,
      saveReaderSettings: (settings) async => localSaved?.add(settings),
      loadReaderTipsSeen: () => true,
      loadReaderStyles: () async => List<ReaderStyle>.from(accountStyles),
      saveReaderStyles: (styles) async {
        accountStyles
          ..clear()
          ..addAll(styles);
        return List<ReaderStyle>.from(accountStyles);
      },
      generateStyleId: () => 'saved-${++idCounter}',
      listBooks: (_, _) async => const [],
      loadFont: (_, {regularOnly = false}) async {},
    );
    addTearDown(controller.dispose);

    final router = GoRouter(
      initialLocation: AppRoutes.bookReaderPath(path, from: AppRoutes.books),
      routes: [
        GoRoute(
          path: AppRoutes.books,
          builder: (_, _) => const Scaffold(body: Text('books')),
        ),
        GoRoute(
          path: '${AppRoutes.bookReader}/:path(.*)',
          builder: (_, state) => BookReaderPage(
            filePath: state.pathParameters['path'] ?? '',
            controller: controller,
            openExternal: (_) {},
          ),
        ),
      ],
    );
    addTearDown(router.dispose);

    await tester.pumpWidget(
      MaterialApp.router(
        theme: QuarkTheme.from(
          QuarkThemeColor.classic.tokensFor(Brightness.dark),
          Brightness.dark,
        ),
        routerConfig: router,
      ),
    );
    await tester.pumpAndSettle();
    return controller;
  }

  testWidgets(
    'applies built-ins, saves, edits, updates, renames and deletes a style',
    (tester) async {
      final accountStyles = <ReaderStyle>[];
      final controller = await pumpReaderWithStyles(
        tester,
        accountStyles: accountStyles,
      );

      // Open the Aa panel.
      await tester.tap(find.byKey(const ValueKey('reader_settings')));
      await tester.pumpAndSettle();

      // Styles section sits at the top of the Aa panel with all 5 built-ins.
      expect(find.byType(QuarkReaderStylesSection), findsOneWidget);
      expect(
        find.byKey(const ValueKey('reader_style_standard')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('reader_style_largePrint')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('reader_style_highContrast')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('reader_style_compact')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('reader_style_night')), findsOneWidget);

      // Tap Large print built-in style.
      await tester.tap(find.byKey(const ValueKey('reader_style_largePrint')));
      await tester.pumpAndSettle();
      expect(controller.readerSettings.font, BookFont.atkinsonHyperlegible);
      expect(controller.readerSettings.textSize, 30);

      // Save current settings as "Evening".
      await tester.tap(find.byKey(const ValueKey('reader_style_save')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('name_dialog_field')),
        'Evening',
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('name_dialog_submit')));
      await tester.pumpAndSettle();

      final savedChip = find.byKey(const ValueKey('reader_style_saved-1'));
      await tester.ensureVisible(savedChip);
      await tester.pumpAndSettle();
      expect(savedChip, findsOneWidget);
      expect(find.text('Evening'), findsOneWidget);
      expect(accountStyles.single.name, 'Evening');

      // Change a control -> marks "Evening" as Edited and shows "Update style".
      await tester.ensureVisible(find.byKey(const ValueKey('reader_size_up')));
      await tester.tap(find.byKey(const ValueKey('reader_size_up')));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('reader_style_edited')), findsOneWidget);
      expect(find.byKey(const ValueKey('reader_style_update')), findsOneWidget);

      // Tap "Update style" -> updates account style and clears Edited.
      await tester.ensureVisible(
        find.byKey(const ValueKey('reader_style_update')),
      );
      await tester.tap(find.byKey(const ValueKey('reader_style_update')));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('reader_style_edited')), findsNothing);
      expect(find.byKey(const ValueKey('reader_style_update')), findsNothing);
      expect(accountStyles.single.textSize, 34);

      // Rename "Evening" to "Bedtime".
      final savedMenu = find.byKey(const ValueKey('reader_style_menu_saved-1'));
      await tester.ensureVisible(savedMenu);
      await tester.pumpAndSettle();
      await tester.tap(savedMenu);
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('reader_style_rename_saved-1')),
      );
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('name_dialog_field')),
        'Bedtime',
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('name_dialog_submit')));
      await tester.pumpAndSettle();

      expect(find.text('Bedtime'), findsOneWidget);
      expect(accountStyles.single.name, 'Bedtime');

      // Delete "Bedtime" with confirmation dialog.
      await tester.ensureVisible(savedMenu);
      await tester.pumpAndSettle();
      await tester.tap(savedMenu);
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('reader_style_delete_saved-1')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('reader_style_delete_dialog_confirm')),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('reader_style_saved-1')), findsNothing);
      expect(accountStyles, isEmpty);
      // Device's current reading settings remain intact after deleting the style.
      expect(controller.readerSettings.textSize, 34);
    },
  );
}
