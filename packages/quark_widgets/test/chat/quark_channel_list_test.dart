import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:quark_widgets/src/chat/quark_channel_list/chat_channel_tile.dart';

import '../support/pump.dart';

/// `find.byTooltip` only sees `package:flutter/material`'s Tooltip. The unread
/// pill sets `excludeFromSemantics`, so its message stays on material_ui's
/// Tooltip and never reaches a RawTooltip.
Finder _tooltip(String message) => find.byWidgetPredicate(
  (widget) => widget is Tooltip && widget.message == message,
);

/// The chat server's channel list (#2420): every state on its own, the open
/// channel highlighted, private channels locked, and taps reported by id.
void main() {
  const channels = [
    ChatChannelItem(id: 'general', name: 'general'),
    ChatChannelItem(id: 'family', name: 'family', isPrivate: true),
    ChatChannelItem(id: 'books', name: 'books'),
  ];

  testWidgets('shows a spinner while loading and no channels', (tester) async {
    await pumpAt(
      tester,
      const QuarkChannelList(
        serverName: 'Home',
        channels: channels,
        isLoading: true,
      ),
    );

    expect(find.byType(QuarkLoader), findsOneWidget);
    expect(find.text('Home'), findsOneWidget);
    expect(find.byKey(const ValueKey('channel_tile_general')), findsNothing);
    expect(find.text('No channels yet'), findsNothing);
  });

  testWidgets('renders the error the caller handed it', (tester) async {
    await pumpAt(
      tester,
      const QuarkChannelList(
        serverName: 'Home',
        channels: channels,
        error: "Couldn't load the channels.",
      ),
    );

    expect(find.text("Couldn't load the channels."), findsOneWidget);
    expect(find.byKey(const ValueKey('channel_tile_general')), findsNothing);
    expect(find.byType(QuarkLoader), findsNothing);
  });

  testWidgets('shows the empty copy when there are no channels', (
    tester,
  ) async {
    await pumpAt(
      tester,
      const QuarkChannelList(serverName: 'Home', channels: []),
    );

    expect(find.text('No channels yet'), findsOneWidget);
    expect(find.byType(QuarkLoader), findsNothing);
  });

  testWidgets('locks only the private channels', (tester) async {
    await pumpAt(
      tester,
      const QuarkChannelList(serverName: 'Home', channels: channels),
    );

    expect(find.byIcon(QuarkIcons.lock_outline), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('channel_tile_family')),
        matching: find.byIcon(QuarkIcons.lock_outline),
      ),
      findsOneWidget,
    );
  });

  // #3257: a conversation is a person, not a `#`.
  testWidgets('draws a conversation with a person', (tester) async {
    await pumpAt(
      tester,
      const QuarkChannelList(
        serverName: 'Home',
        channels: [
          ChatChannelItem(id: '1', name: 'general'),
          ChatChannelItem(
            id: '2',
            name: 'grace',
            isPrivate: true,
            isDirect: true,
          ),
        ],
      ),
    );

    Finder iconIn(String id, IconData icon) => find.descendant(
      of: find.byKey(ValueKey('channel_tile_$id')),
      matching: find.byIcon(icon),
    );
    expect(iconIn('2', QuarkIcons.person_outline), findsOneWidget);
    expect(iconIn('2', QuarkIcons.tag), findsNothing);
    expect(iconIn('1', QuarkIcons.tag), findsOneWidget);
  });

  testWidgets('highlights the open channel', (tester) async {
    await pumpAt(
      tester,
      const QuarkChannelList(
        serverName: 'Home',
        channels: channels,
        selectedChannelId: 'books',
      ),
    );

    bool selected(String id) => tester
        .widget<ListTile>(find.byKey(ValueKey('channel_tile_$id')))
        .selected;
    expect(selected('books'), isTrue);
    expect(selected('general'), isFalse);
    expect(selected('family'), isFalse);
    expect(find.byKey(const ValueKey('channel_list_header')), findsOneWidget);
  });

  testWidgets('reports the channel that was tapped', (tester) async {
    final selected = <String>[];
    await pumpAt(
      tester,
      QuarkChannelList(
        serverName: 'Home',
        channels: channels,
        onSelect: selected.add,
      ),
    );

    await tester.tap(find.byKey(const ValueKey('channel_tile_family')));
    await tester.tap(find.byKey(const ValueKey('channel_tile_general')));
    await tester.pump();

    expect(selected, ['family', 'general']);
  });

  testBothViewports('survives long names and many channels', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      QuarkChannelList(
        serverName: 'The Lovelace family server ' * 10,
        channels: [
          for (var i = 0; i < 200; i++)
            ChatChannelItem(
              id: '$i',
              name: 'a${'n' * 200}',
              isPrivate: i.isEven,
            ),
        ],
        selectedChannelId: '0',
      ),
      size: size,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('lists other channels under their own heading', (tester) async {
    final selected = <String>[];
    await pumpAt(
      tester,
      QuarkChannelList(
        serverName: 'Home',
        channels: channels,
        otherChannels: const [
          ChatChannelItem(id: 'secret', name: 'secret', isPrivate: true),
        ],
        selectedChannelId: 'secret',
        onSelect: selected.add,
      ),
    );

    expect(
      find.byKey(const ValueKey('channel_list_other_header')),
      findsOneWidget,
    );
    expect(find.text('Other channels'), findsOneWidget);
    final tile = find.byKey(const ValueKey('channel_tile_secret'));
    expect(tester.widget<ListTile>(tile).selected, isTrue);
    await tester.tap(tile);
    expect(selected, ['secret']);
  });

  testBothViewports('lists direct messages under their own heading', (
    tester,
    size,
  ) async {
    final selected = <String>[];
    await pumpAt(
      tester,
      QuarkChannelList(
        serverName: 'Home',
        channels: channels,
        directMessages: const [
          ChatChannelItem(
            id: '7',
            name: 'grace, a very long list of people in one conversation',
            isPrivate: true,
            isDirect: true,
          ),
        ],
        otherChannels: const [
          ChatChannelItem(id: 'secret', name: 'secret', isPrivate: true),
        ],
        onSelect: selected.add,
      ),
      size: size,
    );

    final heading = find.byKey(const ValueKey('channel_list_dm_header'));
    expect(heading, findsOneWidget);
    expect(find.text('Direct messages'), findsOneWidget);
    final tile = find.byKey(const ValueKey('channel_tile_7'));
    expect(
      tester.getTopLeft(tile).dy,
      greaterThan(tester.getTopLeft(heading).dy),
    );
    expect(
      tester.getTopLeft(tile).dy,
      lessThan(
        tester
            .getTopLeft(find.byKey(const ValueKey('channel_list_other_header')))
            .dy,
      ),
    );
    await tester.tap(tile);
    expect(selected, ['7']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('marks a direct message with someone online', (tester) async {
    final handle = tester.ensureSemantics();
    await pumpAt(
      tester,
      const QuarkChannelList(
        serverName: 'Home',
        // A channel that is not a direct message shows no presence.
        channels: [
          ChatChannelItem(id: 'general', name: 'general', isOnline: true),
        ],
        directMessages: [
          ChatChannelItem(
            id: '7',
            name: 'grace',
            isDirect: true,
            isOnline: true,
          ),
          ChatChannelItem(id: '8', name: 'hal', isDirect: true),
        ],
      ),
    );

    expect(find.byKey(const ValueKey('channel_online_7')), findsOneWidget);
    expect(find.byKey(const ValueKey('channel_online_8')), findsNothing);
    expect(find.byKey(const ValueKey('channel_online_general')), findsNothing);
    expect(_tooltip('Online'), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('Online')), findsOneWidget);
    handle.dispose();
  });

  testWidgets('shows no other heading without other channels', (tester) async {
    await pumpAt(
      tester,
      const QuarkChannelList(serverName: 'Home', channels: channels),
    );

    expect(
      find.byKey(const ValueKey('channel_list_other_header')),
      findsNothing,
    );
    expect(find.byKey(const ValueKey('channel_list_dm_header')), findsNothing);
  });

  testWidgets('names what the account may do in each channel', (tester) async {
    await pumpAt(
      tester,
      const QuarkChannelList(
        serverName: 'Home',
        channels: [
          ChatChannelItem(
            id: '1',
            name: 'general',
            permissions: {
              ChatPermission.readMessages,
              ChatPermission.sendMessages,
              ChatPermission.addReactions,
              ChatPermission.attachFiles,
            },
          ),
          ChatChannelItem(
            id: '2',
            name: 'ops',
            permissions: {ChatPermission.manageMembers},
          ),
          ChatChannelItem(id: '3', name: 'plain'),
        ],
      ),
    );

    expect(find.text('Member'), findsOneWidget);
    expect(find.text('Custom'), findsOneWidget);
  });

  // #2424: a channel with messages the account has not read says so.
  testWidgets('shows an unread channel in bold with its count', (tester) async {
    await pumpAt(
      tester,
      const QuarkChannelList(
        serverName: 'Home',
        channels: [
          ChatChannelItem(id: 'general', name: 'general', unreadCount: 3),
          ChatChannelItem(id: 'one', name: 'one', unreadCount: 1),
          ChatChannelItem(id: 'books', name: 'books'),
        ],
      ),
    );

    final pill = find.byKey(const ValueKey('channel_unread_general'));
    expect(find.descendant(of: pill, matching: find.text('3')), findsOneWidget);
    expect(
      tester.widget<Text>(find.text('general')).style?.fontWeight,
      FontWeight.w700,
    );
    expect(_tooltip('3 unread messages'), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('3 unread messages')), findsOneWidget);
    expect(_tooltip('1 unread message'), findsOneWidget);

    // Read: no pill, and the name exactly as it was drawn before.
    expect(find.byKey(const ValueKey('channel_unread_books')), findsNothing);
    expect(tester.widget<Text>(find.text('books')).style, isNull);
  });

  // #3157: unread messages that mention the account get a pill of their own.
  testBothViewports('counts unread mentions in an @ pill before the count', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      QuarkChannelList(
        serverName: 'Home',
        channels: [
          const ChatChannelItem(
            id: 'family',
            name: 'family',
            isPrivate: true,
            unreadCount: 120,
            mentionCount: 2,
          ),
          ChatChannelItem(
            id: 'busy',
            name: 'b${'u' * 200}',
            unreadCount: 300,
            mentionCount: 100,
          ),
          const ChatChannelItem(id: 'one', name: 'one', unreadCount: 1),
        ],
      ),
      size: size,
    );

    final mention = find.byKey(const ValueKey('channel_mention_family'));
    expect(
      find.descendant(of: mention, matching: find.text('@2')),
      findsOneWidget,
    );
    expect(_tooltip('2 unread mentions'), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('2 unread mentions')), findsOneWidget);
    expect(find.text('@99+'), findsOneWidget);
    expect(
      tester.getRect(mention).right,
      lessThan(
        tester
            .getRect(find.byKey(const ValueKey('channel_unread_family')))
            .left,
      ),
    );
    final tile = tester.getRect(
      find.byKey(const ValueKey('channel_tile_busy')),
    );
    expect(
      tester.getRect(find.byKey(const ValueKey('channel_unread_busy'))).right,
      lessThanOrEqualTo(tile.right),
    );

    // Unread without a mention: the count alone.
    expect(find.byKey(const ValueKey('channel_mention_one')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('caps the unread count at 99+', (tester) async {
    await pumpAt(
      tester,
      const QuarkChannelList(
        serverName: 'Home',
        channels: [
          ChatChannelItem(id: 'a', name: 'a', unreadCount: 99),
          ChatChannelItem(id: 'b', name: 'b', unreadCount: 100),
        ],
      ),
    );

    expect(find.text('99'), findsOneWidget);
    expect(find.text('99+'), findsOneWidget);
    expect(_tooltip('100 unread messages'), findsOneWidget);
  });

  testBothViewports('fits a long name with an unread count and a lock', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      QuarkChannelList(
        serverName: 'Home',
        channels: [
          ChatChannelItem(
            id: 'long',
            name: 'a${'n' * 200}',
            isPrivate: true,
            unreadCount: 1234,
          ),
        ],
      ),
      size: size,
    );

    final tile = find.byKey(const ValueKey('channel_tile_long'));
    final pill = find.byKey(const ValueKey('channel_unread_long'));
    final lock = find.descendant(
      of: tile,
      matching: find.byIcon(QuarkIcons.lock_outline),
    );
    expect(find.text('99+'), findsOneWidget);
    expect(lock, findsOneWidget);
    // Both sit inside the row, the pill before the lock.
    expect(
      tester.getRect(pill).right,
      lessThanOrEqualTo(tester.getRect(lock).left),
    );
    expect(
      tester.getRect(lock).right,
      lessThanOrEqualTo(tester.getRect(tile).right),
    );
    expectNoClippedText(tester);
    expect(tester.takeException(), isNull);
  });

  // #4675: the newest message's text under the name and its time at the end,
  // on the phone list and the wide pane alike.
  testBothViewports('shows the newest message and when, or neither', (
    tester,
    size,
  ) async {
    final at = DateTime.now().subtract(const Duration(minutes: 5));
    await pumpAt(
      tester,
      QuarkChannelList(
        serverName: 'Home',
        channels: [
          ChatChannelItem(
            id: 'family',
            name: 'family',
            isPrivate: true,
            unreadCount: 2,
            mentionCount: 1,
            permissions: const {ChatPermission.readMessages},
            preview: 'Dinner at six? ${'Bring the pie. ' * 30}',
            lastActivity: at,
          ),
          const ChatChannelItem(
            id: 'quiet',
            name: 'quiet',
            permissions: {ChatPermission.readMessages},
          ),
        ],
      ),
      size: size,
    );

    final tile = find.byKey(const ValueKey('channel_tile_family'));
    final preview = find.byKey(const ValueKey('channel_preview_family'));
    final time = find.byKey(const ValueKey('channel_time_family'));
    expect(preview, findsOneWidget);
    expect(
      find.text(ChatChannelTile.activityLabel(at, DateTime.now())),
      findsOneWidget,
    );
    // The preview takes the permissions line's place; the quiet channel
    // keeps its own.
    expect(
      find.descendant(of: tile, matching: find.text('Custom')),
      findsNothing,
    );
    expect(find.byKey(const ValueKey('channel_preview_quiet')), findsNothing);
    expect(find.byKey(const ValueKey('channel_time_quiet')), findsNothing);
    // The preview sits under the name, the time at the end above the pills,
    // all inside the row.
    final name = find.descendant(of: tile, matching: find.text('family'));
    expect(
      tester.getRect(preview).top,
      greaterThanOrEqualTo(tester.getRect(name).bottom),
    );
    expect(
      tester.getRect(time).bottom,
      lessThanOrEqualTo(
        tester.getRect(find.byKey(const ValueKey('channel_unread_family'))).top,
      ),
    );
    expect(
      tester.getRect(time).right,
      lessThanOrEqualTo(tester.getRect(tile).right),
    );
    expect(
      tester.getRect(preview).right,
      lessThanOrEqualTo(tester.getRect(time).left),
    );
    expect(tester.takeException(), isNull);
  });

  test('words the time by how long ago it was', () {
    final now = DateTime(2026, 12, 14, 9, 30);
    expect(
      ChatChannelTile.activityLabel(DateTime(2026, 12, 14, 8, 5), now),
      '08:05',
    );
    expect(
      ChatChannelTile.activityLabel(DateTime(2026, 12, 13, 23, 59), now),
      'Yesterday',
    );
    expect(
      ChatChannelTile.activityLabel(DateTime(2026, 12, 9, 12), now),
      'Wed',
    );
    expect(
      ChatChannelTile.activityLabel(DateTime(2026, 12, 3, 12), now),
      'Dec 3',
    );
    expect(
      ChatChannelTile.activityLabel(DateTime(2025, 12, 20, 12), now),
      'Dec 20, 2025',
    );
  });

  testBothViewports(
    'groups channels into collapsible areas with ungrouped first and badges when collapsed',
    (tester, size) async {
      final toggled = <String>[];
      var managedTapped = 0;
      await pumpAt(
        tester,
        QuarkChannelList(
          serverName: 'Home',
          canManageAreas: true,
          onManageAreas: () => managedTapped++,
          onToggleAreaCollapsed: toggled.add,
          areas: const [
            ChatChannelAreaItem(id: 'home', name: 'Household'),
            ChatChannelAreaItem(id: 'kids', name: 'Kids', isCollapsed: true),
            ChatChannelAreaItem(id: 'empty', name: 'Projects'),
          ],
          channels: const [
            ChatChannelItem(id: 'general', name: 'general'),
            ChatChannelItem(id: 'bills', name: 'bills', areaId: 'home'),
            ChatChannelItem(
              id: 'school',
              name: 'school',
              areaId: 'kids',
              unreadCount: 4,
              mentionCount: 1,
            ),
            ChatChannelItem(id: 'random', name: 'random'),
          ],
        ),
        size: size,
      );

      // Ungrouped channels render above every area header.
      final generalY = tester
          .getTopLeft(find.byKey(const ValueKey('channel_tile_general')))
          .dy;
      final randomY = tester
          .getTopLeft(find.byKey(const ValueKey('channel_tile_random')))
          .dy;
      final homeHeaderY = tester
          .getTopLeft(find.byKey(const ValueKey('chat_area_header_home')))
          .dy;
      final billsY = tester
          .getTopLeft(find.byKey(const ValueKey('channel_tile_bills')))
          .dy;
      final kidsHeaderY = tester
          .getTopLeft(find.byKey(const ValueKey('chat_area_header_kids')))
          .dy;
      expect(generalY, lessThan(randomY));
      expect(randomY, lessThan(homeHeaderY));
      expect(homeHeaderY, lessThan(billsY));
      expect(billsY, lessThan(kidsHeaderY));

      // Collapsed area hides its channel tile and shows mention + unread badges.
      expect(find.byKey(const ValueKey('channel_tile_school')), findsNothing);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('chat_area_mention_kids')),
          matching: find.text('@1'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('chat_area_unread_kids')),
          matching: find.text('4'),
        ),
        findsOneWidget,
      );

      // Manager sees empty area header and Manage areas button.
      expect(
        find.byKey(const ValueKey('chat_area_header_empty')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('chat_manage_areas')));
      await tester.tap(find.byKey(const ValueKey('chat_area_header_kids')));
      expect(managedTapped, 1);
      expect(toggled, ['kids']);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'hides empty areas and management controls for ordinary readers',
    (tester) async {
      await pumpAt(
        tester,
        const QuarkChannelList(
          serverName: 'Home',
          canManageAreas: false,
          areas: [
            ChatChannelAreaItem(id: 'empty', name: 'Empty Area'),
            ChatChannelAreaItem(id: 'kids', name: 'Kids'),
          ],
          channels: [
            ChatChannelItem(id: 'general', name: 'general'),
            ChatChannelItem(id: 'school', name: 'school', areaId: 'kids'),
          ],
        ),
      );

      expect(find.byKey(const ValueKey('chat_manage_areas')), findsNothing);
      expect(
        find.byKey(const ValueKey('chat_area_header_empty')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('chat_area_header_kids')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('channel_tile_school')), findsOneWidget);
      expect(find.byKey(const ValueKey('chat_household_admin')), findsNothing);
    },
  );

  testBothViewports(
    'shows Household chat admin button when onManageHouseholdChat is provided',
    (tester, size) async {
      var openedAdmin = 0;
      await pumpAt(
        tester,
        QuarkChannelList(
          serverName: 'Home',
          channels: channels,
          canManageAreas: true,
          onManageAreas: () {},
          onManageHouseholdChat: () => openedAdmin++,
        ),
        size: size,
      );

      final button = find.byKey(const ValueKey('chat_household_admin'));
      expect(button, findsOneWidget);
      expect(tester.getSize(button).width, greaterThanOrEqualTo(48));
      expect(tester.getSize(button).height, greaterThanOrEqualTo(48));
      await tester.tap(button);
      expect(openedAdmin, 1);
      expect(tester.takeException(), isNull);
    },
  );

  testLargeText('the time and counts stay inside their row', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      QuarkChannelList(
        serverName: 'Home',
        channels: [
          ChatChannelItem(
            id: 'family',
            name: 'family',
            unreadCount: 12,
            mentionCount: 2,
            lastActivity: DateTime.now(),
          ),
        ],
      ),
      size: size,
    );

    expect(tester.takeException(), isNull);
    final row = tester.getRect(
      find.byKey(const ValueKey('channel_tile_family')),
    );
    for (final part in ['time', 'unread', 'mention']) {
      final rect = tester.getRect(
        find.byKey(ValueKey('channel_${part}_family')),
      );
      expect(rect.top, greaterThanOrEqualTo(row.top), reason: part);
      expect(rect.bottom, lessThanOrEqualTo(row.bottom), reason: part);
    }
  });

  // #5939: who is in a channel's voice room shows on its row.
  testBothViewports('draws who is in the voice room under the name', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      QuarkChannelList(
        serverName: 'Home',
        channels: const [
          ChatChannelItem(id: 'general', name: 'general'),
          ChatChannelItem(
            id: 'family',
            name: 'family',
            preview: 'Dinner at 7?',
            roomPeople: [
              ChatRoomPersonItem(id: '2', name: 'Ada', isTalking: true),
              ChatRoomPersonItem(id: '3', name: 'Bob'),
            ],
          ),
        ],
        avatarBuilder: (_, id, size) =>
            SizedBox.square(key: ValueKey('picture_$id'), dimension: size),
      ),
      size: size,
    );

    expect(find.byKey(const ValueKey('channel_room_general')), findsNothing);
    final room = find.byKey(const ValueKey('channel_room_family'));
    expect(room, findsOneWidget);
    expect(
      find.descendant(
        of: room,
        matching: find.byKey(const ValueKey('picture_3')),
      ),
      findsOneWidget,
    );
    expect(
      tester.getTopLeft(room).dy,
      greaterThan(tester.getBottomLeft(find.text('family')).dy),
    );
    expect(find.text('Dinner at 7?'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
