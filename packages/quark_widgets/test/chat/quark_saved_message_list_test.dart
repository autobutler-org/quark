import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// The reader's own saved messages (#3562): each line over its channel and
/// day, a message still waiting for its key named as such, the private note
/// at the head, and loading, error and empty drawn as asked.
void main() {
  final sent = DateTime(2026, 9, 24, 9);

  final saved = [
    ChatSavedItem(
      messageId: '7',
      channelId: '2',
      channelName: '#family',
      sentAt: sent,
      line: 'Grandma\'s apple pie: 6 apples, 1 cup sugar',
    ),
    ChatSavedItem(
      messageId: '3',
      channelId: '5',
      channelName: 'Bob',
      sentAt: sent.subtract(const Duration(days: 40)),
    ),
  ];

  Future<void> pump(
    WidgetTester tester,
    Size size, {
    List<ChatSavedItem>? items,
    bool isLoading = false,
    String? error,
    bool hasMore = false,
    List<ChatSavedItem>? opened,
    List<String>? removed,
    VoidCallback? onLoadMore,
  }) => pumpAt(
    tester,
    QuarkSavedMessageList(
      saved: items ?? saved,
      isLoading: isLoading,
      error: error,
      hasMore: hasMore,
      onLoadMore: onLoadMore,
      onOpen: opened?.add ?? (_) {},
      onRemove: removed?.add,
    ),
    size: size,
  );

  Finder key(String value) => find.byKey(ValueKey(value));

  testBothViewports('lists each message over its channel and day', (
    tester,
    size,
  ) async {
    await pump(tester, size);

    expect(find.text(QuarkSavedMessageList.privacyNote), findsOneWidget);
    expect(
      find.text('Grandma\'s apple pie: 6 apples, 1 cup sugar'),
      findsOneWidget,
    );
    expect(find.text('#family · September 24, 2026'), findsOneWidget);
    expect(
      find.descendant(
        of: key('saved_row_3'),
        matching: find.text(QuarkSavedMessageList.waitingText),
      ),
      findsOneWidget,
    );
    expect(
      tester.getRect(key('saved_row_7')).top,
      lessThan(tester.getRect(key('saved_row_3')).top),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('a tap opens a row, and its button removes it', (tester) async {
    final opened = <ChatSavedItem>[];
    final removed = <String>[];
    await pump(tester, wideViewport, opened: opened, removed: removed);

    await tester.tap(key('saved_row_7'));
    await tester.tap(key('saved_remove_3'));

    expect(opened, [saved.first]);
    expect(removed, ['3']);
    expect(
      find.byTooltip(QuarkSavedMessageList.removeTooltip),
      findsNWidgets(2),
    );
  });

  testWidgets('without onRemove there is no remove button', (tester) async {
    await pump(tester, wideViewport);
    expect(key('saved_remove_7'), findsNothing);
  });

  testBothViewports('says how to save one when the list is empty', (
    tester,
    size,
  ) async {
    await pump(tester, size, items: const []);
    expect(key('saved_list_empty'), findsOneWidget);
    expect(find.text(QuarkSavedMessageList.emptyTitle), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('loading with no rows shows a loader', (tester) async {
    await pump(tester, wideViewport, items: const [], isLoading: true);
    expect(key('saved_list_loading'), findsOneWidget);
    expect(key('saved_list_empty'), findsNothing);
  });

  testWidgets('an error shows in place of the rows', (tester) async {
    await pump(tester, wideViewport, error: 'Couldn\'t load your saves.');
    expect(key('saved_list_error'), findsOneWidget);
    expect(key('saved_row_7'), findsNothing);
  });

  testWidgets('Load more loads the next page, or a loader stands there', (
    tester,
  ) async {
    var loads = 0;
    await pump(tester, wideViewport, hasMore: true, onLoadMore: () => loads++);
    await tester.tap(key('saved_list_load_more'));
    expect(loads, 1);

    await pump(tester, wideViewport, hasMore: true, isLoading: true);
    expect(key('saved_list_load_more'), findsNothing);
    expect(key('saved_list_loading'), findsOneWidget);
  });
}
