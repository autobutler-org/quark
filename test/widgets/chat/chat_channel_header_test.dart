import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/chat_alert_choices.dart';
import 'package:quark/widgets/chat/chat_channel_header.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../../support/tap_target_guidelines.dart';

/// The channel header's settings menu keeps leave and delete apart from the
/// routine actions (#2498), and a private channel says what its lock means
/// (#2501), on narrow and wide viewports alike.
void main() {
  Finder key(String k) => find.byKey(ValueKey(k));

  Future<void> pumpHeader(
    WidgetTester tester,
    Size size,
    ChatChannelHeader header, {
    double? width,
  }) async {
    setViewport(tester, size);
    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
        home: Scaffold(
          body: Padding(
            padding: const EdgeInsets.all(8),
            child: SizedBox(width: width, child: header),
          ),
        ),
      ),
    );
  }

  Future<void> openMenu(WidgetTester tester) async {
    await tester.tap(key('chat_channel_settings'));
    await tester.pumpAndSettle();
  }

  double top(WidgetTester tester, String k) => tester.getTopLeft(key(k)).dy;

  for (final size in const [Size(360, 640), Size(1280, 800)]) {
    // #4232: the open channel's header says how many people are in it.
    testWidgets('counts the members before the topic at $size', (tester) async {
      await pumpHeader(
        tester,
        size,
        const ChatChannelHeader(
          name: 'design',
          topic: 'Mockups and reviews',
          memberCount: 4,
        ),
      );

      expect(find.text('4 members'), findsOneWidget);
      expect(find.text('Mockups and reviews'), findsOneWidget);
      expect(
        tester.getTopLeft(key('chat_channel_member_count')).dx,
        lessThan(tester.getTopLeft(find.text('Mockups and reviews')).dx),
      );
      expect(tester.takeException(), isNull);
    });
  }

  const size = wideViewport;

  // #4361: every member sees that messages here are deleted, and only
  // whoever may change it gets the menu item.
  testWidgets('says when messages are auto-deleted', (tester) async {
    var opened = 0;
    await pumpHeader(
      tester,
      size,
      ChatChannelHeader(
        name: 'family',
        memberCount: 3,
        retentionDays: 30,
        onRetention: () => opened++,
      ),
    );

    expect(
      find.text('Messages here are deleted after 30 days'),
      findsOneWidget,
    );
    await openMenu(tester);
    await tester.tap(key('chat_channel_retention'));
    await tester.pumpAndSettle();
    expect(opened, 1);
    expect(tester.takeException(), isNull);

    await pumpHeader(tester, size, const ChatChannelHeader(name: 'family'));
    expect(key('chat_channel_retention_notice'), findsNothing);
  });

  testWidgets('a direct message and an empty count say nothing', (
    tester,
  ) async {
    await pumpHeader(
      tester,
      size,
      const ChatChannelHeader(name: 'bob', isDirect: true, memberCount: 0),
    );

    expect(key('chat_channel_member_count'), findsNothing);
  });

  testWidgets('a divider puts leave and delete after the rest', (tester) async {
    final log = <String>[];
    await pumpHeader(
      tester,
      size,
      ChatChannelHeader(
        name: 'design',
        onEdit: () => log.add('edit'),
        onMembers: () => log.add('members'),
        onLeave: () => log.add('leave'),
        onDelete: () => log.add('delete'),
      ),
    );
    await openMenu(tester);

    final divider = top(tester, 'chat_channel_menu_divider');
    expect(top(tester, 'chat_channel_members'), lessThan(divider));
    expect(top(tester, 'chat_channel_leave'), greaterThan(divider));
    expect(
      top(tester, 'chat_channel_delete'),
      greaterThan(top(tester, 'chat_channel_leave')),
    );
    expect(find.text('Delete channel for everyone'), findsOneWidget);
    expect(find.text('Leave channel'), findsOneWidget);

    await tester.tap(key('chat_channel_delete'));
    await tester.pumpAndSettle();
    expect(log, ['delete']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a direct message offers Add people alone', (tester) async {
    final log = <String>[];
    await pumpHeader(
      tester,
      size,
      ChatChannelHeader(
        name: 'bob, cy',
        isDirect: true,
        onAddPeople: () => log.add('add'),
      ),
    );
    await openMenu(tester);

    expect(find.text('Add people'), findsOneWidget);
    expect(key('chat_channel_menu_divider'), findsNothing);
    await tester.tap(key('chat_channel_add_people'));
    await tester.pumpAndSettle();
    expect(log, ['add']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('no divider without both kinds', (tester) async {
    await pumpHeader(
      tester,
      size,
      ChatChannelHeader(name: 'general', onEdit: () {}, onMembers: () {}),
    );
    await openMenu(tester);
    expect(key('chat_channel_menu_divider'), findsNothing);

    await pumpHeader(
      tester,
      size,
      ChatChannelHeader(name: 'design', onLeave: () {}),
    );
    await tester.pumpAndSettle();
    await openMenu(tester);
    expect(key('chat_channel_menu_divider'), findsNothing);
  });

  // #2427, #5629, #6038: the menu names the levels, ticks the one in force,
  // explains why Mentions only has no closed-app alerts, and reports the one
  // tapped.
  for (final menuSize in const [narrowViewport, wideViewport]) {
    testWidgets('chooses which messages alert at $menuSize', (tester) async {
      final chosen = <ChatAlertLevel>[];
      for (final level in ChatAlertLevel.values) {
        await pumpHeader(
          tester,
          menuSize,
          ChatChannelHeader(
            name: 'family',
            alertLevel: ChatAlertLevel.mentions,
            onAlertLevel: chosen.add,
          ),
        );
        await openMenu(tester);
        for (final label in ['All messages', 'Mentions only', 'Muted']) {
          expect(find.text(label), findsOneWidget);
        }
        expect(
          find.descendant(
            of: key('chat_channel_alerts_mentions'),
            matching: find.text(
              'No alerts while Quark is closed, because messages are '
              'end-to-end encrypted.',
            ),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: key('chat_channel_alerts_mentions'),
            matching: find.byIcon(QuarkIcons.check),
          ),
          findsOneWidget,
        );
        expect(find.byIcon(QuarkIcons.check), findsOneWidget);
        await tester.tap(key('chat_channel_alerts_${level.name}'));
        await tester.pumpAndSettle();
      }
      expect(chosen, ChatAlertLevel.values);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('a direct message offers no mentions only', (tester) async {
    await pumpHeader(
      tester,
      size,
      ChatChannelHeader(name: 'sam', isDirect: true, onAlertLevel: (_) {}),
    );
    await openMenu(tester);
    expect(key('chat_channel_alerts_all'), findsOneWidget);
    expect(key('chat_channel_alerts_mentions'), findsNothing);
    expect(key('chat_channel_alerts_muted'), findsOneWidget);
  });

  // #2429: search sits beside the settings, only where there is a timeline
  // to search.
  testWidgets('search shows only with a handler, and fires it', (tester) async {
    var searches = 0;
    await pumpHeader(
      tester,
      size,
      ChatChannelHeader(
        name: 'design',
        onSearch: () => searches++,
        onEdit: () {},
      ),
    );
    expect(find.byTooltip('Search messages'), findsOneWidget);
    expect(
      tester.getCenter(key('chat_channel_search')).dx,
      lessThan(tester.getCenter(key('chat_channel_settings')).dx),
    );
    await tester.tap(key('chat_channel_search'));
    await tester.pump();
    expect(searches, 1);

    await pumpHeader(tester, size, const ChatChannelHeader(name: 'design'));
    expect(key('chat_channel_search'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('side conversations shows only with a handler, before '
      'search (#4351)', (tester) async {
    var opens = 0;
    await pumpHeader(
      tester,
      size,
      ChatChannelHeader(
        name: 'design',
        onBranches: () => opens++,
        onSearch: () {},
      ),
    );
    expect(find.byTooltip('Side conversations'), findsOneWidget);
    expect(
      tester.getCenter(key('chat_channel_branches')).dx,
      lessThan(tester.getCenter(key('chat_channel_search')).dx),
    );
    await tester.tap(key('chat_channel_branches'));
    expect(opens, 1);

    await pumpHeader(tester, size, const ChatChannelHeader(name: 'design'));
    expect(key('chat_channel_branches'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('pinned messages button shows badge when pinCount > 0 (#5498)', (
    tester,
  ) async {
    var opens = 0;
    await pumpHeader(
      tester,
      size,
      ChatChannelHeader(
        name: 'family',
        pinCount: 3,
        onPins: () => opens++,
        onSearch: () {},
      ),
    );
    expect(find.byTooltip('Pinned messages (3)'), findsOneWidget);
    expect(key('chat_channel_pins_badge'), findsOneWidget);
    expect(find.text('3'), findsOneWidget);
    expect(
      tester.getCenter(key('chat_channel_pins')).dx,
      lessThan(tester.getCenter(key('chat_channel_search')).dx),
    );
    await tester.tap(key('chat_channel_pins'));
    expect(opens, 1);

    await pumpHeader(
      tester,
      size,
      ChatChannelHeader(name: 'family', onPins: () {}),
    );
    expect(find.byTooltip('Pinned messages'), findsOneWidget);
    expect(key('chat_channel_pins_badge'), findsNothing);

    await pumpHeader(tester, size, const ChatChannelHeader(name: 'family'));
    expect(key('chat_channel_pins'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'channel resources button shows badge when resourceCount > 0 (#5538)',
    (tester) async {
      var opens = 0;
      await pumpHeader(
        tester,
        size,
        ChatChannelHeader(
          name: 'family',
          pinCount: 1,
          onPins: () {},
          resourceCount: 4,
          onResources: () => opens++,
          onSearch: () {},
        ),
      );
      expect(find.byTooltip('Channel resources (4)'), findsOneWidget);
      expect(key('chat_channel_resources_badge'), findsOneWidget);
      expect(find.text('4'), findsOneWidget);
      expect(
        tester.getCenter(key('chat_channel_pins')).dx,
        lessThan(tester.getCenter(key('chat_channel_resources')).dx),
      );
      expect(
        tester.getCenter(key('chat_channel_resources')).dx,
        lessThan(tester.getCenter(key('chat_channel_search')).dx),
      );
      await tester.tap(key('chat_channel_resources'));
      expect(opens, 1);

      await pumpHeader(
        tester,
        size,
        ChatChannelHeader(name: 'family', onResources: () {}),
      );
      expect(find.byTooltip('Channel resources'), findsOneWidget);
      expect(key('chat_channel_resources_badge'), findsNothing);

      await pumpHeader(tester, size, const ChatChannelHeader(name: 'family'));
      expect(key('chat_channel_resources'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('a private channel explains its lock', (tester) async {
    await pumpHeader(
      tester,
      size,
      const ChatChannelHeader(name: 'design', isPrivate: true),
    );
    expect(key('chat_channel_private'), findsOneWidget);
    expect(find.byTooltip(ChatChannelHeader.privateTooltip), findsOneWidget);

    await pumpHeader(tester, size, const ChatChannelHeader(name: 'general'));
    expect(key('chat_channel_private'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  // #2949: an anonymous channel says so beside its name.
  testWidgets('an anonymous channel is marked', (tester) async {
    await pumpHeader(
      tester,
      size,
      const ChatChannelHeader(
        name: 'whispers',
        isPrivate: true,
        isAnonymous: true,
      ),
    );
    expect(key('chat_channel_anonymous'), findsOneWidget);
    expect(find.byTooltip(ChatChannelHeader.anonymousTooltip), findsOneWidget);

    await pumpHeader(tester, size, const ChatChannelHeader(name: 'design'));
    expect(key('chat_channel_anonymous'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  // #2423: the lock says to add people from Members, which a direct
  // message doesn't have.
  testWidgets('a direct message has no channel lock', (tester) async {
    await pumpHeader(
      tester,
      size,
      const ChatChannelHeader(name: 'bob', isPrivate: true, isDirect: true),
    );
    expect(key('chat_channel_private'), findsNothing);
    expect(find.byTooltip(ChatChannelHeader.privateTooltip), findsNothing);
    expect(tester.takeException(), isNull);
  });

  // #3257: a conversation was titled like a channel, '# grace, ux-test'.
  testWidgets('a conversation shows the other person, no #', (tester) async {
    await pumpHeader(
      tester,
      size,
      const ChatChannelHeader(name: 'grace', isDirect: true, isPrivate: true),
    );

    expect(find.text('grace'), findsOneWidget);
    expect(find.textContaining('#'), findsNothing);

    await pumpHeader(tester, size, const ChatChannelHeader(name: 'design'));
    expect(find.text('# design'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  // #2603, #2605: the header and its settings menu are labeled 48dp targets.
  for (final size in const [narrowViewport, wideViewport]) {
    testWidgets('every control is a labeled 48dp target at $size', (
      tester,
    ) async {
      await pumpHeader(
        tester,
        size,
        ChatChannelHeader(
          name: 'design',
          topic: 'Mockups and reviews',
          isPrivate: true,
          pinCount: 2,
          onPins: () {},
          resourceCount: 3,
          onResources: () {},
          onSearch: () {},
          onEdit: () {},
          onMembers: () {},
          onLeave: () {},
          onDelete: () {},
        ),
      );
      await expectTapTargetGuidelines(tester);
      await openMenu(tester);
      await expectTapTargetGuidelines(tester);
    });
  }

  testWidgets(
    'folds channel resources into settings menu without overflow when squeezed (#5538)',
    (tester) async {
      var opens = 0;
      setViewport(tester, narrowViewport);
      await tester.pumpWidget(
        MaterialApp(
          theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
          home: Scaffold(
            body: SizedBox(
              width: 244,
              child: ChatChannelHeader(
                name: 'whispers',
                isPrivate: true,
                isAnonymous: true,
                pinCount: 2,
                onPins: () {},
                resourceCount: 3,
                onResources: () => opens++,
                onBranches: () {},
                onSearch: () {},
                onLeave: () {},
              ),
            ),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
      await openMenu(tester);
      expect(find.text('Channel resources (3)'), findsOneWidget);
      await tester.tap(key('chat_channel_resources'));
      await tester.pumpAndSettle();
      expect(opens, 1);
    },
  );

  testWidgets(
    'shows system notices badge on wide viewports and folds into the menu on a phone without overflow (#5551)',
    (tester) async {
      var opens = 0;
      await pumpHeader(
        tester,
        wideViewport,
        ChatChannelHeader(
          name: 'general',
          noticeCount: 2,
          onNotices: () => opens++,
          onSearch: () {},
        ),
      );
      expect(find.byTooltip('System notices (2)'), findsOneWidget);
      expect(key('chat_channel_notices_badge'), findsOneWidget);
      await expectTapTargetGuidelines(tester);
      await tester.tap(key('chat_channel_notices'));
      expect(opens, 1);

      // On a phone it is in the menu.
      await pumpHeader(
        tester,
        narrowViewport,
        ChatChannelHeader(
          name: 'general',
          pinCount: 1,
          onPins: () {},
          resourceCount: 2,
          onResources: () {},
          noticeCount: 2,
          onNotices: () => opens++,
          onBranches: () {},
          onSearch: () {},
        ),
      );
      expect(tester.takeException(), isNull);
      await expectTapTargetGuidelines(tester);
      await openMenu(tester);
      expect(find.text('System notices (2)'), findsOneWidget);
      await expectTapTargetGuidelines(tester);
      await tester.tap(key('chat_channel_notices'));
      await tester.pumpAndSettle();
      expect(opens, 2);
    },
  );

  // #5939: the voice room's people and button share the bar with everything
  // else, down to a small phone.
  for (final (window, width) in const [
    (320.0, 304.0),
    (360.0, 344.0),
    // A pane beside the channel list, where the button keeps its words.
    (1280.0, 440.0),
    (1280.0, 540.0),
    (1280.0, 640.0),
    (1280.0, 1264.0),
  ]) {
    testWidgets('fits the voice room at $width of $window', (tester) async {
      var opened = 0;
      await pumpHeader(
        tester,
        Size(window, 640),
        width: width,
        ChatChannelHeader(
          name: 'a channel with quite a long name',
          topic: 'Mockups and reviews',
          memberCount: 12,
          onPins: () {},
          onResources: () {},
          onNotices: () {},
          onBranches: () {},
          onSearch: () {},
          onMembers: () {},
          roomButton: QuarkRoomButton(
            state: ChatRoomButtonState.join,
            onJoin: () {},
            onLeave: () {},
          ),
          roomPeople: const [
            ChatRoomPersonItem(id: '1', name: 'Ada'),
            ChatRoomPersonItem(id: '2', name: 'Bob'),
            ChatRoomPersonItem(id: '3', name: 'Cy'),
            ChatRoomPersonItem(id: '4', name: 'Di'),
          ],
          onRoomPeople: () => opened++,
        ),
      );

      expect(key('room_button'), findsOneWidget);
      expect(tester.takeException(), isNull);
      final inBar = width >= ChatChannelHeader.roomPeopleWidth;
      expect(
        key('chat_channel_room_people'),
        inBar ? findsOneWidget : findsNothing,
      );
      if (!inBar) {
        await openMenu(tester);
        expect(find.text('In voice (4)'), findsOneWidget);
      }
      await tester.tap(key('chat_channel_room_people'));
      await tester.pumpAndSettle();
      expect(opened, 1);
    });
  }

  // #5985: seven buttons left a phone's header two letters for the name.
  testWidgets('a phone keeps the name, voice and one menu', (tester) async {
    final log = <String>[];
    await pumpHeader(
      tester,
      const Size(390, 844),
      width: 334,
      ChatChannelHeader(
        name: 'alexandra',
        isDirect: true,
        pinCount: 2,
        onPins: () => log.add('pins'),
        onBranches: () => log.add('branches'),
        onSearch: () => log.add('search'),
        onMembers: () => log.add('manage'),
        onMemberList: () => log.add('members'),
        roomButton: QuarkRoomButton(
          state: ChatRoomButtonState.join,
          onJoin: () {},
          onLeave: () {},
        ),
        onRoomPeople: () {},
      ),
    );
    expect(key('room_button'), findsOneWidget);
    expect(key('chat_channel_search'), findsNothing);
    expect(find.byTooltip('More'), findsOneWidget);
    expect(key('chat_channel_settings_badge'), findsOneWidget);
    expect(
      tester
          .renderObject<RenderParagraph>(find.text('alexandra'))
          .didExceedMaxLines,
      isFalse,
    );

    for (final label in [
      'Search messages',
      'Pinned messages (2)',
      'Side conversations',
      'Members',
    ]) {
      await openMenu(tester);
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
    }
    expect(log, ['search', 'pins', 'branches', 'members']);
  });

  testWidgets(
    'compact More button shows an indicator dot only when folded counts exist (#6040)',
    (tester) async {
      for (final header in [
        ChatChannelHeader(name: 'general', pinCount: 1, onPins: () {}),
        ChatChannelHeader(
          name: 'general',
          resourceCount: 1,
          onResources: () {},
        ),
        ChatChannelHeader(name: 'general', noticeCount: 1, onNotices: () {}),
      ]) {
        await pumpHeader(tester, narrowViewport, header);
        expect(key('chat_channel_settings_badge'), findsOneWidget);
      }

      // Zero counts or missing callbacks leave the More button without a badge.
      await pumpHeader(
        tester,
        narrowViewport,
        ChatChannelHeader(
          name: 'general',
          pinCount: 2,
          onPins: null,
          onResources: () {},
          onNotices: () {},
          onSearch: () {},
        ),
      );
      expect(key('chat_channel_settings_badge'), findsNothing);

      // Wide header shows the individual bar badges, not a menu dot.
      await pumpHeader(
        tester,
        wideViewport,
        ChatChannelHeader(
          name: 'general',
          pinCount: 2,
          onPins: () {},
          resourceCount: 1,
          onResources: () {},
          noticeCount: 1,
          onNotices: () {},
          onEdit: () {},
        ),
      );
      expect(key('chat_channel_settings_badge'), findsNothing);
    },
  );
}
