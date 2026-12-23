// cspell:ignore Atuan Earthsea

import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/book_group_controller.dart';
import 'package:quark/models/author_rename.dart';
import 'package:quark/models/book.dart';
import 'package:quark/models/book_group.dart';
import 'package:quark/pages/book_group_page.dart';
import 'package:quark/router.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/tap_target_guidelines.dart' as tap;

const _library = [
  Book(
    path: 'tombs.epub',
    fileName: 'tombs.epub',
    title: 'The Tombs of Atuan',
    authors: ['Ursula K. Le Guin'],
    series: 'Earthsea',
    seriesIndex: 2,
  ),
  Book(
    path: 'wizard.epub',
    fileName: 'wizard.epub',
    title: 'A Wizard of Earthsea',
    authors: ['Ursula K. Le Guin'],
    series: 'Earthsea',
    seriesIndex: 1,
  ),
];

/// One author's or one series' page (#4893): its books, opening each and
/// coming back, the way back to the tab, and a name with no books left.
void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    AppSettings.instance.refreshInterval.value = 15;
  });

  Future<GoRouter> visit(
    WidgetTester tester,
    BookGroupKind kind,
    String name, {
    List<Book> library = _library,
    RenameAuthorFn? renameAuthor,
    UndoRenameAuthorFn? undoRename,
  }) async {
    final here = kind == BookGroupKind.author
        ? AppRoutes.bookAuthor(name)
        : AppRoutes.bookSeries(name);
    final router = GoRouter(
      initialLocation: here,
      routes: [
        GoRoute(
          path: '${AppRoutes.books}/:tab',
          builder: (_, state) => Text('tab ${state.pathParameters['tab']}'),
        ),
        GoRoute(
          path: '${AppRoutes.books}/:tab/:name',
          builder: (_, state) {
            final controller = BookGroupController(
              kind: kind,
              name: state.pathParameters['name']!,
              listBooks: (_, _) async => library,
              renameAuthor: renameAuthor ?? (_, _) async => fail('renamed'),
              undoRename: undoRename ?? (_) async => fail('undone'),
            );
            addTearDown(controller.dispose);
            return BookGroupPage(
              key: ValueKey(state.uri.path),
              kind: kind,
              name: controller.name,
              controller: controller,
            );
          },
        ),
        GoRoute(
          path: '${AppRoutes.viewFile}/:path(.*)',
          builder: (_, state) => Text('viewer ${state.uri}'),
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(
      MaterialApp.router(
        theme: QuarkTheme.light(themeColor: QuarkThemeColor.classic),
        routerConfig: router,
      ),
    );
    await tester.pumpAndSettle();
    return router;
  }

  for (final (name, size) in [
    ('narrow', tap.narrowViewport),
    ('wide', tap.wideViewport),
  ]) {
    testWidgets('a series shows its books in order, numbered ($name)', (
      tester,
    ) async {
      tap.setViewport(tester, size);
      final router = await visit(tester, BookGroupKind.series, 'Earthsea');

      expect(find.text('Earthsea'), findsWidgets);
      final first = find.text('Book 1: A Wizard of Earthsea');
      final second = find.text('Book 2: The Tombs of Atuan');
      expect(first, findsWidgets);
      expect(
        tester.getTopLeft(first.last).dx,
        lessThan(tester.getTopLeft(second.last).dx),
      );
      expect(tester.takeException(), isNull);
      await tap.expectTapTargetGuidelines(tester);

      // A book opens in the viewer and closes back here.
      await tester.tap(find.byKey(const ValueKey('book_tile_wizard.epub')));
      await tester.pumpAndSettle();
      expect(
        router.routerDelegate.currentConfiguration.uri.toString(),
        AppRoutes.viewFilePath(
          'wizard.epub',
          from: AppRoutes.bookSeries('Earthsea'),
        ),
      );
    });
  }

  testWidgets('the way back returns to the Authors tab', (tester) async {
    await visit(tester, BookGroupKind.author, 'Ursula K. Le Guin');
    expect(find.text('Ursula K. Le Guin'), findsWidgets);

    await tester.tap(find.byKey(const ValueKey('book_group_back')));
    await tester.pumpAndSettle();
    expect(find.text('tab authors'), findsOneWidget);
  });

  testWidgets('a name with no books left says so', (tester) async {
    await visit(tester, BookGroupKind.author, 'Jane Austen');
    expect(find.text('No books by this author'), findsOneWidget);
    expect(find.byKey(const ValueKey('book_group_rename')), findsNothing);
  });

  group('Rename author (#5230)', () {
    const library = [
      ..._library,
      Book(
        path: 'left.epub',
        fileName: 'left.epub',
        title: 'The Left Hand of Darkness',
        authors: ['Le Guin, Ursula'],
      ),
    ];
    String here(GoRouter router) =>
        router.routerDelegate.currentConfiguration.uri.toString();

    Future<void> type(WidgetTester tester, String name) async {
      await tester.tap(find.byKey(const ValueKey('book_group_rename')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('name_dialog_field')),
        name,
      );
      await tester.pumpAndSettle();
    }

    Future<void> submit(WidgetTester tester) async {
      await tester.tap(find.byKey(const ValueKey('name_dialog_submit')));
      await tester.pumpAndSettle();
    }

    for (final (label, size) in [
      ('narrow', tap.narrowViewport),
      ('wide', tap.wideViewport),
    ]) {
      testWidgets('merges, goes to the new name, and undoes ($label)', (
        tester,
      ) async {
        tap.setViewport(tester, size);
        final asked = <(String, String)>[];
        final undone = <AuthorRename>[];
        const done = AuthorRename(changed: 1, leftAlone: 2, before: ['was']);
        final router = await visit(
          tester,
          BookGroupKind.author,
          'Le Guin, Ursula',
          library: library,
          renameAuthor: (from, to) async {
            asked.add((from, to));
            return done;
          },
          undoRename: (rename) async {
            undone.add(rename);
            return rename;
          },
        );
        await type(tester, 'ursula  k. le guin');
        expect(
          find.text(
            'Ursula K. Le Guin is already an author. This moves 1 book there.',
          ),
          findsOneWidget,
        );
        await submit(tester);

        expect(asked, [('Le Guin, Ursula', 'ursula k. le guin')]);
        expect(here(router), AppRoutes.bookAuthor('ursula k. le guin'));
        expect(
          find.text(
            '1 book is now by ursula k. le guin. '
            "2 books are in folders you can't change.",
          ),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);

        await tester.tap(find.text('Undo'));
        await tester.pumpAndSettle();
        expect(undone, [done]);
        expect(here(router), AppRoutes.bookAuthor('Le Guin, Ursula'));
      });
    }

    testWidgets('changes only the capitals without calling it a merge', (
      tester,
    ) async {
      final router = await visit(
        tester,
        BookGroupKind.author,
        'Le Guin, Ursula',
        library: library,
        renameAuthor: (_, _) async => const AuthorRename(changed: 1),
      );
      await type(tester, 'LE GUIN, URSULA');
      expect(find.byKey(const ValueKey('name_dialog_notice')), findsNothing);
      await submit(tester);
      expect(here(router), AppRoutes.bookAuthor('LE GUIN, URSULA'));
    });

    testWidgets('the same name again asks the Quark for nothing', (
      tester,
    ) async {
      await visit(
        tester,
        BookGroupKind.author,
        'Le Guin, Ursula',
        library: library,
      );
      await type(tester, 'Le Guin, Ursula ');
      await submit(tester);
      expect(find.byType(QuarkNameDialog), findsNothing);
    });

    testWidgets('stays when the reader can change none of the books', (
      tester,
    ) async {
      final router = await visit(
        tester,
        BookGroupKind.author,
        'Le Guin, Ursula',
        library: library,
        renameAuthor: (_, _) async => const AuthorRename(leftAlone: 1),
      );
      await type(tester, 'Someone');
      await submit(tester);
      expect(here(router), AppRoutes.bookAuthor('Le Guin, Ursula'));
      expect(find.text(Errors.booksNotRenamed(1, all: true)), findsOneWidget);
      expect(find.text('Undo'), findsNothing);
    });

    testWidgets('keeps what was typed when the Quark refuses', (tester) async {
      await visit(
        tester,
        BookGroupKind.author,
        'Le Guin, Ursula',
        library: library,
        renameAuthor: (_, _) async => throw const MessageException('too many'),
      );
      await type(tester, 'Someone');
      await submit(tester);
      expect(find.widgetWithText(TextField, 'Someone'), findsOneWidget);
      expect(find.text('Too many.'), findsOneWidget);
    });

    testWidgets('an undo that fails says so and stays', (tester) async {
      final router = await visit(
        tester,
        BookGroupKind.author,
        'Le Guin, Ursula',
        library: library,
        renameAuthor: (_, _) async => const AuthorRename(changed: 1),
        undoRename: (_) async => throw Exception('down'),
      );
      await type(tester, 'Someone');
      await submit(tester);
      await tester.tap(find.text('Undo'));
      await tester.pumpAndSettle();
      expect(find.text("Couldn't undo the rename."), findsOneWidget);
      expect(here(router), AppRoutes.bookAuthor('Someone'));
    });

    testWidgets('is not offered on a series', (tester) async {
      await visit(tester, BookGroupKind.series, 'Earthsea');
      expect(find.byKey(const ValueKey('book_group_rename')), findsNothing);
    });
  });
}
