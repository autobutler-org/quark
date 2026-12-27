import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/chat_alerts_controller.dart';
import 'package:quark/controllers/chat_unread_controller.dart';
import 'package:quark/models/chat_channel.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/widgets/layout/app_drawer.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../../support/fake_chat_alerts.dart';
import '../../support/secure_storage.dart';
import '../../support/tap_target_guidelines.dart' show setViewport;

/// #2424: the drawer's Chat row carries a dot while any channel holds an
/// unread message, read as the drawer opens and cleared live.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const dot = ValueKey('drawer_chat_unread');

  setUpAll(mockSecureStorage);

  Future<void> pumpDrawer(
    WidgetTester tester,
    Size size,
    ChatUnreadController unread, {
    ChatAlertsController? alerts,
  }) async {
    setViewport(tester, size);
    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
        home: Scaffold(
          body: AppDrawer(
            activeSection: QuarkDrawerSection.files,
            unread: unread,
            alerts: alerts,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  for (final (label, size) in [
    ('narrow', const Size(360, 640)),
    ('wide', const Size(1280, 800)),
  ]) {
    testWidgets('dots the Chat row while a channel is unread, and clears '
        'it when another session reads it ($label)', (tester) async {
      final events = StreamController<FileEvent>.broadcast();
      addTearDown(events.close);
      final unread = ChatUnreadController(
        listChannels: () async => const [
          ChatChannel(id: 1, name: 'general'),
          ChatChannel(id: 4, name: 'family', unreadCount: 2),
        ],
        currentUserId: () => 7,
        events: events.stream,
      );
      addTearDown(unread.dispose);

      await pumpDrawer(tester, size, unread);

      expect(find.byKey(dot), findsOneWidget);
      expect(tester.takeException(), isNull);

      events.add(
        const FileEvent(
          kind: 'chat_read_marker_changed',
          path: '',
          data: {'channelId': 4, 'lastReadMessageId': 9, 'unreadCount': 0},
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(dot), findsNothing);
    });
  }

  // #5641: a muted channel keeps its count in the list and lights no dot.
  testWidgets('a muted channel lights no dot, any other still does', (
    tester,
  ) async {
    final fake = FakeChatAlerts()
      ..channels = const [ChatChannel(id: 4, name: 'family', unreadCount: 2)]
      ..settings = {
        'mutedChatChannels': [4],
      };
    addTearDown(fake.dispose);
    await fake.controller.load();

    await pumpDrawer(
      tester,
      const Size(360, 640),
      fake.unread,
      alerts: fake.controller,
    );
    expect(fake.unread.countOf(4), 2);
    expect(find.byKey(dot), findsNothing);

    fake.settings = {
      'mentionsOnlyChatChannels': [4],
    };
    await fake.controller.load();
    await tester.pumpAndSettle();
    expect(find.byKey(dot), findsOneWidget);
  });

  testWidgets('shows no dot with everything read', (tester) async {
    final unread = ChatUnreadController(
      listChannels: () async => const [ChatChannel(id: 1, name: 'general')],
      currentUserId: () => 7,
      events: const Stream.empty(),
    );
    addTearDown(unread.dispose);

    await pumpDrawer(tester, const Size(360, 640), unread);

    expect(find.byKey(const ValueKey('drawer_chat')), findsOneWidget);
    expect(find.byKey(dot), findsNothing);
  });
}
