import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/chat_controller.dart';
import 'package:quark/controllers/chat_plans_controller.dart';
import 'package:quark/models/calendar_event.dart';
import 'package:quark/models/chat_channel.dart';
import 'package:quark/models/chat_message.dart';
import 'package:quark/models/chat_plan.dart';
import 'package:quark/models/chat_poll.dart';
import 'package:quark/pages/chat_page.dart';
import 'package:quark/router.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/fake_chat.dart';
import '../support/tap_target_guidelines.dart' show setViewport;

/// Planning an event from a channel (#5639): where it is offered, what it
/// saves and posts, and how its card follows the calendar.
void main() {
  const narrow = Size(360, 640);
  const wide = Size(1280, 800);

  final everyone = [
    ChatMember(userId: 7, name: 'ada', permissions: ownerSet),
    ChatMember(
      groupId: 1,
      name: 'everyone',
      builtin: true,
      permissions: memberSet,
    ),
  ];

  late List<(CalendarEventDraft, int?)> saves;
  late CalendarEvent? stored;

  setUp(() {
    saves = [];
    stored = null;
  });

  FakeChat fake({List<ChatMember>? members, List<ChatChannel>? channels}) =>
      FakeChat(
        members: members ?? everyone,
        channels: channels,
        plans: ChatPlansController(
          getEvent: (id) async => stored ?? (throw const ApiException(404)),
          saveEvent: (draft, {id}) async {
            saves.add((draft, id));
            return stored = CalendarEvent(
              id: 14,
              title: draft.title,
              start: draft.start.toUtc(),
              end: draft.end.toUtc(),
            );
          },
          listPeople: () async => const [],
          loadMySettings: () async => const {},
        ),
      );

  Future<GoRouter> pumpChat(
    WidgetTester tester,
    FakeChat chat, {
    Size size = wide,
  }) async {
    ChatController.clearSessionDrafts();
    addTearDown(() {
      ChatController.clearSessionDrafts();
      AppSettings.instance.clearApps();
    });
    setViewport(tester, size);
    final router = GoRouter(
      initialLocation: '/chat/1',
      routes: [
        GoRoute(
          path: '/chat/:channelId',
          pageBuilder: (context, state) => MaterialPage<void>(
            key: ChatPage.pageKey,
            child: ChatPage(
              channelId: state.pathParameters['channelId'],
              controller: chat.controller,
            ),
          ),
        ),
        GoRoute(
          path: '${AppRoutes.calendar}/:view',
          builder: (_, state) => Scaffold(body: Text('${state.uri}')),
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(MaterialApp.router(routerConfig: router));
    await tester.pumpAndSettle();
    return router;
  }

  final ask = find.byKey(const ValueKey('chat_ask'));
  final post = find.byKey(const ValueKey('event_save'));

  // On a phone the composer's buttons share its More menu (#5853).
  final more = find.byKey(const ValueKey('message_composer_more'));

  Future<void> openForm(WidgetTester tester) async {
    await tester.tap(tester.any(more) ? more : ask);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('chat_plan_event')));
    await tester.pumpAndSettle();
  }

  Future<void> tapPost(WidgetTester tester) async {
    await tester.ensureVisible(post);
    await tester.pumpAndSettle();
    await tester.tap(post);
    await tester.pumpAndSettle();
  }

  for (final (name, size) in [('narrow', narrow), ('wide', wide)]) {
    testWidgets('saves the event for everyone and posts it ($name)', (
      tester,
    ) async {
      final chat = fake();
      await pumpChat(tester, chat, size: size);
      await openForm(tester);
      await tester.enterText(
        find.byKey(const ValueKey('event_title')),
        'Picnic',
      );
      await tester.pump();
      await tapPost(tester);

      final (draft, id) = saves.single;
      expect(id, isNull);
      expect(draft.household, isTrue);
      expect(draft.isPrivate, isFalse);
      expect(chat.opened[1]!.sentPlans.single.eventId, 14);
      expect(post, findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('a post that fails keeps the form, and trying again does not '
      'make a second event', (tester) async {
    final chat = fake();
    await pumpChat(tester, chat);
    chat.opened[1]!.failPlanWith = const ApiException(500);
    await openForm(tester);
    await tester.enterText(find.byKey(const ValueKey('event_title')), 'Picnic');
    await tester.pump();
    await tapPost(tester);
    expect(find.text(Errors.chatPlanNotPosted), findsOneWidget);
    expect(chat.opened[1]!.sentPlans, isEmpty);

    await tapPost(tester);
    expect([for (final (_, id) in saves) id], [null, 14]);
    expect(chat.opened[1]!.sentPlans, hasLength(1));
    expect(post, findsNothing);
  });

  group('offers only a poll', () {
    final poll = find.byKey(const ValueKey('chat_new_poll'));

    testWidgets('where not everyone reads', (tester) async {
      await pumpChat(tester, fake(members: [everyone.first]));
      expect(ask, findsNothing);
      expect(poll, findsOneWidget);
    });

    testWidgets('in an anonymous channel', (tester) async {
      await pumpChat(
        tester,
        fake(
          channels: [
            ChatChannel(
              id: 1,
              name: 'masks',
              anonymous: true,
              selfId: -700,
              permissions: memberSet,
            ),
          ],
        ),
      );
      expect(ask, findsNothing);
      expect(poll, findsOneWidget);
    });

    testWidgets('without the Calendar app', (tester) async {
      AppSettings.instance.setApps([AppId.chat]);
      await pumpChat(tester, fake());
      expect(ask, findsNothing);
      expect(poll, findsOneWidget);
    });
  });

  testWidgets('the card follows the calendar and opens the day', (
    tester,
  ) async {
    CalendarEvent at(int day) => CalendarEvent(
      id: 14,
      title: 'Picnic',
      start: DateTime(2026, 11, day, 13).toUtc(),
      end: DateTime(2026, 11, day, 15).toUtc(),
    );
    stored = at(8);
    final chat = fake();
    chat.entries[1] = [
      ChatTimelineMessage(
        message: ChatMessage(
          id: 21,
          channelId: 1,
          authorId: 8,
          keyVersion: 1,
          ciphertext: null,
          createdAt: DateTime.utc(2026, 9, 25, 10),
          poll: const ChatPoll(allowChange: true),
        ),
        state: ChatMessageState.ready,
        question: ChatPollQuestion.forPlan(ChatPlan.of(at(8))),
      ),
    ];
    final router = await pumpChat(tester, chat);
    // The fake timeline doesn't say when it has loaded, as the real one does.
    chat.opened[1]!.notifyListeners();
    await tester.pumpAndSettle();
    expect(find.text('Sun, Nov 8, 2026 · 1:00 – 3:00 PM'), findsOneWidget);
    expect(find.text('Moved'), findsNothing);

    stored = at(9);
    chat.events.add(const FileEvent(kind: 'calendar_changed', path: ''));
    await tester.pumpAndSettle();
    expect(find.text('Mon, Nov 9, 2026 · 1:00 – 3:00 PM'), findsOneWidget);
    expect(find.text('Moved'), findsOneWidget);

    stored = null;
    chat.events.add(const FileEvent(kind: 'calendar_changed', path: ''));
    await tester.pumpAndSettle();
    expect(find.text('Canceled'), findsOneWidget);

    stored = at(9);
    chat.events.add(const FileEvent(kind: 'calendar_changed', path: ''));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('poll_plan_open_21')));
    await tester.pumpAndSettle();
    expect(router.state.uri.toString(), '/calendar/day?date=2026-11-09');
  });
}
