import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// A channel's shared pinned messages (#5498): author and date, decrypted
/// preview or honest key-waiting state, pinner attribution, jump-to-message
/// tap, permission-gated unpin action, 25-pin capacity notice, and loading,
/// error and empty states across narrow and wide viewports.
void main() {
  final sent = DateTime(2026, 9, 24, 9);
  final pinnedAt = DateTime(2026, 9, 25, 14);

  final samplePins = [
    ChatPinnedItem(
      messageId: '11',
      authorName: 'Ada',
      sentAt: sent,
      pinnedAt: pinnedAt,
      pinnedByName: 'Carol',
      line: 'Guest Wi-Fi: cabin-guest / cedar-brook-42',
    ),
    ChatPinnedItem(
      messageId: '4',
      authorName: 'Bob',
      sentAt: sent.subtract(const Duration(days: 10)),
      pinnedAt: pinnedAt.subtract(const Duration(days: 1)),
      pinnedByName: 'Ada',
      waitingForKey: true,
    ),
  ];

  Future<void> pump(
    WidgetTester tester,
    Size size, {
    List<ChatPinnedItem>? pins,
    bool canPin = false,
    int maxPins = QuarkPinnedMessageList.defaultMaxPins,
    bool isLoading = false,
    String? error,
    List<ChatPinnedItem>? opened,
    List<String>? unpinned,
  }) => pumpAt(
    tester,
    QuarkPinnedMessageList(
      pins: pins ?? samplePins,
      canPin: canPin,
      maxPins: maxPins,
      isLoading: isLoading,
      error: error,
      onOpen: opened?.add ?? (_) {},
      onUnpin: unpinned?.add,
    ),
    size: size,
  );

  Finder key(String value) => find.byKey(ValueKey(value));

  testBothViewports('renders decrypted pins and honest key-waiting state', (
    tester,
    size,
  ) async {
    await pump(tester, size);

    expect(find.text('2 of 25 pinned'), findsOneWidget);
    expect(
      find.text('Guest Wi-Fi: cabin-guest / cedar-brook-42'),
      findsOneWidget,
    );
    expect(find.text('Ada · September 24, 2026'), findsOneWidget);
    expect(find.text('Pinned by Carol'), findsOneWidget);
    expect(
      find.descendant(
        of: key('pinned_row_4'),
        matching: find.text(QuarkPinnedMessageList.waitingText),
      ),
      findsOneWidget,
    );
    expect(
      tester.getRect(key('pinned_row_11')).top,
      lessThan(tester.getRect(key('pinned_row_4')).top),
    );
    // Read-only Viewer (canPin: false) sees no unpin buttons.
    expect(key('pinned_unpin_11'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testBothViewports(
    'tapping jumps to message and unpin shows only when canPin is true',
    (tester, size) async {
      final opened = <ChatPinnedItem>[];
      final unpinned = <String>[];
      await pump(
        tester,
        size,
        canPin: true,
        opened: opened,
        unpinned: unpinned,
      );

      await tester.tap(key('pinned_row_11'));
      await tester.tap(key('pinned_unpin_4'));

      expect(opened, [samplePins.first]);
      expect(unpinned, ['4']);
      expect(
        find.byTooltip(QuarkPinnedMessageList.unpinTooltip),
        findsNWidgets(2),
      );
      expect(tester.takeException(), isNull);
    },
  );

  testBothViewports('shows capacity notice banner at 25 / 25 pins', (
    tester,
    size,
  ) async {
    final full = [
      for (var i = 1; i <= 25; i++)
        ChatPinnedItem(
          messageId: '$i',
          authorName: 'Ada',
          sentAt: sent,
          pinnedAt: pinnedAt,
          pinnedByName: 'Ada',
          line: 'Standing note $i',
        ),
    ];
    await pump(tester, size, pins: full);

    expect(key('pinned_list_capacity_notice'), findsOneWidget);
    expect(find.text(QuarkPinnedMessageList.capacityNotice), findsOneWidget);
    expect(key('pinned_list_count'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testBothViewports('shows inviting empty state when nothing is pinned', (
    tester,
    size,
  ) async {
    await pump(tester, size, pins: const []);

    expect(key('pinned_list_empty'), findsOneWidget);
    expect(find.text(QuarkPinnedMessageList.emptyTitle), findsOneWidget);
    expect(find.text(QuarkPinnedMessageList.emptyHint), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('loading with no rows shows loader, and error replaces rows', (
    tester,
  ) async {
    await pump(tester, wideViewport, pins: const [], isLoading: true);
    expect(key('pinned_list_loading'), findsOneWidget);
    expect(key('pinned_list_empty'), findsNothing);

    await pump(tester, wideViewport, error: "Couldn't load pinned messages.");
    expect(key('pinned_list_error'), findsOneWidget);
    expect(key('pinned_row_11'), findsNothing);
  });
}
