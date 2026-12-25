import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/chat_controller.dart';
import 'package:quark/controllers/chat_pins_controller.dart';
import 'package:quark/models/chat_channel.dart';
import 'package:quark/models/chat_message.dart';
import 'package:quark/pages/chat_page.dart';
import 'package:quark/router.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/widgets/chat/chat_pinned_list_sheet.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../../support/fake_chat.dart';
import '../../support/fake_chat_alerts.dart';
import '../../support/fake_chat_emoji.dart';
import '../../support/tap_target_guidelines.dart' show setViewport;

void main() {
  final sentAt = DateTime.utc(2026, 9, 24, 9);
  final pinnedAt = DateTime.utc(2026, 9, 25, 10);

  ChatPinnedMessage entry(
    int id,
    String text, {
    int authorId = 3,
    int pinnedBy = 8,
  }) => ChatPinnedMessage(
    pinnedAt: pinnedAt,
    pinnedBy: pinnedBy,
    pinnedByName: 'carol',
    message: ChatMessage(
      id: id,
      channelId: 7,
      authorId: authorId,
      keyVersion: 1,
      ciphertext: Uint8List.fromList(utf8.encode(text)),
      createdAt: sentAt,
    ),
  );

  testWidgets('renders live pins, jumps on tap, and gates unpin on canPin', (
    tester,
  ) async {
    final emoji = FakeChatEmoji();
    final opened = <String>[];
    final unpinned = <String>[];

    final pins = ChatPinsController(
      fetchPins: (_) async =>
          (pins: [entry(12, 'Wi-Fi password for @bob: cedar-42')], maxPins: 25),
      pinMessage: (_, _) async => throw UnimplementedError(),
      unpinMessage: (_, _) async {},
      ensureKeys: (_) async => true,
      openMessage: (m) => m.ciphertext,
      isUnlocked: () => true,
      keyChanges: ChangeNotifier(),
      events: const Stream.empty(),
    )..setChannel(7, loadNow: false);
    addTearDown(pins.dispose);
    await pins.load();

    Widget buildSheet({required bool canPin}) => MaterialApp(
      theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
      home: Scaffold(
        body: ChatPinnedListSheet(
          pins: pins,
          emoji: emoji.controller,
          authorName: (id) => id == 3 ? 'Ada' : 'Member $id',
          pinnerName: (_, fallback) => fallback,
          shownLine: (line) => line.replaceAll('@bob', '@Bobby'),
          canPin: canPin,
          onOpen: (item) => opened.add(item.messageId),
          onUnpin: unpinned.add,
        ),
      ),
    );

    await tester.pumpWidget(buildSheet(canPin: false));
    expect(find.text('Wi-Fi password for @Bobby: cedar-42'), findsOneWidget);
    expect(find.text('Pinned by carol'), findsOneWidget);
    expect(find.byKey(const ValueKey('pinned_unpin_12')), findsNothing);

    await tester.pumpWidget(buildSheet(canPin: true));
    await tester.tap(find.byKey(const ValueKey('pinned_row_12')));
    await tester.tap(find.byKey(const ValueKey('pinned_unpin_12')));
    expect(opened, ['12']);
    expect(unpinned, ['12']);
  });

  testWidgets('formats load failures through Errors.message', (tester) async {
    final emoji = FakeChatEmoji();
    final pins = ChatPinsController(
      fetchPins: (_) async => throw const ApiException(500, 'pins'),
      pinMessage: (_, _) async => throw UnimplementedError(),
      unpinMessage: (_, _) async {},
      ensureKeys: (_) async => true,
      openMessage: (m) => m.ciphertext,
      isUnlocked: () => true,
      keyChanges: ChangeNotifier(),
      events: const Stream.empty(),
    )..setChannel(7, loadNow: false);
    addTearDown(pins.dispose);
    await pins.load();

    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
        home: Scaffold(
          body: ChatPinnedListSheet(
            pins: pins,
            emoji: emoji.controller,
            authorName: (id) => '$id',
            pinnerName: (_, fallback) => fallback,
            shownLine: (line) => line,
            onOpen: (_) {},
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
    'ChatPage pins from message menu, badges header, jumps from sheet, and hides pin actions for Viewer',
    (tester) async {
      ChatController.clearSessionDrafts();
      addTearDown(() {
        ChatController.clearSessionDrafts();
        AppSettings.instance.clearApps();
      });
      setViewport(tester, const Size(1280, 800));

      final msg = ChatTimelineMessage(
        message: ChatMessage(
          id: 42,
          channelId: 1,
          authorId: 8,
          keyVersion: 1,
          ciphertext: Uint8List.fromList(utf8.encode('Guest Wi-Fi: cedar-42')),
          createdAt: sentAt,
        ),
        state: ChatMessageState.ready,
        text: 'Guest Wi-Fi: cedar-42',
      );
      final fake = FakeChat()..entries[1] = [msg];
      final alerts = FakeChatAlerts();
      final emoji = FakeChatEmoji();
      final router = GoRouter(
        initialLocation: '/chat/1',
        routes: [
          GoRoute(
            path: '${AppRoutes.chat}/:channelId',
            builder: (_, state) => ChatPage(
              channelId: state.pathParameters['channelId'],
              branchId: state.uri.queryParameters[AppRoutes.chatBranchParam],
              controller: fake.controller,
              alerts: alerts.controller,
              emoji: emoji.controller,
            ),
          ),
        ],
      );
      addTearDown(router.dispose);

      await tester.pumpWidget(MaterialApp.router(routerConfig: router));
      await tester.pumpAndSettle();

      // Initially unpinned: no badge on the header's Pinned messages button.
      expect(find.byKey(const ValueKey('chat_channel_pins')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('chat_channel_pins_badge')),
        findsNothing,
      );

      // Pin message 42 from its message actions menu (long-press on default touch platform).
      await tester.longPress(find.byKey(const ValueKey('message_body_42')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('message_pin_42')));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('chat_channel_pins_badge')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('message_pinned_42')), findsOneWidget);

      // Open Pinned messages sheet and tap row to jump back to message 42.
      await tester.tap(find.byKey(const ValueKey('chat_channel_pins')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('pinned_row_42')), findsOneWidget);
      expect(find.byKey(const ValueKey('pinned_unpin_42')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('pinned_row_42')));
      await tester.pumpAndSettle();
      // Sheet closed and jumped to message 42 (clear highlight timer).
      expect(find.byKey(const ValueKey('pinned_row_42')), findsNothing);
      await tester.pump(QuarkMessageList.highlightDuration);

      // Demote to read-only Viewer: menu has no Pin/Unpin and sheet is read-only.
      fake.channels = [
        for (final c in fake.channels)
          c.id == 1
              ? ChatChannel(
                  id: c.id,
                  name: c.name,
                  topic: c.topic,
                  isDefault: c.isDefault,
                  isPrivate: c.isPrivate,
                  permissions: const {ChatPermission.readMessages},
                )
              : c,
      ];
      await fake.controller.refresh();
      await tester.pumpAndSettle();

      await tester.longPress(find.byKey(const ValueKey('message_body_42')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('message_pin_42')), findsNothing);
      // Dismiss the context menu before opening the sheet.
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('chat_channel_pins')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('pinned_row_42')), findsOneWidget);
      expect(find.byKey(const ValueKey('pinned_unpin_42')), findsNothing);
    },
  );
}
