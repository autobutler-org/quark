import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/widgets/doc_sheet_body.dart';
import 'package:quark/widgets/doc_sheet_kind.dart';

/// #2044: both lists offered "Create new …" only when the library was empty,
/// so a search that matched nothing left the user with centered copy and a
/// toolbar icon somewhere else on screen — at the exact moment they knew what
/// they wanted and did not have it.
void main() {
  Future<void> pumpBody(
    WidgetTester tester, {
    required DocSheetKind kind,
    required String query,
    required VoidCallback onCreateNew,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DocSheetBody(
            kind: kind,
            loading: false,
            error: null,
            files: const [],
            otherFiles: const [],
            contentResults: const [],
            contentSearching: false,
            searchQuery: query,
            onRetry: () {},
            onCreateNew: onCreateNew,
            onOpenDoc: (_) {},
            onOpenSheet: (_) {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('an empty Docs library still leads with create', (tester) async {
    await pumpBody(
      tester,
      kind: DocSheetKind.docs,
      query: '',
      onCreateNew: () {},
    );

    expect(find.text('Create new doc'), findsOneWidget);
  });

  for (final (kind, query, emptyText, ctaKey) in [
    (
      DocSheetKind.docs,
      'invoice',
      'No docs match your search.',
      const ValueKey('docs_create_cta'),
    ),
    (
      DocSheetKind.sheets,
      'budget',
      'No sheets match your search.',
      const ValueKey('sheets_create_cta'),
    ),
  ]) {
    testWidgets('a ${kind.name} search with no hits offers create too', (
      tester,
    ) async {
      var creates = 0;
      await pumpBody(
        tester,
        kind: kind,
        query: query,
        onCreateNew: () => creates++,
      );

      expect(find.text(emptyText), findsOneWidget);
      final cta = find.byKey(ctaKey);
      expect(cta, findsOneWidget);

      await tester.tap(cta);
      await tester.pump();
      expect(creates, 1);
    });
  }
  // #4150: a phone's bar has no refresh button, so an empty library has to
  // pull down to refresh, or nothing is left to reload it with.
  testWidgets('an empty library pulls down to refresh', (tester) async {
    var refreshes = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: RefreshIndicator(
            onRefresh: () async => refreshes++,
            child: DocSheetBody(
              kind: DocSheetKind.docs,
              loading: false,
              error: null,
              files: const [],
              otherFiles: const [],
              contentResults: const [],
              contentSearching: false,
              searchQuery: '',
              onRetry: () {},
              onCreateNew: () {},
              onOpenDoc: (_) {},
              onOpenSheet: (_) {},
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.fling(
      find.byType(RefreshIndicator),
      const Offset(0, 300),
      1000,
    );
    await tester.pumpAndSettle();

    expect(refreshes, 1);
  });
}
