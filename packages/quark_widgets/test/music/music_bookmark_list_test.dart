import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// The bookmark list (#4931): each bookmark's time and note, tapping and
/// deleting reported out, and its loading, empty and error states.
void main() {
  const bookmarks = [
    MusicBookmarkItem(id: 1, position: Duration(minutes: 5), note: 'The map'),
    MusicBookmarkItem(id: 2, position: Duration(hours: 1, minutes: 2)),
  ];

  Future<List<Object>> pumpList(
    WidgetTester tester, {
    Size size = wideViewport,
    List<MusicBookmarkItem> bookmarks = bookmarks,
    bool isLoading = false,
    String? error,
    bool canDelete = true,
  }) async {
    final calls = <Object>[];
    await pumpAt(
      tester,
      MusicBookmarkList(
        bookmarks: bookmarks,
        isLoading: isLoading,
        error: error,
        onSelected: (b) => calls.add('open ${b.id}'),
        onDelete: canDelete ? (b) => calls.add('delete ${b.id}') : null,
      ),
      size: size,
    );
    return calls;
  }

  testBothViewports('lists each time and note and fits', (tester, size) async {
    await pumpList(
      tester,
      size: size,
      bookmarks: [
        ...bookmarks,
        MusicBookmarkItem(id: 3, position: Duration.zero, note: 'Long ' * 60),
      ],
    );

    expect(tester.takeException(), isNull);
    expect(find.text('5:00'), findsOneWidget);
    expect(find.text('The map'), findsOneWidget);
    expect(find.text('1:02:00'), findsOneWidget);
    expect(find.text('Bookmark'), findsOneWidget);
  });

  testWidgets('tapping opens and the delete button deletes', (tester) async {
    final calls = await pumpList(tester);

    await tester.tap(find.byKey(const ValueKey('music_bookmark_1')));
    await tester.tap(find.byKey(const ValueKey('music_bookmark_delete_2')));

    expect(calls, ['open 1', 'delete 2']);
  });

  testWidgets('without onDelete the delete buttons are disabled', (
    tester,
  ) async {
    await pumpList(tester, canDelete: false);

    final delete = tester.widget<IconButton>(
      find.byKey(const ValueKey('music_bookmark_delete_1')),
    );
    expect(delete.onPressed, isNull);
  });

  testWidgets('shows loading, empty and error', (tester) async {
    await pumpList(tester, isLoading: true);
    expect(
      find.byKey(const ValueKey('music_bookmark_list_loading')),
      findsOneWidget,
    );

    await pumpList(tester, bookmarks: const []);
    expect(
      find.byKey(const ValueKey('music_bookmark_list_empty')),
      findsOneWidget,
    );

    await pumpList(tester, error: "Couldn't delete the bookmark.");
    expect(find.text("Couldn't delete the bookmark."), findsOneWidget);
    expect(find.byKey(const ValueKey('music_bookmark_1')), findsOneWidget);
  });
}
