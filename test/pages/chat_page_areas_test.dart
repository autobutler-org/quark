import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/chat_controller.dart';
import 'package:quark/models/chat_channel.dart';
import 'package:quark/models/chat_message.dart';
import 'package:quark/pages/chat_page.dart';
import 'package:quark/router.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/chat_collapsed_areas_store.dart';
import 'package:quark/widgets/chat/chat_manage_areas_sheet.dart';

import '../support/fake_chat.dart';
import '../support/fake_chat_alerts.dart';
import '../support/tap_target_guidelines.dart' show setViewport;

void main() {
  const narrow = Size(360, 640);
  const wide = Size(1280, 800);

  Future<(GoRouter, FakeChat)> pumpChat(
    WidgetTester tester,
    Size size, {
    String location = '/chat/general',
    FakeChat? chat,
    FakeChatAlerts? alerts,
  }) async {
    ChatController.clearSessionDrafts();
    SharedPreferencesCollapsedAreasKeyValue.clearFallback();
    addTearDown(() {
      ChatController.clearSessionDrafts();
      SharedPreferencesCollapsedAreasKeyValue.clearFallback();
      AppSettings.instance.clearApps();
    });
    setViewport(tester, size);
    final fake = chat ?? FakeChat();
    Page<void> page(BuildContext context, GoRouterState state) =>
        MaterialPage<void>(
          key: ChatPage.pageKey,
          child: ChatPage(
            channelId: state.pathParameters['channelId'],
            branchId: state.uri.queryParameters[AppRoutes.chatBranchParam],
            controller: fake.controller,
            alerts: alerts?.controller,
          ),
        );
    final r = GoRouter(
      initialLocation: location,
      routes: [
        GoRoute(path: AppRoutes.chat, pageBuilder: page),
        GoRoute(path: '${AppRoutes.chat}/:channelId', pageBuilder: page),
      ],
    );
    addTearDown(r.dispose);
    await tester.pumpWidget(MaterialApp.router(routerConfig: r));
    await tester.pumpAndSettle();
    return (r, fake);
  }

  for (final (label, size, startLocation) in [
    ('narrow', narrow, '/chat'),
    ('wide', wide, '/chat/general'),
  ]) {
    testWidgets(
      'groups channels under areas, preserves collapsed state across rebuilds, and badges non-muted unread counts ($label)',
      (tester) async {
        final store = ChatCollapsedAreasStore(
          storage: MemoryCollapsedAreasKeyValue(),
        );
        final channels = [
          const ChatChannel(
            id: 1,
            name: 'general',
            isDefault: true,
            permissions: memberSet,
          ),
          ChatChannel(
            id: 2,
            name: 'recipes',
            permissions: ownerSet,
            areaId: 10,
            unreadCount: 3,
          ),
          ChatChannel(
            id: 3,
            name: 'chores',
            permissions: ownerSet,
            areaId: 10,
            unreadCount: 4,
          ),
        ];
        final chat = FakeChat(
          collapsedAreasStore: store,
          areas: const [ChatChannelArea(id: 10, name: 'Kitchen', position: 0)],
          channels: channels,
        );
        chat.unreadMessages[2] = [
          ChatMessage(
            id: 50,
            channelId: 2,
            authorId: 8,
            keyVersion: 1,
            ciphertext: Uint8List.fromList(
              utf8.encode('hey @ada dinner is ready'),
            ),
            createdAt: DateTime.utc(2026, 9, 25, 12),
          ),
        ];
        final alerts = FakeChatAlerts()
          ..channels = channels
          ..settings = {
            'mutedChatChannels': [3],
          };
        addTearDown(alerts.dispose);
        await alerts.controller.start();

        await pumpChat(
          tester,
          size,
          location: startLocation,
          chat: chat,
          alerts: alerts,
        );

        final generalTile = find.byKey(const ValueKey('channel_tile_1'));
        final kitchenHeader = find.byKey(const ValueKey('chat_area_header_10'));
        final recipesTile = find.byKey(const ValueKey('channel_tile_2'));
        expect(generalTile, findsOneWidget);
        expect(kitchenHeader, findsOneWidget);
        expect(recipesTile, findsOneWidget);
        expect(
          tester.getTopLeft(generalTile).dy,
          lessThan(tester.getTopLeft(kitchenHeader).dy),
        );
        expect(
          tester.getTopLeft(kitchenHeader).dy,
          lessThan(tester.getTopLeft(recipesTile).dy),
        );

        // Collapse Kitchen: channel tiles fold away, and only non-muted channel
        // 2 (unreadCount 3, 1 @ada mention) contributes to the collapsed badges
        // while muted channel 3 (unreadCount 4) is excluded.
        await tester.tap(kitchenHeader);
        await tester.pumpAndSettle();

        expect(recipesTile, findsNothing);
        expect(
          find.byKey(const ValueKey('chat_area_unread_10')),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('chat_area_unread_10')),
            matching: find.text('3'),
          ),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('chat_area_mention_10')),
          findsOneWidget,
        );

        // Trigger a controller refresh to verify collapsed state persists.
        await chat.controller.refresh();
        await tester.pumpAndSettle();
        expect(recipesTile, findsNothing);

        // Expand Kitchen again.
        await tester.tap(kitchenHeader);
        await tester.pumpAndSettle();
        expect(recipesTile, findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'hides empty areas and Manage areas from ordinary readers ($label)',
      (tester) async {
        final chat = FakeChat(
          areas: const [
            ChatChannelArea(id: 10, name: 'Kitchen', position: 0),
            ChatChannelArea(id: 20, name: 'Empty Area', position: 1),
          ],
          channels: const [
            ChatChannel(
              id: 1,
              name: 'general',
              isDefault: true,
              permissions: memberSet,
            ),
            ChatChannel(
              id: 2,
              name: 'recipes',
              permissions: memberSet,
              areaId: 10,
            ),
          ],
        );

        await pumpChat(tester, size, location: startLocation, chat: chat);

        expect(
          find.byKey(const ValueKey('chat_area_header_10')),
          findsOneWidget,
        );
        expect(find.byKey(const ValueKey('chat_area_header_20')), findsNothing);
        expect(find.byKey(const ValueKey('chat_manage_areas')), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'managers can create, rename, reorder, and delete areas without losing channels',
    (tester) async {
      final chat = FakeChat(
        areas: const [ChatChannelArea(id: 10, name: 'Kitchen', position: 0)],
        channels: [
          const ChatChannel(
            id: 1,
            name: 'general',
            isDefault: true,
            permissions: memberSet,
          ),
          ChatChannel(
            id: 2,
            name: 'recipes',
            permissions: ownerSet,
            areaId: 10,
          ),
        ],
      );

      await pumpChat(tester, wide, chat: chat);

      await tester.tap(find.byKey(const ValueKey('chat_manage_areas')));
      await tester.pumpAndSettle();

      // Create a second area.
      await tester.tap(find.byKey(const ValueKey('chat_areas_create')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('name_dialog_field')),
        'Garden',
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('name_dialog_submit')));
      await tester.pumpAndSettle();

      expect(chat.areas.map((a) => a.name).toList(), ['Kitchen', 'Garden']);
      final gardenId = chat.areas.firstWhere((a) => a.name == 'Garden').id;

      // Move Garden above Kitchen.
      await tester.tap(find.byKey(ValueKey('chat_area_move_up_$gardenId')));
      await tester.pumpAndSettle();
      expect(chat.controller.areaItems.map((a) => a.name).toList(), [
        'Garden',
        'Kitchen',
      ]);

      // Rename Garden -> Outdoors.
      await tester.tap(find.byKey(ValueKey('chat_area_rename_$gardenId')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('name_dialog_field')),
        'Outdoors',
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('name_dialog_submit')));
      await tester.pumpAndSettle();
      expect(chat.controller.areaItems.map((a) => a.name).toList(), [
        'Outdoors',
        'Kitchen',
      ]);

      // Delete Kitchen: confirm plain-language reassurance copy and verify
      // #recipes moves back to the main list rather than being deleted.
      await tester.tap(find.byKey(const ValueKey('chat_area_delete_10')));
      await tester.pumpAndSettle();
      expect(
        find.text(ChatManageAreasSheet.deleteConfirmationCopy),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('delete_chat_area_confirm')));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('chat_area_header_10')), findsNothing);
      expect(find.byKey(const ValueKey('channel_tile_2')), findsOneWidget);
      expect(chat.channels.firstWhere((c) => c.id == 2).areaId, isNull);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'channel edit dialog assigns and clears an area for regular channels and hides it for general',
    (tester) async {
      final chat = FakeChat(
        isAdmin: true,
        areas: const [ChatChannelArea(id: 10, name: 'Kitchen', position: 0)],
        channels: [
          ChatChannel(
            id: 1,
            name: 'general',
            isDefault: true,
            permissions: ownerSet,
          ),
          ChatChannel(id: 2, name: 'recipes', permissions: ownerSet),
        ],
      );

      await pumpChat(tester, wide, location: '/chat/1', chat: chat);

      Future<void> openEditChannel() async {
        await tester.tap(find.byKey(const ValueKey('chat_channel_settings')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('chat_channel_edit')));
        await tester.pumpAndSettle();
      }

      // Editing #general does not offer an Area dropdown.
      await openEditChannel();
      expect(find.byKey(const ValueKey('channel_dialog_area')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('channel_dialog_cancel')));
      await tester.pumpAndSettle();

      // Switch to #recipes and move it into Kitchen.
      await tester.tap(find.byKey(const ValueKey('channel_tile_2')));
      await tester.pumpAndSettle();
      await openEditChannel();

      expect(find.byKey(const ValueKey('channel_dialog_area')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('channel_dialog_area')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Kitchen').last);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('channel_dialog_submit')));
      await tester.pumpAndSettle();

      expect(chat.channels.firstWhere((c) => c.id == 2).areaId, 10);

      // Move #recipes back to None (ungrouped).
      await openEditChannel();
      await tester.tap(find.byKey(const ValueKey('channel_dialog_area')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('None (ungrouped)').last);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('channel_dialog_submit')));
      await tester.pumpAndSettle();

      expect(chat.channels.firstWhere((c) => c.id == 2).areaId, isNull);
      expect(tester.takeException(), isNull);
    },
  );
}
