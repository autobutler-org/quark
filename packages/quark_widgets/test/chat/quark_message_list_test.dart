import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:quark_widgets/src/chat/quark_message_list/chat_message_row.dart';
import 'package:quark_widgets/src/chat/quark_message_list/chat_message_row/chat_branch_chip.dart';
import 'package:quark_widgets/src/chat/quark_message_list/chat_message_row/chat_message_body.dart';
import 'package:quark_widgets/src/chat/quark_message_list/chat_message_row/chat_message_context_menu.dart';
import 'package:quark_widgets/src/chat/quark_message_list/chat_message_row/chat_reaction_picker.dart';

import '../support/pump.dart';

/// A channel's message list (#2420): newest at the bottom, one header per run
/// of one author's messages, a rule per day, the special lines drawn their
/// own way, and older pages asked for rather than loaded.
void main() {
  final day1 = DateTime(2026, 9, 23, 9);
  final day2 = DateTime(2026, 9, 24, 9);

  ChatMessageItem msg(
    String id,
    DateTime at, {
    String author = 'ada',
    String body = 'hello',
    ChatMessageKind kind = ChatMessageKind.text,
    bool isUnverified = false,
    ChatLinkPreviewItem? linkPreview,
  }) => ChatMessageItem(
    id: id,
    authorId: author,
    authorName: author == 'ada' ? 'Ada' : 'Bob',
    sentAt: at,
    body: body,
    kind: kind,
    isUnverified: isUnverified,
    linkPreview: linkPreview,
  );

  // Newest first.
  final messages = [
    msg(
      'm6',
      day2.add(const Duration(minutes: 20)),
      kind: ChatMessageKind.deleted,
    ),
    msg(
      'm5',
      day2.add(const Duration(minutes: 2)),
      author: 'bob',
      kind: ChatMessageKind.waitingForKey,
    ),
    msg(
      'm4',
      day2.add(const Duration(minutes: 1)),
      author: 'bob',
      body: 'morning',
    ),
    msg(
      'm3',
      day2,
      kind: ChatMessageKind.system,
      body: 'The channel key was rotated',
    ),
    msg('m2', day1.add(const Duration(minutes: 3)), body: 'still me'),
    msg('m1', day1, body: 'first'),
  ];

  Finder inMessage(String id, Finder matching) => find.descendant(
    of: find.byKey(ValueKey('message_$id')),
    matching: matching,
  );

  final defaultMessages = messages;

  Future<void> pumpList(
    WidgetTester tester, {
    List<ChatMessageItem>? messages,
    bool isLoading = false,
    String? error,
    bool hasMore = false,
    VoidCallback? onLoadOlder,
    Set<ChatPermission>? permissions,
    String? currentUserId,
    List<String> mentionNames = const [],
    String? currentUserName,
    Set<String> mentionEveryoneAuthorIds = const {},
    ValueChanged<String>? onCopy,
    ValueChanged<String>? onReply,
    ValueChanged<String>? onForward,
    ValueChanged<String>? onToggleSaved,
    String? jumpToId,
    VoidCallback? onJumped,
    ValueChanged<String>? onOpenBranch,
    bool isBranch = false,
    ValueChanged<String>? onEdit,
    ValueChanged<String>? onDelete,
    void Function(String messageId, String emoji)? onReact,
    Future<String?> Function(BuildContext context, String messageId)?
    pickMoreEmoji,
    ValueChanged<Uri>? onOpenLink,
    void Function(String messageId, ChatAttachmentItem attachment)?
    onOpenAttachment,
    VoidCallback? onEncryptionHelp,
    ValueChanged<bool>? onAtBottomChanged,
    Widget Function(BuildContext context, String userId)? avatarBuilder,
    Widget Function(BuildContext context, String messageId)? roomButtonBuilder,
    ScrollController? controller,
    Size size = wideViewport,
    Brightness brightness = Brightness.dark,
    ThemeData? theme,
  }) => pumpAt(
    tester,
    QuarkMessageList(
      messages: messages ?? defaultMessages,
      roomButtonBuilder: roomButtonBuilder,
      isLoading: isLoading,
      error: error,
      hasMore: hasMore,
      onLoadOlder: onLoadOlder,
      permissions: permissions,
      currentUserId: currentUserId,
      mentionNames: mentionNames,
      currentUserName: currentUserName,
      mentionEveryoneAuthorIds: mentionEveryoneAuthorIds,
      onCopy: onCopy,
      onReply: onReply,
      onForward: onForward,
      onToggleSaved: onToggleSaved,
      jumpToId: jumpToId,
      onJumped: onJumped,
      onOpenBranch: onOpenBranch,
      isBranch: isBranch,
      onEdit: onEdit,
      onDelete: onDelete,
      onReact: onReact,
      pickMoreEmoji: pickMoreEmoji,
      onOpenLink: onOpenLink,
      onOpenAttachment: onOpenAttachment,
      onEncryptionHelp: onEncryptionHelp,
      onAtBottomChanged: onAtBottomChanged,
      avatarBuilder: avatarBuilder,
      controller: controller,
    ),
    size: size,
    brightness: brightness,
    theme: theme,
  );

  testWidgets('shows a spinner while the first page loads', (tester) async {
    await pumpList(tester, messages: const [], isLoading: true);

    expect(find.byType(QuarkLoader), findsOneWidget);
    expect(find.text('No messages yet'), findsNothing);
  });

  testWidgets('renders the error the caller handed it', (tester) async {
    await pumpList(
      tester,
      messages: const [],
      error: "Couldn't load messages.",
    );

    expect(find.text("Couldn't load messages."), findsOneWidget);
    expect(find.byType(QuarkLoader), findsNothing);
    expect(find.text('No messages yet'), findsNothing);
  });

  testWidgets('retries the first page after it fails', (tester) async {
    final events = <String>[];
    await pumpList(
      tester,
      messages: const [],
      error: "Couldn't load messages.",
      onLoadOlder: () => events.add('load'),
    );

    await tester.tap(find.byKey(const ValueKey('message_list_retry')));
    await tester.pump();

    expect(events, ['load']);
  });

  testWidgets('offers no retry when the caller cannot load', (tester) async {
    await pumpList(
      tester,
      messages: const [],
      error: "Couldn't load messages.",
    );

    expect(find.byKey(const ValueKey('message_list_retry')), findsNothing);
  });

  testWidgets('says so when the channel is empty', (tester) async {
    await pumpList(tester, messages: const []);

    expect(find.text('No messages yet'), findsOneWidget);
    expect(find.byType(QuarkLoader), findsNothing);
  });

  testWidgets('draws the newest message at the bottom', (tester) async {
    await pumpList(tester);

    final newest = tester.getTopLeft(find.byKey(const ValueKey('message_m6')));
    final oldest = tester.getTopLeft(find.byKey(const ValueKey('message_m1')));
    expect(newest.dy, greaterThan(oldest.dy));
  });

  testWidgets('groups one author under one header and splits days', (
    tester,
  ) async {
    final avatars = <String>[];
    await pumpList(
      tester,
      avatarBuilder: (context, userId) {
        avatars.add(userId);
        return const SizedBox();
      },
    );

    // m1 starts ada's run, m2 joins it. The system line m3 breaks runs, so
    // bob's m4 starts one that m5 joins, and ada's m6 starts another.
    expect(inMessage('m1', find.text('Ada')), findsOneWidget);
    expect(inMessage('m2', find.text('Ada')), findsNothing);
    expect(inMessage('m4', find.text('Bob')), findsOneWidget);
    expect(inMessage('m5', find.text('Bob')), findsNothing);
    expect(inMessage('m6', find.text('Ada')), findsOneWidget);
    expect(avatars..sort(), ['ada', 'ada', 'bob']);

    expect(inMessage('m1', find.text('September 23, 2026')), findsOneWidget);
    expect(inMessage('m3', find.text('September 24, 2026')), findsOneWidget);
    expect(find.byType(Divider), findsNWidgets(4));
    for (final message in messages) {
      expect(find.byKey(ValueKey('message_${message.id}')), findsOneWidget);
    }
  });

  testWidgets('starts a new header after five quiet minutes', (tester) async {
    await pumpList(
      tester,
      messages: [
        msg('b', day1.add(const Duration(minutes: 6))),
        msg('a', day1),
      ],
    );

    expect(inMessage('a', find.text('Ada')), findsOneWidget);
    expect(inMessage('b', find.text('Ada')), findsOneWidget);
  });

  // The 48dp reaction and menu buttons used to stand beside the header as
  // well as the body, so a header soaked up part of their height and the gap
  // under a group's first message came out smaller than the rest (#2890).
  testBothViewports('spaces one author\'s run of messages evenly', (
    tester,
    size,
  ) async {
    await pumpList(
      tester,
      messages: [
        msg('c', day1.add(const Duration(minutes: 2)), body: 'three'),
        msg('b', day1.add(const Duration(minutes: 1)), body: 'two'),
        msg('a', day1, body: 'one'),
      ],
      onCopy: (_) {},
      onDelete: (_) {},
      onReact: (_, _) {},
      size: size,
    );

    Rect body(String id) =>
        tester.getRect(find.byKey(ValueKey('message_body_$id')));
    expect(inMessage('a', find.text('Ada')), findsOneWidget);
    expect(inMessage('b', find.text('Ada')), findsNothing);
    expect(body('b').top - body('a').bottom, body('c').top - body('b').bottom);
  });

  testWidgets('draws the special lines their own way', (tester) async {
    await pumpList(
      tester,
      messages: [
        msg(
          'u',
          day2.add(const Duration(minutes: 3)),
          kind: ChatMessageKind.system,
          body: 'Eve joined',
          isUnverified: true,
        ),
        ...messages,
      ],
    );

    expect(
      inMessage('m3', find.text('The channel key was rotated')),
      findsOneWidget,
    );
    expect(
      inMessage('m3', find.byIcon(QuarkIcons.info_outline)),
      findsOneWidget,
    );
    expect(
      inMessage('u', find.text('Eve joined (unverified)')),
      findsOneWidget,
    );
    expect(
      inMessage('u', find.byIcon(QuarkIcons.warning_amber)),
      findsOneWidget,
    );
    expect(
      inMessage('m5', find.text('Waiting for the key to read this message')),
      findsOneWidget,
    );
    expect(
      inMessage('m6', find.text('This message was deleted')),
      findsOneWidget,
    );
    expect(inMessage('m6', find.text('hello')), findsNothing);
  });

  testWidgets('unverified lines take the warning color', (tester) async {
    await pumpList(
      tester,
      messages: [
        msg(
          'u',
          day1,
          kind: ChatMessageKind.system,
          body: 'Eve joined',
          isUnverified: true,
        ),
      ],
    );

    final text = tester.widget<Text>(find.text('Eve joined (unverified)'));
    expect(text.style?.color, QuarkTokens.dark.warning);
  });

  testWidgets('asks for older messages from the load button', (tester) async {
    final events = <String>[];
    await pumpList(
      tester,
      hasMore: true,
      onLoadOlder: () => events.add('older'),
    );

    await tester.tap(find.byKey(const ValueKey('message_list_load_older')));
    await tester.pump();

    expect(events, ['older']);
  });

  testWidgets('shows progress at the top while older ones load', (
    tester,
  ) async {
    await pumpList(tester, hasMore: true, isLoading: true);

    expect(find.byType(QuarkLoader), findsOneWidget);
    expect(find.byKey(const ValueKey('message_list_load_older')), findsNothing);
    expect(find.byKey(const ValueKey('message_m1')), findsOneWidget);
  });

  testWidgets('retries older messages after an error', (tester) async {
    final events = <String>[];
    await pumpList(
      tester,
      hasMore: true,
      error: "Couldn't load older messages.",
      onLoadOlder: () => events.add('older'),
    );

    expect(find.text("Couldn't load older messages."), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('message_list_retry')));
    await tester.pump();

    expect(events, ['older']);
  });

  testWidgets('offers nothing older at the start of the channel', (
    tester,
  ) async {
    await pumpList(tester);

    expect(find.byKey(const ValueKey('message_list_load_older')), findsNothing);
    expect(find.byKey(const ValueKey('message_list_retry')), findsNothing);
  });

  testWidgets('asks for older messages when scrolled near the top', (
    tester,
  ) async {
    var asked = 0;
    final many = [
      for (var i = 59; i >= 0; i--)
        msg(
          '$i',
          day1.add(Duration(minutes: i)),
          author: i.isEven ? 'ada' : 'bob',
        ),
    ];
    await pumpList(
      tester,
      messages: many,
      hasMore: true,
      onLoadOlder: () => asked++,
    );
    expect(asked, 0);

    await tester.drag(find.byType(ListView), const Offset(0, 10000));
    await tester.pumpAndSettle();

    expect(asked, greaterThan(0));
  });

  group('message menu (#2631)', () {
    Finder key(String value) => find.byKey(ValueKey(value));

    /// Quark's theme on macOS, for the pointer presentation: the three-dot
    /// button and `showQuarkMenu`. `flutter test` runs as Android, which is
    /// the touch one.
    final pointer = QuarkTheme.from(
      QuarkThemeColor.classic.tokensFor(Brightness.dark),
      Brightness.dark,
    ).copyWith(platform: TargetPlatform.macOS);

    /// Opens [id]'s menu from its button, says whether it offers Delete, and
    /// closes it again.
    Future<bool> offersDelete(WidgetTester tester, String id) async {
      if (key('message_menu_$id').evaluate().isEmpty) return false;
      await tester.tap(key('message_menu_$id'));
      await tester.pumpAndSettle();
      final offered = key('message_delete_$id').evaluate().isNotEmpty;
      await tester.tapAt(const Offset(1, 1));
      await tester.pumpAndSettle();
      return offered;
    }

    testWidgets('a long press opens the menu and Copy calls back', (
      tester,
    ) async {
      final copied = <String>[];
      await pumpList(tester, onCopy: copied.add);
      expect(find.byType(SelectionArea), findsNothing);

      await tester.longPress(key('message_body_m4'));
      await tester.pumpAndSettle();
      expect(find.text('Copy text'), findsOneWidget);
      // Nobody passed onReact or onDelete.
      expect(find.text('Add reaction'), findsNothing);
      expect(find.text('Delete'), findsNothing);

      await tester.tap(key('message_copy_m4'));
      await tester.pumpAndSettle();
      expect(copied, ['m4']);
      expect(find.text('Copy text'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('Edit is on the user\'s own text messages alone (#2426)', (
      tester,
    ) async {
      final edited = <String>[];
      await pumpList(
        tester,
        messages: [
          msg('u1', day2, author: 'ada', body: 'garbled', isUnverified: true),
          ...messages,
        ],
        currentUserId:
            'ada', // Every permission still grants no edit of someone else's.
        permissions: ChatPermission.values.toSet(),
        onCopy: (_) {},
        onEdit: edited.add,
      );

      Future<bool> offersEdit(String id) async {
        await tester.longPress(key('message_body_$id'));
        await tester.pumpAndSettle();
        final offered = key('message_edit_$id').evaluate().isNotEmpty;
        await tester.tapAt(const Offset(1, 1));
        await tester.pumpAndSettle();
        return offered;
      }

      expect(await offersEdit('m4'), isFalse);
      expect(await offersEdit('u1'), isFalse);
      expect(await offersEdit('m2'), isTrue);

      await tester.longPress(key('message_body_m2'));
      await tester.pumpAndSettle();
      await tester.tap(key('message_edit_m2'));
      await tester.pumpAndSettle();
      expect(edited, ['m2']);
    });

    testWidgets('an edited message says so under its body', (tester) async {
      await pumpList(
        tester,
        messages: [
          ChatMessageItem(
            id: 'e1',
            authorId: 'ada',
            authorName: 'Ada',
            sentAt: day2,
            body: 'Dinner at 6, traffic',
            isEdited: true,
          ),
          ...messages,
        ],
      );

      expect(key('message_edited_e1'), findsOneWidget);
      expect(find.text('(edited)'), findsOneWidget);
    });

    testWidgets('Reply needs send_messages and calls back (#2426)', (
      tester,
    ) async {
      final replied = <String>[];
      Future<bool> offersReply(Set<ChatPermission> permissions) async {
        await pumpList(
          tester,
          permissions: permissions,
          onCopy: (_) {},
          onReply: replied.add,
        );
        await tester.longPress(key('message_body_m4'));
        await tester.pumpAndSettle();
        final offered = key('message_reply_m4').evaluate().isNotEmpty;
        if (offered) {
          await tester.tap(key('message_reply_m4'));
        } else {
          await tester.tapAt(const Offset(1, 1));
        }
        await tester.pumpAndSettle();
        return offered;
      }

      expect(await offersReply({ChatPermission.readMessages}), isFalse);
      expect(
        await offersReply({
          ChatPermission.readMessages,
          ChatPermission.sendMessages,
        }),
        isTrue,
      );
      expect(replied, ['m4']);
    });

    testWidgets('a reply quotes its message, or a placeholder', (tester) async {
      await pumpList(
        tester,
        messages: [
          ChatMessageItem(
            id: 'r2',
            authorId: 'bob',
            authorName: 'Bob',
            sentAt: day2.add(const Duration(minutes: 40)),
            body: 'it was deleted?',
            quote: const ChatQuoteItem(messageId: 'm6', authorName: 'Ada'),
          ),
          ChatMessageItem(
            id: 'r1',
            authorId: 'bob',
            authorName: 'Bob',
            sentAt: day2.add(const Duration(minutes: 30)),
            body: 'yes, 10am',
            quote: const ChatQuoteItem(
              messageId: 'm2',
              authorName: 'Ada',
              text: 'still me',
            ),
          ),
          ...messages,
        ],
      );

      expect(
        find.descendant(
          of: key('message_quote_r1'),
          matching: find.text('still me'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: key('message_quote_r2'),
          matching: find.text('Original message unavailable'),
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });

    Color? tintOf(WidgetTester tester, String id) =>
        (tester.widget<DecoratedBox>(key('message_menu_open_$id')).decoration
                as BoxDecoration)
            .color;

    testWidgets('a quote goes to its message far back, and tints it', (
      tester,
    ) async {
      final many = [
        ChatMessageItem(
          id: 'reply',
          authorId: 'bob',
          authorName: 'Bob',
          sentAt: day2,
          body: 'this one',
          quote: const ChatQuoteItem(messageId: '3', text: 'hello'),
        ),
        for (var i = 59; i >= 0; i--)
          msg('$i', day1.add(Duration(minutes: i)), body: 'line $i'),
      ];
      await pumpList(tester, messages: many);
      expect(key('message_body_3'), findsNothing);

      await tester.tap(key('message_quote_reply'));
      await tester.pumpAndSettle();

      expect(key('message_body_3'), findsOneWidget);
      expect(tintOf(tester, '3'), isNotNull);
      await tester.pump(QuarkMessageList.highlightDuration);
      expect(tintOf(tester, '3'), isNull);
    });

    testWidgets('a quote of an unloaded message loads older pages first', (
      tester,
    ) async {
      final reply = ChatMessageItem(
        id: 'reply',
        authorId: 'bob',
        authorName: 'Bob',
        sentAt: day2,
        body: 'this one',
        quote: const ChatQuoteItem(messageId: 'old'),
      );
      var asked = 0;
      Widget list(List<ChatMessageItem> shown, {bool hasMore = true}) =>
          QuarkMessageList(
            messages: shown,
            hasMore: hasMore,
            onLoadOlder: () => asked++,
          );
      await pumpAt(tester, list([reply, ...messages]));

      await tester.tap(key('message_quote_reply'));
      await tester.pumpAndSettle();
      expect(asked, greaterThan(0));

      await pumpAt(
        tester,
        list([
          reply,
          ...messages,
          msg('old', day1.subtract(const Duration(days: 1)), body: 'way back'),
        ], hasMore: false),
      );
      await tester.pumpAndSettle();
      expect(tintOf(tester, 'old'), isNotNull);
      await tester.pump(QuarkMessageList.highlightDuration);
    });

    testBothViewports('a right-click opens the menu at the pointer', (
      tester,
      size,
    ) async {
      await pumpList(tester, onCopy: (_) {}, theme: pointer, size: size);

      final at = tester.getCenter(key('message_body_m2'));
      await tester.tapAt(at, buttons: kSecondaryButton);
      await tester.pumpAndSettle();

      final entry = tester.getRect(key('message_copy_m2'));
      expect(entry.top, lessThan(at.dy + 40));
      expect(entry.bottom, greaterThan(at.dy - 40));
      expect(tester.takeException(), isNull);
    });

    testWidgets('the menu button opens it from the keyboard', (tester) async {
      final copied = <String>[];
      await pumpList(tester, onCopy: copied.add, theme: pointer);

      Focus.of(
        tester.element(find.byIcon(QuarkIcons.more_vert).first),
      ).requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.text('Copy text'), findsOneWidget);

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(copied, hasLength(1));
    });

    testBothViewports('the menu and add-reaction glyphs share a center line', (
      tester,
      size,
    ) async {
      await pumpList(
        tester,
        permissions: ChatPermissionPreset.member.permissions,
        onReact: (_, _) {},
        theme: pointer,
        size: size,
      );
      Finder glyph(String id) =>
          find.descendant(of: key(id), matching: find.byType(Icon));

      expect(
        tester.getSize(key('message_menu_m4')),
        tester.getSize(key('message_react_m4')),
      );
      expect(
        tester.getCenter(glyph('message_menu_m4')).dy,
        tester.getCenter(glyph('message_react_m4')).dy,
      );
    });

    testWidgets('Add reaction offers the emoji and fires onReact', (
      tester,
    ) async {
      final events = <String>[];
      await pumpList(
        tester,
        permissions: ChatPermissionPreset.member.permissions,
        onReact: (id, emoji) => events.add('$id $emoji'),
        theme: pointer,
      );

      await tester.tap(key('message_menu_m4'));
      await tester.pumpAndSettle();
      await tester.tap(key('message_menu_react_m4'));
      await tester.pumpAndSettle();
      for (final emoji in ['👍', '❤️', '😂', '😮', '😢', '🎉']) {
        expect(key('message_menu_react_m4_$emoji'), findsOneWidget);
      }
      await tester.tap(key('message_menu_react_m4_🎉'));
      await tester.pumpAndSettle();

      expect(events, ['m4 🎉']);
      expect(tester.takeException(), isNull);
    });

    testWidgets('More emoji opens the picker and a dismissal sends nothing', (
      tester,
    ) async {
      final events = <String>[];
      await pumpList(
        tester,
        permissions: ChatPermissionPreset.member.permissions,
        onReact: (id, emoji) => events.add('$id $emoji'),
        theme: pointer,
      );

      await tester.tap(key('message_menu_m4'));
      await tester.pumpAndSettle();
      await tester.tap(key('message_menu_react_m4'));
      await tester.pumpAndSettle();
      expect(key('message_menu_react_m4_more'), findsOneWidget);
      for (final emoji in ['👍', '❤️', '😂', '😮', '😢', '🎉']) {
        expect(key('message_menu_react_m4_$emoji'), findsOneWidget);
      }

      await tester.tap(key('message_menu_react_m4_more'));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('message_emoji_search_m4')),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const ValueKey('message_emoji_close_m4')));
      await tester.pumpAndSettle();
      expect(events, isEmpty);

      await tester.tap(key('message_menu_m4'));
      await tester.pumpAndSettle();
      await tester.tap(key('message_menu_react_m4'));
      await tester.pumpAndSettle();
      await tester.tap(key('message_menu_react_m4_more'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('message_emoji_search_m4')),
        'party popper',
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('message_react_m4_🎉')));
      await tester.pumpAndSettle();
      expect(events, ['m4 🎉']);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a viewer without add_reactions gets no Add reaction', (
      tester,
    ) async {
      await pumpList(
        tester,
        permissions: ChatPermissionPreset.viewer.permissions,
        onCopy: (_) {},
        onReact: (_, _) {},
        theme: pointer,
      );

      await tester.tap(key('message_menu_m4'));
      await tester.pumpAndSettle();
      expect(find.text('Copy text'), findsOneWidget);
      expect(find.text('Add reaction'), findsNothing);
    });

    testWidgets('a moderator may delete any text message', (tester) async {
      final deleted = <String>[];
      await pumpList(
        tester,
        permissions: ChatPermissionPreset.moderator.permissions,
        currentUserId: 'ada',
        onDelete: deleted.add,
        theme: pointer,
      );

      expect(await offersDelete(tester, 'm2'), isTrue);
      expect(await offersDelete(tester, 'm4'), isTrue);

      await tester.tap(key('message_menu_m4'));
      await tester.pumpAndSettle();
      expect(
        tester.widget<Text>(find.text('Delete')).style?.color,
        QuarkTokens.dark.error,
      );
      await tester.tap(key('message_delete_m4'));
      await tester.pumpAndSettle();
      expect(deleted, ['m4']);
    });

    testWidgets('without delete_messages only the author may delete', (
      tester,
    ) async {
      await pumpList(
        tester,
        permissions: ChatPermissionPreset.member.permissions,
        currentUserId: 'ada',
        onCopy: (_) {},
        onDelete: (_) {},
        theme: pointer,
      );

      expect(await offersDelete(tester, 'm2'), isTrue);
      expect(await offersDelete(tester, 'm4'), isFalse);
    });

    testWidgets('a viewer sees no delete on anyone else\'s message', (
      tester,
    ) async {
      await pumpList(
        tester,
        permissions: ChatPermissionPreset.viewer.permissions,
        currentUserId: 'cy',
        onCopy: (_) {},
        onDelete: (_) {},
        theme: pointer,
      );

      expect(await offersDelete(tester, 'm2'), isFalse);
      expect(await offersDelete(tester, 'm4'), isFalse);
    });

    testWidgets('deleted, waiting and system lines have no menu', (
      tester,
    ) async {
      await pumpList(
        tester,
        permissions: ChatPermissionPreset.owner.permissions,
        currentUserId: 'ada',
        onCopy: (_) {},
        onDelete: (_) {},
        onReact: (_, _) {},
        theme: pointer,
      );

      for (final id in ['m3', 'm5', 'm6']) {
        expect(key('message_menu_$id'), findsNothing);
        final at = tester.getCenter(key('message_$id'));
        await tester.longPressAt(at);
        await tester.pumpAndSettle();
        await tester.tapAt(at, buttons: kSecondaryButton);
        await tester.pumpAndSettle();
        expect(find.byType(PopupMenuItem<int>), findsNothing);
      }
      expect(key('message_menu_m4'), findsOneWidget);
    });

    group('on a desktop platform', () {
      const desktop = TargetPlatformVariant({
        TargetPlatform.macOS,
        TargetPlatform.windows,
        TargetPlatform.linux,
      });
      final linked = [
        msg('m1', day1, body: 'some words to select https://a.com/x'),
      ];

      Iterable<RenderParagraph> selected(WidgetTester tester) => tester
          .renderObjectList<RenderParagraph>(
            find.descendant(
              of: key('message_body_m1'),
              matching: find.byType(RichText),
            ),
          )
          .where((paragraph) => paragraph.selections.isNotEmpty);

      testWidgets('dragging the mouse selects message text', (tester) async {
        await pumpList(tester, messages: linked, onCopy: (_) {});
        expect(selected(tester), isEmpty);

        final body = tester.getRect(key('message_body_m1'));
        final gesture = await tester.startGesture(
          body.centerLeft + const Offset(2, 0),
          kind: PointerDeviceKind.mouse,
        );
        await tester.pump();
        await gesture.moveTo(body.centerLeft + const Offset(90, 0));
        await tester.pump();
        await gesture.up();
        await tester.pumpAndSettle();

        final selection = selected(tester).single.selections.single;
        printOnFailure('$selection');
        expect(selection.isCollapsed, isFalse);
        // The drag was the selection's: it opened nothing.
        expect(find.byType(PopupMenuItem<int>), findsNothing);
      }, variant: desktop);

      testWidgets('a right-click opens the menu, not a toolbar', (
        tester,
      ) async {
        final copied = <String>[];
        await pumpList(tester, messages: linked, onCopy: copied.add);

        await tester.tap(
          key('message_body_m1'),
          buttons: kSecondaryButton,
          kind: PointerDeviceKind.mouse,
        );
        await tester.pumpAndSettle();
        expect(find.byType(AdaptiveTextSelectionToolbar), findsNothing);

        await tester.tap(key('message_copy_m1'));
        await tester.pumpAndSettle();
        expect(copied, ['m1']);
      }, variant: desktop);

      testWidgets('a long press is not the menu\'s', (tester) async {
        await pumpList(tester, messages: linked, onCopy: (_) {});

        await tester.longPress(key('message_body_m1'));
        await tester.pumpAndSettle();

        expect(find.byType(PopupMenuItem<int>), findsNothing);
        expect(key('message_menu_m1'), findsOneWidget);
      }, variant: desktop);

      // Flutter web's semantics layer swallows the clicks on a node with a tap
      // action, so text under one cannot be selected or deselected.
      testWidgets('a message is not announced as clickable', (tester) async {
        final semantics = tester.ensureSemantics();
        await pumpList(tester, onCopy: (_) {});

        SemanticsNode? node = tester.getSemantics(find.text('morning'));
        while (node != null) {
          expect(
            node.getSemanticsData().hasAction(SemanticsAction.tap),
            isFalse,
          );
          node = node.parent;
        }
        semantics.dispose();
      }, variant: desktop);

      // In a browser a click goes to the tap action of the node it lands on. A
      // part whose node merges into the message's gives it to the whole row.
      ChatMessageItem withPart({
        List<ChatReactionItem> reactions = const [],
        List<ChatAttachmentItem> attachments = const [],
        ChatQuoteItem? quote,
        ChatLinkPreviewItem? linkPreview,
        ChatBranchItem? branch,
      }) => ChatMessageItem(
        id: 'p1',
        authorId: 'ada',
        authorName: 'Ada',
        sentAt: day1,
        body: 'plain words',
        reactions: reactions,
        attachments: attachments,
        quote: quote,
        linkPreview: linkPreview,
        branch: branch,
      );
      for (final (part, item) in [
        (
          'reaction',
          withPart(
            reactions: const [
              ChatReactionItem(emoji: '👍', count: 1, reactedByMe: false),
            ],
          ),
        ),
        (
          'quote',
          withPart(
            quote: const ChatQuoteItem(
              messageId: 'm1',
              authorName: 'Bob',
              text: 'quoted',
            ),
          ),
        ),
        (
          'link preview',
          withPart(
            linkPreview: ChatLinkPreviewItem(
              url: Uri.parse('https://a.com/x'),
              title: 'A page',
            ),
          ),
        ),
        (
          'file',
          withPart(
            attachments: const [
              ChatAttachmentItem(
                id: 'a1',
                name: 'notes.pdf',
                mime: 'application/pdf',
                size: 10,
                kind: ChatAttachmentKind.file,
              ),
            ],
          ),
        ),
        (
          'side conversation',
          withPart(branch: ChatBranchItem(replyCount: 1, lastReplyAt: day1)),
        ),
      ]) {
        testWidgets('a $part does not make its whole message clickable', (
          tester,
        ) async {
          final semantics = tester.ensureSemantics();
          await pumpList(
            tester,
            messages: [item],
            permissions: ChatPermissionPreset.moderator.permissions,
            currentUserId: 'ada',
            onReact: (_, _) {},
            onOpenLink: (_) {},
            onOpenAttachment: (_, _) {},
            onOpenBranch: (_) {},
          );

          SemanticsNode? node = tester.getSemantics(find.text('plain words'));
          while (node != null) {
            expect(
              node.getSemanticsData().hasAction(SemanticsAction.tap),
              isFalse,
              reason: '${node.getSemanticsData()}',
            );
            node = node.parent;
          }
          semantics.dispose();
        }, variant: desktop);
      }

      testWidgets('only the reaction itself answers a click', (tester) async {
        final reacted = <String>[];
        await pumpList(
          tester,
          messages: [
            withPart(
              reactions: const [
                ChatReactionItem(emoji: '👍', count: 1, reactedByMe: false),
              ],
            ),
          ],
          onReact: (_, emoji) => reacted.add(emoji),
        );
        final chip = tester.getRect(
          find.byKey(const ValueKey('message_reaction_p1_👍')),
        );

        await tester.tapAt(chip.topCenter - const Offset(0, 4));
        await tester.tapAt(chip.bottomCenter + const Offset(0, 4));
        await tester.pump();
        expect(reacted, isEmpty);

        await tester.tapAt(chip.center);
        await tester.pump();
        expect(reacted, ['👍']);
      }, variant: desktop);

      testWidgets('a link still opens inside the selection area', (
        tester,
      ) async {
        final opened = <Uri>[];
        await pumpList(tester, messages: linked, onOpenLink: opened.add);
        expect(find.byType(SelectionArea), findsOneWidget);

        await tester.tapOnText(find.textRange.ofSubstring('https://a.com/x'));
        await tester.pump();

        expect(opened, [Uri.parse('https://a.com/x')]);
      }, variant: desktop);

      testWidgets('a double-click opens a link once', (tester) async {
        final opened = <Uri>[];
        final link = Uri.parse('https://a.com/x');
        await pumpList(
          tester,
          messages: [
            msg(
              'm1',
              day1,
              body: 'see https://a.com/x',
              linkPreview: ChatLinkPreviewItem(url: link, title: 'A page'),
            ),
          ],
          onOpenLink: opened.add,
        );
        final text = tester.getRect(key('message_body_m1')).centerRight;

        for (final at in [
          text - const Offset(20, 0),
          tester.getCenter(find.text('A page')),
        ]) {
          opened.clear();
          await tester.tapAt(at, kind: PointerDeviceKind.mouse);
          expect(opened, [link], reason: 'the first click opens it at once');
          // As slow as a system's double-click gets.
          await tester.pump(const Duration(milliseconds: 450));
          await tester.tapAt(at, kind: PointerDeviceKind.mouse);
          await tester.pump(const Duration(milliseconds: 450));
          await tester.tapAt(at, kind: PointerDeviceKind.mouse);
          expect(opened, [link]);

          await tester.pump(const Duration(seconds: 1));
          await tester.tapAt(at, kind: PointerDeviceKind.mouse);
          expect(opened, [link, link]);
          await tester.pump(const Duration(seconds: 1));
        }
      }, variant: desktop);

      group('selecting with clicks', () {
        final items = [
          msg('m3', day1, body: 'third words'),
          msg('m2', day1, body: 'a much longer first line\nshort'),
          msg('m1', day1, body: 'first words'),
        ];

        /// The selected text of every paragraph, top to bottom.
        List<String> selection(WidgetTester tester) => [
          for (final paragraph in tester.renderObjectList<RenderParagraph>(
            find.byType(RichText),
          ))
            for (final range in paragraph.selections)
              if (!range.isCollapsed)
                paragraph.text.toPlainText().substring(range.start, range.end),
        ];

        Future<void> clicks(WidgetTester tester, Offset at, int count) async {
          for (var i = 0; i < count; i++) {
            await tester.tapAt(at, kind: PointerDeviceKind.mouse);
            await tester.pump(const Duration(milliseconds: 80));
          }
        }

        Future<void> settle(WidgetTester tester) =>
            tester.pump(const Duration(seconds: 1));

        testWidgets('a double-click on blank space selects nothing', (
          tester,
        ) async {
          await pumpList(tester, messages: items);
          final first = tester.getRect(key('message_body_m1'));
          final second = tester.getRect(key('message_body_m2'));
          final blanks = {
            'beside the text': first.centerRight + const Offset(40, 0),
            'just under the text': first.bottomCenter + const Offset(0, 4),
            'between messages': Offset(first.left + 5, second.top - 3),
            'beside a short line': second.bottomRight - const Offset(8, 5),
            'above the messages': const Offset(200, 20),
          };
          for (final MapEntry(key: where, value: at) in blanks.entries) {
            for (final count in [2, 3]) {
              await clicks(tester, at, count);
              expect(selection(tester), isEmpty, reason: '$count, $where');
              await settle(tester);
            }
          }
        }, variant: desktop);

        testWidgets('a double-click selects a word and a click clears it', (
          tester,
        ) async {
          await pumpList(tester, messages: items);
          final body = tester.getRect(key('message_body_m1'));

          for (final (at, word) in [
            (body.centerLeft + const Offset(3, 0), 'first'),
            // The far half of the last letter.
            (body.centerRight - const Offset(2, 0), 'words'),
          ]) {
            await clicks(tester, at, 2);
            expect(selection(tester), [word]);
            await settle(tester);

            await clicks(tester, body.centerRight + const Offset(40, 0), 1);
            expect(selection(tester), isEmpty);
            await settle(tester);
          }

          await clicks(tester, body.center, 3);
          expect(selection(tester), ['first words']);
        }, variant: desktop);

        testWidgets('a drag from blank space selects across messages', (
          tester,
        ) async {
          await pumpList(tester, messages: items);
          final gesture = await tester.startGesture(
            tester.getRect(key('message_body_m1')).topLeft - const Offset(9, 0),
            kind: PointerDeviceKind.mouse,
          );
          await tester.pump();
          final end = tester.getRect(key('message_body_m3')).centerRight;
          for (var i = 0; i < 2; i++) {
            await gesture.moveTo(end + Offset(30.0 + i, 0));
            await tester.pump();
          }
          await gesture.up();
          await tester.pump();

          expect(
            selection(tester),
            containsAll([
              'first words',
              'a much longer first line\nshort',
              'third words',
            ]),
          );
        }, variant: desktop);
      });
    });

    group('on a touch platform (#4052)', () {
      Finder contextMenu() => find.byType(ChatMessageContextMenu);

      Widget list(List<String> events, {List<ChatMessageItem>? items}) =>
          QuarkMessageList(
            messages: items ?? messages,
            permissions: ChatPermissionPreset.moderator.permissions,
            currentUserId: 'ada',
            onCopy: (id) => events.add('copy $id'),
            onDelete: (id) => events.add('delete $id'),
            onReact: (id, emoji) => events.add('react $id $emoji'),
          );

      /// Expects the bar, the copy and every action of [id]'s menu to lie
      /// on screen, above [floor].
      void expectAllAbove(WidgetTester tester, String id, double floor) {
        for (final part in [
          'message_menu_react_${id}_👍',
          'message_menu_react_${id}_more',
          'message_context_copy_$id',
          'message_copy_$id',
          'message_delete_$id',
        ]) {
          final rect = tester.getRect(key(part));
          expect(rect.top, greaterThanOrEqualTo(0), reason: '$part $rect');
          expect(rect.bottom, lessThanOrEqualTo(floor), reason: '$part $rect');
        }
      }

      testWidgets('a long press lifts the message and shows every action', (
        tester,
      ) async {
        final events = <String>[];
        await pumpAt(tester, list(events));

        Future<void> open() async {
          await tester.longPress(key('message_body_m4'));
          await tester.pumpAndSettle();
        }

        await open();
        expect(contextMenu(), findsOneWidget);
        expect(key('message_context_copy_m4'), findsOneWidget);
        expect(key('message_context_lift_m4'), findsOneWidget);
        for (final emoji in ChatReactionPicker.choices) {
          expect(key('message_menu_react_m4_$emoji'), findsOneWidget);
        }
        expect(key('message_menu_react_m4_more'), findsOneWidget);
        expect(key('message_copy_m4'), findsOneWidget);
        expect(key('message_delete_m4'), findsOneWidget);
        // The bar replaces the pointer menu's "Add reaction".
        expect(key('message_menu_react_m4'), findsNothing);
        expect(
          tester.widget<Text>(find.text('Delete')).style?.color,
          QuarkTokens.dark.error,
        );
        expect(find.byType(BackdropFilter), findsOneWidget);

        await tester.tap(key('message_delete_m4'));
        await tester.pumpAndSettle();
        expect(events, ['delete m4']);
        expect(contextMenu(), findsNothing);

        await open();
        await tester.tap(key('message_menu_react_m4_🎉'));
        await tester.pumpAndSettle();
        await open();
        await tester.tap(key('message_copy_m4'));
        await tester.pumpAndSettle();
        expect(events, ['delete m4', 'react m4 🎉', 'copy m4']);
        expect(contextMenu(), findsNothing);

        // A tap outside closes it with nothing chosen.
        await open();
        await tester.tapAt(const Offset(1, 1));
        await tester.pumpAndSettle();
        expect(contextMenu(), findsNothing);
        expect(events, hasLength(3));
        expect(tester.takeException(), isNull);
      }, variant: TargetPlatformVariant.mobile());

      testWidgets('More emoji in the bar opens the full picker', (
        tester,
      ) async {
        final events = <String>[];
        await pumpAt(tester, list(events));

        await tester.longPress(key('message_body_m4'));
        await tester.pumpAndSettle();
        await tester.tap(key('message_menu_react_m4_more'));
        await tester.pumpAndSettle();
        expect(contextMenu(), findsNothing);
        await tester.enterText(key('message_emoji_search_m4'), 'party popper');
        await tester.pump();
        await tester.tap(key('message_react_m4_🎉'));
        await tester.pumpAndSettle();

        expect(events, ['react m4 🎉']);
      });

      testWidgets('rows have no three-dot button; a right-click is the '
          'pointer menu', (tester) async {
        await pumpAt(tester, list([]));
        expect(key('message_menu_m4'), findsNothing);

        await tester.tap(key('message_body_m4'), buttons: kSecondaryButton);
        await tester.pumpAndSettle();
        expect(find.byType(PopupMenuItem<int>), findsWidgets);
        expect(contextMenu(), findsNothing);
      }, variant: TargetPlatformVariant.mobile());

      testWidgets('a screen reader reaches every action on the row', (
        tester,
      ) async {
        final semantics = tester.ensureSemantics();
        final events = <String>[];
        await pumpAt(tester, list(events));

        final node = tester.getSemantics(key('message_menu_open_m4'));
        final actions = {
          for (final id in node.getSemanticsData().customSemanticsActionIds!)
            CustomSemanticsAction.getAction(id)!.label: id,
        };
        expect(actions.keys, ['Copy text', 'Delete', 'Add reaction']);

        for (final label in ['Copy text', 'Delete']) {
          node.owner!.performAction(
            node.id,
            SemanticsAction.customAction,
            actions[label],
          );
          await tester.pump();
        }
        expect(events, ['copy m4', 'delete m4']);

        node.owner!.performAction(
          node.id,
          SemanticsAction.customAction,
          actions['Add reaction'],
        );
        await tester.pumpAndSettle();
        expect(key('message_menu_react_m4_👍'), findsOneWidget);
        semantics.dispose();
      });

      testBothViewports('the menu fits above the keyboard', (
        tester,
        size,
      ) async {
        const keyboard = 300.0;
        tester.view.viewInsets = const FakeViewPadding(bottom: keyboard);
        // m4 newest, at the foot of the list, so its actions would fall
        // under the keyboard.
        await pumpAt(tester, list([], items: messages.sublist(2)), size: size);

        await tester.longPress(key('message_body_m4'));
        await tester.pumpAndSettle();

        expectAllAbove(tester, 'm4', size.height - keyboard);
        expect(tester.takeException(), isNull);
      });

      testBothViewports('a message taller than the screen keeps every action', (
        tester,
        size,
      ) async {
        final tall = msg('t', day2, body: List.filled(1500, 'word').join(' '));
        await pumpAt(tester, list([], items: [tall]), size: size);

        await tester.longPressAt(size.center(Offset.zero));
        await tester.pumpAndSettle();

        expectAllAbove(tester, 't', size.height);
        final scroll = tester.state<ScrollableState>(
          find.descendant(
            of: key('message_context_copy_t'),
            matching: find.byType(Scrollable),
          ),
        );
        expect(scroll.position.maxScrollExtent, greaterThan(0));
        expect(tester.takeException(), isNull);
      });

      testWidgets('reduced motion drops the lift', (tester) async {
        reduceMotion(tester);
        await pumpAt(tester, list([]));

        await tester.longPress(key('message_body_m4'));
        await tester.pumpAndSettle();

        expect(key('message_context_copy_m4'), findsOneWidget);
        expect(key('message_context_lift_m4'), findsNothing);
        expect(
          find.descendant(
            of: contextMenu(),
            matching: find.byType(ScaleTransition),
          ),
          findsNothing,
        );
        expect(
          tester.widget<Material>(key('message_context_copy_m4')).elevation,
          0,
        );
      });

      testWidgets('Remove animations drops the lift too', (tester) async {
        await pumpAt(
          tester,
          Builder(
            builder: (context) => MediaQuery(
              data: MediaQuery.of(context).copyWith(disableAnimations: true),
              child: list([]),
            ),
          ),
        );

        await tester.longPress(key('message_body_m4'));
        await tester.pumpAndSettle();

        expect(key('message_context_copy_m4'), findsOneWidget);
        expect(key('message_context_lift_m4'), findsNothing);
      });

      testWidgets('deleted, waiting and system lines open nothing', (
        tester,
      ) async {
        await pumpAt(tester, list([]));
        for (final id in ['m3', 'm5', 'm6']) {
          await tester.longPressAt(tester.getCenter(key('message_$id')));
          await tester.pumpAndSettle();
          expect(contextMenu(), findsNothing);
        }
      });
    });
  });

  testWidgets('a delegated manager gets the not-a-member pane', (tester) async {
    await pumpList(
      tester,
      isLoading: true,
      permissions: const {ChatPermission.manageMembers},
      currentUserId: 'ada',
      onDelete: (_) {},
    );

    expect(
      find.byKey(const ValueKey('message_list_not_member')),
      findsOneWidget,
    );
    expect(find.text(QuarkMessageList.notMemberText), findsOneWidget);
    expect(find.byKey(const ValueKey('message_m1')), findsNothing);
    expect(find.byType(QuarkLoader), findsNothing);
    expect(find.text('Waiting for the key to read this message'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testBothViewports('survives a thousand messages and unbroken words', (
    tester,
    size,
  ) async {
    await pumpList(
      tester,
      messages: [
        for (var i = 999; i >= 0; i--)
          msg(
            '$i',
            day1.add(Duration(minutes: i * 3)),
            author: i % 3 == 0 ? 'ada' : 'bob',
            body: i.isEven ? 'x' * 500 : 'word ' * 80,
          ),
      ],
      permissions: ChatPermissionPreset.owner.permissions,
      onDelete: (_) {},
      size: size,
    );
    expect(tester.takeException(), isNull);
  });

  group('reactions (#2426)', () {
    final reacted = [
      ChatMessageItem(
        id: 'r2',
        authorId: 'bob',
        authorName: 'Bob',
        sentAt: day2,
        kind: ChatMessageKind.deleted,
        reactions: const [ChatReactionItem(emoji: '🎉', count: 1)],
      ),
      ChatMessageItem(
        id: 'r1',
        authorId: 'ada',
        authorName: 'Ada',
        sentAt: day1,
        body: 'lunch?',
        reactions: const [
          ChatReactionItem(emoji: '👍', count: 3, reactedByMe: true),
          ChatReactionItem(emoji: '😂', count: 1),
        ],
      ),
    ];

    testWidgets('shows each emoji with its count', (tester) async {
      await pumpList(tester, messages: reacted);

      expect(inMessage('r1', find.text('👍 3')), findsOneWidget);
      expect(inMessage('r1', find.text('😂 1')), findsOneWidget);
      expect(
        tester.getSemantics(
          find.byKey(const ValueKey('message_reaction_r1_👍')),
        ),
        matchesSemantics(
          label: '👍 3, including you',
          isSelected: true,
          hasSelectedState: true,
        ),
      );
      // A deleted message draws none, and no picker without onReact.
      expect(inMessage('r2', find.text('🎉 1')), findsNothing);
      expect(find.byKey(const ValueKey('message_react_r1')), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('tapping a chip or picking an emoji fires onReact', (
      tester,
    ) async {
      final events = <String>[];
      await pumpList(
        tester,
        messages: reacted,
        permissions: ChatPermissionPreset.member.permissions,
        onReact: (id, emoji) => events.add('$id $emoji'),
      );

      await tester.tap(find.byKey(const ValueKey('message_reaction_r1_👍')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('message_react_r1')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('message_react_r1_🎉')));
      await tester.pump();

      expect(events, ['r1 👍', 'r1 🎉']);
      expect(find.byKey(const ValueKey('message_react_r2')), findsNothing);
      expect(tester.takeException(), isNull);
    }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

    testWidgets('the button\'s More emoji opens the full picker', (
      tester,
    ) async {
      final events = <String>[];
      await pumpList(
        tester,
        messages: reacted,
        permissions: ChatPermissionPreset.member.permissions,
        onReact: (id, emoji) => events.add('$id $emoji'),
      );

      await tester.tap(find.byKey(const ValueKey('message_react_r1')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('message_react_r1_👍')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('message_react_r1_more')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('message_emoji_search_r1')),
        findsOneWidget,
      );

      await tester.enterText(
        find.byKey(const ValueKey('message_emoji_search_r1')),
        'unicorn',
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('message_react_r1_🦄')));
      await tester.pumpAndSettle();
      expect(events, ['r1 🦄']);
      expect(tester.takeException(), isNull);
    }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

    testWidgets('pickMoreEmoji replaces the picker, and null sends nothing', (
      tester,
    ) async {
      final events = <String>[];
      var calls = 0;
      await pumpList(
        tester,
        messages: reacted,
        permissions: ChatPermissionPreset.member.permissions,
        onReact: (id, emoji) => events.add('$id $emoji'),
        pickMoreEmoji: (context, id) async {
          calls += 1;
          return calls == 1 ? null : '🦄';
        },
      );

      await tester.tap(find.byKey(const ValueKey('message_react_r1')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('message_react_r1_more')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('message_emoji_search_r1')),
        findsNothing,
      );
      expect(events, isEmpty);

      await tester.tap(find.byKey(const ValueKey('message_react_r1')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('message_react_r1_more')));
      await tester.pumpAndSettle();
      expect(events, ['r1 🦄']);
      expect(calls, 2);
    }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

    testBothViewports('a chip is a 48dp button a screen reader can press', (
      tester,
      size,
    ) async {
      final events = <String>[];
      await pumpList(
        tester,
        messages: reacted,
        permissions: ChatPermissionPreset.member.permissions,
        onReact: (id, emoji) => events.add('$id $emoji'),
        size: size,
      );
      final handle = tester.ensureSemantics();

      final chip = find.byKey(const ValueKey('message_reaction_r1_😂'));
      final node = tester.getSemantics(chip);
      expect(node.flagsCollection.isButton, isTrue);
      expect(node.rect.width, greaterThanOrEqualTo(48));
      expect(node.rect.height, greaterThanOrEqualTo(48));
      node.owner!.performAction(node.id, SemanticsAction.tap);
      // A tap just below the drawn chip, in its touch target, lands too.
      await tester.tapAt(tester.getBottomLeft(chip) + const Offset(4, 4));
      expect(events, ['r1 😂', 'r1 😂']);
      handle.dispose();
      await expectTapTargetGuidelines(tester);
    });

    testWidgets('a viewer without add_reactions only sees them', (
      tester,
    ) async {
      final events = <String>[];
      await pumpList(
        tester,
        messages: reacted,
        permissions: ChatPermissionPreset.viewer.permissions,
        onReact: (id, emoji) => events.add('$id $emoji'),
      );

      expect(find.byKey(const ValueKey('message_react_r1')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('message_reaction_r1_👍')));
      await tester.pump();
      expect(events, isEmpty);
    });

    testWidgets('the picker opens without animating', (tester) async {
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(reduceMotion: true);
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
      await pumpList(tester, messages: reacted, onReact: (_, _) {});

      await tester.tap(find.byKey(const ValueKey('message_react_r1')));
      await tester.pump();

      // Fully open on the first frame: the rect doesn't move once the ink
      // ripple and everything else settle.
      final item = find.byKey(const ValueKey('message_react_r1_👍'));
      final first = tester.getRect(item);
      await tester.pumpAndSettle();
      expect(tester.getRect(item), first);
    }, variant: TargetPlatformVariant.only(TargetPlatform.linux));
  });

  group('links (#2630)', () {
    List<String> urls(String text) => [
      for (final link in ChatMessageBody.linksIn(text)) link.uri.toString(),
    ];
    List<String> shown(String text) => [
      for (final link in ChatMessageBody.linksIn(text))
        text.substring(link.start, link.end),
    ];

    test('finds http, https and www addresses', () {
      expect(urls('see http://a.com/x'), ['http://a.com/x']);
      expect(urls('HTTPS://A.com/Path?q=1#f'), ['https://a.com/Path?q=1#f']);
      expect(urls('http://localhost:8080/files'), [
        'http://localhost:8080/files',
      ]);

      // www. opens as https, and is shown as written.
      expect(urls('go to www.example.org now'), ['https://www.example.org']);
      expect(shown('go to www.example.org now'), ['www.example.org']);
    });

    test('finds every address in one message', () {
      const text = 'first https://a.com then www.b.org\nand http://c.net/x';
      expect(urls(text), [
        'https://a.com',
        'https://www.b.org',
        'http://c.net/x',
      ]);
      expect(shown(text), ['https://a.com', 'www.b.org', 'http://c.net/x']);
    });

    test('leaves sentence punctuation and wrapping brackets out', () {
      expect(shown('Read https://a.com/x.'), ['https://a.com/x']);
      expect(shown('https://a.com/x, then lunch'), ['https://a.com/x']);
      expect(shown('really https://a.com/x?!'), ['https://a.com/x']);
      expect(shown('"https://a.com/x"'), ['https://a.com/x']);
      expect(shown('(see https://a.com/x)'), ['https://a.com/x']);
      expect(shown('(see https://a.com/x).'), ['https://a.com/x']);
      expect(shown('[https://a.com/x]'), ['https://a.com/x']);
      expect(shown('https://en.wikipedia.org/wiki/Foo_(bar)'), [
        'https://en.wikipedia.org/wiki/Foo_(bar)',
      ]);
      expect(shown('(https://en.wikipedia.org/wiki/Foo_(bar))'), [
        'https://en.wikipedia.org/wiki/Foo_(bar)',
      ]);
    });

    test('everything else is not a link', () {
      for (final text in [
        '',
        'no address here',
        'v1.2.3',
        'report.pdf',
        'foo.com',
        'mailto:ada@example.com',
        'ada@www.example.com',
        'javascript:alert(1)',
        'ftp://a.com/x',
        'file:///etc/passwd',
        'http://',
        'https://.',
        'www.',
        'www',
        '3www.example.com',
        'xhttp://a.com',
      ]) {
        expect(ChatMessageBody.linksIn(text), isEmpty, reason: text);
      }
    });

    const first = 'https://a.com/x';
    const second = 'www.b.org';
    final linked = [
      msg('l1', day1, body: 'see $first, or $second.\nsecond line'),
    ];

    TextSpan spanOf(WidgetTester tester, String text) {
      final rich = tester.widget<RichText>(
        find.descendant(
          of: find.byKey(const ValueKey('message_body_l1')),
          matching: find.byType(RichText),
        ),
      );
      TextSpan? found;
      rich.text.visitChildren((span) {
        if (span is TextSpan && span.text == text) found = span;
        return found == null;
      });
      return found!;
    }

    for (final (label, brightness, tokens) in [
      ('dark', Brightness.dark, QuarkTokens.dark),
      ('light', Brightness.light, QuarkTokens.light),
    ]) {
      testWidgets('$label: a link takes the primary color and an underline', (
        tester,
      ) async {
        await pumpList(
          tester,
          messages: linked,
          onOpenLink: (_) {},
          brightness: brightness,
        );

        for (final url in [first, second]) {
          final span = spanOf(tester, url);
          expect(span.style?.color, tokens.primary);
          expect(span.style?.decoration, TextDecoration.underline);
          expect(span.recognizer, isNotNull);
        }
        // The words around a link stay as written, not drawn as a link.
        expect(
          spanOf(tester, 'see ').style?.decoration,
          isNot(TextDecoration.underline),
        );
        expect(spanOf(tester, 'see ').recognizer, isNull);
        expect(
          find.text('see $first, or $second.\nsecond line'),
          findsOneWidget,
        );
      });
    }

    testWidgets('tapping a link fires onOpenLink with its address', (
      tester,
    ) async {
      final opened = <Uri>[];
      await pumpList(tester, messages: linked, onOpenLink: opened.add);

      await tester.tapOnText(find.textRange.ofSubstring(first));
      await tester.pump();
      expect(opened, [Uri.parse('https://a.com/x')]);

      await tester.tapOnText(find.textRange.ofSubstring(second));
      await tester.pump();
      expect(opened, [
        Uri.parse('https://a.com/x'),
        Uri.parse('https://www.b.org'),
      ]);
      expect(tester.takeException(), isNull);
    });

    // #4637: the preview the message carries is a card under its body, and
    // a tap on it opens the same address the link in the text does.
    testBothViewports('a preview is a card under the body that opens', (
      tester,
      size,
    ) async {
      final opened = <Uri>[];
      await pumpList(
        tester,
        messages: [
          ChatMessageItem(
            id: 'p1',
            authorId: '1',
            authorName: 'ada',
            sentAt: day1,
            body: 'read https://news.example.com/a',
            linkPreview: ChatLinkPreviewItem(
              url: Uri.parse('https://news.example.com/a'),
              title: 'A headline ' * 30,
              siteName: 'Example News',
            ),
          ),
        ],
        onOpenLink: opened.add,
        size: size,
      );

      expect(find.byKey(const ValueKey('link_preview_p1')), findsOneWidget);
      expect(find.text('Example News · news.example.com'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('link_preview_p1')));
      await tester.pump();
      expect(opened, [Uri.parse('https://news.example.com/a')]);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a link follows the message when its text changes', (
      tester,
    ) async {
      final opened = <Uri>[];
      await pumpList(tester, messages: linked, onOpenLink: opened.add);
      await pumpList(
        tester,
        messages: [msg('l1', day1, body: 'now http://c.net')],
        onOpenLink: opened.add,
      );

      await tester.tapOnText(find.textRange.ofSubstring('http://c.net'));
      await tester.pump();
      expect(opened, [Uri.parse('http://c.net')]);
    });

    testWidgets('draws no link the caller cannot open', (tester) async {
      await pumpList(tester, messages: linked);

      final body = find.byKey(const ValueKey('message_body_l1'));
      final rich = tester.widget<RichText>(
        find.descendant(of: body, matching: find.byType(RichText)),
      );
      rich.text.visitChildren((span) {
        expect((span as TextSpan).recognizer, isNull);
        expect(span.style?.decoration, isNot(TextDecoration.underline));
        return true;
      });
      expect(find.text('see $first, or $second.\nsecond line'), findsOneWidget);
    });

    testWidgets('an unverified message keeps its address plain', (
      tester,
    ) async {
      final opened = <Uri>[];
      await pumpList(
        tester,
        messages: [msg('l1', day1, body: 'see $first', isUnverified: true)],
        onOpenLink: opened.add,
      );

      final text = tester.widget<Text>(find.text('see $first'));
      expect(text.textSpan, isNull);
      expect(text.style?.color, QuarkTokens.dark.warning);
      await tester.tap(find.byKey(const ValueKey('message_body_l1')));
      await tester.pump();
      expect(opened, isEmpty);
    });

    testWidgets('a system line keeps its address plain', (tester) async {
      await pumpList(
        tester,
        messages: [
          msg('l1', day1, body: 'see $first', kind: ChatMessageKind.system),
        ],
        onOpenLink: (_) {},
      );

      expect(find.byKey(const ValueKey('message_body_l1')), findsNothing);
      expect(tester.widget<Text>(find.text('see $first')).textSpan, isNull);
    });

    testBothViewports('long lines and an unbroken address still fit', (
      tester,
      size,
    ) async {
      final long = 'https://a.com/${'segment-' * 80}end';
      final opened = <Uri>[];
      await pumpList(
        tester,
        messages: [
          msg('l2', day1.add(const Duration(minutes: 1)), body: long),
          msg(
            'l1',
            day1,
            body: 'one\ntwo $first\n\nthree ${'word ' * 60}$second',
          ),
        ],
        permissions: ChatPermissionPreset.owner.permissions,
        onDelete: (_) {},
        onReact: (_, _) {},
        onOpenLink: opened.add,
        size: size,
      );

      expect(tester.takeException(), isNull);
      // The address wrapped rather than ran off the side.
      final body = find.byKey(const ValueKey('message_body_l2'));
      expect(tester.getSize(body).width, lessThan(size.width));
      expect(tester.getSize(body).height, greaterThan(40));
      expect(ChatMessageBody.linksIn(long).single.end, long.length);
    });
  });

  // #2496: encryption lines and unverified lines offer a "(?)" that explains
  // them; other system lines don't.
  testWidgets('encryption and unverified lines offer help', (tester) async {
    final asked = <String>[];
    await pumpList(
      tester,
      messages: [
        msg('u', day2, kind: ChatMessageKind.system, isUnverified: true),
        ChatMessageItem(
          id: 'k',
          authorId: 'ada',
          authorName: 'Ada',
          sentAt: day1.add(const Duration(minutes: 1)),
          body: 'Ada set up encryption for this channel',
          kind: ChatMessageKind.system,
          isEncryptionEvent: true,
        ),
        msg('j', day1, kind: ChatMessageKind.system, body: 'Bob joined'),
      ],
      onEncryptionHelp: () => asked.add('help'),
    );

    expect(find.byKey(const ValueKey('message_help_j')), findsNothing);
    final help = find.byKey(const ValueKey('message_help_k'));
    expect(
      tester.widget<IconButton>(help).tooltip,
      QuarkMessageList.encryptionHelpTooltip,
    );
    await tester.tap(help);
    await tester.tap(find.byKey(const ValueKey('message_help_u')));
    expect(asked, ['help', 'help']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('without onEncryptionHelp no line offers help', (tester) async {
    await pumpList(
      tester,
      messages: [
        msg('u', day2, kind: ChatMessageKind.system, isUnverified: true),
      ],
    );

    expect(find.byKey(const ValueKey('message_help_u')), findsNothing);
  });

  // #2424: the caller marks a channel read only while its newest message is
  // in view, so the list says when it is.
  testWidgets('reports a short list as at the bottom after layout', (
    tester,
  ) async {
    final reports = <bool>[];
    await pumpList(
      tester,
      messages: [msg('m1', day1)],
      onAtBottomChanged: reports.add,
    );

    // No scroll happened: this is the first layout's metrics alone.
    expect(reports, isNotEmpty);
    expect(reports, everyElement(isTrue));
  });

  testWidgets('reports leaving the bottom and coming back', (tester) async {
    final reports = <bool>[];
    final controller = ScrollController();
    addTearDown(controller.dispose);
    await pumpList(
      tester,
      messages: [
        for (var i = 200; i > 0; i--)
          msg('m$i', day1.add(Duration(minutes: i)), body: 'message $i'),
      ],
      controller: controller,
      onAtBottomChanged: reports.add,
    );
    expect(reports.last, isTrue);

    controller.jumpTo(600);
    await tester.pump();
    expect(reports.last, isFalse);

    controller.jumpTo(0);
    await tester.pump();
    expect(reports.last, isTrue);
  });

  testWidgets('reports the bottom when a message arrives', (tester) async {
    final reports = <bool>[];
    Widget list(int count) => QuarkMessageList(
      messages: [
        for (var i = count; i > 0; i--)
          msg('m$i', day1.add(Duration(minutes: i)), body: 'message $i'),
      ],
      onAtBottomChanged: reports.add,
    );
    await pumpAt(tester, list(200));
    reports.clear();

    // A new message with no scroll: only the content size changed.
    await pumpAt(tester, list(201));
    expect(reports, isNotEmpty);
    expect(reports.last, isTrue);
  });

  testWidgets('reports nothing where there is no list', (tester) async {
    final reports = <bool>[];
    for (final list in [
      QuarkMessageList(messages: const [], onAtBottomChanged: reports.add),
      QuarkMessageList(
        messages: const [],
        isLoading: true,
        onAtBottomChanged: reports.add,
      ),
      QuarkMessageList(
        messages: const [],
        error: "Couldn't load messages.",
        onAtBottomChanged: reports.add,
      ),
      QuarkMessageList(
        messages: messages,
        permissions: const {ChatPermission.manageMembers},
        onAtBottomChanged: reports.add,
      ),
    ]) {
      await pumpAt(tester, list);
    }

    expect(reports, isEmpty);
  });

  // #3255: scrolled up, a new message is counted on a pill. Tapping it
  // returns to the newest message and clears the count.
  testWidgets(
    'shows the new-message count while scrolled up and clears it on tap',
    (tester) async {
      final controller = ScrollController();
      addTearDown(controller.dispose);
      final history = [
        for (var i = 40; i >= 1; i--)
          msg('m$i', day1.add(Duration(minutes: i)), body: 'message $i'),
      ];
      await pumpList(tester, messages: history, controller: controller);
      expect(find.byKey(const ValueKey('message_list_jump')), findsNothing);

      expect(controller.position.maxScrollExtent, greaterThan(0));
      controller.jumpTo(controller.position.maxScrollExtent);
      await tester.pump();
      expect(find.text('1 new message'), findsNothing);

      await pumpList(
        tester,
        messages: [
          msg(
            'm41',
            day1.add(const Duration(minutes: 41)),
            body: 'just arrived',
          ),
          ...history,
        ],
        controller: controller,
      );

      expect(find.text('1 new message'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.tap(find.byKey(const ValueKey('message_list_jump')));
      await tester.pump();

      expect(
        controller.offset,
        lessThanOrEqualTo(QuarkMessageList.atBottomTolerance),
      );
      expect(find.byKey(const ValueKey('message_list_jump')), findsNothing);
      expect(find.text('just arrived'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  // #2623: a mention of a member is drawn apart, and a message that mentions
  // the reader is highlighted.
  group('mentions', () {
    final mentioning = [
      msg('m3', day2.add(const Duration(minutes: 2)), body: 'plain words'),
      msg('m2', day2.add(const Duration(minutes: 1)), body: 'ask @Bob or @zed'),
      msg('m1', day2, author: 'bob', body: 'hey @ada, see https://a.example'),
    ];

    List<String> mentionsIn(WidgetTester tester, String id) {
      final spans = <String>[];
      tester
          .widget<Text>(
            find.descendant(
              of: find.byKey(ValueKey('message_body_$id')),
              matching: find.byType(Text),
            ),
          )
          .textSpan
          ?.visitChildren((span) {
            if (span is TextSpan && span.style?.backgroundColor != null) {
              spans.add(span.text!);
            }
            return true;
          });
      return spans;
    }

    testWidgets('draws members mentioned and highlights the reader', (
      tester,
    ) async {
      await pumpList(
        tester,
        messages: mentioning,
        mentionNames: const ['ada', 'bob'],
        currentUserName: 'ada',
        onOpenLink: (_) {},
      );

      expect(mentionsIn(tester, 'm1'), ['@ada']);
      expect(mentionsIn(tester, 'm2'), ['@Bob']);
      expect(mentionsIn(tester, 'm3'), isEmpty);
      expect(find.textRange.ofSubstring('https://a.example'), findsOneWidget);
      expect(find.byKey(const ValueKey('message_mention_m1')), findsOneWidget);
      expect(find.byKey(const ValueKey('message_mention_m2')), findsNothing);
      expect(find.byKey(const ValueKey('message_mention_m3')), findsNothing);
      expect(find.bySemanticsLabel(RegExp('Mentions you')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    // #4293: @everyone mentions the reader, but only from an author in
    // mentionEveryoneAuthorIds.
    testWidgets('@everyone reaches the reader from an allowed author', (
      tester,
    ) async {
      await pumpList(
        tester,
        messages: [
          msg('m2', day2.add(const Duration(minutes: 1)), body: '@everyone'),
          msg('m1', day2, author: 'bob', body: 'hi @everyone'),
        ],
        mentionNames: const ['ada', 'bob'],
        mentionEveryoneAuthorIds: const {'bob'},
        currentUserName: 'ada',
      );

      expect(mentionsIn(tester, 'm1'), ['@everyone']);
      expect(find.byKey(const ValueKey('message_mention_m1')), findsOneWidget);
      expect(mentionsIn(tester, 'm2'), isEmpty);
      expect(find.byKey(const ValueKey('message_mention_m2')), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('without names or a reader nothing is marked', (tester) async {
      await pumpList(tester, messages: mentioning);
      expect(mentionsIn(tester, 'm1'), isEmpty);
      expect(find.byKey(const ValueKey('message_mention_m1')), findsNothing);

      await pumpList(
        tester,
        messages: mentioning,
        mentionNames: const ['ada', 'bob'],
      );
      expect(mentionsIn(tester, 'm1'), ['@ada']);
      expect(find.byKey(const ValueKey('message_mention_m1')), findsNothing);
    });

    testWidgets('an unverified message draws no mention', (tester) async {
      await pumpList(
        tester,
        messages: [msg('m1', day2, body: 'hey @ada', isUnverified: true)],
        mentionNames: const ['ada'],
        currentUserName: 'ada',
      );

      expect(mentionsIn(tester, 'm1'), isEmpty);
      expect(find.byKey(const ValueKey('message_mention_m1')), findsNothing);
    });
  });

  // #3257: opened from the keyboard, the reaction menu left focus on its
  // button, so the arrow keys walked on to the next message's button and
  // Enter opened that row's menu instead. And the first reaction grew the row
  // upward, moving the button just used out from under the focus.
  group('reacting from the keyboard (#3257)', () {
    List<ChatMessageItem> thread(Set<String> reacted) => [
      for (var i = 6; i >= 1; i--)
        ChatMessageItem(
          id: 'k$i',
          authorId: i.isEven ? 'ada' : 'bob',
          authorName: i.isEven ? 'Ada' : 'Bob',
          sentAt: day2.add(Duration(minutes: i)),
          body: 'line $i',
          reactions: [
            if (reacted.contains('k$i'))
              const ChatReactionItem(emoji: '❤️', count: 1, reactedByMe: true),
          ],
        ),
    ];

    /// Tabs until focus is on [target]'s add-reaction button.
    Future<void> tabTo(WidgetTester tester, String target) async {
      for (var i = 0; i < 60; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        final focused = FocusManager.instance.primaryFocus?.context;
        if (focused?.findAncestorWidgetOfExactType<IconButton>()?.key ==
            ValueKey(target)) {
          return;
        }
      }
      fail('Tab never reached $target');
    }

    String? focusedMenuItem() => switch (FocusManager
        .instance
        .primaryFocus
        ?.context
        ?.findAncestorWidgetOfExactType<MenuItemButton>()
        ?.key) {
      ValueKey<String>(:final value) => value,
      _ => null,
    };

    testBothViewports(
      'the menu is the focused row\'s, and the row holds still',
      (tester, size) async {
        final reacted = <String>{};
        final events = <String>[];
        await pumpAt(
          tester,
          StatefulBuilder(
            builder: (context, setState) => QuarkMessageList(
              messages: thread(reacted),
              onReact: (id, emoji) => setState(() {
                events.add('$id $emoji');
                reacted.add(id);
              }),
            ),
          ),
          size: size,
        );
        final button = find.byKey(const ValueKey('message_react_k3'));
        final before = tester.getRect(button);

        await tabTo(tester, 'message_react_k3');
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();
        expect(focusedMenuItem(), 'message_react_k3_👍');
        // The menu stands against the button it came from.
        final first = tester.getRect(
          find.byKey(const ValueKey('message_react_k3_👍')),
        );
        final last = tester.getRect(
          find.byKey(
            ValueKey('message_react_k3_${ChatReactionPicker.choices.last}'),
          ),
        );
        final menu = first.expandToInclude(last);
        expect(
          menu.top >= before.top - 1 || menu.bottom <= before.bottom + 1,
          isTrue,
          reason: 'menu $menu is away from its button $before',
        );

        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pump();
        expect(focusedMenuItem(), 'message_react_k3_❤️');
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();

        expect(events, ['k3 ❤️']);
        expect(
          find.byKey(const ValueKey('message_reaction_k3_❤️')),
          findsOneWidget,
        );
        expect(tester.getRect(button), before);
        expect(
          FocusManager.instance.primaryFocus?.context
              ?.findAncestorWidgetOfExactType<IconButton>()
              ?.key,
          const ValueKey('message_react_k3'),
        );
        expect(tester.takeException(), isNull);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.linux),
    );

    testWidgets('a pointer opens the menu without focusing into it', (
      tester,
    ) async {
      await pumpList(tester, messages: thread(const {}), onReact: (_, _) {});

      await tester.tap(find.byKey(const ValueKey('message_react_k3')));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('message_react_k3_👍')), findsOneWidget);
      expect(focusedMenuItem(), isNull);
    }, variant: TargetPlatformVariant.only(TargetPlatform.linux));
  });

  // #3257: text ran the whole width of a desktop window.
  testBothViewports('wraps long text at a readable width', (
    tester,
    size,
  ) async {
    await pumpList(
      tester,
      messages: [msg('long', day1, body: 'word ' * 200)],
      onReact: (_, _) {},
      size: size,
    );

    final body = tester.getRect(
      find.byKey(const ValueKey('message_body_long')),
    );
    expect(body.width, lessThanOrEqualTo(ChatMessageRow.maxBodyWidth));
    // The buttons stay at the row's end, not after the text.
    expect(
      tester.getRect(find.byKey(const ValueKey('message_react_long'))).right,
      greaterThan(size.width - 120),
    );
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  testWidgets('dragging the list closes the keyboard (#4051)', (tester) async {
    final focus = FocusNode();
    addTearDown(focus.dispose);
    await pumpAt(
      tester,
      Column(
        children: [
          Expanded(
            child: QuarkMessageList(
              messages: [
                for (var i = 40; i > 0; i--)
                  msg('n$i', day1.add(Duration(minutes: i))),
              ],
            ),
          ),
          TextField(focusNode: focus),
        ],
      ),
      size: narrowViewport,
    );
    focus.requestFocus();
    await tester.pump();

    await tester.drag(find.byType(QuarkMessageList), const Offset(0, 200));
    await tester.pump();

    expect(focus.hasFocus, isFalse);
  });

  group('side conversations (#4347)', () {
    Finder key(String value) => find.byKey(ValueKey(value));

    final branched = [
      ChatMessageItem(
        id: 'b1',
        authorId: 'ada',
        authorName: 'Ada',
        sentAt: day2,
        body: 'The sink is leaking',
        branch: ChatBranchItem(
          replyCount: 3,
          lastReplyAt: DateTime.now().subtract(const Duration(hours: 2)),
        ),
      ),
      ...messages,
    ];

    testWidgets('a branched message draws its chip under it', (tester) async {
      await pumpList(tester, messages: branched, onOpenBranch: (_) {});

      expect(key('message_branch_b1'), findsOneWidget);
      expect(find.text('3 replies, last 2h ago'), findsOneWidget);
      expect(
        tester.getTopLeft(key('message_branch_b1')).dy,
        greaterThan(tester.getBottomLeft(key('message_body_b1')).dy - 1),
      );
      // Only the branched message has one.
      expect(key('message_branch_m4'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a tap on the chip opens the side conversation', (
      tester,
    ) async {
      final opened = <String>[];
      await pumpList(tester, messages: branched, onOpenBranch: opened.add);

      await tester.tap(key('message_branch_b1'));
      expect(opened, ['b1']);
    });

    testWidgets('the chip reads one reply, minutes, days and just now', (
      tester,
    ) async {
      final now = DateTime(2026, 11, 22, 12);
      String label(int count, Duration ago) => ChatBranchChip.labelFor(
        ChatBranchItem(replyCount: count, lastReplyAt: now.subtract(ago)),
        now,
      );
      expect(label(1, const Duration(seconds: 5)), '1 reply, last just now');
      expect(label(2, const Duration(minutes: 7)), '2 replies, last 7m ago');
      expect(label(9, const Duration(days: 3)), '9 replies, last 3d ago');
    });

    testWidgets('Start side conversation needs send_messages and calls back', (
      tester,
    ) async {
      final opened = <String>[];
      Future<bool> offersStart(
        Set<ChatPermission> permissions,
        String id,
      ) async {
        await pumpList(
          tester,
          messages: branched,
          permissions: permissions,
          onCopy: (_) {},
          onOpenBranch: opened.add,
        );
        await tester.longPress(key('message_body_$id'));
        await tester.pumpAndSettle();
        final offered = key('message_start_branch_$id').evaluate().isNotEmpty;
        if (offered) {
          await tester.tap(key('message_start_branch_$id'));
        } else {
          await tester.tapAt(const Offset(1, 1));
        }
        await tester.pumpAndSettle();
        return offered;
      }

      const reads = {ChatPermission.readMessages};
      const sends = {ChatPermission.readMessages, ChatPermission.sendMessages};
      expect(await offersStart(reads, 'm4'), isFalse);
      expect(await offersStart(sends, 'm4'), isTrue);
      expect(find.text('Start side conversation'), findsNothing);
      expect(opened, ['m4']);

      // A message that has one offers to open it instead.
      await tester.longPress(key('message_body_b1'));
      await tester.pumpAndSettle();
      expect(find.text('Open side conversation'), findsOneWidget);
      await tester.tapAt(const Offset(1, 1));
      await tester.pumpAndSettle();

      // A reader still opens one from its chip.
      await offersStart(reads, 'm4');
      await tester.tap(key('message_branch_b1'));
      expect(opened, ['m4', 'b1']);
    });

    testWidgets('a side conversation draws no chip and no entry', (
      tester,
    ) async {
      final opened = <String>[];
      await pumpList(
        tester,
        messages: branched,
        isBranch: true,
        onCopy: (_) {},
        onOpenBranch: opened.add,
      );

      expect(key('message_branch_b1'), findsNothing);
      await tester.longPress(key('message_body_m4'));
      await tester.pumpAndSettle();
      expect(find.text('Copy text'), findsOneWidget);
      expect(key('message_start_branch_m4'), findsNothing);
      expect(opened, isEmpty);
    });
  });

  group('forwarding (#4638)', () {
    Finder key(String value) => find.byKey(ValueKey(value));
    final pointer = QuarkTheme.from(
      QuarkThemeColor.classic.tokensFor(Brightness.dark),
      Brightness.dark,
    ).copyWith(platform: TargetPlatform.macOS);
    final withPoll = [
      ChatMessageItem(
        id: 'p1',
        authorId: 'bob',
        authorName: 'Bob',
        sentAt: day2.add(const Duration(minutes: 30)),
        kind: ChatMessageKind.poll,
        poll: const ChatPollItem(prompt: 'Lunch?', options: ['Yes', 'No']),
      ),
      msg(
        'u1',
        day2.add(const Duration(minutes: 25)),
        isUnverified: true,
        body: "This message couldn't be opened.",
      ),
      ...messages,
    ];

    testWidgets('a long press offers Forward, with a tooltip', (tester) async {
      final forwarded = <String>[];
      await pumpList(tester, onForward: forwarded.add);

      await tester.longPress(key('message_body_m4'));
      await tester.pumpAndSettle();
      expect(key('message_forward_m4'), findsOneWidget);
      expect(
        find.byTooltip('Send a copy to another channel or person'),
        findsOneWidget,
      );
      await tester.tap(key('message_forward_m4'));
      await tester.pumpAndSettle();

      expect(forwarded, ['m4']);
      expect(tester.takeException(), isNull);
    });

    testWidgets('the pointer menu offers Forward too', (tester) async {
      final forwarded = <String>[];
      await pumpList(tester, onForward: forwarded.add, theme: pointer);

      await tester.tap(key('message_menu_m2'));
      await tester.pumpAndSettle();
      expect(
        find.byTooltip('Send a copy to another channel or person'),
        findsOneWidget,
      );
      await tester.tap(key('message_forward_m2'));
      await tester.pumpAndSettle();

      expect(forwarded, ['m2']);
    });

    testWidgets(
      'polls, system lines, deleted, waiting and unopened messages have none',
      (tester) async {
        await pumpList(
          tester,
          messages: withPoll,
          onForward: (_) {},
          theme: pointer,
        );

        for (final id in ['p1', 'u1', 'm3', 'm5', 'm6']) {
          expect(key('message_menu_$id'), findsNothing, reason: id);
        }
        expect(key('message_menu_m4'), findsOneWidget);
      },
    );

    testWidgets('a forwarded copy says so above its body', (tester) async {
      await pumpList(
        tester,
        messages: [
          ChatMessageItem(
            id: 'f1',
            authorId: 'ada',
            authorName: 'Ada',
            sentAt: day2,
            body: 'Trail closes at dusk.',
            isForwarded: true,
          ),
          msg('m1', day1, body: 'first'),
        ],
      );

      expect(key('message_forwarded_f1'), findsOneWidget);
      expect(find.text('Forwarded'), findsOneWidget);
      expect(key('message_forwarded_m1'), findsNothing);
      expect(
        tester.getRect(key('message_forwarded_f1')).bottom,
        lessThanOrEqualTo(tester.getRect(key('message_body_f1')).top),
      );
      expect(tester.takeException(), isNull);
    });
  });

  group('saved messages (#3562)', () {
    Finder key(String value) => find.byKey(ValueKey(value));
    final pointer = QuarkTheme.from(
      QuarkThemeColor.classic.tokensFor(Brightness.dark),
      Brightness.dark,
    ).copyWith(platform: TargetPlatform.macOS);

    testWidgets('the menu saves a message, and takes a saved one off', (
      tester,
    ) async {
      final toggled = <String>[];
      final shown = [
        for (final m in messages)
          m.id == 'm4'
              ? ChatMessageItem(
                  id: m.id,
                  authorId: m.authorId,
                  authorName: m.authorName,
                  sentAt: m.sentAt,
                  body: m.body,
                  isSaved: true,
                )
              : m,
      ];
      await pumpList(
        tester,
        messages: shown,
        onToggleSaved: toggled.add,
        theme: pointer,
      );

      await tester.tap(key('message_menu_m2'));
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: key('message_save_m2'),
          matching: find.text('Save message'),
        ),
        findsOneWidget,
      );
      await tester.tap(key('message_save_m2'));
      await tester.pumpAndSettle();

      await tester.tap(key('message_menu_m4'));
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: key('message_save_m4'),
          matching: find.text('Remove from saved'),
        ),
        findsOneWidget,
      );
      await tester.tap(key('message_save_m4'));
      await tester.pumpAndSettle();

      expect(toggled, ['m2', 'm4']);
    });

    testWidgets('waiting, deleted and unopened messages offer no Save', (
      tester,
    ) async {
      await pumpList(
        tester,
        messages: [
          msg('u1', day2, isUnverified: true, body: 'unopened'),
          ...messages,
        ],
        onToggleSaved: (_) {},
        theme: pointer,
      );
      for (final id in ['u1', 'm5', 'm6']) {
        expect(key('message_menu_$id'), findsNothing, reason: id);
      }
    });

    testWidgets('jumpToId goes to a message far back and tints it', (
      tester,
    ) async {
      final many = [
        for (var i = 59; i >= 0; i--)
          msg('$i', day1.add(Duration(minutes: i)), body: 'line $i'),
      ];
      var jumped = 0;
      await pumpList(
        tester,
        messages: many,
        jumpToId: '3',
        onJumped: () => jumped++,
      );
      await tester.pumpAndSettle();

      expect(key('message_body_3'), findsOneWidget);
      expect(jumped, 1);
      expect(
        (tester.widget<DecoratedBox>(key('message_menu_open_3')).decoration
                as BoxDecoration)
            .color,
        isNotNull,
      );
      await tester.pump(QuarkMessageList.highlightDuration);
      expect(tester.takeException(), isNull);
    });

    testWidgets('jumpToId waits for messages, and gives up on a missing one', (
      tester,
    ) async {
      var jumped = 0;
      Widget list(List<ChatMessageItem> shown) => QuarkMessageList(
        messages: shown,
        jumpToId: 'gone',
        onJumped: () => jumped++,
      );
      await pumpAt(tester, list(const []));
      await tester.pumpAndSettle();
      expect(jumped, 0);

      await pumpAt(tester, list(messages));
      await tester.pumpAndSettle();
      expect(jumped, 1);
    });
  });

  group('in voice (#5944)', () {
    Finder key(String value) => find.byKey(ValueKey(value));
    final inVoice = ChatMessageItem(
      id: 'v1',
      authorId: 'ada',
      authorName: 'Ada',
      sentAt: day2,
      body: 'Ada is in voice',
      isInVoice: true,
    );

    testBothViewports('is a small line with a button and no author header', (
      tester,
      size,
    ) async {
      final joined = <String>[];
      await pumpList(
        tester,
        size: size,
        messages: [inVoice],
        roomButtonBuilder: (_, id) => TextButton(
          onPressed: () => joined.add(id),
          child: const Text('Join'),
        ),
      );

      expect(key('message_in_voice_v1'), findsOneWidget);
      expect(find.text('Ada is in voice'), findsOneWidget);
      expect(find.text('Ada'), findsNothing);
      expect(key('message_body_v1'), findsNothing);
      await tester.tap(find.text('Join'));
      expect(joined, ['v1']);
      expect(tester.takeException(), isNull);
    });

    testWidgets('has no button without a builder', (tester) async {
      await pumpList(tester, messages: [inVoice]);
      expect(find.text('Ada is in voice'), findsOneWidget);
      expect(find.byType(TextButton), findsNothing);
    });

    testWidgets('the author\'s next message has a header again', (
      tester,
    ) async {
      final next = ChatMessageItem(
        id: 'v2',
        authorId: 'ada',
        authorName: 'Ada',
        sentAt: day2.add(const Duration(minutes: 1)),
        body: 'come and talk',
      );
      await pumpList(tester, messages: [next, inVoice]);
      expect(find.text('Ada'), findsOneWidget);
    });

    testWidgets('can be replied to, forwarded and deleted but not edited', (
      tester,
    ) async {
      await pumpList(
        tester,
        messages: [inVoice],
        currentUserId: 'ada',
        onReply: (_) {},
        onForward: (_) {},
        onEdit: (_) {},
        onDelete: (_) {},
        theme: QuarkTheme.from(
          QuarkThemeColor.classic.tokensFor(Brightness.dark),
          Brightness.dark,
        ).copyWith(platform: TargetPlatform.macOS),
      );
      await tester.tap(key('message_menu_v1'));
      await tester.pumpAndSettle();
      expect(key('message_reply_v1'), findsOneWidget);
      expect(key('message_forward_v1'), findsOneWidget);
      expect(key('message_delete_v1'), findsOneWidget);
      expect(key('message_edit_v1'), findsNothing);
    });
  });

  group('stickers (#4410)', () {
    Finder key(String value) => find.byKey(ValueKey(value));
    final pointer = QuarkTheme.from(
      QuarkThemeColor.classic.tokensFor(Brightness.dark),
      Brightness.dark,
    ).copyWith(platform: TargetPlatform.macOS);
    final cat = ChatStickers.find('quark', 'waving-cat')!;
    final stickerMessage = ChatMessageItem(
      id: 's1',
      authorId: 'ada',
      authorName: 'Ada',
      sentAt: day2,
      body: '[Sticker: waving cat]',
      sticker: cat,
      reactions: const [ChatReactionItem(emoji: '👍', count: 1)],
    );

    testWidgets('a sticker is drawn as the picture, not its caption', (
      tester,
    ) async {
      await pumpList(tester, messages: [stickerMessage, msg('m1', day1)]);

      expect(key('message_sticker_s1'), findsOneWidget);
      expect(
        tester.getSize(key('message_sticker_s1')),
        const Size.square(ChatStickerImage.messageSize),
      );
      expect(key('message_body_s1'), findsNothing);
      expect(find.text('[Sticker: waving cat]'), findsNothing);
      // Reactions still sit under it.
      expect(key('message_reaction_s1_👍'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('an unknown sticker is a placeholder with its name', (
      tester,
    ) async {
      await pumpList(
        tester,
        messages: [
          ChatMessageItem(
            id: 's2',
            authorId: 'bob',
            authorName: 'Bob',
            sentAt: day2,
            body: '[Sticker: dancing llama]',
            sticker: const ChatStickerItem(
              pack: 'quark',
              id: 'dancing-llama',
              name: 'dancing llama',
            ),
          ),
        ],
      );

      expect(key('chat_sticker_missing_dancing-llama'), findsOneWidget);
      expect(find.text('dancing llama'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('its menu replies, reacts and deletes but has no text to copy, '
        'edit or forward', (tester) async {
      await pumpList(
        tester,
        messages: [stickerMessage],
        currentUserId: 'ada',
        onCopy: (_) {},
        onReply: (_) {},
        onForward: (_) {},
        onEdit: (_) {},
        onDelete: (_) {},
        onReact: (_, _) {},
        theme: pointer,
      );

      await tester.tap(key('message_menu_s1'));
      await tester.pumpAndSettle();

      expect(key('message_reply_s1'), findsOneWidget);
      expect(key('message_delete_s1'), findsOneWidget);
      expect(key('message_menu_react_s1'), findsOneWidget);
      expect(key('message_copy_s1'), findsNothing);
      expect(key('message_edit_s1'), findsNothing);
      expect(key('message_forward_s1'), findsNothing);
    });

    testWidgets('a reply to a sticker quotes a small picture and name', (
      tester,
    ) async {
      await pumpList(
        tester,
        messages: [
          ChatMessageItem(
            id: 'r1',
            authorId: 'bob',
            authorName: 'Bob',
            sentAt: day2.add(const Duration(minutes: 1)),
            body: 'so cute',
            quote: ChatQuoteItem(
              messageId: 's1',
              authorName: 'Ada',
              text: 'waving cat',
              sticker: cat,
            ),
          ),
          stickerMessage,
        ],
      );

      final quote = key('message_quote_r1');
      expect(quote, findsOneWidget);
      expect(
        find.descendant(of: quote, matching: find.text('waving cat')),
        findsOneWidget,
      );
      final thumbnail = find.descendant(
        of: quote,
        matching: find.byType(ChatStickerImage),
      );
      expect(thumbnail, findsOneWidget);
      expect(tester.getSize(thumbnail), const Size.square(36));
      expect(tester.takeException(), isNull);
    });
  });

  // #5386: a label sits between the name and the time and gives way to both.
  testBothViewports('shows the author label beside the name', (
    tester,
    size,
  ) async {
    await pumpList(
      tester,
      messages: [
        ChatMessageItem(
          id: 'm1',
          authorId: 'bob',
          authorName: 'Bartholomew Montgomery-Smith III',
          authorLabel: 'Treasurer of everything we own',
          sentAt: DateTime(2026, 9, 25, 10),
          body: 'hello',
        ),
      ],
      size: size,
    );

    final name = tester.getRect(find.text('Bartholomew Montgomery-Smith III'));
    final label = tester.getRect(find.text('Treasurer of everything we own'));
    expect(label.left, greaterThan(name.right));
    expect(label.right, lessThan(size.width));
    expect(
      find.bySemanticsLabel(RegExp('Label: Treasurer of everything we own')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  group('your own messages (#5985)', () {
    final thread = [
      msg('own', day1.add(const Duration(minutes: 1)), body: 'on my way'),
      msg('theirs', day1, author: 'bob', body: 'are you here'),
    ];

    testBothViewports('stand at the end on a tint, with your picture', (
      tester,
      size,
    ) async {
      await pumpList(
        tester,
        messages: thread,
        currentUserId: 'ada',
        size: size,
      );

      final bubble = find.byKey(const ValueKey('message_own_own'));
      expect(bubble, findsOneWidget);
      expect(find.byKey(const ValueKey('message_own_theirs')), findsNothing);
      final avatars = find.byType(QuarkAvatar);
      final own = tester.getRect(inMessage('own', avatars));
      final theirs = tester.getRect(inMessage('theirs', avatars));
      expect(size.width - own.right, theirs.left);
      expect(tester.getRect(bubble).right, lessThan(own.left));
      expect(tester.getRect(bubble).left, greaterThan(theirs.right));
      expect(tester.takeException(), isNull);
    });

    testWidgets('no reader, no side', (tester) async {
      await pumpList(tester, messages: thread);
      expect(find.byKey(const ValueKey('message_own_own')), findsNothing);
    });

    for (final themeColor in QuarkThemeColor.presets) {
      test('are readable in ${themeColor.storageValue}', () {
        for (final brightness in Brightness.values) {
          for (final highContrast in [false, true]) {
            final tokens = themeColor.tokensFor(
              brightness,
              highContrast: highContrast,
            );
            final on = tokens.onOwnMessage;
            for (final color in [
              on.foreground,
              on.mutedForeground,
              on.secondaryForeground,
              on.primary,
              on.warning,
            ]) {
              expect(
                contrastRatio(color, tokens.ownMessage),
                greaterThanOrEqualTo(4.5),
                reason: '$color, $brightness, high contrast $highContrast',
              );
            }
          }
        }
      });
    }
  });

  // #5985: the button made every message 48dp tall. A finger holds the
  // message, whose menu starts with the emoji.
  testWidgets('a touch screen has no reaction button on a message', (
    tester,
  ) async {
    await pumpList(
      tester,
      messages: [msg('m', day1, body: 'hi')],
      onReact: (_, _) {},
    );
    expect(find.byKey(const ValueKey('message_react_m')), findsNothing);

    await tester.longPress(find.text('hi'));
    await tester.pumpAndSettle();
    expect(find.text(ChatReactionPicker.choices.first), findsOneWidget);
  }, variant: TargetPlatformVariant.mobile());
}
