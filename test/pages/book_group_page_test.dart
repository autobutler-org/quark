// cspell:ignore Atuan Earthsea

import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/book_group_controller.dart';
import 'package:quark/models/book.dart';
import 'package:quark/models/book_group.dart';
import 'package:quark/pages/book_group_page.dart';
import 'package:quark/router.dart';
import 'package:quark/services/app_settings.dart';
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
  }) async {
    final controller = BookGroupController(
      kind: kind,
      name: name,
      listBooks: (_, _) async => library,
    );
    addTearDown(controller.dispose);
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
          builder: (_, _) =>
              BookGroupPage(kind: kind, name: name, controller: controller),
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
  });
}
