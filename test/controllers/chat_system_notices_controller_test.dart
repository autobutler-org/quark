import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/chat_system_notices_controller.dart';
import 'package:quark/models/chat_system_notice.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

void main() {
  final baseNow = DateTime.utc(2026, 12, 26, 14, 30);

  ChatSystemNotice makeNotice(
    int id, {
    int channelId = 1,
    ChatSystemNoticeCategory category = ChatSystemNoticeCategory.backup,
    String summary = 'Snapshot backup completed.',
    DateTime? createdAt,
  }) => ChatSystemNotice(
    id: id,
    channelId: channelId,
    category: category,
    summary: summary,
    createdAt: createdAt ?? baseNow,
  );

  test(
    'loads notices, pages older rows, updates live on chat_system_notice, and manages banner dismissal',
    () async {
      final events = StreamController<FileEvent>.broadcast();
      addTearDown(events.close);

      final allNotices = [
        makeNotice(10, summary: 'System update v0.9.4 is staged.'),
        makeNotice(8, summary: 'Snapshot backup completed.'),
        makeNotice(5, summary: 'A public share link was updated.'),
      ];

      final controller = ChatSystemNoticesController(
        listNotices: (channelId, {before, limit}) async {
          final filtered = [
            for (final n in allNotices)
              if (n.channelId == channelId && (before == null || n.id < before))
                n,
          ];
          final page = filtered.take(2).toList();
          return (
            notices: page,
            nextBefore: filtered.length > 2 ? page.last.id : null,
            encrypted: false,
          );
        },
        fetchSettings: () async => const ChatSystemNoticeSettings(
          enabled: true,
          channelId: 1,
          channelName: 'general',
          categories: ChatNoticeCategoriesData(),
          canManage: true,
        ),
        updateSettings:
            ({
              required enabled,
              required channelId,
              required categories,
            }) async => ChatSystemNoticeSettings(
              enabled: enabled,
              channelId: channelId,
              channelName: 'ops',
              categories: categories,
              canManage: true,
            ),
        events: events.stream,
        now: () => baseNow,
      );
      addTearDown(controller.dispose);

      controller.setChannel(1);
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);

      expect(controller.count, 2);
      expect(controller.hasMore, isTrue);
      expect(controller.bannerItem?.id, '10');
      expect(controller.bannerItem?.encrypted, isFalse);

      // Dismiss banner for notice 10.
      controller.dismissBanner();
      expect(controller.bannerItem, isNull);

      // Load older page brings in notice 5.
      await controller.loadOlder();
      expect(controller.notices.map((n) => n.id), [10, 8, 5]);
      expect(controller.hasMore, isFalse);

      // Other channel's SSE notice is ignored.
      events.add(
        const FileEvent(
          kind: 'chat_system_notice',
          path: '',
          data: {
            'channelId': 99,
            'noticeId': 20,
            'notice': {
              'id': 20,
              'channelId': 99,
              'category': 'calendar',
              'summary': 'Other channel notice',
              'encrypted': false,
              'createdAt': '2026-12-26T14:35:00Z',
            },
          },
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(controller.count, 3);

      // Active channel's SSE notice prepends live and re-surfaces bannerItem.
      events.add(
        const FileEvent(
          kind: 'chat_system_notice',
          path: '',
          data: {
            'channelId': 1,
            'noticeId': 15,
            'notice': {
              'id': 15,
              'channelId': 1,
              'category': 'calendar',
              'summary': 'The household calendar was updated.',
              'encrypted': false,
              'createdAt': '2026-12-26T14:36:00Z',
            },
          },
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(controller.notices.first.id, 15);
      expect(
        controller.bannerItem?.summary,
        'The household calendar was updated.',
      );
    },
  );

  test(
    'loads and saves household notice settings and captures refusals',
    () async {
      var shouldFailSave = false;
      final controller = ChatSystemNoticesController(
        listNotices: (_, {before, limit}) async => (
          notices: const <ChatSystemNotice>[],
          nextBefore: null,
          encrypted: false,
        ),
        fetchSettings: () async => const ChatSystemNoticeSettings(
          enabled: false,
          channelId: 1,
          channelName: 'general',
          categories: ChatNoticeCategoriesData(),
          canManage: true,
        ),
        updateSettings:
            ({
              required enabled,
              required channelId,
              required categories,
            }) async {
              if (shouldFailSave) {
                throw const ApiException(403, 'updateSettings');
              }
              return ChatSystemNoticeSettings(
                enabled: enabled,
                channelId: channelId,
                channelName: 'ops',
                categories: categories,
                canManage: true,
              );
            },
        events: const Stream.empty(),
      );
      addTearDown(controller.dispose);

      final initial = await controller.loadSettings();
      expect(initial?.enabled, isFalse);
      expect(initial?.channelId, 1);

      final saved = await controller.saveSettings(
        enabled: true,
        channelId: 2,
        categories: const ChatNoticeCategoriesData(sharing: false),
      );
      expect(saved?.enabled, isTrue);
      expect(saved?.channelId, 2);
      expect(saved?.categories.sharing, isFalse);
      expect(controller.settingsError, isNull);

      shouldFailSave = true;
      final failed = await controller.saveSettings(
        enabled: false,
        channelId: 2,
        categories: const ChatNoticeCategoriesData(),
      );
      expect(failed, isNull);
      expect(controller.settingsError, isA<ApiException>());
    },
  );
}
