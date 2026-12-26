import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/chat_controller.dart';
import 'package:quark/controllers/chat_resources_controller.dart';
import 'package:quark/models/chat_channel.dart';
import 'package:quark/models/chat_channel_resource.dart';
import 'package:quark/models/file_node.dart';
import 'package:quark/models/photo_album.dart';
import 'package:quark/pages/chat_page.dart';
import 'package:quark/router.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/widgets/chat/chat_channel_resources_sheet.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../../support/fake_chat.dart';
import '../../support/fake_chat_alerts.dart';
import '../../support/fake_chat_emoji.dart';
import '../../support/tap_target_guidelines.dart' show setViewport;

void main() {
  final now = DateTime.utc(2026, 9, 25, 10);

  FileNode fileNode(String name, String dirPath, {bool isDir = false}) =>
      FileNode(
        name: name,
        size: isDir ? 0 : 128,
        isDir: isDir,
        deviceName: 'Internal',
        devicePath: dirPath,
        deviceSerial: '',
        dirPath: dirPath,
      );

  testWidgets('formats load failures through Errors.message', (tester) async {
    final resources = ChatResourcesController(
      listResources: (_) async => throw const ApiException(500, 'resources'),
      addResource:
          (
            _, {
            required keyVersion,
            required ciphertext,
            required nonce,
            signature,
            signingPubKey,
          }) async => throw UnimplementedError(),
      removeResource: (_, _) async {},
      ensureKeys: (_) async => true,
      isUnlocked: () => true,
      keyChanges: ChangeNotifier(),
      events: const Stream.empty(),
    )..setChannel(7, loadNow: false);
    addTearDown(resources.dispose);
    await resources.load();

    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
        home: Scaffold(
          body: ChatChannelResourcesSheet(
            resources: resources,
            addedByName: (_, fallback) => fallback,
            onSelect: (_) {},
          ),
        ),
      ),
    );

    expect(
      find.text('Your Quark ran into a problem. Try again.'),
      findsOneWidget,
    );
  });

  testWidgets(
    'ChatAttachResourceSheet browses Files folders, picks docs/sheets, and switches to Photo albums',
    (tester) async {
      final picked = <ChatChannelResourcePayload>[];
      final filesByPath = <String, List<FileNode>>{
        '': [
          fileNode('Household', 'Household', isDir: true),
          fileNode('Rules.qdoc', 'Rules.qdoc'),
        ],
        'Household': [
          fileNode('Budget 2026.qsheet', 'Household/Budget 2026.qsheet'),
        ],
      };
      final albums = [
        PhotoAlbum(
          id: 9,
          name: 'Cabin Trip',
          createdAt: now,
          updatedAt: now,
          itemCount: 24,
        ),
      ];

      await tester.pumpWidget(
        MaterialApp(
          theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
          home: Scaffold(
            body: ChatAttachResourceSheet(
              listFiles: (path) async => filesByPath[path] ?? const [],
              listAlbums: () async => albums,
              onPicked: picked.add,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Navigate into Household folder and pick Budget 2026.qsheet.
      await tester.tap(
        find.byKey(const ValueKey('attach_resource_item_Household')),
      );
      await tester.pumpAndSettle();
      expect(find.text('Budget 2026.qsheet'), findsOneWidget);

      await tester.tap(
        find.byKey(
          const ValueKey('attach_resource_item_Household/Budget 2026.qsheet'),
        ),
      );
      expect(picked.single.kind, ChatChannelResourceKind.sheet);
      expect(picked.single.path, 'Household/Budget 2026.qsheet');
      expect(picked.single.label, 'Budget 2026');

      // Switch to Photo albums tab and pick Cabin Trip.
      await tester.tap(
        find.byKey(const ValueKey('attach_resource_tab_albums')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('attach_resource_album_9')));
      expect(picked.last.kind, ChatChannelResourceKind.album);
      expect(picked.last.albumId, 9);
      expect(picked.last.label, 'Cabin Trip');
    },
  );

  testWidgets(
    'ChatPage attaches resources, badges header, checks live access on open, hides manager controls for Member/Viewer, and removes non-destructively',
    (tester) async {
      ChatController.clearSessionDrafts();
      AppSettings.instance.clearApps();
      addTearDown(() {
        ChatController.clearSessionDrafts();
        AppSettings.instance.clearApps();
      });
      setViewport(tester, const Size(1280, 800));

      var privateDocAccessible = false;
      final fake = FakeChat(
        channels: [
          ChatChannel(
            id: 1,
            name: 'family',
            isDefault: true,
            isPrivate: false,
            permissions: ownerSet,
          ),
        ],
      );
      fake.onCheckResourceFile = (path, {serial}) async {
        if (path == 'users/ada/Private.qdoc' && !privateDocAccessible) {
          throw const FilesRequestException(statusCode: 403, message: 'denied');
        }
        return (
          isDir: false,
          fileType: path.endsWith('.qsheet') ? 'qsheet' : 'qdoc',
          name: path.split('/').last,
        );
      };

      final alerts = FakeChatAlerts();
      final emoji = FakeChatEmoji();
      String? openedRoute;

      final router = GoRouter(
        initialLocation: '/chat/1',
        routes: [
          GoRoute(
            path: '${AppRoutes.chat}/:channelId',
            builder: (_, state) => ChatPage(
              channelId: state.pathParameters['channelId'],
              controller: fake.controller,
              alerts: alerts.controller,
              emoji: emoji.controller,
              listFilesForResources: (_) async => [
                fileNode('Budget.qsheet', 'Household/Budget.qsheet'),
                fileNode('Private.qdoc', 'users/ada/Private.qdoc'),
              ],
              listAlbumsForResources: () async => const [],
            ),
          ),
          GoRoute(
            path: '${AppRoutes.sheets}/:path(.*)',
            builder: (_, state) {
              openedRoute = state.uri.toString();
              return Scaffold(
                body: Center(
                  child: Text('Opened sheet: ${state.pathParameters['path']}'),
                ),
              );
            },
          ),
        ],
      );
      addTearDown(router.dispose);

      await tester.pumpWidget(MaterialApp.router(routerConfig: router));
      await tester.pumpAndSettle();

      // Header starts with Channel resources button and no badge.
      expect(
        find.byKey(const ValueKey('chat_channel_resources')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('chat_channel_resources_badge')),
        findsNothing,
      );

      // Open Channel resources sheet, tap Attach resource, and attach both items.
      await tester.tap(find.byKey(const ValueKey('chat_channel_resources')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('channel_resources_empty')),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const ValueKey('channel_resources_attach')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(
          const ValueKey('attach_resource_item_Household/Budget.qsheet'),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('channel_resources_attach')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(
          const ValueKey('attach_resource_item_users/ada/Private.qdoc'),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('2 of 25 attached'), findsOneWidget);

      // Tap Private.qdoc without file access (403) -> marked unavailable + calm feedback, no navigation.
      final privateId = fake.controller.resources.resources.first.id;
      final budgetId = fake.controller.resources.resources.last.id;
      await tester.tap(find.byKey(ValueKey('channel_resource_row_$privateId')));
      await tester.pumpAndSettle();

      expect(
        find.byKey(ValueKey('channel_resource_unavailable_$privateId')),
        findsOneWidget,
      );
      expect(find.text(Errors.chatResourceUnavailable), findsOneWidget);
      expect(openedRoute, isNull);

      // Remove Private.qdoc non-destructively from the channel.
      await tester.tap(
        find.byKey(ValueKey('channel_resource_remove_$privateId')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(ValueKey('channel_resource_row_$privateId')),
        findsNothing,
      );

      // Close sheet and verify header badge reads 1.
      Navigator.of(
        tester.element(find.byType(ChatChannelResourcesSheet)),
      ).pop();
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('chat_channel_resources_badge')),
        findsOneWidget,
      );

      // Demote signed-in member to ordinary Member (without manage_channel):
      // sheet still opens and opens accessible resource, but attach & remove are hidden.
      fake.channels = [
        ChatChannel(
          id: 1,
          name: 'family',
          isDefault: true,
          isPrivate: false,
          permissions: memberSet,
        ),
      ];
      await fake.controller.refresh();
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('chat_channel_resources')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('channel_resources_attach')),
        findsNothing,
      );
      expect(
        find.byKey(ValueKey('channel_resource_remove_$budgetId')),
        findsNothing,
      );

      // Tap accessible Budget.qsheet -> closes sheet and navigates to /sheets/...
      await tester.tap(find.byKey(ValueKey('channel_resource_row_$budgetId')));
      await tester.pumpAndSettle();
      expect(openedRoute, contains('/sheets/Household/Budget.qsheet'));
    },
  );
}
