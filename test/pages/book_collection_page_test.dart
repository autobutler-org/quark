import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/book_collection_controller.dart';
import 'package:quark/models/book.dart';
import 'package:quark/models/book_collection.dart';
import 'package:quark/pages/book_collection_page.dart';
import 'package:quark/router.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/tap_target_guidelines.dart' as tap;

Book _book(String title) =>
    Book(path: '$title.epub', fileName: '$title.epub', title: title);

/// One collection's page (#4895): its books, taking one out, renaming the
/// collection, and deleting it after saying the books stay.
void main() {
  late String? name;
  late List<Book> inside;
  late List<String> calls;
  late bool gone;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    AppSettings.instance.refreshInterval.value = 15;
    name = 'Book club';
    inside = [_book('Dune'), _book('Emma')];
    calls = [];
    gone = false;
  });

  BookCollection answer() =>
      BookCollection(id: 3, name: name!, bookCount: inside.length);

  Future<GoRouter> visit(WidgetTester tester) async {
    final controller = BookCollectionController(
      id: 3,
      listCollections: () async => [if (!gone) answer()],
      listCollectionBooks: (_) async =>
          gone ? throw ApiException(404, 'list') : inside,
      renameCollection: (id, newName) async {
        calls.add('rename $id $newName');
        name = newName;
        return answer();
      },
      deleteCollection: (id) async => calls.add('delete $id'),
      removeFromCollection: (id, books) async {
        calls.add('remove $id ${books.single.path}');
        inside = [
          for (final b in inside)
            if (b.key != books.single.key) b,
        ];
        return answer();
      },
    );
    addTearDown(controller.dispose);
    final router = GoRouter(
      initialLocation: AppRoutes.bookCollection(3),
      routes: [
        GoRoute(
          path: AppRoutes.booksTab(BooksTab.collections),
          builder: (_, _) => const Text('collections tab'),
        ),
        GoRoute(
          path: '${AppRoutes.booksTab(BooksTab.collections)}/:id',
          builder: (_, _) => BookCollectionPage(id: 3, controller: controller),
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

  for (final (label, size) in [
    ('narrow', tap.narrowViewport),
    ('wide', tap.wideViewport),
  ]) {
    testWidgets('shows the collection and its books ($label)', (tester) async {
      tap.setViewport(tester, size);
      await visit(tester);

      expect(find.text('Book club'), findsWidgets);
      expect(find.text('2 books'), findsOneWidget);
      expect(find.byKey(const ValueKey('book_tile_Dune.epub')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('book_collection_rename')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('book_collection_delete')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
      await tap.expectTapTargetGuidelines(tester);
    });
  }

  testWidgets('a book comes out from its menu', (tester) async {
    tap.setViewport(tester, tap.narrowViewport);
    await visit(tester);

    await tester.tap(find.byKey(const ValueKey('book_menu_Dune.epub')));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('book_remove_from_collection_Dune.epub')),
    );
    await tester.pumpAndSettle();

    expect(calls, ['remove 3 Dune.epub']);
    expect(find.byKey(const ValueKey('book_tile_Dune.epub')), findsNothing);
    expect(find.text('1 book'), findsOneWidget);
  });

  testWidgets('rename asks for the new name', (tester) async {
    tap.setViewport(tester, tap.narrowViewport);
    await visit(tester);

    await tester.tap(find.byKey(const ValueKey('book_collection_rename')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('name_dialog_field')),
      'Reading group',
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('name_dialog_submit')));
    await tester.pumpAndSettle();

    expect(calls, ['rename 3 Reading group']);
    expect(find.text('Reading group'), findsWidgets);
  });

  testWidgets('delete says the books stay, then goes back', (tester) async {
    tap.setViewport(tester, tap.narrowViewport);
    final router = await visit(tester);

    await tester.tap(find.byKey(const ValueKey('book_collection_delete')));
    await tester.pumpAndSettle();
    expect(find.text('Delete "Book club"?'), findsOneWidget);
    expect(find.textContaining('books in it are not deleted'), findsOneWidget);

    await tester.tap(
      find.byKey(const ValueKey('book_collection_delete_cancel')),
    );
    await tester.pumpAndSettle();
    expect(calls, isEmpty);

    await tester.tap(find.byKey(const ValueKey('book_collection_delete')));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('book_collection_delete_confirm')),
    );
    await tester.pumpAndSettle();

    expect(calls, ['delete 3']);
    expect(
      router.routerDelegate.currentConfiguration.uri.toString(),
      '/books/collections',
    );
  });

  testWidgets('a collection deleted elsewhere says so', (tester) async {
    tap.setViewport(tester, tap.narrowViewport);
    gone = true;
    await visit(tester);

    expect(find.text('This collection is gone'), findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey('book_collection_missing_back')),
    );
    await tester.pumpAndSettle();
    expect(find.text('collections tab'), findsOneWidget);
  });
}
