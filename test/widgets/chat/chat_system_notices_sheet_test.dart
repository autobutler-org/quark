import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/chat_controller.dart';
import 'package:quark/controllers/chat_system_notices_controller.dart';
import 'package:quark/models/chat_channel.dart';
import 'package:quark/models/chat_system_notice.dart';
import 'package:quark/pages/chat_page.dart';
import 'package:quark/router.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/widgets/chat/chat_system_notices_sheet.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../../support/fake_chat.dart';
import '../../support/fake_chat_alerts.dart';
import '../../support/fake_chat_emoji.dart';
import '../../support/tap_target_guidelines.dart' show setViewport;

void main() {
  testWidgets(
    'ChatSystemNoticesSheet formats load failures with Errors.message',
    (tester) async {
      final notices = ChatSystemNoticesController(
        listNotices: (_, {before, limit}) async =>
            throw const ApiException(500, 'notices'),
        fetchSettings: () async => const ChatSystemNoticeSettings(
          enabled: false,
          channelId: 1,
          channelName: 'general',
          categories: ChatNoticeCategoriesData(),
          canManage: false,
        ),
        updateSettings:
            ({
              required enabled,
              required channelId,
              required categories,
            }) async => throw UnimplementedError(),
        events: const Stream.empty(),
      )..setChannel(1, loadNow: false);
      addTearDown(notices.dispose);
      await notices.load();

      await tester.pumpWidget(
        MaterialApp(
          theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
          home: Scaffold(body: ChatSystemNoticesSheet(notices: notices)),
        ),
      );

      expect(
        find.text('Your Quark ran into a problem. Try again.'),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'a failed settings load never lets an admin save made-up defaults, and reopening loads the real ones',
    (tester) async {
      var online = false;
      final saves = <int>[];
      final notices = ChatSystemNoticesController(
        listNotices: (_, {before, limit}) async =>
            (notices: <ChatSystemNotice>[], nextBefore: null, encrypted: false),
        fetchSettings: () async => online
            ? const ChatSystemNoticeSettings(
                enabled: true,
                channelId: 2,
                channelName: 'ops',
                categories: ChatNoticeCategoriesData(sharing: false),
                canManage: true,
              )
            : throw Exception('offline'),
        updateSettings:
            ({
              required enabled,
              required channelId,
              required categories,
            }) async {
              saves.add(channelId);
              return ChatSystemNoticeSettings(
                enabled: enabled,
                channelId: channelId,
                channelName: 'ops',
                categories: categories,
                canManage: true,
              );
            },
        events: const Stream.empty(),
      )..setChannel(1, loadNow: false);
      addTearDown(notices.dispose);
      await notices.loadSettings();

      await tester.pumpWidget(
        MaterialApp(
          theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
          home: Scaffold(
            body: ChatSystemNoticesSheet(
              notices: notices,
              canManage: true,
              channels: const [
                ChatNoticeChannelOption(
                  id: '1',
                  name: 'general',
                  isDefault: true,
                ),
                ChatNoticeChannelOption(id: '2', name: 'ops'),
              ],
            ),
          ),
        ),
      );
      final save = find.byKey(const ValueKey('chat_notice_settings_save'));
      final open = find.byKey(const ValueKey('chat_system_notices_settings'));

      await tester.tap(open);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.textContaining('load the notice settings'), findsOneWidget);
      expect(tester.widget<FilledButton>(save).onPressed, isNull);

      await tester.ensureVisible(
        find.byKey(const ValueKey('chat_notice_settings_cancel')),
      );
      await tester.tap(
        find.byKey(const ValueKey('chat_notice_settings_cancel')),
      );
      await tester.pumpAndSettle();
      online = true;
      await tester.tap(open);
      await tester.pumpAndSettle();
      await tester.ensureVisible(save);
      await tester.tap(save);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(saves, [2]);
    },
  );

  testWidgets(
    'ChatPage renders labeled latest-notice banner, opens System notices sheet, configures admin settings, updates live on SSE, and survives 360x640 and 1280x800 without overflow',
    (tester) async {
      ChatController.clearSessionDrafts();
      AppSettings.instance.clearApps();
      addTearDown(() {
        ChatController.clearSessionDrafts();
        AppSettings.instance.clearApps();
      });

      final fake = FakeChat(
        isAdmin: true,
        channels: [
          const ChatChannel(
            id: 1,
            name: 'general',
            isDefault: true,
            permissions: memberSet,
          ),
          ChatChannel(
            id: 2,
            name: 'ops',
            isPrivate: true,
            permissions: ownerSet,
          ),
          ChatChannel(
            id: 3,
            name: 'whispers',
            isPrivate: true,
            anonymous: true,
            permissions: ownerSet,
          ),
        ],
      );
      fake.channelNotices[1] = [
        ChatSystemNotice(
          id: 7,
          channelId: 1,
          category: ChatSystemNoticeCategory.backup,
          summary: 'Snapshot backup completed (42 files copied).',
          createdAt: DateTime.utc(2026, 9, 25, 11, 45),
        ),
      ];

      final alerts = FakeChatAlerts();
      final emoji = FakeChatEmoji();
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
            ),
          ),
        ],
      );
      addTearDown(router.dispose);

      // First verify narrow 360x640 viewport renders banner & header with zero overflow.
      setViewport(tester, const Size(360, 640));
      await tester.pumpWidget(MaterialApp.router(routerConfig: router));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(
        find.byKey(const ValueKey('chat_system_notice_banner')),
        findsOneWidget,
      );
      expect(
        find.text(QuarkChatSystemNoticeList.unencryptedBadgeText),
        findsOneWidget,
      );

      // Switch to wide 1280x800 viewport: header shows badged System notices button.
      setViewport(tester, const Size(1280, 800));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(
        find.byKey(const ValueKey('chat_channel_notices_badge')),
        findsOneWidget,
      );

      // Tapping the banner opens the System notices sheet.
      await tester.tap(find.byKey(const ValueKey('chat_system_notice_banner')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('system_notice_row_7')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('chat_system_notices_settings')),
        findsOneWidget,
      );

      // Admin opens Notice settings, enables notices, picks #ops (anonymous #whispers is excluded),
      // turns off Sharing, and saves.
      await tester.tap(
        find.byKey(const ValueKey('chat_system_notices_settings')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('chat_notice_settings_enabled')),
      );
      await tester.pump();

      await tester.tap(
        find.byKey(const ValueKey('chat_notice_settings_channel')),
      );
      await tester.pumpAndSettle();
      expect(find.text('# whispers'), findsNothing);
      await tester.tap(find.text('# ops').last);
      await tester.pumpAndSettle();

      await tester.ensureVisible(
        find.byKey(const ValueKey('chat_notice_settings_category_sharing')),
      );
      await tester.tap(
        find.byKey(const ValueKey('chat_notice_settings_category_sharing')),
      );
      await tester.pump();

      await tester.ensureVisible(
        find.byKey(const ValueKey('chat_notice_settings_save')),
      );
      await tester.tap(find.byKey(const ValueKey('chat_notice_settings_save')));
      await tester.pumpAndSettle();

      expect(
        fake.calls,
        contains(
          'notice settings enabled=true channel=2 '
          'backup=true updates=true sharing=false calendar=true',
        ),
      );

      // Close System notices sheet, dismiss banner, then emit a live SSE notice.
      Navigator.of(tester.element(find.byType(ChatSystemNoticesSheet))).pop();
      await tester.pumpAndSettle();

      await tester.tap(
        find.byKey(const ValueKey('chat_system_notice_banner_dismiss')),
      );
      await tester.pump();
      expect(
        find.byKey(const ValueKey('chat_system_notice_banner')),
        findsNothing,
      );

      fake.events.add(
        const FileEvent(
          kind: 'chat_system_notice',
          path: '',
          data: {
            'channelId': 1,
            'noticeId': 12,
            'notice': {
              'id': 12,
              'channelId': 1,
              'category': 'updates',
              'summary': 'System update v1.0.0 is staged and ready to apply.',
              'encrypted': false,
              'createdAt': '2026-09-25T12:00:00Z',
            },
          },
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('chat_system_notice_banner')),
        findsOneWidget,
      );
      expect(
        find.text('System update v1.0.0 is staged and ready to apply.'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );
}
