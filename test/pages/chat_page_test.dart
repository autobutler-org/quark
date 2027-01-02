import 'dart:async';
import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:image/image.dart' as img;
import 'package:quark/controllers/chat_admin_controller.dart';
import 'package:quark/controllers/chat_controller.dart';
import 'package:quark/controllers/chat_unread_controller.dart';
import 'package:quark/models/chat_alert_choices.dart';
import 'package:quark/models/chat_admin.dart';
import 'package:quark/models/chat_channel.dart';
import 'package:quark/models/chat_channel_keys.dart';
import 'package:quark/models/chat_message.dart';
import 'package:quark/models/chat_poll.dart';
import 'package:quark/pages/chat_page.dart';
import 'package:quark/pages/image_viewer_page.dart';
import 'package:quark/router.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/chat_crypto.dart';
import 'package:quark/services/chat_emoji_service.dart';
import 'package:quark/utils/chat_config.dart';
import 'package:quark/models/chat_keys.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/widgets/chat/chat_branch_pane.dart';
import 'package:quark/widgets/chat/show_chat_save_folder.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/close_file.dart';
import '../support/fake_chat.dart';
import '../support/fake_chat_alerts.dart';
import '../support/fake_chat_emoji.dart';
import '../support/fake_chat_nicknames.dart';
import '../support/fake_chat_rooms.dart';
import '../support/fake_search_index.dart';
import '../support/tap_target_guidelines.dart' show setViewport;

/// The chat page (#2421) composes the chat widgets over a [FakeChat], at a
/// phone's size and a desktop's.
void main() {
  const narrow = Size(360, 640);
  const wide = Size(1280, 800);

  Future<(GoRouter, FakeChat)> pumpChat(
    WidgetTester tester,
    Size size, {
    String location = '/chat/general',
    FakeChat? chat,
    FakeChatAlerts? alerts,
    FakeChatEmoji? emoji,
    ChatAdminController Function()? createAdminController,
    FakeChatRooms? rooms,
    bool settle = true,
  }) async {
    ChatController.clearSessionDrafts();
    addTearDown(() {
      ChatController.clearSessionDrafts();
      AppSettings.instance.clearApps();
    });
    setViewport(tester, size);
    final fake = chat ?? FakeChat();
    // The app's two chat routes, sharing one page as lib/router.dart's do.
    Page<void> page(BuildContext context, GoRouterState state) =>
        MaterialPage<void>(
          key: ChatPage.pageKey,
          child: ChatPage(
            channelId: state.pathParameters['channelId'],
            branchId: state.uri.queryParameters[AppRoutes.chatBranchParam],
            controller: fake.controller,
            alerts: alerts?.controller,
            emoji: emoji?.controller,
            createAdminController: createAdminController,
            rooms: rooms,
          ),
        );
    final r = GoRouter(
      initialLocation: location,
      routes: [
        GoRoute(path: AppRoutes.chat, pageBuilder: page),
        GoRoute(path: '${AppRoutes.chat}/:channelId', pageBuilder: page),
        GoRoute(
          path: '${AppRoutes.sheets}/:path(.*)',
          builder: (_, state) => Scaffold(
            body: Text('sheet editor ${state.pathParameters['path']}'),
          ),
        ),
      ],
    );
    addTearDown(r.dispose);
    await tester.pumpWidget(MaterialApp.router(routerConfig: r));
    if (settle) {
      await tester.pumpAndSettle();
    } else {
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
    }
    return (r, fake);
  }

  String at(GoRouter r) => r.state.uri.toString();

  const field = ValueKey('message_composer_field');

  String fieldText(WidgetTester tester) =>
      tester.widget<TextField>(find.byKey(field)).controller!.text;

  Future<void> openChannel(
    WidgetTester tester,
    FakeChat chat,
    String id,
  ) async {
    // A narrow window shows one channel at a time: back to the list first.
    if (find.byKey(ValueKey('channel_tile_$id')).evaluate().isEmpty) {
      await tester.tap(find.byKey(const ValueKey('chat_layout_back')));
      await tester.pumpAndSettle();
    }
    await tester.tap(find.byKey(ValueKey('channel_tile_$id')));
    await tester.pumpAndSettle();
  }

  for (final (label, size) in [('narrow', narrow), ('wide', wide)]) {
    // #2788: the body pins the composer to the bottom edge, so the page has
    // to keep it off the home indicator and the rounded display corners.
    testWidgets('the composer clears the bottom screen edge ($label)', (
      tester,
    ) async {
      const home = FakeViewPadding(bottom: 34);
      tester.view.viewPadding = home;
      tester.view.padding = home;
      await pumpChat(tester, size);

      final composer = find.byType(QuarkMessageComposer);
      final gutter = QuarkTokens.of(tester.element(composer)).spacingSm;
      final rect = tester.getRect(composer);
      expect(rect.bottom, size.height - 34);
      expect(rect.left, greaterThanOrEqualTo(gutter));
      expect(rect.right, lessThanOrEqualTo(size.width - gutter));
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('opens general and moves the URL to its id', (tester) async {
    final (r, _) = await pumpChat(tester, wide);

    expect(at(r), '/chat/1');
    expect(find.text('# general'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('message_composer_field')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  // #2424: an unread channel is bold with its count; the one on screen,
  // sitting at its newest message, is marked read and loses its count.
  testWidgets('marks the open channel read and counts the rest', (
    tester,
  ) async {
    final chat = FakeChat(
      channels: [
        const ChatChannel(
          id: 1,
          name: 'general',
          isDefault: true,
          permissions: memberSet,
          unreadCount: 2,
        ),
        ChatChannel(
          id: 2,
          name: 'random',
          permissions: ownerSet,
          unreadCount: 5,
        ),
      ],
    );
    chat.entries[1] = [
      for (final id in [11, 12])
        ChatTimelineMessage(
          message: ChatMessage(
            id: id,
            channelId: 1,
            authorId: 8,
            keyVersion: 1,
            ciphertext: null,
            createdAt: DateTime.utc(2026, 9, 25, 10, id),
          ),
          state: ChatMessageState.ready,
          text: 'message $id',
        ),
    ];
    await pumpChat(tester, wide, chat: chat);
    expect(chat.marked, ['1 12']);
    expect(find.byKey(const ValueKey('channel_unread_1')), findsNothing);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('channel_unread_2')),
        matching: find.text('5'),
      ),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  // #4425: switching to an unread channel whose timeline loads asynchronously
  // marks it read and keeps its badge cleared after leaving the channel.
  testWidgets('clears an unread channel after opening it and switching away', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    try {
      final chat = FakeChat(
        channels: [
          const ChatChannel(
            id: 1,
            name: 'general',
            isDefault: true,
            permissions: memberSet,
          ),
          ChatChannel(
            id: 2,
            name: 'random',
            permissions: ownerSet,
            unreadCount: 3,
            lastReadMessageId: 20,
          ),
        ],
      );
      final randomEntry = ChatTimelineMessage(
        message: ChatMessage(
          id: 25,
          channelId: 2,
          authorId: 8,
          keyVersion: 1,
          ciphertext: null,
          createdAt: DateTime.utc(2026, 9, 25, 10, 25),
        ),
        state: ChatMessageState.ready,
        text: 'unread message 25',
      );
      await pumpChat(tester, wide, chat: chat);

      expect(
        find.descendant(
          of: find.byKey(const ValueKey('channel_unread_2')),
          matching: find.text('3'),
        ),
        findsOneWidget,
      );

      await openChannel(tester, chat, '2');
      chat.opened[2]!.isLoading = true;
      chat.opened[2]!.setEntries(const []);
      await tester.pump();
      expect(find.byType(QuarkLoader), findsOneWidget);

      chat.opened[2]!.isLoading = false;
      chat.opened[2]!.setEntries([randomEntry]);
      await tester.pumpAndSettle();

      expect(chat.marked, ['2 25']);

      await openChannel(tester, chat, '1');
      expect(find.byKey(const ValueKey('channel_tile_2')), findsOneWidget);
      expect(find.byKey(const ValueKey('channel_unread_2')), findsNothing);
      expect(tester.takeException(), isNull);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  // #2499: the pane says the channel can't be opened.
  testWidgets('a link to a missing channel says so', (tester) async {
    final (r, _) = await pumpChat(tester, wide, location: '/chat/999');

    expect(at(r), '/chat/999');
    expect(find.text(Errors.chatChannelNotFound), findsOneWidget);
    expect(
      find.byKey(const ValueKey('message_composer_disabled')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  // #2503: the composer refuses what the Quark would refuse once
  // encrypted.
  testWidgets('a message past the length limit does not send', (tester) async {
    final (_, fake) = await pumpChat(tester, wide);

    await tester.enterText(
      find.byKey(const ValueKey('message_composer_field')),
      'x' * (ChatConfig.maxMessageLength + 1),
    );
    await tester.pump();
    expect(
      find.byKey(const ValueKey('message_composer_too_long')),
      findsOneWidget,
    );
    expect(
      tester
          .widget<IconButton>(
            find.byKey(const ValueKey('message_composer_send')),
          )
          .onPressed,
      isNull,
    );
    expect(fake.opened[1]!.sent, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a sent message shows at once', (tester) async {
    final (_, fake) = await pumpChat(tester, wide);

    await tester.enterText(
      find.byKey(const ValueKey('message_composer_field')),
      'hello',
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('message_composer_send')));
    await tester.pumpAndSettle();

    expect(fake.opened[1]!.sent, ['hello']);
    expect(tester.takeException(), isNull);
  });

  // #3254: each channel keeps its own draft in the composer field.
  testWidgets('composer shows each channel draft and clears on send', (
    tester,
  ) async {
    final (_, chat) = await pumpChat(tester, wide);

    await tester.enterText(find.byKey(field), 'from general');
    await tester.pump();
    await openChannel(tester, chat, '2');
    expect(fieldText(tester), isEmpty);

    await openChannel(tester, chat, '1');
    expect(fieldText(tester), 'from general');
    await tester.tap(find.byKey(const ValueKey('message_composer_send')));
    await tester.pumpAndSettle();
    expect(fieldText(tester), isEmpty);
    expect(chat.opened[1]!.sent, ['from general']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a draft survives leaving chat and coming back', (tester) async {
    ChatController.clearSessionDrafts();
    addTearDown(ChatController.clearSessionDrafts);
    setViewport(tester, wide);

    Future<void> show(FakeChat fake) async {
      final router = GoRouter(
        initialLocation: '/chat/general',
        routes: [
          GoRoute(
            path: '${AppRoutes.chat}/:channelId',
            builder: (context, state) => ChatPage(
              channelId: state.pathParameters['channelId']!,
              controller: fake.controller,
            ),
          ),
        ],
      );
      addTearDown(router.dispose);
      await tester.pumpWidget(MaterialApp.router(routerConfig: router));
      await tester.pumpAndSettle();
    }

    await show(FakeChat());
    await tester.enterText(find.byKey(field), 'still here');
    await tester.pump();

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();

    await show(FakeChat());
    expect(fieldText(tester), 'still here');
    expect(tester.takeException(), isNull);
  });

  // #3253: a failed send offers retry and an in-flight send shows sending.
  testWidgets('a failed send retries and a pending one shows sending', (
    tester,
  ) async {
    final (_, fake) = await pumpChat(tester, wide);
    fake.opened[1]!.onSend = (_) async =>
        throw const MessageException('offline');

    await tester.enterText(find.byKey(field), 'one');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('message_composer_send')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('chat_outbox_retry_pending_0')),
      findsOneWidget,
    );

    final before = fake.opened[1]!.sent.length;
    fake.opened[1]!.onSend = null;
    await tester.tap(find.byKey(const ValueKey('chat_outbox_retry_pending_0')));
    await tester.pumpAndSettle();
    expect(fake.opened[1]!.sent.skip(before), ['one']);
    expect(
      find.byKey(const ValueKey('chat_outbox_retry_pending_0')),
      findsNothing,
    );

    final gate = Completer<void>();
    fake.opened[1]!.onSend = (_) => gate.future;
    await tester.enterText(find.byKey(field), 'two');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('message_composer_send')));
    await tester.pump();
    expect(
      find.byKey(const ValueKey('chat_outbox_sending_pending_1')),
      findsOneWidget,
    );

    gate.complete();
    await tester.pump();
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('chat_outbox_sending_pending_1')),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('locked chat asks for session re-authentication once (#6119)', (
    tester,
  ) async {
    final (_, fake) = await pumpChat(
      tester,
      wide,
      chat: FakeChat(unlocked: false),
    );

    expect(find.byKey(const ValueKey('session_reauth_prompt')), findsOneWidget);
    expect(find.byKey(const ValueKey('vault_password_field')), findsOneWidget);
    expect(find.byKey(const ValueKey('message_composer_field')), findsNothing);

    await tester.enterText(
      find.byKey(const ValueKey('vault_password_field')),
      'wrong',
    );
    await tester.tap(find.byKey(const ValueKey('vault_password_submit')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('vault_password_field')), findsOneWidget);
    expect(
      find.textContaining("Couldn't unlock your messages"),
      findsOneWidget,
    );

    await tester.enterText(
      find.byKey(const ValueKey('vault_password_field')),
      'right',
    );
    await tester.tap(find.byKey(const ValueKey('vault_password_submit')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('message_composer_field')),
      findsOneWidget,
    );
    expect(fake.opened[1]!.opens, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a viewer reads without a composer or delete', (tester) async {
    final fake = FakeChat(
      channels: const [
        ChatChannel(
          id: 1,
          name: 'general',
          isDefault: true,
          permissions: {ChatPermission.readMessages},
        ),
      ],
    );
    await pumpChat(tester, wide, chat: fake);

    expect(find.text(QuarkMessageComposer.noSendReason), findsOneWidget);
    expect(find.byKey(const ValueKey('message_composer_field')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a delegated manager sees the not-a-member pane', (tester) async {
    final fake = FakeChat(
      channels: const [
        ChatChannel(
          id: 1,
          name: 'general',
          isDefault: true,
          permissions: memberSet,
        ),
        ChatChannel(
          id: 3,
          name: 'ops',
          permissions: {ChatPermission.manageMembers},
        ),
      ],
    )..waiting.add(3);
    await pumpChat(tester, wide, chat: fake, location: '/chat/3');

    expect(
      find.byKey(const ValueKey('message_list_not_member')),
      findsOneWidget,
    );
    expect(find.text(QuarkMessageComposer.waitingForKeyReason), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the author deletes their message after confirming', (
    tester,
  ) async {
    final fake = FakeChat();
    fake.entries[1] = [
      ChatTimelineMessage(
        message: ChatMessage(
          id: 12,
          channelId: 1,
          authorId: 7,
          keyVersion: 1,
          ciphertext: null,
          createdAt: DateTime.utc(2026, 9, 25, 10),
        ),
        state: ChatMessageState.ready,
        text: 'mine',
      ),
    ];
    await pumpChat(tester, wide, chat: fake);

    // A phone has no three-dot button: a long press opens the actions.
    await tester.longPress(find.byKey(const ValueKey('message_body_12')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('message_delete_12')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('delete_message_confirm')));
    await tester.pumpAndSettle();

    expect(fake.opened[1]!.deleted, [12]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a member copies a message from its menu', (tester) async {
    final copied = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied.add((call.arguments as Map)['text'] as String);
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    final fake = FakeChat();
    fake.entries[1] = [
      ChatTimelineMessage(
        message: ChatMessage(
          id: 12,
          channelId: 1,
          authorId: 8,
          keyVersion: 1,
          ciphertext: null,
          createdAt: DateTime.utc(2026, 9, 25, 10),
        ),
        state: ChatMessageState.ready,
        text: 'the door code is 4471',
      ),
    ];
    await pumpChat(tester, wide, chat: fake);

    await tester.longPress(find.byKey(const ValueKey('message_body_12')));
    await tester.pumpAndSettle();
    // Someone else's message: a member may copy and react, not delete.
    expect(find.byKey(const ValueKey('message_delete_12')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('message_copy_12')));
    await tester.pumpAndSettle();

    expect(copied, ['the door code is 4471']);
    expect(find.text('Copied to clipboard'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('typing is said while writing and shown for others (#2426)', (
    tester,
  ) async {
    final (_, fake) = await pumpChat(tester, wide);
    final messages = fake.opened[1]!;

    await tester.enterText(
      find.byKey(const ValueKey('message_composer_field')),
      'on my',
    );
    await tester.pump();
    expect(messages.typed, greaterThan(0));
    expect(find.byKey(const ValueKey('typing_indicator')), findsNothing);

    messages
      ..fakeTyping = {7}
      ..setEntries(const []);
    await tester.pump();
    expect(find.text('ada is typing'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a member replies quoting a message (#2426)', (tester) async {
    final fake = FakeChat();
    fake.entries[1] = [
      ChatTimelineMessage(
        message: ChatMessage(
          id: 12,
          channelId: 1,
          authorId: 8,
          keyVersion: 1,
          ciphertext: null,
          createdAt: DateTime.utc(2026, 9, 25, 10),
        ),
        state: ChatMessageState.ready,
        text: 'dentist at 10?',
      ),
    ];
    await pumpChat(tester, wide, chat: fake);
    Finder key(String value) => find.byKey(ValueKey(value));

    await tester.longPress(key('message_body_12'));
    await tester.pumpAndSettle();
    await tester.tap(key('message_reply_12'));
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: key('composer_context'),
        matching: find.text('dentist at 10?'),
      ),
      findsOneWidget,
    );
    expect(key('message_composer_attach'), findsNothing);

    await tester.enterText(key('message_composer_field'), 'yes, 10am');
    await tester.pump();
    await tester.tap(key('message_composer_send'));
    await tester.pumpAndSettle();

    expect(fake.opened[1]!.sent, ['yes, 10am']);
    expect(fake.opened[1]!.sentReplyTo, [12]);
    expect(key('composer_context'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a member forwards a message to a channel (#4638)', (
    tester,
  ) async {
    final fake = FakeChat();
    fake.entries[1] = [
      ChatTimelineMessage(
        message: ChatMessage(
          id: 12,
          channelId: 1,
          authorId: 8,
          keyVersion: 1,
          ciphertext: null,
          createdAt: DateTime.utc(2026, 9, 25, 10),
        ),
        state: ChatMessageState.ready,
        text: 'trail closes at dusk',
      ),
    ];
    await pumpChat(tester, wide, chat: fake);
    Finder key(String value) => find.byKey(ValueKey(value));

    await tester.longPress(key('message_body_12'));
    await tester.pumpAndSettle();
    await tester.tap(key('message_forward_12'));
    await tester.pumpAndSettle();
    expect(find.byType(QuarkForwardDialog), findsOneWidget);
    expect(key('forward_destination_1'), findsOneWidget);

    await tester.tap(key('forward_destination_2'));
    await tester.pumpAndSettle();

    expect(fake.opened[2]!.forwarded, ['trail closes at dusk']);
    expect(find.byType(QuarkForwardDialog), findsNothing);
    expect(find.text('Forwarded to #random'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the author edits a message in the composer (#2426)', (
    tester,
  ) async {
    final fake = FakeChat();
    ChatTimelineMessage mine(int id, String text, {DateTime? editedAt}) =>
        ChatTimelineMessage(
          message: ChatMessage(
            id: id,
            channelId: 1,
            authorId: 7,
            keyVersion: 1,
            ciphertext: null,
            createdAt: DateTime.utc(2026, 9, 25, 10),
            editedAt: editedAt,
          ),
          state: ChatMessageState.ready,
          text: text,
        );
    fake.entries[1] = [mine(12, 'Dinner at 7')];
    await pumpChat(tester, wide, chat: fake);
    Finder key(String value) => find.byKey(ValueKey(value));
    String field() => tester
        .widget<TextField>(key('message_composer_field'))
        .controller!
        .text;
    await tester.enterText(key('message_composer_field'), 'a draft');
    await tester.pump();

    await tester.longPress(key('message_body_12'));
    await tester.pumpAndSettle();
    await tester.tap(key('message_edit_12'));
    await tester.pumpAndSettle();
    expect(key('composer_context'), findsOneWidget);
    expect(field(), 'Dinner at 7');

    // Stopping puts the draft back; the message is untouched.
    await tester.tap(key('composer_context_cancel'));
    await tester.pumpAndSettle();
    expect(key('composer_context'), findsNothing);
    expect(field(), 'a draft');

    await tester.longPress(key('message_body_12'));
    await tester.pumpAndSettle();
    await tester.tap(key('message_edit_12'));
    await tester.pumpAndSettle();
    await tester.enterText(key('message_composer_field'), 'Dinner at 6');
    await tester.tap(key('message_composer_send'));
    await tester.pumpAndSettle();

    expect(fake.opened[1]!.edited, ['12 Dinner at 6']);
    expect(fake.opened[1]!.sent, isEmpty);
    expect(key('composer_context'), findsNothing);
    expect(field(), 'a draft');

    fake.opened[1]!.setEntries([
      mine(12, 'Dinner at 6', editedAt: DateTime.utc(2026, 9, 25, 11)),
    ]);
    await tester.pumpAndSettle();
    expect(key('message_edited_12'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a member reacts and sees reactions grouped', (tester) async {
    ChatReaction reaction(int id, int userId) => ChatReaction(
      id: id,
      messageId: 12,
      userId: userId,
      keyVersion: 1,
      ciphertext: Uint8List(0),
      createdAt: DateTime.utc(2026, 9, 25, 10),
    );
    final fake = FakeChat();
    fake.entries[1] = [
      ChatTimelineMessage(
        message: ChatMessage(
          id: 12,
          channelId: 1,
          authorId: 8,
          keyVersion: 1,
          ciphertext: null,
          createdAt: DateTime.utc(2026, 9, 25, 10),
        ),
        state: ChatMessageState.ready,
        text: 'lunch?',
        reactions: [
          ChatOpenReaction(reaction: reaction(20, 7), emoji: '👍'),
          ChatOpenReaction(reaction: reaction(21, 8), emoji: '👍'),
          ChatOpenReaction(reaction: reaction(22, 8)),
        ],
      ),
    ];
    await pumpChat(tester, wide, chat: fake);

    expect(find.text('👍 2'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('message_reaction_12_👍')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('message_react_12')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('message_react_12_🎉')));
    await tester.pumpAndSettle();

    expect(fake.opened[1]!.reacted, ['12 👍', '12 🎉']);
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  testWidgets(
    'a reply to a deleted edited message shows the deleted placeholder '
    'without crashing (#3483)',
    (tester) async {
      final fake = FakeChat();
      final editedAt = DateTime.utc(2026, 9, 25, 10, 5);
      final deletedAt = DateTime.utc(2026, 9, 25, 10, 6);
      fake.entries[1] = [
        ChatTimelineMessage(
          message: ChatMessage(
            id: 11,
            channelId: 1,
            authorId: 8,
            keyVersion: 1,
            ciphertext: null,
            createdAt: DateTime.utc(2026, 9, 25, 10),
            editedAt: editedAt,
            deletedAt: deletedAt,
          ),
          state: ChatMessageState.deleted,
        ),
        ChatTimelineMessage(
          message: ChatMessage(
            id: 12,
            channelId: 1,
            authorId: 7,
            keyVersion: 1,
            ciphertext: null,
            createdAt: DateTime.utc(2026, 9, 25, 10, 7),
          ),
          state: ChatMessageState.ready,
          text: 'still here',
          replyTo: 11,
        ),
      ];
      await pumpChat(tester, wide, chat: fake);

      expect(find.text('This message was deleted'), findsOneWidget);
      expect(find.text('still here'), findsOneWidget);
      expect(find.text('Original message unavailable'), findsOneWidget);
      await tester.tap(find.text('Original message unavailable'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('a member picks any emoji from the full picker (#3452, #3483)', (
    tester,
  ) async {
    final fake = FakeChat();
    fake.entries[1] = [
      ChatTimelineMessage(
        message: ChatMessage(
          id: 12,
          channelId: 1,
          authorId: 8,
          keyVersion: 1,
          ciphertext: null,
          createdAt: DateTime.utc(2026, 9, 25, 10),
        ),
        state: ChatMessageState.ready,
        text: 'celebrate?',
      ),
    ];
    await pumpChat(tester, wide, chat: fake);

    await tester.tap(find.byKey(const ValueKey('message_react_12')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('message_react_12_more')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('message_emoji_search_12')),
      'avocado',
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('message_react_12_🥑')));
    await tester.pumpAndSettle();

    expect(fake.opened[1]!.reacted, ['12 🥑']);
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  testWidgets('an address in a message is a link', (tester) async {
    final fake = FakeChat();
    fake.entries[1] = [
      ChatTimelineMessage(
        message: ChatMessage(
          id: 12,
          channelId: 1,
          authorId: 8,
          keyVersion: 1,
          ciphertext: null,
          createdAt: DateTime.utc(2026, 9, 25, 10),
        ),
        state: ChatMessageState.ready,
        text: 'see https://example.com/a',
      ),
    ];
    await pumpChat(tester, wide, chat: fake);

    // Opening it is url_launcher's, so this stops at the page handing the
    // list an opener and the list drawing the link.
    expect(
      tester.widget<QuarkMessageList>(find.byType(QuarkMessageList)).onOpenLink,
      isNotNull,
    );
    expect(find.textRange.ofSubstring('https://example.com/a'), findsOneWidget);
    final body = tester.widget<Text>(
      find.descendant(
        of: find.byKey(const ValueKey('message_body_12')),
        matching: find.byType(Text),
      ),
    );
    expect(body.textSpan, isNotNull);
    expect(tester.takeException(), isNull);
  });

  // #2623: @ suggests the members, and a message naming you stands out.
  testWidgets('a mention is suggested, sent and highlighted', (tester) async {
    final fake = FakeChat(
      members: [
        ChatMember(userId: 7, name: 'ada', permissions: ownerSet),
        const ChatMember(userId: 8, name: 'bob', permissions: memberSet),
      ],
    );
    fake.entries[1] = [
      for (final (id, text) in [(11, 'morning all'), (12, 'ping @ada')])
        ChatTimelineMessage(
          message: ChatMessage(
            id: id,
            channelId: 1,
            authorId: 8,
            keyVersion: 1,
            ciphertext: null,
            createdAt: DateTime.utc(2026, 9, 25, 10, id),
          ),
          state: ChatMessageState.ready,
          text: text,
        ),
    ];
    await pumpChat(tester, wide, chat: fake);

    expect(find.byKey(const ValueKey('message_mention_12')), findsOneWidget);
    expect(find.byKey(const ValueKey('message_mention_11')), findsNothing);

    await tester.enterText(
      find.byKey(const ValueKey('message_composer_field')),
      'thanks @b',
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('mention_suggestion_bob')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('message_composer_send')));
    await tester.pumpAndSettle();

    expect(fake.opened[1]!.sent, ['thanks @bob']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('waiting for a key closes the composer', (tester) async {
    final fake = FakeChat()..waiting.add(1);
    await pumpChat(tester, wide, chat: fake);

    expect(
      find.byKey(const ValueKey('message_composer_disabled')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  // #2495: waiting says what's going on and what to do, and checks again.
  testWidgets('waiting for a key explains the next step', (tester) async {
    final fake = FakeChat()..waiting.add(1);
    await pumpChat(tester, wide, chat: fake);
    fake.calls.clear();

    expect(
      find.text(
        QuarkEncryptionNotice.titleOf(ChatEncryptionStatus.waitingForKey),
      ),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('encryption_notice_regenerate')),
      findsNothing,
    );
    await tester.tap(
      find.byKey(const ValueKey('encryption_notice_check_again')),
    );
    await tester.pumpAndSettle();
    expect(fake.calls, ['ensure keys 1']);

    await tester.tap(
      find.byKey(const ValueKey('encryption_notice_learn_more')),
    );
    await tester.pumpAndSettle();
    expect(find.byType(QuarkEncryptionHelpDialog), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  // #3455: an admin stuck waiting can mint a new key. The notice says
  // what that leaves unreadable, and nothing happens until they confirm.
  testWidgets('an admin can regenerate a stuck channel key', (tester) async {
    final fake = FakeChat(isAdmin: true)..waiting.add(1);
    await pumpChat(tester, wide, chat: fake);
    fake.calls.clear();

    await tester.tap(
      find.byKey(const ValueKey('encryption_notice_regenerate')),
    );
    await tester.pumpAndSettle();
    expect(find.byType(ConfirmDeleteDialog), findsOneWidget);
    expect(
      find.textContaining(QuarkEncryptionNotice.regenerateHint),
      findsOneWidget,
    );
    expect(fake.calls, isEmpty);

    await tester.tap(find.byKey(const ValueKey('regenerate_keys_cancel')));
    await tester.pumpAndSettle();
    expect(fake.calls, isEmpty);

    await tester.tap(
      find.byKey(const ValueKey('encryption_notice_regenerate')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('regenerate_keys_confirm')));
    await tester.pumpAndSettle();
    expect(fake.calls, ['regenerate keys 1']);
    expect(
      find.byKey(const ValueKey('encryption_notice_regenerate')),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
  });

  // #2496: an encryption line's "(?)" opens the explainer.
  testWidgets('an encryption line explains itself', (tester) async {
    final fake = FakeChat();
    fake.entries[1] = [
      ChatTimelineSystem(
        event: ChatChannelEvent(
          id: 5,
          channelId: 1,
          kind: ChatChannelEvent.keyCreated,
          actorId: 7,
          payload: '{"version":1}',
          createdAt: DateTime.utc(2026, 9, 25, 10),
        ),
        isVerified: true,
      ),
    ];
    await pumpChat(tester, wide, chat: fake);

    expect(find.byType(QuarkEncryptionNotice), findsNothing);
    await tester.tap(find.byKey(const ValueKey('message_help_event_5')));
    await tester.pumpAndSettle();
    expect(find.byType(QuarkEncryptionHelpDialog), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('quark_help_close')));
    await tester.pumpAndSettle();
    expect(find.byType(QuarkEncryptionHelpDialog), findsNothing);
    expect(tester.takeException(), isNull);
  });

  Future<void> tapKey(WidgetTester tester, String key) async {
    // A phone's create actions are in the + button's sheet over the channel
    // list (#4232): back to the list, then open the sheet.
    for (final step in ['chat_layout_back', 'chat_create_fab']) {
      if (find.byKey(ValueKey(key)).evaluate().isNotEmpty) break;
      if (find.byKey(ValueKey(step)).evaluate().isEmpty) continue;
      await tester.tap(find.byKey(ValueKey(step)));
      await tester.pumpAndSettle();
    }
    await tester.tap(find.byKey(ValueKey(key)));
    await tester.pumpAndSettle();
  }

  testWidgets('creates a channel and goes to it', (tester) async {
    final (r, fake) = await pumpChat(tester, wide);

    await tapKey(tester, 'chat_new_channel');
    await tester.enterText(
      find.byKey(const ValueKey('channel_dialog_name')),
      'design',
    );
    await tester.enterText(
      find.byKey(const ValueKey('channel_dialog_topic')),
      'Mockups',
    );
    await tester.pump();
    await tapKey(tester, 'channel_dialog_submit');

    expect(fake.calls, ['create design "Mockups"', 'ensure keys 12']);
    expect(find.byType(QuarkChannelDialog), findsNothing);
    expect(at(r), '/chat/12');
    expect(find.text('# design'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  // #2501: the dialog asks who can see the channel, private by default.
  testWidgets('creates a channel for everyone', (tester) async {
    final (r, fake) = await pumpChat(tester, wide);

    await tapKey(tester, 'chat_new_channel');
    await tester.enterText(
      find.byKey(const ValueKey('channel_dialog_name')),
      'design',
    );
    await tester.pump();
    await tester.ensureVisible(
      find.byKey(const ValueKey('channel_dialog_public')),
    );
    await tapKey(tester, 'channel_dialog_public');
    await tapKey(tester, 'channel_dialog_submit');

    expect(fake.calls, [
      'create design ""',
      'ensure keys 12',
      'principals',
      'set 12 user=null group=1 Member',
      'sign 43 user=null $memberSet',
    ]);
    expect(at(r), '/chat/12');
    expect(tester.takeException(), isNull);
  });

  // #5638: the third answer makes a channel everyone reads and few post in.
  testWidgets('creates a noticeboard', (tester) async {
    final (r, fake) = await pumpChat(tester, wide);

    await tapKey(tester, 'chat_new_channel');
    await tester.enterText(
      find.byKey(const ValueKey('channel_dialog_name')),
      'notices',
    );
    await tester.pump();
    await tester.ensureVisible(
      find.byKey(const ValueKey('channel_dialog_noticeboard')),
    );
    await tapKey(tester, 'channel_dialog_noticeboard');
    await tapKey(tester, 'channel_dialog_submit');

    expect(fake.calls, contains('set 12 user=null group=1 Read and react'));
    expect(at(r), '/chat/12');
    expect(tester.takeException(), isNull);
  });

  // #2497, #2423: one flow from the top bar to a direct message.
  testWidgets('messages someone in a direct message', (tester) async {
    final (r, fake) = await pumpChat(tester, wide);

    await tapKey(tester, 'chat_message_someone');
    expect(find.byType(QuarkStartConversationDialog), findsOneWidget);
    expect(
      find.byKey(const ValueKey('principal_option_user_7')),
      findsNothing,
      reason: 'not yourself',
    );
    await tester.ensureVisible(
      find.byKey(const ValueKey('principal_option_user_8')),
    );
    await tapKey(tester, 'principal_option_user_8');
    await tester.ensureVisible(
      find.byKey(const ValueKey('principal_option_user_9')),
    );
    await tapKey(tester, 'principal_option_user_9');
    await tapKey(tester, 'start_conversation_submit');

    expect(fake.calls, ['principals', 'open dm 8,9', 'ensure keys 12']);
    expect(find.byType(QuarkStartConversationDialog), findsNothing);
    expect(at(r), '/chat/12');
    expect(find.text('# bob, cy'), findsNothing);
    expect(find.text('bob, cy'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a taken name keeps the dialog open', (tester) async {
    final (r, fake) = await pumpChat(tester, wide);
    fake.failWith = const ApiException(409);

    await tapKey(tester, 'chat_new_channel');
    await tester.enterText(
      find.byKey(const ValueKey('channel_dialog_name')),
      'random',
    );
    await tester.pump();
    await tapKey(tester, 'channel_dialog_submit');

    expect(find.text(Errors.chatChannelNameTaken), findsOneWidget);
    expect(find.byType(QuarkChannelDialog), findsOneWidget);
    expect(at(r), '/chat/1');
    expect(tester.takeException(), isNull);
  });

  testWidgets('an owner renames, then deletes, a channel', (tester) async {
    final (r, fake) = await pumpChat(tester, wide, location: '/chat/2');

    await tapKey(tester, 'chat_channel_settings');
    await tapKey(tester, 'chat_channel_edit');
    await tester.enterText(
      find.byKey(const ValueKey('channel_dialog_name')),
      'ideas',
    );
    await tester.pump();
    await tapKey(tester, 'channel_dialog_submit');
    expect(find.text('# ideas'), findsOneWidget);

    await tapKey(tester, 'chat_channel_settings');
    await tapKey(tester, 'chat_channel_delete');
    await tester.enterText(
      find.byKey(const ValueKey('delete_channel_field')),
      'ideas',
    );
    await tester.pump();
    await tapKey(tester, 'delete_channel_confirm');

    expect(fake.calls, ['update 2 ideas ""', 'delete 2']);
    expect(at(r), '/chat/1');
    expect(find.text('# general'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  // #4434: the channel's settings set its slow mode.
  testWidgets('an owner turns on slow mode', (tester) async {
    final (_, fake) = await pumpChat(tester, wide, location: '/chat/2');

    await tapKey(tester, 'chat_channel_settings');
    await tapKey(tester, 'chat_channel_edit');
    await tester.ensureVisible(
      find.byKey(const ValueKey('channel_dialog_slow_mode')),
    );
    await tapKey(tester, 'channel_dialog_slow_mode');
    await tester.tap(
      find.byKey(const ValueKey('channel_dialog_slow_mode_60')).last,
    );
    await tester.pumpAndSettle();
    await tapKey(tester, 'channel_dialog_submit');

    expect(fake.calls, ['update 2 random "" slow 60']);
    expect(find.byType(QuarkChannelDialog), findsNothing);
    expect(tester.takeException(), isNull);
  });

  // #4361: turning auto-delete on warns first; canceling changes nothing.
  testWidgets('an owner turns on auto-delete after a warning', (tester) async {
    final (_, fake) = await pumpChat(tester, wide, location: '/chat/2');

    await tapKey(tester, 'chat_channel_settings');
    await tapKey(tester, 'chat_channel_retention');
    await tapKey(tester, 'retention_option_30');
    await tester.ensureVisible(find.byKey(const ValueKey('retention_save')));
    await tapKey(tester, 'retention_save');
    expect(find.byType(QuarkRetentionWarningDialog), findsOneWidget);
    await tapKey(tester, 'retention_warning_cancel');
    expect(fake.calls, isEmpty, reason: 'canceling changes nothing');
    expect(find.byType(QuarkRetentionDialog), findsOneWidget);

    await tester.ensureVisible(find.byKey(const ValueKey('retention_save')));
    await tapKey(tester, 'retention_save');
    await tapKey(tester, 'retention_warning_confirm');

    expect(fake.calls, ['retention 2 30', 'sign event 44']);
    expect(find.byType(QuarkRetentionDialog), findsNothing);
    expect(
      find.text('Messages here are deleted after 30 days'),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('an owner hides the history from new members', (tester) async {
    final (_, fake) = await pumpChat(tester, wide, location: '/chat/2');

    await tapKey(tester, 'chat_channel_settings');
    await tapKey(tester, 'chat_channel_edit');
    final history = find.byKey(const ValueKey('channel_dialog_history'));
    await tester.ensureVisible(history);
    expect(tester.widget<SwitchListTile>(history).value, isTrue);
    await tester.tap(history);
    await tester.pump();
    expect(tester.widget<SwitchListTile>(history).value, isFalse);
    await tapKey(tester, 'channel_dialog_submit');

    expect(fake.calls, ['update 2 random "" hideHistory=true']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a member leaves a channel', (tester) async {
    final (r, fake) = await pumpChat(tester, wide, location: '/chat/2');

    await tapKey(tester, 'chat_channel_settings');
    await tapKey(tester, 'chat_channel_leave');
    expect(find.text('Leave #random?'), findsOneWidget);
    await tapKey(tester, 'leave_channel_confirm');

    expect(fake.calls, ['remove 2 user=7 group=null', 'sign 42 user=7 null']);
    expect(at(r), '/chat/1');
    expect(tester.takeException(), isNull);
  });

  testWidgets('a refused leave says why', (tester) async {
    final (r, fake) = await pumpChat(tester, wide, location: '/chat/2');
    fake.failWith = const MessageException(
      'this would leave the channel without an owner',
    );

    await tapKey(tester, 'chat_channel_settings');
    await tapKey(tester, 'chat_channel_leave');
    await tapKey(tester, 'leave_channel_confirm');

    expect(
      find.text('This would leave the channel without an owner.'),
      findsOneWidget,
    );
    expect(at(r), '/chat/2');
    expect(tester.takeException(), isNull);
  });

  // #2429: on native, search lists the messages saved on the device, and
  // choosing one goes back to the channel at that message.
  testWidgets('search lists the saved messages and goes to one', (
    tester,
  ) async {
    final index = (await tester.runAsync(() async {
      final crypto = await ChatCrypto.load();
      return openSearchIndex(
        crypto,
        FakeChatIdentity(crypto.generateIdentity()),
        MemoryChatSearchStorage(),
      );
    }))!;
    ChatTimelineMessage said(int id, String text) => ChatTimelineMessage(
      message: ChatMessage(
        id: id,
        channelId: 1,
        authorId: 7,
        keyVersion: 1,
        ciphertext: null,
        createdAt: DateTime.utc(2026, 9, 25, 10, id),
      ),
      state: ChatMessageState.ready,
      text: text,
    );
    final fake = FakeChat(searchIndex: index)
      ..entries[1] = [said(11, 'Lunch at noon?'), said(12, 'See you there')];
    await pumpChat(tester, narrow, chat: fake);
    Finder key(String k) => find.byKey(ValueKey(k));
    fake.opened[1]!.setEntries(fake.entries[1]!);
    await tester.pumpAndSettle();

    // On a phone it is in the header's menu (#5985).
    await tapKey(tester, 'chat_channel_settings');
    await tapKey(tester, 'chat_channel_search');
    expect(find.text('Save older messages'), findsOneWidget);
    await tester.enterText(key('chat_search_field'), 'lunch');
    await tester.pumpAndSettle();
    expect(
      tester.widget<Text>(key('chat_search_status')).data,
      '1 match in the messages saved on this device.',
    );
    expect(key('message_11'), findsNothing);

    await tester.enterText(key('chat_search_field'), 'dinner');
    await tester.pumpAndSettle();
    expect(find.text('No saved message matches'), findsOneWidget);

    await tester.enterText(key('chat_search_field'), 'lunch');
    await tester.pumpAndSettle();
    await tapKey(tester, 'chat_search_result_11');
    expect(key('chat_search_field'), findsNothing);
    expect(key('message_11'), findsOneWidget);
    expect(fake.controller.channelJumpId, isNull);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    index.dispose();
  });

  // #2429: without saved messages, as on the web, search filters what this
  // device has already decrypted, and
  // says that is all it covers.
  testWidgets('search shows only the loaded messages that match', (
    tester,
  ) async {
    ChatTimelineMessage said(int id, String text) => ChatTimelineMessage(
      message: ChatMessage(
        id: id,
        channelId: 1,
        authorId: 8,
        keyVersion: 1,
        ciphertext: null,
        createdAt: DateTime.utc(2026, 9, 25, 10, id),
      ),
      state: ChatMessageState.ready,
      text: text,
    );
    final fake = FakeChat()
      ..entries[1] = [said(11, 'Lunch at noon?'), said(12, 'See you there')];
    await pumpChat(tester, wide, chat: fake);
    Finder key(String k) => find.byKey(ValueKey(k));
    expect(key('chat_search_field'), findsNothing);

    await tapKey(tester, 'chat_channel_search');
    expect(key('message_11'), findsOneWidget);
    expect(key('message_12'), findsOneWidget);
    expect(
      tester.widget<Text>(key('chat_search_status')).data,
      contains('on this device'),
    );

    await tester.enterText(key('chat_search_field'), 'lunch');
    await tester.pumpAndSettle();
    expect(key('message_11'), findsOneWidget);
    expect(key('message_12'), findsNothing);
    expect(
      tester.widget<Text>(key('chat_search_status')).data,
      '1 match in the messages loaded on this device.',
    );

    await tester.enterText(key('chat_search_field'), 'dinner');
    await tester.pumpAndSettle();
    expect(key('message_11'), findsNothing);
    expect(key('message_12'), findsNothing);
    expect(find.text('No loaded message matches'), findsOneWidget);
    expect(
      tester.widget<Text>(key('chat_search_status')).data,
      'No matches in the messages loaded on this device.',
    );

    await tapKey(tester, 'chat_search_close');
    expect(key('chat_search_field'), findsNothing);
    expect(key('message_11'), findsOneWidget);
    expect(key('message_12'), findsOneWidget);
    expect(fake.calls, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('general offers a writer no settings', (tester) async {
    await pumpChat(tester, wide);

    expect(find.text('# general'), findsOneWidget);
    expect(find.byKey(const ValueKey('chat_channel_settings')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('an admin opens a channel they are not in without its messages', (
    tester,
  ) async {
    final (r, fake) = await pumpChat(
      tester,
      wide,
      location: '/chat/9',
      chat: FakeChat(
        isAdmin: true,
        otherChannels: const [
          ChatChannel(id: 9, name: 'payroll', isPrivate: true),
        ],
      ),
    );

    expect(at(r), '/chat/9');
    expect(find.text('Other channels'), findsOneWidget);
    expect(find.text('# payroll'), findsOneWidget);
    expect(fake.opened[9], isNull);
    expect(
      find.byKey(const ValueKey('message_composer_disabled')),
      findsOneWidget,
    );

    await tapKey(tester, 'chat_channel_settings');
    expect(find.byKey(const ValueKey('chat_channel_members')), findsOneWidget);
    expect(find.byKey(const ValueKey('chat_channel_delete')), findsOneWidget);
    expect(find.byKey(const ValueKey('chat_channel_leave')), findsNothing);
  });

  testWidgets('a delegated manager gets members, not channel settings', (
    tester,
  ) async {
    await pumpChat(
      tester,
      wide,
      location: '/chat/3',
      chat: FakeChat(
        channels: [
          ...fakeChannels,
          const ChatChannel(
            id: 3,
            name: 'ops',
            permissions: {ChatPermission.manageMembers},
          ),
        ],
      ),
    );

    expect(find.byKey(const ValueKey('member_list_add')), findsOneWidget);
    await tapKey(tester, 'member_more_7');
    expect(find.byKey(const ValueKey('member_remove_7')), findsOneWidget);
    await tester.tapAt(Offset.zero);
    await tester.pumpAndSettle();
    await tapKey(tester, 'chat_channel_settings');
    expect(find.byKey(const ValueKey('chat_channel_members')), findsOneWidget);
    expect(find.byKey(const ValueKey('chat_channel_edit')), findsNothing);
    expect(find.byKey(const ValueKey('chat_channel_delete')), findsNothing);
  });

  // #2423: Message on a member opens your direct message with them.
  testWidgets('messages a member from the member list', (tester) async {
    final (r, fake) = await pumpChat(
      tester,
      wide,
      chat: FakeChat(
        members: [
          ChatMember(userId: 7, name: 'ada', permissions: ownerSet),
          ChatMember(
            userId: 8,
            name: 'bob',
            permissions: ChatPermissionPreset.member.permissions,
          ),
        ],
      ),
    );

    expect(find.byKey(const ValueKey('member_message_7')), findsNothing);
    await tapKey(tester, 'member_message_8');

    expect(fake.calls, ['open dm 8', 'ensure keys 12']);
    expect(at(r), '/chat/12');
    expect(
      find.byKey(const ValueKey('channel_list_dm_header')),
      findsOneWidget,
    );
    await tapKey(tester, 'chat_channel_settings');
    expect(
      find.byKey(const ValueKey('chat_channel_add_people')),
      findsOneWidget,
    );
    for (final k in ['edit', 'members', 'leave', 'delete']) {
      expect(find.byKey(ValueKey('chat_channel_$k')), findsNothing);
    }
    expect(tester.takeException(), isNull);
  });

  // #2423: Add people in a direct message forks a new one, which says so.
  testWidgets('adds people to a direct message as a new one', (tester) async {
    final fake = FakeChat(
      channels: [
        ...fakeChannels,
        ChatChannel(
          id: 5,
          name: '',
          kind: ChatChannel.directKind,
          isPrivate: true,
          permissions: ChatPermissionPreset.member.permissions,
          members: const [
            ChatMemberUser(id: 7, username: 'ada'),
            ChatMemberUser(id: 8, username: 'bob'),
          ],
        ),
      ],
    );
    final (r, _) = await pumpChat(
      tester,
      wide,
      location: '/chat/5',
      chat: fake,
    );

    await tapKey(tester, 'chat_channel_settings');
    await tapKey(tester, 'chat_channel_add_people');
    expect(
      find.byKey(const ValueKey('principal_option_user_8')),
      findsNothing,
      reason: 'bob is already in it',
    );
    await tapKey(tester, 'principal_option_user_9');
    await tapKey(tester, 'start_conversation_submit');

    expect(fake.calls, contains('open dm 8,9 from 5'));
    final forked = fake.channels.last;
    expect(at(r), '/chat/${forked.id}');
    expect(forked.forked, isTrue);

    // The line opens the new conversation as a system line: no body to
    // long-press, so no Edit, Reply or Delete on it.
    fake.opened[forked.id]!
      ..hasOlder = false
      ..setEntries(const []);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('message_dm_forked')), findsOneWidget);
    expect(
      find.textContaining('started this conversation by adding people'),
      findsOneWidget,
    );
    for (final k in ['body', 'reply', 'edit', 'delete']) {
      expect(find.byKey(ValueKey('message_${k}_dm_forked')), findsNothing);
    }
    expect(tester.takeException(), isNull);
  });

  // #2423 with #2426: edit, reply and typing work in a direct message, under
  // its own header.
  testWidgets('edits, replies and sees typing in a direct message', (
    tester,
  ) async {
    final fake = FakeChat(
      channels: [
        ...fakeChannels,
        ChatChannel(
          id: 5,
          name: '',
          kind: ChatChannel.directKind,
          isPrivate: true,
          permissions: ChatPermissionPreset.member.permissions,
          members: const [
            ChatMemberUser(id: 7, username: 'ada'),
            ChatMemberUser(id: 8, username: 'bob'),
          ],
        ),
      ],
      members: [
        ChatMember(
          userId: 7,
          name: 'ada',
          permissions: ChatPermissionPreset.member.permissions,
        ),
        ChatMember(
          userId: 8,
          name: 'bob',
          permissions: ChatPermissionPreset.member.permissions,
        ),
      ],
    );
    ChatTimelineMessage from(int id, int author, String text) =>
        ChatTimelineMessage(
          message: ChatMessage(
            id: id,
            channelId: 5,
            authorId: author,
            keyVersion: 1,
            ciphertext: null,
            createdAt: DateTime.utc(2026, 9, 25, 10, id),
          ),
          state: ChatMessageState.ready,
          text: text,
        );
    fake.entries[5] = [from(12, 8, 'dentist at 10?'), from(13, 7, 'yes')];
    await pumpChat(tester, wide, location: '/chat/5', chat: fake);
    Finder key(String value) => find.byKey(ValueKey(value));

    expect(find.text('# bob'), findsNothing);
    expect(key('chat_channel_private'), findsNothing);

    await tester.longPress(key('message_body_12'));
    await tester.pumpAndSettle();
    await tester.tap(key('message_reply_12'));
    await tester.pumpAndSettle();
    expect(key('composer_context'), findsOneWidget);
    await tester.tap(key('composer_context_cancel'));
    await tester.pumpAndSettle();

    await tester.longPress(key('message_body_13'));
    await tester.pumpAndSettle();
    await tester.tap(key('message_edit_13'));
    await tester.pumpAndSettle();
    await tester.enterText(key('message_composer_field'), 'yes, 10am');
    await tester.tap(key('message_composer_send'));
    await tester.pumpAndSettle();
    expect(fake.opened[5]!.edited, ['13 yes, 10am']);

    fake.opened[5]!
      ..fakeTyping = {8}
      ..setEntries([from(12, 8, 'dentist at 10?'), from(13, 7, 'yes, 10am')]);
    await tester.pump();
    expect(find.text('bob is typing'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a member gets no member-management buttons', (tester) async {
    await pumpChat(tester, wide);

    expect(find.byKey(const ValueKey('member_list_add')), findsNothing);
    expect(find.byKey(const ValueKey('member_remove_7')), findsNothing);
  });

  // #2949: an anonymous channel is marked, offers nobody a Message button,
  // and lets a member manager rename an alias, saying so when it's taken.
  testWidgets('a manager renames an alias in an anonymous channel', (
    tester,
  ) async {
    final fake = FakeChat(
      channels: [
        ...fakeChannels,
        ChatChannel(
          id: 5,
          name: 'whispers',
          anonymous: true,
          selfId: -70,
          permissions: ownerSet,
        ),
      ],
      members: [
        ChatMember(
          userId: 7,
          name: 'ada',
          pseudonymId: -70,
          alias: 'Anonymous 1',
          permissions: ownerSet,
        ),
        const ChatMember(
          userId: 8,
          name: 'bob',
          pseudonymId: -80,
          alias: 'Fox',
          permissions: memberSet,
        ),
      ],
    );
    await pumpChat(tester, wide, chat: fake, location: '/chat/5');

    expect(
      find.byKey(const ValueKey('chat_channel_anonymous')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('member_message_8')), findsNothing);
    expect(find.textContaining('bob'), findsOneWidget);

    Future<void> rename(String alias) async {
      await tester.tap(find.byKey(const ValueKey('member_alias_8')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('name_dialog_field')),
        alias,
      );
      await tester.tap(find.byKey(const ValueKey('name_dialog_submit')));
      await tester.pumpAndSettle();
    }

    await rename('Wolf');
    expect(fake.calls.last, 'alias 5 user=8 "Wolf"');
    expect(find.byKey(const ValueKey('name_dialog_field')), findsNothing);

    fake.failWith = const ApiException(409);
    await rename('Anonymous 1');
    expect(find.text(Errors.chatAliasTaken), findsOneWidget);
    expect(find.byKey(const ValueKey('name_dialog_field')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  // #2949: a member without manage_members renames only themselves.
  testWidgets('a member renames their own alias and no one else\'s', (
    tester,
  ) async {
    final fake = FakeChat(
      channels: [
        ...fakeChannels,
        const ChatChannel(
          id: 5,
          name: 'whispers',
          anonymous: true,
          selfId: -70,
          permissions: memberSet,
        ),
      ],
      members: const [
        ChatMember(
          userId: -70,
          name: 'Anonymous 1',
          pseudonymId: -70,
          alias: 'Anonymous 1',
          permissions: memberSet,
        ),
        ChatMember(
          userId: -80,
          name: 'Fox',
          pseudonymId: -80,
          alias: 'Fox',
          permissions: memberSet,
        ),
      ],
    );
    await pumpChat(tester, wide, chat: fake, location: '/chat/5');

    expect(find.byKey(const ValueKey('member_alias_-80')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('member_alias_-70')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('name_dialog_field')),
      'Wren',
    );
    await tester.tap(find.byKey(const ValueKey('name_dialog_submit')));
    await tester.pumpAndSettle();
    expect(fake.calls.last, 'alias 5 user=-70 "Wren"');
    expect(tester.takeException(), isNull);
  });

  // #4232: a phone opens on the channel list, a channel opens full screen
  // at its own URL, and back returns to the list on the same page.
  testWidgets('narrow: /chat shows the channel list first, with unread', (
    tester,
  ) async {
    final chat = FakeChat(
      channels: [
        const ChatChannel(
          id: 1,
          name: 'general',
          isDefault: true,
          permissions: memberSet,
        ),
        ChatChannel(
          id: 2,
          name: 'random',
          permissions: ownerSet,
          unreadCount: 5,
        ),
      ],
    );
    final (r, _) = await pumpChat(
      tester,
      narrow,
      chat: chat,
      location: AppRoutes.chat,
    );

    expect(at(r), AppRoutes.chat);
    expect(chat.controller.selectedChannel, isNull);
    expect(find.byKey(const ValueKey('channel_tile_1')), findsOneWidget);
    expect(find.byKey(const ValueKey('message_composer_field')), findsNothing);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('channel_unread_2')),
        matching: find.text('5'),
      ),
      findsOneWidget,
    );
    expect(
      tester
          .widget<Text>(
            find.descendant(
              of: find.byKey(const ValueKey('channel_tile_2')),
              matching: find.text('random'),
            ),
          )
          .style
          ?.fontWeight,
      FontWeight.w700,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'narrow: opening a channel and pressing back returns to the list',
    (tester) async {
      final (r, fake) = await pumpChat(
        tester,
        narrow,
        location: AppRoutes.chat,
      );

      await tester.tap(find.text('random'));
      await tester.pumpAndSettle();
      expect(at(r), '/chat/2');
      expect(find.text('# random'), findsOneWidget);
      expect(find.byKey(const ValueKey('channel_tile_1')), findsNothing);
      expect(find.byKey(const ValueKey('chat_layout_back')), findsOneWidget);
      expect(find.text('1 member'), findsOneWidget);

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(at(r), AppRoutes.chat);
      expect(find.byKey(const ValueKey('channel_tile_2')), findsOneWidget);
      expect(fake.controller.selectedChannel, isNull);
      expect(fake.opened[2]!.disposed, isTrue);

      // The back button does the same, and the page was never built again:
      // the channels loaded once.
      await tester.tap(find.text('random'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('chat_layout_back')));
      await tester.pumpAndSettle();
      expect(at(r), AppRoutes.chat);
      expect(find.byType(ChatPage), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('narrow: the + button offers a new channel and a message', (
    tester,
  ) async {
    await pumpChat(tester, narrow, location: AppRoutes.chat);

    expect(find.byKey(const ValueKey('chat_new_channel')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('chat_create_fab')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('chat_message_someone')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('chat_new_channel')));
    await tester.pumpAndSettle();

    expect(find.text('New channel'), findsOneWidget);
    expect(find.byKey(const ValueKey('chat_message_someone')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('narrow: an open channel has no + button', (tester) async {
    await pumpChat(tester, narrow);

    expect(find.byKey(const ValueKey('chat_create_fab')), findsNothing);
  });

  testWidgets('wide: the create chips stay in the bar, with no + button', (
    tester,
  ) async {
    await pumpChat(tester, wide);

    expect(find.byKey(const ValueKey('chat_new_channel')), findsOneWidget);
    expect(find.byKey(const ValueKey('chat_message_someone')), findsOneWidget);
    expect(find.byKey(const ValueKey('chat_create_fab')), findsNothing);
  });

  // #3894: Export asks for a format and a destination, says a Quark copy
  // isn't end-to-end encrypted, and says where it went.
  testWidgets('exports a poll to the Quark', (tester) async {
    final chat = FakeChat();
    chat.entries[1] = [
      ChatTimelineMessage(
        message: ChatMessage(
          id: 5,
          channelId: 1,
          authorId: 8,
          keyVersion: 1,
          ciphertext: null,
          createdAt: DateTime.utc(2026, 9, 25, 10),
          poll: const ChatPoll(),
        ),
        state: ChatMessageState.ready,
        question: const ChatPollQuestion(
          prompt: 'Lunch?',
          options: ['Soup', 'Salad'],
        ),
      ),
    ];
    final (r, _) = await pumpChat(tester, wide, chat: chat);

    await tester.tap(find.byKey(const ValueKey('poll_export_5')));
    await tester.pumpAndSettle();
    expect(
      find.text('A copy saved to your Quark is not end-to-end encrypted.'),
      findsOneWidget,
    );
    await tester.tap(
      find.byKey(const ValueKey('poll_export_dialog_format_qsheet')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('poll_export_dialog_quark')));
    await tester.pumpAndSettle();

    expect(chat.calls.last, endsWith('Lunch.qsheet keepBoth=true'));
    expect(at(r), '/sheets/Lunch.qsheet?from=/chat/1');
    expect(find.text('sheet editor Lunch.qsheet'), findsOneWidget);
    expect(find.textContaining('Exported to '), findsOneWidget);

    // #5728: the channel under the sheet is not on screen, so its badge
    // counts, and losing it does not close the sheet.
    expect(ChatUnreadController.instance.isViewing(1), isFalse);
    chat.controller.select('2');
    await tester.pumpAndSettle();
    expect(at(r), '/sheets/Lunch.qsheet?from=/chat/1');

    await closeFile(tester, r);
    expect(at(r), '/chat/2');
    expect(ChatUnreadController.instance.isViewing(2), isTrue);
  });

  // #4296: a phone offers its photo picker beside the file browser.
  group('attach', () {
    const attach = ValueKey('message_composer_attach');
    const media = ValueKey('message_composer_attach_media');
    const send = ValueKey('message_composer_send');
    const staged = ValueKey('chat_attachment_staged');
    late _CancelingFilePicker picker;

    setUp(() {
      picker = _CancelingFilePicker();
      FilePickerPlatform.instance = picker;
    });

    testWidgets('on Android, Photo or video opens the media picker and a '
        'cancel keeps the draft', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      try {
        await pumpChat(tester, narrow);
        await tester.enterText(find.byKey(field), 'look at this');
        await tester.tap(find.byKey(const ValueKey('message_composer_more')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(media));
        await tester.pumpAndSettle();

        expect(picker.types, [FileType.media]);
        expect(fieldText(tester), 'look at this');
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });

    testWidgets('on a desktop, attach opens the file picker directly', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      try {
        await pumpChat(tester, wide);
        await tester.tap(find.byKey(attach));
        await tester.pumpAndSettle();

        expect(find.byKey(media), findsNothing);
        expect(picker.types, [FileType.any]);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });

    testWidgets(
      'a failed or over-limit attachment shows the error, posts nothing, '
      'and keeps the composer draft and the file (#3480, #5198)',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
        try {
          final fake = FakeChat();
          await pumpChat(tester, wide, chat: fake);
          fake.opened[1]!.onSendAttachment = () async =>
              throw const MessageException('That file is too large.');
          picker.result = _PickedFile(
            'oversized.png',
            Uint8List.fromList([1, 2, 3]),
          );

          await tester.enterText(find.byKey(field), 'keep this draft');
          await tester.tap(find.byKey(attach));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(send));
          await tester.pumpAndSettle();

          expect(find.text('That file is too large.'), findsOneWidget);
          expect(fieldText(tester), 'keep this draft');
          expect(find.byKey(staged), findsOneWidget);
          expect(fake.opened[1]!.sent, isEmpty);
          expect(tester.takeException(), isNull);
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      },
    );

    // #5198: a picked file waits in the composer for send, with text typed
    // after it as its caption.
    testWidgets(
      'a picked file is staged, and send posts it once with the text',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
        try {
          final fake = FakeChat();
          await pumpChat(tester, wide, chat: fake);
          picker.result = _PickedFile('cat.png', Uint8List.fromList([1, 2]));

          await tester.tap(find.byKey(attach));
          await tester.pumpAndSettle();
          expect(fake.opened[1]!.sentAttachments, isEmpty);
          expect(find.byKey(staged), findsOneWidget);

          await tester.enterText(find.byKey(field), 'look');
          await tester.tap(find.byKey(send));
          await tester.pumpAndSettle();

          expect(fake.opened[1]!.sentAttachments, ['cat.png|look']);
          expect(fake.opened[1]!.sent, isEmpty);
          expect(find.byKey(staged), findsNothing);
          expect(fieldText(tester), isEmpty);
          expect(tester.takeException(), isNull);
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      },
    );

    testWidgets('removing the staged file keeps the text', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      try {
        final fake = FakeChat();
        await pumpChat(tester, wide, chat: fake);
        picker.result = _PickedFile('notes.txt', Uint8List.fromList([1]));

        await tester.enterText(find.byKey(field), 'draft');
        await tester.tap(find.byKey(attach));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('message_composer_remove_attachment')),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(staged), findsNothing);
        expect(fieldText(tester), 'draft');
        expect(fake.opened[1]!.sentAttachments, isEmpty);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });
  });

  group('household emoji (#5366)', () {
    const openPicker = ValueKey('message_composer_emoji');
    const addButton = ValueKey('household_emoji_add');
    const removeButton = ValueKey('household_emoji_remove');
    const submit = ValueKey('add_emoji_submit');
    late FakeChatEmoji emoji;
    late _CancelingFilePicker picker;

    setUp(() {
      emoji = FakeChatEmoji({'grandma': 1, 'our-dog': 1});
      picker = _CancelingFilePicker();
      FilePickerPlatform.instance = picker;
    });
    tearDown(() => emoji.dispose());

    ChatTimelineMessage entry(
      int id,
      String text, {
      List<String> reactions = const [],
    }) => ChatTimelineMessage(
      message: ChatMessage(
        id: id,
        channelId: 1,
        authorId: 8,
        keyVersion: 1,
        ciphertext: null,
        createdAt: DateTime.utc(2026, 9, 25, 10, id % 60),
      ),
      state: ChatMessageState.ready,
      text: text,
      reactions: [
        for (final (i, emoji) in reactions.indexed)
          ChatOpenReaction(
            reaction: ChatReaction(
              id: i,
              messageId: id,
              userId: 8,
              keyVersion: 1,
              ciphertext: Uint8List(0),
              createdAt: DateTime.utc(2026, 9, 25, 11),
            ),
            emoji: emoji,
          ),
      ],
    );

    FakeChat withMessages({bool isAdmin = false}) {
      final chat = FakeChat(isAdmin: isAdmin);
      chat.entries[1] = [
        for (var i = 1; i <= 40; i++)
          entry(i, i.isEven ? 'hi :our-dog:' : 'who is :a-stranger:?'),
      ];
      return chat;
    }

    Future<void> openEmoji(WidgetTester tester) async {
      await tester.tap(find.byKey(openPicker));
      await tester.pumpAndSettle();
    }

    testWidgets('showing, scrolling to, picking, suggesting and sending one '
        'asks the Quark for nothing', (tester) async {
      final (_, chat) = await pumpChat(
        tester,
        wide,
        chat: withMessages(),
        emoji: emoji,
      );
      expect(emoji.requests, ['list', 'read grandma 1', 'read our-dog 1']);
      expect(find.byType(ChatHouseholdEmojiImage), findsWidgets);
      emoji.requests.clear();

      await tester.drag(find.byType(QuarkMessageList), const Offset(0, 900));
      await tester.pumpAndSettle();
      expect(find.textContaining(':a-stranger:'), findsWidgets);

      await tester.enterText(find.byKey(field), ':our');
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('emoji_suggestion_our-dog')),
        findsOneWidget,
      );
      await tester.enterText(find.byKey(field), '');
      await tester.pumpAndSettle();

      await openEmoji(tester);
      await tester.tap(
        find.byKey(const ValueKey('message_react_composer_:our-dog:')),
      );
      await tester.pumpAndSettle();
      expect(fieldText(tester), contains(':our-dog:'));
      await tester.tap(find.byKey(const ValueKey('message_composer_send')));
      await tester.pumpAndSettle();

      expect(chat.opened[1]!.sent.single, contains(':our-dog:'));
      expect(emoji.requests, isEmpty);
    });

    // Asking for the picture would tell the Quark which emoji the encrypted
    // reaction holds.
    testWidgets('showing and choosing one as a reaction asks the Quark for '
        'nothing but the reaction', (tester) async {
      final chat = FakeChat();
      chat.entries[1] = [
        entry(5, 'look', reactions: [':our-dog:', ':a-stranger:']),
      ];
      await pumpChat(tester, wide, chat: chat, emoji: emoji);
      // The whole set, whatever is on screen.
      expect(emoji.requests, ['list', 'read grandma 1', 'read our-dog 1']);
      emoji.requests.clear();

      expect(
        find.descendant(
          of: find.byKey(const ValueKey('message_reaction_5_:our-dog:')),
          matching: find.byType(ChatHouseholdEmojiImage),
        ),
        findsOneWidget,
      );
      expect(find.text(':a-stranger: 1'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('message_react_5')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('message_react_5_more')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('message_react_5_:grandma:')));
      await tester.pumpAndSettle();

      expect(chat.opened[1]!.reacted, ['5 :grandma:']);
      expect(emoji.requests, isEmpty);
    }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

    testWidgets('previews draw it, follow the set, and ask the Quark for '
        'nothing', (tester) async {
      final chat = FakeChat(
        channels: [
          ChatChannel(
            id: 1,
            name: 'general',
            isDefault: true,
            permissions: memberSet,
            lastMessageId: 5,
          ),
        ],
      );
      final sent = entry(5, 'look :our-dog:').message;
      chat.unreadMessages[1] = [
        ChatMessage(
          id: sent.id,
          channelId: 1,
          authorId: sent.authorId,
          keyVersion: 1,
          ciphertext: utf8.encode('look :our-dog:'),
          createdAt: sent.createdAt,
        ),
      ];
      final root = ChatTimelineMessage(
        message: sent.copyWith(
          branch: ChatBranch(
            replyCount: 2,
            lastReplyAt: DateTime.now().toUtc(),
          ),
        ),
        state: ChatMessageState.ready,
        text: 'look :our-dog:',
      );
      chat.entries[1] = [root];
      chat.branchLists[1] = [root];
      await pumpChat(tester, wide, chat: chat, emoji: emoji);
      emoji.requests.clear();
      Finder pictureIn(String key) => find.descendant(
        of: find.byKey(ValueKey(key)),
        matching: find.byType(ChatHouseholdEmojiImage),
      );

      expect(pictureIn('channel_preview_1'), findsOneWidget);
      await tester.longPress(find.byKey(const ValueKey('message_body_5')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('message_reply_5')));
      await tester.pumpAndSettle();
      expect(pictureIn('composer_context'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('chat_channel_branches')));
      await tester.pumpAndSettle();
      expect(pictureIn('branch_row_5'), findsOneWidget);
      expect(emoji.requests, isEmpty);

      // Removed with the list still open.
      emoji.emoji = const {};
      await emoji.controller.refresh();
      await tester.pumpAndSettle();
      expect(find.byType(ChatHouseholdEmojiImage), findsNothing);
      expect(find.text('look :our-dog:'), findsWidgets);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a Quark without them shows names, no group and no error', (
      tester,
    ) async {
      emoji.emoji = null;
      await pumpChat(tester, wide, chat: withMessages(), emoji: emoji);

      expect(find.byType(ChatHouseholdEmojiImage), findsNothing);
      expect(find.textContaining(':our-dog:'), findsWidgets);
      await openEmoji(tester);
      expect(find.byKey(addButton), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('anyone can add one, but only an admin sees Remove', (
      tester,
    ) async {
      await pumpChat(tester, wide, chat: withMessages(), emoji: emoji);
      await openEmoji(tester);
      expect(find.byKey(addButton), findsOneWidget);
      expect(find.byKey(removeButton), findsNothing);
    });

    testWidgets('an admin removes one after the warning', (tester) async {
      await pumpChat(
        tester,
        wide,
        chat: withMessages(isAdmin: true),
        emoji: emoji,
      );
      Future<void> askToRemove() async {
        await openEmoji(tester);
        await tester.tap(find.byKey(removeButton));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('household_emoji_remove_our-dog')),
        );
        await tester.pumpAndSettle();
      }

      await askToRemove();
      expect(
        find.textContaining('and reactions will show the new picture'),
        findsOneWidget,
      );
      expect(emoji.requests, isNot(contains('remove our-dog')));

      await tester.tap(find.byKey(const ValueKey('remove_emoji_confirm')));
      await tester.pumpAndSettle();

      expect(emoji.requests, contains('remove our-dog'));
      expect(
        find.descendant(
          of: find.byType(QuarkMessageList),
          matching: find.byType(ChatHouseholdEmojiImage),
        ),
        findsNothing,
      );
      expect(find.textContaining(':our-dog:'), findsWidgets);
    });

    testWidgets('adding one refuses a bad name and shows a refusal', (
      tester,
    ) async {
      picker.result = _PickedFile('cat.png', emojiPng);
      emoji.addError = const MessageException('the library is full');
      await pumpChat(tester, wide, chat: FakeChat(), emoji: emoji);
      await openEmoji(tester);
      await tester.tap(find.byKey(addButton));
      await tester.pumpAndSettle();
      expect(find.text(QuarkAddEmojiDialog.privacyText), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('add_emoji_pick')));
      await tester.pumpAndSettle();
      expect(picker.types, [FileType.image]);

      Future<void> name(String text) async {
        await tester.enterText(
          find.byKey(const ValueKey('add_emoji_name')),
          text,
        );
        await tester.pumpAndSettle();
      }

      Future<void> add() async {
        await tester.ensureVisible(find.byKey(submit));
        await tester.tap(find.byKey(submit), warnIfMissed: false);
        await tester.pumpAndSettle();
      }

      for (final (taken, reason) in [
        ('tada', 'is already'),
        ('our-dog', 'is already an emoji'),
        ('é', 'Use 2 to 32'),
      ]) {
        await name(taken);
        expect(find.textContaining(reason), findsOneWidget);
        await add();
      }
      expect(emoji.requests.where((r) => r.startsWith('add')), isEmpty);

      await name('New Cat');
      await add();
      expect(find.textContaining('library is full'), findsOneWidget);

      emoji.addError = null;
      await add();
      expect(find.byType(QuarkAddEmojiDialog), findsNothing);
      expect(emoji.requests, contains('add new-cat'));
      expect(emoji.controller.emoji.keys, contains('new-cat'));
      expect(tester.takeException(), isNull);
    });

    // #5433: the picker for a reaction can add one too, and stays open with it.
    for (final branch in [false, true]) {
      testWidgets('one added while reacting ${branch ? 'to a reply ' : ''}'
          'can be picked at once', (tester) async {
        picker.result = _PickedFile('cat.png', emojiPng);
        final chat = FakeChat();
        chat.entries[1] = [entry(5, 'look')];
        if (branch) {
          chat.roots[5] = entry(5, 'look');
          chat.replies[5] = [entry(6, 'a reply')];
        }
        await pumpChat(
          tester,
          wide,
          location: branch ? '/chat/1?branch=5' : '/chat/1',
          chat: chat,
          emoji: emoji,
        );
        final id = branch ? 6 : 5;
        await tester.tap(find.byKey(ValueKey('message_react_$id')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(ValueKey('message_react_${id}_more')));
        await tester.pumpAndSettle();
        expect(find.byKey(removeButton), findsNothing);
        await tester.tap(find.byKey(addButton));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('add_emoji_pick')));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const ValueKey('add_emoji_name')),
          'new-cat',
        );
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.byKey(submit));
        await tester.tap(find.byKey(submit));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(ValueKey('message_react_${id}_:new-cat:')));
        await tester.pumpAndSettle();

        final opened = branch ? chat.branches[5]! : chat.opened[1]!;
        expect(opened.reacted, ['$id :new-cat:']);
        expect(find.byType(ChatEmojiPicker), findsNothing);
        expect(tester.takeException(), isNull);
      }, variant: TargetPlatformVariant.only(TargetPlatform.linux));
    }

    testWidgets('a picture over the limit is refused before it is read', (
      tester,
    ) async {
      picker.result = _PickedFile(
        'huge.png',
        Uint8List(ChatEmojiService.maxBytes + 1),
      );
      await pumpChat(tester, wide, emoji: emoji);
      await openEmoji(tester);
      await tester.tap(find.byKey(addButton));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('add_emoji_pick')));
      await tester.pumpAndSettle();

      expect(find.text(Errors.pictureTooLarge), findsOneWidget);
      expect(find.text('Choose a picture'), findsOneWidget);
    });

    testWidgets('a side conversation draws and offers them too', (
      tester,
    ) async {
      final chat = FakeChat();
      chat.entries[1] = [entry(5, 'look at :our-dog:')];
      chat.roots[5] = entry(5, 'look at :our-dog:');
      await pumpChat(
        tester,
        wide,
        location: '/chat/1?branch=5',
        chat: chat,
        emoji: emoji,
      );
      final branch = tester.widget<ChatBranchPane>(find.byType(ChatBranchPane));
      expect(branch.householdEmoji.keys, ['grandma', 'our-dog']);
      expect(branch.onAddEmoji, isNotNull);
      expect(branch.onRemoveEmoji, isNull);
    });
  });

  group('side conversations (#4348)', () {
    ChatTimelineMessage entry(
      int id,
      String text, {
      int author = 8,
      int? rootId,
      ChatBranch? branch,
    }) => ChatTimelineMessage(
      message: ChatMessage(
        id: id,
        channelId: 1,
        authorId: author,
        keyVersion: 1,
        ciphertext: null,
        createdAt: DateTime.utc(2026, 9, 25, 10, id),
        rootId: rootId,
        branch: branch,
      ),
      state: ChatMessageState.ready,
      text: text,
    );

    FakeChat withRoot() {
      final chat = FakeChat();
      chat.entries[1] = [entry(5, 'the sink is leaking')];
      chat.roots[5] = entry(5, 'the sink is leaking');
      return chat;
    }

    Finder inBranch(Finder matching) => find.descendant(
      of: find.byKey(const ValueKey('chat_layout_branch')),
      matching: matching,
    );

    testWidgets('start one, reply, edit and delete the reply, close', (
      tester,
    ) async {
      final (r, chat) = await pumpChat(tester, wide, chat: withRoot());

      await tester.longPress(find.byKey(const ValueKey('message_body_5')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('message_start_branch_5')));
      await tester.pumpAndSettle();

      expect(at(r), '/chat/1?branch=5');
      expect(find.byKey(const ValueKey('chat_layout_branch')), findsOne);
      expect(inBranch(find.text('the sink is leaking')), findsWidgets);
      final branch = chat.branches[5]!;

      await tester.enterText(inBranch(find.byKey(field)), 'plumber at 3');
      await tester.pump();
      await tester.tap(
        inBranch(find.byKey(const ValueKey('message_composer_send'))),
      );
      await tester.pumpAndSettle();
      expect(branch.sent, ['plumber at 3']);
      expect(chat.opened[1]!.sent, isEmpty);

      // The Quark stored it.
      branch.setEntries([entry(6, 'plumber at 3', author: 7, rootId: 5)]);
      await tester.pumpAndSettle();

      await tester.longPress(
        inBranch(find.byKey(const ValueKey('message_body_6'))),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('message_edit_6')));
      await tester.pumpAndSettle();
      expect(inBranch(find.text('Editing message')), findsOneWidget);
      expect(find.text('Editing message'), findsOneWidget);
      await tester.enterText(inBranch(find.byKey(field)), 'plumber at 4');
      await tester.pump();
      await tester.tap(
        inBranch(find.byKey(const ValueKey('message_composer_send'))),
      );
      await tester.pumpAndSettle();
      expect(branch.edited, ['6 plumber at 4']);

      await tester.longPress(
        inBranch(find.byKey(const ValueKey('message_body_6'))),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('message_delete_6')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('delete_message_confirm')));
      await tester.pumpAndSettle();
      expect(branch.deleted, [6]);

      await tester.tap(find.byKey(const ValueKey('branch_panel_close')));
      await tester.pumpAndSettle();
      expect(at(r), '/chat/1');
      expect(find.byKey(const ValueKey('chat_layout_branch')), findsNothing);
      expect(branch.disposed, isTrue);
      expect(tester.takeException(), isNull);
    });

    testWidgets('the channel\'s side conversations list opens one, quiet '
        'ones folded (#4351)', (tester) async {
      final chat = withRoot();
      final recent = DateTime.now().toUtc();
      chat.roots[5] = entry(5, 'the sink is leaking');
      chat.branchLists[1] = [
        entry(
          5,
          'the sink is leaking',
          branch: ChatBranch(replyCount: 2, lastReplyAt: recent),
        ),
        entry(
          4,
          'holiday plans',
          branch: ChatBranch(
            replyCount: 1,
            lastReplyAt: recent.subtract(const Duration(days: 30)),
          ),
        ),
      ];
      final (r, _) = await pumpChat(tester, wide, chat: chat);

      await tester.tap(find.byKey(const ValueKey('chat_channel_branches')));
      await tester.pumpAndSettle();
      expect(chat.opened[1]!.branchLoads, 1);
      expect(find.byKey(const ValueKey('branch_row_5')), findsOneWidget);
      expect(find.byKey(const ValueKey('branch_row_4')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('branch_list_quiet')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('branch_row_4')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('branch_row_5')));
      await tester.pumpAndSettle();
      expect(at(r), '/chat/1?branch=5');
      expect(find.byKey(const ValueKey('chat_layout_branch')), findsOne);
      expect(find.byKey(const ValueKey('branch_list_quiet')), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('also send to channel is the side conversation\'s alone '
        '(#4350)', (tester) async {
      const box = ValueKey('message_composer_also_channel');
      final (r, chat) = await pumpChat(
        tester,
        wide,
        chat: withRoot(),
        location: '/chat/1?branch=5',
      );
      final branch = chat.branches[5]!;

      // One composer offers it: the side conversation's, which takes no
      // file, so it never sits beside an attachment.
      expect(find.byKey(box), findsOneWidget);
      expect(inBranch(find.byKey(box)), findsOneWidget);
      expect(
        inBranch(find.byKey(const ValueKey('message_composer_attach'))),
        findsNothing,
      );

      await tester.tap(find.byKey(box));
      await tester.pump();
      await tester.enterText(inBranch(find.byKey(field)), 'plumber booked');
      await tester.pump();
      await tester.tap(
        inBranch(find.byKey(const ValueKey('message_composer_send'))),
      );
      await tester.pumpAndSettle();

      expect(branch.sent, ['plumber booked']);
      expect(chat.opened[1]!.sent, ['plumber booked']);
      expect(chat.opened[1]!.sentReplyTo, [5]);
      expect(tester.widget<CheckboxListTile>(find.byKey(box)).value, isFalse);

      // Not while editing a reply.
      branch.setEntries([entry(6, 'plumber booked', author: 7, rootId: 5)]);
      await tester.pumpAndSettle();
      await tester.longPress(
        inBranch(find.byKey(const ValueKey('message_body_6'))),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('message_edit_6')));
      await tester.pumpAndSettle();
      expect(find.byKey(box), findsNothing);
      expect(at(r), '/chat/1?branch=5');
      expect(tester.takeException(), isNull);
    });

    testWidgets('the chip the Quark reports opens the side conversation', (
      tester,
    ) async {
      final chat = withRoot();
      chat.entries[1] = [
        entry(
          5,
          'the sink is leaking',
          branch: ChatBranch(
            replyCount: 2,
            lastReplyAt: DateTime.utc(2026, 9, 25, 10, 7),
          ),
        ),
      ];
      final (r, _) = await pumpChat(tester, wide, chat: chat);

      final chip = find.byKey(const ValueKey('message_branch_5'));
      expect(chip, findsOneWidget);
      expect(
        find.descendant(of: chip, matching: find.textContaining('2 replies')),
        findsOneWidget,
      );
      await tester.tap(chip);
      await tester.pumpAndSettle();

      expect(at(r), '/chat/1?branch=5');
      expect(find.byKey(const ValueKey('chat_layout_branch')), findsOne);
      expect(tester.takeException(), isNull);
    });

    testWidgets('the URL reopens a side conversation after a rebuild', (
      tester,
    ) async {
      for (var load = 0; load < 2; load++) {
        final (r, chat) = await pumpChat(
          tester,
          wide,
          location: '/chat/1?branch=5',
          chat: withRoot(),
        );
        expect(at(r), '/chat/1?branch=5', reason: 'load $load');
        expect(chat.branches[5]!.opens, 1);
        expect(
          find.byKey(const ValueKey('branch_panel_parent')),
          findsOneWidget,
        );
        await tester.pumpWidget(const SizedBox());
      }
    });

    testWidgets('an id that is no parent here opens the channel alone', (
      tester,
    ) async {
      final (r, _) = await pumpChat(
        tester,
        wide,
        location: '/chat/1?branch=99',
        chat: withRoot(),
      );

      expect(at(r), '/chat/1');
      expect(find.byKey(const ValueKey('chat_layout_branch')), findsNothing);
      expect(find.text('the sink is leaking'), findsOneWidget);
    });
  });

  group('recovery phrase backup banner (#3530)', () {
    testWidgets('appears when chat keys lack a phrase wrap and hides when '
        'added', (tester) async {
      final chat = FakeChat(needsPhraseWrap: true);
      await pumpChat(tester, wide, chat: chat);

      expect(
        find.byKey(const ValueKey('recovery_phrase_wrap_banner')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('add_recovery_phrase_banner_button')),
        findsOneWidget,
      );

      chat.needsPhraseWrap = false;
      chat.keys.notifyListeners();
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('recovery_phrase_wrap_banner')),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    });
  });

  group('photos and videos in the thread (#5836)', () {
    ChatTimelineMessage entry({
      String name = 'beach.png',
      String mime = 'image/png',
      int size = 512,
      int? width,
      int? height,
    }) => ChatTimelineMessage(
      message: ChatMessage(
        id: 20,
        channelId: 1,
        authorId: 8,
        keyVersion: 1,
        ciphertext: null,
        createdAt: DateTime.utc(2026, 9, 25, 10),
      ),
      state: ChatMessageState.ready,
      attachments: [
        ChatOpenAttachment(
          id: 'pic',
          name: name,
          mime: mime,
          size: size,
          key: Uint8List(32),
          nonce: Uint8List(16),
          width: width,
          height: height,
        ),
      ],
    );

    final png = img.encodePng(img.Image(width: 60, height: 40));
    const picture = ValueKey('chat_attachment_pic');
    const deviceButton = ValueKey('chat_attachment_save_device_pic');

    /// Opens a chat on [message], whose photo reads as [read] gives it.
    Future<FakeChat> open(
      WidgetTester tester,
      Size size,
      ChatTimelineMessage message, {
      Future<Uint8List> Function(String id)? read,
      bool settle = true,
    }) async {
      final chat = FakeChat()
        ..entries[1] = [message]
        ..readImage = read ?? (_) async => png;
      AppSettings.instance.setApps([AppId.chat, AppId.files]);
      await pumpChat(tester, size, chat: chat, settle: settle);
      return chat;
    }

    /// Lets the engine decode, outside the fake clock.
    Future<void> decode(WidgetTester tester) async {
      for (var i = 0; i < 5; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    for (final (label, size) in [('narrow', narrow), ('wide', wide)]) {
      testWidgets('a photo is the picture alone ($label)', (tester) async {
        await open(tester, size, entry(width: 60, height: 40));

        expect(tester.getSize(find.byKey(picture)), const Size(60, 48));
        expect(find.text('beach.png'), findsNothing);
        expect(find.byKey(deviceButton), findsNothing);
        expect(tester.takeException(), isNull);
      });

      testWidgets('full screen saves a photo ($label)', (tester) async {
        final chat = await open(tester, size, entry(width: 60, height: 40));
        await tester.tap(find.byKey(picture));
        await tester.pumpAndSettle();
        expect(find.byType(ImageViewerPage), findsOneWidget);

        if (size == narrow) {
          await tester.tap(find.byKey(const ValueKey('image_viewer_more')));
          await tester.pumpAndSettle();
          expect(find.text('Save to my files'), findsOneWidget);
          await tester.tap(find.text('Save to device'));
        } else {
          expect(find.byTooltip('Save to my files'), findsOneWidget);
          await tester.tap(find.byTooltip('Save to device'));
        }
        await tester.pumpAndSettle();

        expect(chat.opened[1]!.savedToDevice, ['pic']);
        expect(find.text('Saved'), findsOneWidget);
      });
    }

    testWidgets('a photo saves from a long press on a phone', (tester) async {
      final chat = await open(tester, narrow, entry(width: 60, height: 40));

      await tester.longPress(find.byKey(picture));
      await tester.pumpAndSettle();
      expect(find.text('Save message'), findsOneWidget);
      expect(find.text('Save to my files'), findsOneWidget);
      await tester.tap(find.text('Save to device'));
      await tester.pumpAndSettle();

      expect(chat.opened[1]!.savedToDevice, ['pic']);
    });

    testWidgets('without the Files app only the device is offered', (
      tester,
    ) async {
      await open(tester, narrow, entry(width: 60, height: 40));
      AppSettings.instance.setApps([AppId.chat]);
      await tester.pumpAndSettle();

      await tester.longPress(find.byKey(picture));
      await tester.pumpAndSettle();
      expect(find.text('Save to device'), findsOneWidget);
      expect(find.text('Save to my files'), findsNothing);
      await tester.tapAt(const Offset(1, 1));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(picture));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('image_viewer_more')));
      await tester.pumpAndSettle();
      expect(find.text('Save to device'), findsOneWidget);
      expect(find.text('Save to my files'), findsNothing);
    });

    testWidgets('a photo over 20 MiB keeps its card and saves from it', (
      tester,
    ) async {
      final chat = await open(
        tester,
        wide,
        entry(size: (20 << 20) + 1, width: 60, height: 40),
      );

      expect(find.text('beach.png'), findsOneWidget);
      await tester.tap(find.byKey(deviceButton));
      await tester.pumpAndSettle();
      expect(chat.opened[1]!.savedToDevice, ['pic']);
    });

    testWidgets('a photo this device cannot decode turns into its card', (
      tester,
    ) async {
      await open(
        tester,
        wide,
        entry(name: 'beach.heic', mime: 'image/heic'),
        read: (_) async => Uint8List.fromList(const [1, 2, 3]),
        settle: false,
      );
      await decode(tester);

      expect(find.text('beach.heic'), findsOneWidget);
      expect(find.byKey(deviceButton), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('an older message takes its shape once decoded', (
      tester,
    ) async {
      final bytes = Completer<Uint8List>();
      await open(
        tester,
        wide,
        entry(),
        read: (_) => bytes.future,
        settle: false,
      );
      expect(tester.getSize(find.byKey(picture)), const Size(280, 160));

      bytes.complete(png);
      await decode(tester);
      expect(tester.getSize(find.byKey(picture)), const Size(60, 48));
    });

    testWidgets('a row keeps its height while its photo loads', (tester) async {
      final bytes = Completer<Uint8List>();
      await open(
        tester,
        narrow,
        entry(width: 60, height: 40),
        read: (_) => bytes.future,
        settle: false,
      );
      final row = find.byKey(const ValueKey('message_20'));
      final loader = find.descendant(
        of: row,
        matching: find.byType(QuarkLoader),
      );
      expect(loader, findsOneWidget);
      final before = tester.getSize(row);

      bytes.complete(png);
      await decode(tester);

      expect(loader, findsNothing);
      expect(tester.getSize(row), before);
    });
  });

  group('cross-app grant gating (#4119)', () {
    ChatTimelineMessage attachmentEntry() => ChatTimelineMessage(
      message: ChatMessage(
        id: 20,
        channelId: 1,
        authorId: 8,
        keyVersion: 1,
        ciphertext: null,
        createdAt: DateTime.utc(2026, 9, 25, 10),
      ),
      state: ChatMessageState.ready,
      attachments: [
        ChatOpenAttachment(
          id: 'att1',
          name: 'notes.pdf',
          mime: 'application/pdf',
          size: 512,
          key: Uint8List(32),
          nonce: Uint8List(16),
        ),
      ],
    );

    ChatTimelineMessage pollEntry() => ChatTimelineMessage(
      message: ChatMessage(
        id: 21,
        channelId: 1,
        authorId: 8,
        keyVersion: 1,
        ciphertext: null,
        createdAt: DateTime.utc(2026, 9, 25, 10),
        poll: const ChatPoll(),
      ),
      state: ChatMessageState.ready,
      question: const ChatPollQuestion(
        prompt: 'Lunch?',
        options: ['Soup', 'Salad'],
      ),
    );

    testWidgets(
      'hides Save to my files on attachments without files grant while keeping Save to device, and reacts live',
      (tester) async {
        final chat = FakeChat();
        chat.entries[1] = [attachmentEntry()];
        AppSettings.instance.setApps([AppId.chat]);

        await pumpChat(tester, wide, chat: chat);

        expect(
          find.byKey(const ValueKey('chat_attachment_save_device_att1')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('chat_attachment_save_files_att1')),
          findsNothing,
        );

        AppSettings.instance.setApps([AppId.chat, AppId.files]);
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('chat_attachment_save_device_att1')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('chat_attachment_save_files_att1')),
          findsOneWidget,
        );

        AppSettings.instance.setApps([AppId.chat]);
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('chat_attachment_save_files_att1')),
          findsNothing,
        );
      },
    );

    testWidgets(
      'showChatSaveFolderPicker returns null without listing files when files is not granted',
      (tester) async {
        AppSettings.instance.setApps([AppId.chat]);
        addTearDown(AppSettings.instance.clearApps);
        var listed = false;
        late BuildContext captured;

        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) {
                captured = context;
                return const SizedBox.shrink();
              },
            ),
          ),
        );

        final picked = await showChatSaveFolderPicker(
          captured,
          listFiles: (_) async {
            listed = true;
            return const [];
          },
        );
        expect(picked, isNull);
        expect(listed, isFalse);
      },
    );

    testWidgets(
      'poll export hides Save to Quark without files grant and keeps Download',
      (tester) async {
        final chat = FakeChat();
        chat.entries[1] = [pollEntry()];
        AppSettings.instance.setApps([AppId.chat, AppId.sheets]);

        await pumpChat(tester, wide, chat: chat);

        await tester.tap(find.byKey(const ValueKey('poll_export_21')));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('poll_export_dialog_quark')),
          findsNothing,
        );
        expect(
          find.text('A copy saved to your Quark is not end-to-end encrypted.'),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('poll_export_dialog_download')),
          findsOneWidget,
        );

        await tester.tap(
          find.byKey(const ValueKey('poll_export_dialog_download')),
        );
        await tester.pumpAndSettle();

        expect(chat.calls, contains('download Lunch.csv'));
        expect(find.textContaining('Exported to Lunch.csv'), findsOneWidget);
      },
    );

    testWidgets(
      'poll Save to Quark as Sheet saves without opening Sheets when sheets is not granted',
      (tester) async {
        final chat = FakeChat();
        chat.entries[1] = [pollEntry()];
        AppSettings.instance.setApps([AppId.chat, AppId.files]);

        final (r, _) = await pumpChat(tester, wide, chat: chat);

        await tester.tap(find.byKey(const ValueKey('poll_export_21')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('poll_export_dialog_quark')),
          findsOneWidget,
        );

        await tester.tap(
          find.byKey(const ValueKey('poll_export_dialog_format_qsheet')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('poll_export_dialog_quark')),
        );
        await tester.pumpAndSettle();

        expect(chat.calls.last, endsWith('Lunch.qsheet keepBoth=true'));
        expect(at(r), '/chat/1');
        expect(find.text('sheet editor Lunch.qsheet'), findsNothing);
        expect(find.textContaining('Exported to '), findsOneWidget);
      },
    );

    testWidgets(
      'poll Save to Quark as Sheet opens Sheets when both files and sheets are granted',
      (tester) async {
        final chat = FakeChat();
        chat.entries[1] = [pollEntry()];
        AppSettings.instance.setApps([AppId.chat, AppId.files, AppId.sheets]);

        final (r, _) = await pumpChat(tester, wide, chat: chat);

        await tester.tap(find.byKey(const ValueKey('poll_export_21')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('poll_export_dialog_format_qsheet')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('poll_export_dialog_quark')),
        );
        await tester.pumpAndSettle();

        expect(at(r), '/sheets/Lunch.qsheet?from=/chat/1');
        expect(find.text('sheet editor Lunch.qsheet'), findsOneWidget);
      },
    );
  });

  group('side-conversation suggestion (#4435)', () {
    ChatTimelineMessage entry(
      int id,
      String text, {
      int author = 8,
      int? replyTo,
    }) => ChatTimelineMessage(
      message: ChatMessage(
        id: id,
        channelId: 1,
        authorId: author,
        keyVersion: 1,
        ciphertext: null,
        createdAt: DateTime.utc(2026, 12, 1, 10, id),
      ),
      state: ChatMessageState.ready,
      text: text,
      replyTo: replyTo,
    );

    FakeChat withQuoteChain({int replies = 3}) {
      final root = entry(5, 'The sink is leaking', author: 7);
      final chat = FakeChat(
        members: [
          ChatMember(userId: 7, name: 'ada', permissions: ownerSet),
          ChatMember(userId: 8, name: 'bob', permissions: memberSet),
        ],
      );
      chat.entries[1] = [
        root,
        for (var i = 1; i <= replies; i++)
          entry(5 + i, 'Reply $i', author: i.isOdd ? 8 : 7, replyTo: 5 + i - 1),
      ];
      chat.roots[5] = root;
      return chat;
    }

    testWidgets(
      'suggests starting a side conversation on repeated quote-replies, '
      'opens it on accept, and hides on dismiss',
      (tester) async {
        final (r, _) = await pumpChat(
          tester,
          wide,
          chat: withQuoteChain(replies: 3),
        );

        expect(
          find.byKey(const ValueKey('branch_suggestion_5')),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);

        await tester.tap(
          find.byKey(const ValueKey('branch_suggestion_accept_5')),
        );
        await tester.pumpAndSettle();

        expect(at(r), '/chat/1?branch=5');
        expect(find.byKey(const ValueKey('chat_layout_branch')), findsOne);
        expect(find.byKey(const ValueKey('branch_suggestion_5')), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('dismissing hides the suggestion card', (tester) async {
      await pumpChat(tester, wide, chat: withQuoteChain(replies: 3));

      expect(find.byKey(const ValueKey('branch_suggestion_5')), findsOneWidget);
      await tester.tap(
        find.byKey(const ValueKey('branch_suggestion_dismiss_5')),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('branch_suggestion_5')), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'accepting while composing a quote-reply carries the draft into the '
      'side conversation',
      (tester) async {
        final (r, chat) = await pumpChat(
          tester,
          wide,
          chat: withQuoteChain(replies: 2),
        );

        // Below threshold before starting a reply.
        expect(find.byKey(const ValueKey('branch_suggestion_5')), findsNothing);

        chat.controller.startReply('7');
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('branch_suggestion_5')),
          findsOneWidget,
        );

        await tester.enterText(find.byKey(field), 'I will call the plumber');
        await tester.pump();

        await tester.tap(
          find.byKey(const ValueKey('branch_suggestion_accept_5')),
        );
        await tester.pumpAndSettle();

        expect(at(r), '/chat/1?branch=5');
        final branchField = find.descendant(
          of: find.byKey(const ValueKey('chat_layout_branch')),
          matching: find.byKey(field),
        );
        expect(
          tester.widget<TextField>(branchField).controller!.text,
          'I will call the plumber',
        );
        expect(chat.controller.replyingTo, isNull);
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('chat identity verification (#2748)', () {
    late ChatCrypto crypto;

    setUpAll(() async => crypto = await ChatCrypto.load());

    testWidgets(
      'verifies a member from the member list and resolves key-change warning',
      (tester) async {
        final alice = crypto.generateIdentity();
        final bobOriginal = crypto.generateIdentity();
        final bobRotated = crypto.generateIdentity();

        final chat =
            FakeChat(
                members: [
                  ChatMember(userId: 7, name: 'ada', permissions: ownerSet),
                  const ChatMember(
                    userId: 8,
                    name: 'bob',
                    permissions: memberSet,
                  ),
                ],
              )
              ..chatCrypto = crypto
              ..myPublicKeys = alice.publicKeys
              ..userKeys[8] = bobOriginal.publicKeys;

        await pumpChat(tester, wide, chat: chat);

        // Open Bob's verify dialog from the member list.
        await tester.tap(find.byKey(const ValueKey('member_verify_8')));
        await tester.pumpAndSettle();

        final expectedNumber = crypto.safetyNumber(
          selfUserId: 7,
          selfKeys: alice.publicKeys,
          otherUserId: 8,
          otherKeys: bobOriginal.publicKeys,
        );
        expect(
          find.byKey(const ValueKey('identity_verify_dialog')),
          findsOneWidget,
        );
        expect(find.text(expectedNumber), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('identity_verify_confirm')));
        await tester.pumpAndSettle();
        expect(chat.trustStore.statusFor(8), ChatMemberTrustStatus.verified);

        // Simulate Quark serving a different key for Bob.
        chat.userKeys[8] = bobRotated.publicKeys;
        await chat.trustStore.observeKemKey(8, bobRotated.kem.publicKey);
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('identity_warning_banner')),
          findsOneWidget,
        );
        expect(find.text("bob's identity key changed"), findsOneWidget);

        // Review key from the banner and re-verify.
        chat.calls.clear();
        await tester.tap(find.byKey(const ValueKey('identity_warning_review')));
        await tester.pumpAndSettle();
        expect(find.text('Re-verify identity'), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('identity_verify_confirm')));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('identity_warning_banner')),
          findsNothing,
        );
        expect(chat.trustStore.statusFor(8), ChatMemberTrustStatus.verified);
        expect(chat.calls, contains('ensure keys 1'));
      },
    );

    testWidgets(
      'a member whose keys have no X-Wing key is told to update the app',
      (tester) async {
        final alice = crypto.generateIdentity();
        final bob = crypto.generateIdentity();
        final chat =
            FakeChat(
                members: [
                  ChatMember(userId: 7, name: 'ada', permissions: ownerSet),
                  const ChatMember(
                    userId: 8,
                    name: 'bob',
                    permissions: memberSet,
                  ),
                ],
              )
              ..chatCrypto = crypto
              ..myPublicKeys = alice.publicKeys
              // As an app from before #5244 published them.
              ..userKeys[8] = ChatPublicKeys(
                boxPublicKey: bob.box.publicKey,
                signPublicKey: bob.sign.publicKey,
              );

        await pumpChat(tester, wide, chat: chat);
        await tester.tap(find.byKey(const ValueKey('member_verify_8')));
        await tester.pumpAndSettle();

        expect(find.text(Errors.chatMemberAppOutdated('bob')), findsOneWidget);
        expect(find.textContaining("hasn't set up chat"), findsNothing);
      },
    );
  });

  // #2427, #5629: a channel's settings choose which messages alert the
  // account, and say so when that can't be saved.
  testWidgets('chooses a channel\'s alerts from its settings', (tester) async {
    final alerts = FakeChatAlerts();
    addTearDown(alerts.dispose);
    await alerts.controller.start();
    final (_, chat) = await pumpChat(tester, wide, alerts: alerts);
    final id = chat.controller.selectedChannel!.id;
    alerts.channels = chat.channels;

    Future<void> choose(ChatAlertLevel level) async {
      await tester.tap(find.byKey(const ValueKey('chat_channel_settings')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(ValueKey('chat_channel_alerts_${level.name}')),
      );
      await tester.pumpAndSettle();
    }

    await choose(ChatAlertLevel.mentions);
    expect(alerts.settings['mentionsOnlyChatChannels'], [id]);
    expect(find.textContaining('when someone mentions you'), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();

    alerts.settingsError = Exception('offline');
    await choose(ChatAlertLevel.muted);
    expect(find.textContaining("Couldn't change these alerts"), findsOneWidget);
    expect(alerts.controller.levelOf(id), ChatAlertLevel.mentions);

    alerts.settingsError = null;
    await choose(ChatAlertLevel.muted);
    expect(alerts.settings['mutedChatChannels'], [id]);
    expect(alerts.settings.containsKey('mentionsOnlyChatChannels'), isFalse);

    await choose(ChatAlertLevel.all);
    expect(alerts.settings.containsKey('mutedChatChannels'), isFalse);
  });

  // #5386: the nickname is what is read; the username is what is checked and
  // what is sent.
  testWidgets('nicknames show, and an admin can clear one', (tester) async {
    final chat = FakeChat(
      isAdmin: true,
      members: [
        ChatMember(userId: 7, name: 'ada', permissions: ownerSet),
        const ChatMember(userId: 8, name: 'bob', permissions: memberSet),
      ],
      nicknames: FakeChatNicknames({8: 'Bobby'}),
    );
    chat.entries[1] = [
      ChatTimelineMessage(
        message: ChatMessage(
          id: 4,
          channelId: 1,
          authorId: 8,
          keyVersion: 1,
          ciphertext: null,
          createdAt: DateTime.utc(2026, 9, 25, 10),
        ),
        state: ChatMessageState.ready,
        text: 'call me @bob',
      ),
    ];
    await pumpChat(tester, wide, chat: chat);
    expect(find.text('Bobby'), findsWidgets);
    expect(
      find.textContaining('call me @Bobby', findRichText: true),
      findsOneWidget,
    );

    await tester.enterText(find.byKey(field), 'hi @bobby');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('mention_suggestion_bob')));
    await tester.pump();
    expect(fieldText(tester), 'hi @Bobby ');
    await tester.tap(find.byKey(const ValueKey('message_composer_send')));
    await tester.pumpAndSettle();
    expect(chat.opened[1]!.sent, ['hi @bob']);

    chat.controller.toggleMemberList();
    expect(chat.controller.isMemberListOpen, isTrue);
    chat.controller.toggleMemberList();
    expect(chat.controller.isMemberListOpen, isFalse);

    await tester.tap(find.byKey(const ValueKey('member_verify_8')));
    await tester.pumpAndSettle();
    final dialog = tester.widget<QuarkIdentityVerifyDialog>(
      find.byType(QuarkIdentityVerifyDialog),
    );
    expect(dialog.memberName, 'bob');
    dialog.onCancel();
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('member_more_8')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('member_clear_nickname_8')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('clear_nickname_confirm')));
    await tester.pumpAndSettle();
    expect(chat.nicknames.requests, contains('clear 8'));
    expect(find.text('Bobby'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  // Moved from chat_pinned_list_sheet_test.dart (#5498): verifies ChatPage
  // wiring for pinning, header badge, jumping from sheet, and read-only view.
  testWidgets(
    'pins from message menu, badges header, jumps from sheet, and hides pin actions for Viewer',
    (tester) async {
      final msg = ChatTimelineMessage(
        message: ChatMessage(
          id: 42,
          channelId: 1,
          authorId: 8,
          keyVersion: 1,
          ciphertext: Uint8List.fromList(utf8.encode('Guest Wi-Fi: cedar-42')),
          createdAt: DateTime.utc(2026, 9, 24, 9),
        ),
        state: ChatMessageState.ready,
        text: 'Guest Wi-Fi: cedar-42',
      );
      final fake = FakeChat()..entries[1] = [msg];
      final alerts = FakeChatAlerts();
      final emoji = FakeChatEmoji();
      addTearDown(() {
        alerts.dispose();
        emoji.dispose();
      });
      await pumpChat(
        tester,
        wide,
        location: '/chat/1',
        chat: fake,
        alerts: alerts,
        emoji: emoji,
      );

      expect(find.byKey(const ValueKey('chat_channel_pins')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('chat_channel_pins_badge')),
        findsNothing,
      );

      await tester.longPress(find.byKey(const ValueKey('message_body_42')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('message_pin_42')));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('chat_channel_pins_badge')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('message_pinned_42')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('chat_channel_pins')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('pinned_row_42')), findsOneWidget);
      expect(find.byKey(const ValueKey('pinned_unpin_42')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('pinned_row_42')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('pinned_row_42')), findsNothing);
      await tester.pump(QuarkMessageList.highlightDuration);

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
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('chat_channel_pins')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('pinned_row_42')), findsOneWidget);
      expect(find.byKey(const ValueKey('pinned_unpin_42')), findsNothing);
    },
  );

  // #5422: the nickname is changed where the label is, not only in Settings.
  testWidgets('a member chooses their nickname from the member list', (
    tester,
  ) async {
    final chat = FakeChat(
      members: [ChatMember(userId: 7, name: 'ada', permissions: ownerSet)],
    );
    await pumpChat(tester, wide, chat: chat);

    await tester.tap(find.byKey(const ValueKey('member_more_7')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('member_edit_nickname_7')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('name_dialog_field')),
      'Annie',
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('name_dialog_submit')));
    await tester.pumpAndSettle();

    expect(chat.nicknames.requests, contains('set Annie'));
    expect(find.text('Chat nickname'), findsNothing);
    expect(find.text('Annie'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  // #5386: a label belongs to one chat and is its owner's to choose.
  testWidgets('a member labels themselves in the open chat', (tester) async {
    final chat = FakeChat(
      members: [ChatMember(userId: 7, name: 'ada', permissions: ownerSet)],
    );
    await pumpChat(tester, wide, chat: chat);

    await tester.tap(find.byKey(const ValueKey('member_more_7')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('member_edit_label_7')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('name_dialog_field')),
      'Treasurer',
    );
    await tester.pump();
    expect(find.textContaining('unencrypted'), findsOneWidget);
    chat.members = [
      ChatMember(
        userId: 7,
        name: 'ada',
        permissions: ownerSet,
        label: 'Treasurer',
      ),
    ];
    await tester.tap(find.byKey(const ValueKey('name_dialog_submit')));
    await tester.pumpAndSettle();

    expect(chat.calls, contains('label 1 "Treasurer"'));
    expect(find.text('Your label in this chat'), findsNothing);
    expect(find.text('Treasurer'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('hides Household chat button from non-admin accounts', (
    tester,
  ) async {
    await pumpChat(tester, wide, chat: FakeChat(isAdmin: false));

    expect(find.byKey(const ValueKey('chat_household_admin')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'opens Household chat admin sheet for admins and refreshes channels after ownership handover',
    (tester) async {
      final adminChat = FakeChat(isAdmin: true);
      final transferred = <(int, int)>[];

      await pumpChat(
        tester,
        wide,
        chat: adminChat,
        createAdminController: () => ChatAdminController(
          onChannelsChanged: () => unawaited(adminChat.controller.refresh()),
          getOverview: () async => ChatAdminOverview(
            channelCount: 2,
            totalMessages: 8,
            totalStorageBytes: 1024,
            channelsNeedingAttention: 1,
            channels: [
              ChatAdminChannelOverview(
                id: 1,
                name: 'general',
                isDefault: true,
                isPrivate: false,
                anonymous: false,
                createdAt: DateTime(2026, 12, 1),
                memberCount: 2,
                ownerCount: 0,
                messageCount: 8,
                ciphertextBytes: 1024,
                attachmentBytes: 0,
                totalBytes: 1024,
                latestKeyVersion: 1,
                membersWithLatestKey: 2,
                membersMissingLatestKey: 0,
                waitingForKeyHolder: false,
                needsOwner: false,
              ),
              ChatAdminChannelOverview(
                id: 9,
                name: 'orphaned',
                isDefault: false,
                isPrivate: true,
                anonymous: false,
                createdAt: DateTime(2026, 12, 2),
                memberCount: 1,
                ownerCount: 0,
                messageCount: 0,
                ciphertextBytes: 0,
                attachmentBytes: 0,
                totalBytes: 0,
                latestKeyVersion: 0,
                membersWithLatestKey: 0,
                membersMissingLatestKey: 0,
                waitingForKeyHolder: false,
                needsOwner: true,
              ),
            ],
            members: const [
              ChatAdminMemberOverview(
                userId: 2,
                username: 'carol',
                directChannelCount: 1,
              ),
            ],
          ),
          listEvents: ({before, limit = 50}) async =>
              const ChatAdminEventsPage(events: [], retentionDays: 90),
          transferOwnership: (channelId, {required userId}) async {
            transferred.add((channelId, userId));
            adminChat.channels.add(
              const ChatChannel(id: 9, name: 'orphaned', isPrivate: true),
            );
            return ChatAdminTransferOwnershipResult(
              channelId: channelId,
              userId: userId,
            );
          },
        ),
      );

      final adminButton = find.byKey(const ValueKey('chat_household_admin'));
      expect(adminButton, findsOneWidget);

      await tester.tap(adminButton);
      await tester.pumpAndSettle();

      expect(find.text('Household chat'), findsOneWidget);
      expect(find.text(QuarkChatAdminPanel.guardrailText), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('chat_admin_transfer_9')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('chat_transfer_owner_confirm')),
      );
      await tester.pumpAndSettle();

      expect(transferred, [(9, 2)]);
      expect(find.byKey(const ValueKey('channel_tile_9')), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  // #5939: voice rooms.
  const ada = ChatRoomPersonItem(id: '2', name: 'Ada');
  for (final (label, size) in [('narrow', narrow), ('wide', wide)]) {
    testWidgets('shows a channel\'s voice room and joins it ($label)', (
      tester,
    ) async {
      final rooms = FakeChatRooms();
      await pumpChat(tester, size, rooms: rooms);
      expect(find.byType(QuarkRoomPeople), findsNothing);

      rooms.change(
        () => rooms.inRoom[1] = const [
          ada,
          ChatRoomPersonItem(
            id: '3',
            name: 'Bob',
            unplayableReason: Errors.voiceRoomUnheard,
          ),
        ],
      );
      await tester.pumpAndSettle();
      if (size == wide) {
        expect(find.byKey(const ValueKey('channel_room_1')), findsOneWidget);
      } else {
        await tester.tap(find.byKey(const ValueKey('chat_channel_settings')));
        await tester.pumpAndSettle();
      }
      await tester.tap(find.byKey(const ValueKey('chat_channel_room_people')));
      await tester.pumpAndSettle();
      expect(find.text(Errors.voiceRoomUnheard), findsOneWidget);
      Navigator.of(tester.element(find.byType(QuarkRoomPanel))).pop();
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('room_button')));
      expect(rooms.calls, ['join 1 #general']);
      expect(tester.takeException(), isNull);
    });
  }

  // #5944: "Ada is in voice" in a direct message.
  for (final enabled in [true, false]) {
    testWidgets('someone in voice can be joined from the direct message, with '
        'voice rooms ${enabled ? 'on' : 'off'}', (tester) async {
      final chat = FakeChat();
      chat.channels.add(
        const ChatChannel(
          id: 9,
          name: '',
          isPrivate: true,
          kind: ChatChannel.directKind,
          permissions: {
            ChatPermission.readMessages,
            ChatPermission.sendMessages,
          },
        ),
      );
      final rooms = FakeChatRooms(enabled: enabled);
      await pumpChat(
        tester,
        narrow,
        chat: chat,
        rooms: rooms,
        location: '${AppRoutes.chat}/9',
      );
      chat.opened[9]!.fakeEntries = [
        ChatTimelineMessage(
          message: ChatMessage(
            id: 5,
            channelId: 9,
            authorId: 2,
            keyVersion: 1,
            ciphertext: null,
            createdAt: DateTime.now(),
          ),
          state: ChatMessageState.ready,
          text: 'bob is in voice',
          inVoice: true,
        ),
      ];
      // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
      chat.controller.notifyListeners();
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('message_in_voice_5')), findsOneWidget);
      final join = find.byKey(const ValueKey('message_join_room_5'));
      expect(join, enabled ? findsOneWidget : findsNothing);
      if (enabled) {
        await tester.tap(join);
        expect(rooms.calls.single, startsWith('join 9 '));
      }
      expect(tester.takeException(), isNull);
    });
  }

  // #5940: a browser on plain HTTP, or one that can't encrypt frames.
  for (final (label, size) in [('narrow', narrow), ('wide', wide)]) {
    for (final reason in [
      Errors.voiceRoomNeedsApp,
      Errors.voiceRoomBrowserCantEncrypt,
    ]) {
      testWidgets('says "$reason" in place of joining ($label)', (
        tester,
      ) async {
        final rooms = FakeChatRooms()
          ..unavailableReason = reason
          ..inRoom[1] = const [ada];
        await pumpChat(tester, size, rooms: rooms);
        expect(find.byKey(const ValueKey('room_button')), findsNothing);
        expect(find.text(reason), findsOneWidget);
        expect(tester.takeException(), isNull);
        if (size == narrow) {
          await tester.tap(find.byKey(const ValueKey('chat_channel_settings')));
          await tester.pumpAndSettle();
        }
        expect(
          find.byKey(const ValueKey('chat_channel_room_people')),
          findsOneWidget,
        );
      });
    }
  }

  testWidgets('with voice rooms off, chat shows nothing of them', (
    tester,
  ) async {
    await pumpChat(tester, wide, rooms: FakeChatRooms(enabled: false));
    expect(find.byKey(const ValueKey('room_button')), findsNothing);
    expect(find.byType(QuarkRoomPeople), findsNothing);
  });
}

/// A file picker whose every pick is canceled, recording the type asked for.
class _CancelingFilePicker extends FilePickerPlatform {
  final types = <FileType>[];
  PlatformFile? result;

  @override
  Future<PlatformFile?> pickFile({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    int compressionQuality = 0,
    AndroidOptions androidOptions = const AndroidOptions(),
    DarwinOptions darwinOptions = const DarwinOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async {
    types.add(type);
    return result;
  }
}

final class _PickedFile extends PlatformFile {
  _PickedFile(this.name, this._bytes);

  @override
  final String name;
  final Uint8List _bytes;

  @override
  Uri get uri => Uri.parse('memory:$name');

  @override
  get xFile => throw UnimplementedError();

  @override
  int? lengthSync() => _bytes.length;

  @override
  Future<int> length() async => _bytes.length;

  @override
  Future<Uint8List> readAsBytes() async => _bytes;

  @override
  Stream<Uint8List> readAsByteStream() => Stream.value(_bytes);
}
