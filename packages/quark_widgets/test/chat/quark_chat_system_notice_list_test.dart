import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// Local Quark system notices list (#3566, #5551): category labels, summaries,
/// explicit `System notice · Not end-to-end encrypted` badges, admin-only
/// **Notice settings** action, load-older pagination, and empty/loading/error
/// states across narrow and wide viewports.
void main() {
  const sampleNotices = [
    ChatSystemNoticeItem(
      id: '14',
      category: ChatSystemNoticeCategory.backup,
      summary: 'Snapshot backup completed (18 files copied).',
      formattedTime: '09:15',
    ),
    ChatSystemNoticeItem(
      id: '12',
      category: ChatSystemNoticeCategory.updates,
      summary: 'System update v0.9.4 is staged and ready to apply.',
      formattedTime: 'Yesterday',
    ),
  ];

  Future<void> pump(
    WidgetTester tester,
    Size size, {
    List<ChatSystemNoticeItem>? notices,
    bool canManage = false,
    bool hasMore = false,
    bool isLoading = false,
    String? error,
    Brightness brightness = Brightness.dark,
    List<String>? events,
  }) => pumpAt(
    tester,
    QuarkChatSystemNoticeList(
      notices: notices ?? sampleNotices,
      canManage: canManage,
      hasMore: hasMore,
      isLoading: isLoading,
      error: error,
      onOpenSettings: events == null ? null : () => events.add('settings'),
      onLoadOlder: events == null ? null : () => events.add('older'),
    ),
    size: size,
    brightness: brightness,
  );

  Finder key(String value) => find.byKey(ValueKey(value));

  testBothViewports(
    'renders distinct system notice cards with explicit unencrypted badges',
    (tester, size) async {
      await pump(tester, size);

      expect(key('system_notice_row_14'), findsOneWidget);
      expect(key('system_notice_row_12'), findsOneWidget);
      expect(key('system_notice_badge_14'), findsOneWidget);
      expect(key('system_notice_badge_12'), findsOneWidget);
      expect(
        find.text(QuarkChatSystemNoticeList.unencryptedBadgeText),
        findsNWidgets(2),
      );
      expect(
        find.text('Snapshot backup completed (18 files copied).'),
        findsOneWidget,
      );
      expect(find.text('Backups'), findsOneWidget);
      expect(find.text('Updates'), findsOneWidget);
      expect(key('chat_system_notices_settings'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testBothViewports(
    'exposes 48dp Notice settings and Load older actions when enabled',
    (tester, size) async {
      final events = <String>[];
      await pump(tester, size, canManage: true, hasMore: true, events: events);

      expect(key('chat_system_notices_settings'), findsOneWidget);
      expect(key('chat_system_notices_load_older'), findsOneWidget);
      await expectTapTargetGuidelines(tester);

      await tester.tap(key('chat_system_notices_settings'));
      await tester.ensureVisible(key('chat_system_notices_load_older'));
      await tester.tap(key('chat_system_notices_load_older'));

      expect(events, ['settings', 'older']);
      expect(tester.takeException(), isNull);
    },
  );

  testBothViewports(
    'renders empty state and survives long copy in both themes',
    (tester, size) async {
      await pump(tester, size, notices: const []);
      expect(key('chat_system_notices_empty'), findsOneWidget);
      expect(find.text(QuarkChatSystemNoticeList.emptyTitle), findsOneWidget);
      expect(tester.takeException(), isNull);

      final longNotices = [
        for (var i = 0; i < 8; i++)
          ChatSystemNoticeItem(
            id: '$i',
            category: ChatSystemNoticeCategory.values[i % 4],
            summary: 'Snapshot backup verification warning on drive ' * 5,
            formattedTime: 'Dec 26 · 10:4$i',
          ),
      ];
      for (final brightness in [Brightness.dark, Brightness.light]) {
        await pump(
          tester,
          size,
          notices: longNotices,
          canManage: true,
          brightness: brightness,
          events: <String>[],
        );
        expect(tester.takeException(), isNull);
      }
    },
  );

  testWidgets(
    'loading with no notices shows QuarkLoader, and error replaces list',
    (tester) async {
      await pump(tester, wideViewport, notices: const [], isLoading: true);
      expect(key('chat_system_notices_loading'), findsOneWidget);
      expect(key('chat_system_notices_empty'), findsNothing);

      await pump(tester, wideViewport, error: "Couldn't load system notices.");
      expect(key('chat_system_notices_error'), findsOneWidget);
      expect(key('system_notice_row_14'), findsNothing);
    },
  );
}
