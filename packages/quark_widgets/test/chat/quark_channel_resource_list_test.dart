import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// A channel's standing links to household items (#5538): kind icons, decrypted
/// titles or honest key-waiting state, unavailable and unverified notices,
/// permission-gated attach and non-destructive remove controls, 25-resource
/// capacity banner, and loading, error and empty states across narrow and wide
/// viewports.
void main() {
  const sampleResources = [
    ChatChannelResourceItem(
      id: '11',
      kind: ChatChannelResourceKind.sheet,
      label: 'Household Budget',
      subtitle: 'Sheet · Added by Ada',
    ),
    ChatChannelResourceItem(
      id: '9',
      kind: ChatChannelResourceKind.doc,
      label: 'House Rules',
      subtitle: 'Document · Added by Bob',
      isUnavailable: true,
      isUnverified: true,
    ),
    ChatChannelResourceItem(
      id: '4',
      kind: ChatChannelResourceKind.locked,
      label: '',
      subtitle: 'Added by Carol',
      isLocked: true,
    ),
  ];

  Future<void> pump(
    WidgetTester tester,
    Size size, {
    List<ChatChannelResourceItem>? resources,
    bool canManage = false,
    int maxResources = QuarkChannelResourceList.defaultMaxResources,
    bool isLoading = false,
    String? error,
    Brightness brightness = Brightness.dark,
    List<String>? events,
  }) => pumpAt(
    tester,
    QuarkChannelResourceList(
      resources: resources ?? sampleResources,
      canManage: canManage,
      maxResources: maxResources,
      isLoading: isLoading,
      error: error,
      onAttach: events == null ? null : () => events.add('attach'),
      onSelect: (item) => events?.add('select:${item.id}'),
      onRemove: events == null ? null : (id) => events.add('remove:$id'),
    ),
    size: size,
    brightness: brightness,
  );

  Finder key(String value) => find.byKey(ValueKey(value));

  testBothViewports(
    'renders decrypted items, unavailable and unverified notes, and locked state',
    (tester, size) async {
      await pump(tester, size);

      expect(find.text('3 of 25 attached'), findsOneWidget);
      expect(find.text('Household Budget'), findsOneWidget);
      expect(find.text('Sheet · Added by Ada'), findsOneWidget);
      expect(find.text('Document · Added by Bob · Unverified'), findsOneWidget);
      expect(key('channel_resource_unavailable_9'), findsOneWidget);
      expect(
        find.text(QuarkChannelResourceList.unavailableText),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: key('channel_resource_row_4'),
          matching: find.text(QuarkChannelResourceList.waitingText),
        ),
        findsOneWidget,
      );
      // Non-manager sees no attach button, remove buttons, or manager hint.
      expect(key('channel_resources_attach'), findsNothing);
      expect(key('channel_resource_remove_11'), findsNothing);
      expect(key('channel_resources_footer_hint'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testBothViewports(
    'fires attach, select on unlocked rows only, and remove when canManage is true',
    (tester, size) async {
      final events = <String>[];
      await pump(tester, size, canManage: true, events: events);

      expect(key('channel_resources_attach'), findsOneWidget);
      expect(key('channel_resources_footer_hint'), findsOneWidget);
      expect(
        find.text(QuarkChannelResourceList.nonDestructiveHint),
        findsOneWidget,
      );

      for (final item in sampleResources) {
        expect(key('channel_resource_row_${item.id}'), findsOneWidget);
        expect(key('channel_resource_remove_${item.id}'), findsOneWidget);
      }
      for (final button in tester.widgetList<IconButton>(
        find.byType(IconButton),
      )) {
        expect(button.tooltip, QuarkChannelResourceList.removeTooltip);
      }

      await tester.tap(key('channel_resources_attach'));
      await tester.tap(key('channel_resource_row_11'));
      // Tapping a locked row does not fire onSelect.
      await tester.tap(key('channel_resource_row_4'));
      await tester.tap(key('channel_resource_remove_9'));

      expect(events, ['attach', 'select:11', 'remove:9']);
      expect(tester.takeException(), isNull);
    },
  );

  testBothViewports(
    'shows capacity notice and disables attach at 25 / 25 resources',
    (tester, size) async {
      final events = <String>[];
      final full = [
        for (var i = 1; i <= 25; i++)
          ChatChannelResourceItem(
            id: '$i',
            kind: ChatChannelResourceKind.folder,
            label: 'Shared Folder $i',
            subtitle: 'Folder · Added by Ada',
          ),
      ];
      await pump(
        tester,
        size,
        resources: full,
        canManage: true,
        events: events,
      );

      expect(key('channel_resources_capacity_notice'), findsOneWidget);
      expect(
        find.text(QuarkChannelResourceList.capacityNotice),
        findsOneWidget,
      );
      expect(key('channel_resources_count'), findsNothing);
      await tester.tap(key('channel_resources_attach'));
      expect(events, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  testBothViewports('shows inviting empty state when nothing is attached', (
    tester,
    size,
  ) async {
    await pump(tester, size, resources: const []);

    expect(key('channel_resources_empty'), findsOneWidget);
    expect(find.text(QuarkChannelResourceList.emptyTitle), findsOneWidget);
    expect(find.text(QuarkChannelResourceList.emptyHint), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testBothViewports('survives long labels and subtitles in light and dark', (
    tester,
    size,
  ) async {
    final longItems = [
      for (var i = 0; i < 30; i++)
        ChatChannelResourceItem(
          id: '$i',
          kind: ChatChannelResourceKind.album,
          label: 'Family Reunion Album ' * 10,
          subtitle: 'Photo album · Added by ${'Alexandria ' * 6}',
          isUnavailable: i.isEven,
        ),
    ];
    for (final brightness in [Brightness.dark, Brightness.light]) {
      await pump(
        tester,
        size,
        resources: longItems,
        canManage: true,
        brightness: brightness,
        events: <String>[],
      );
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('loading with no rows shows loader, and error replaces rows', (
    tester,
  ) async {
    await pump(tester, wideViewport, resources: const [], isLoading: true);
    expect(key('channel_resources_loading'), findsOneWidget);
    expect(key('channel_resources_empty'), findsNothing);

    await pump(tester, wideViewport, error: "Couldn't load channel resources.");
    expect(key('channel_resources_error'), findsOneWidget);
    expect(key('channel_resource_row_11'), findsNothing);
  });
}
