/// Widget tests for private on-device message reminders in Chat (#5500):
/// setting and canceling a reminder from a message's menu, surfacing
/// `ChatDueReminderBanner` when due, jumping directly to
/// `/chat?channel=<channelId>&message=<messageId>` via **Open message**, and
/// dismissing a due reminder.
library;

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/chat_controller.dart';
import 'package:quark/controllers/chat_reminders_controller.dart';
import 'package:quark/models/chat_channel.dart';
import 'package:quark/models/chat_message.dart';
import 'package:quark/pages/chat_page.dart';
import 'package:quark/router.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/chat_reminders_store.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../../support/fake_chat.dart';
import '../../support/fake_chat_alerts.dart';
import '../../support/fake_chat_emoji.dart';
import '../../support/tap_target_guidelines.dart' show setViewport;

class _WidgetTimerEntry {
  _WidgetTimerEntry(this.dueAt, this.callback);

  final DateTime dueAt;
  final void Function() callback;
  bool canceled = false;
}

class _WidgetFakeClock {
  _WidgetFakeClock(this.now);

  DateTime now;
  final List<_WidgetTimerEntry> timers = [];

  void Function() schedule(Duration delay, void Function() callback) {
    final entry = _WidgetTimerEntry(now.add(delay), callback);
    timers.add(entry);
    return () => entry.canceled = true;
  }

  void advanceTo(DateTime target) {
    now = target;
    while (true) {
      final due = timers
          .where((t) => !t.canceled && !t.dueAt.isAfter(now))
          .toList();
      if (due.isEmpty) break;
      for (final timer in due) {
        timer.canceled = true;
        timer.callback();
      }
    }
  }
}

void main() {
  const narrow = Size(360, 640);
  const wide = Size(1280, 800);

  Future<(GoRouter, FakeChat, ChatRemindersController, _WidgetFakeClock)>
  pumpChatWithReminders(
    WidgetTester tester,
    Size size, {
    String location = '/chat/1',
  }) async {
    ChatController.clearSessionDrafts();
    addTearDown(() {
      ChatController.clearSessionDrafts();
      AppSettings.instance.clearApps();
    });
    setViewport(tester, size);

    final clock = _WidgetFakeClock(DateTime.utc(2026, 12, 25, 14, 0));
    final store = ChatRemindersStore(storage: MemoryRemindersKeyValue());
    final scopeChanges = ChangeNotifier();
    addTearDown(scopeChanges.dispose);
    final reminders = ChatRemindersController(
      store: store,
      activeHost: () => 'https://quark.local',
      accountId: () => 7,
      sessionToken: () => 'tok',
      scopeChanges: scopeChanges,
      isAlertsSupported: () => false,
      now: () => clock.now,
      scheduleTimer: clock.schedule,
      observeLifecycle: false,
    );
    addTearDown(reminders.dispose);
    await reminders.start();

    final fake = FakeChat(
      reminders: reminders,
      channels: [
        const ChatChannel(
          id: 1,
          name: 'general',
          isDefault: true,
          permissions: memberSet,
        ),
        ChatChannel(
          id: 2,
          name: 'family',
          isPrivate: true,
          permissions: ownerSet,
        ),
      ],
    );
    ChatTimelineMessage textEntry(int id, int channelId, String text) =>
        ChatTimelineMessage(
          message: ChatMessage(
            id: id,
            channelId: channelId,
            authorId: 7,
            keyVersion: 1,
            ciphertext: Uint8List(1),
            createdAt: DateTime.utc(2026, 12, 25, 13, 0),
          ),
          state: ChatMessageState.ready,
          text: text,
        );

    fake.entries[1] = [textEntry(10, 1, 'Welcome home')];
    fake.entries[2] = [textEntry(25, 2, 'Check the oven timer')];

    final alerts = FakeChatAlerts();
    final emoji = FakeChatEmoji();

    Page<void> page(BuildContext context, GoRouterState state) =>
        MaterialPage<void>(
          key: ChatPage.pageKey,
          child: ChatPage(
            channelId:
                state.pathParameters['channelId'] ??
                state.uri.queryParameters[AppRoutes.chatChannelParam],
            branchId: state.uri.queryParameters[AppRoutes.chatBranchParam],
            messageId: state.uri.queryParameters[AppRoutes.chatMessageParam],
            controller: fake.controller,
            alerts: alerts.controller,
            emoji: emoji.controller,
            reminders: reminders,
          ),
        );

    final router = GoRouter(
      initialLocation: location,
      routes: [
        GoRoute(
          path: AppRoutes.chat,
          redirect: (context, state) {
            final channelQuery =
                state.uri.queryParameters[AppRoutes.chatChannelParam];
            if (channelQuery != null && channelQuery.isNotEmpty) {
              return AppRoutes.chatChannel(
                channelQuery,
                branch: state.uri.queryParameters[AppRoutes.chatBranchParam],
                message: state.uri.queryParameters[AppRoutes.chatMessageParam],
              );
            }
            return null;
          },
          pageBuilder: page,
        ),
        GoRoute(path: '${AppRoutes.chat}/:channelId', pageBuilder: page),
      ],
    );
    addTearDown(router.dispose);

    await tester.pumpWidget(
      MaterialApp.router(
        theme: QuarkTheme.dark(themeColor: QuarkThemeColor.classic),
        routerConfig: router,
      ),
    );
    await tester.pumpAndSettle();
    return (router, fake, reminders, clock);
  }

  testWidgets(
    'touch long-press menu sets a reminder via Remind me… and cancels it via Cancel reminder',
    (tester) async {
      final (_, _, reminders, _) = await pumpChatWithReminders(tester, narrow);

      expect(reminders.hasReminder(1, 10), isFalse);

      // Long-press message 10 to open the touch context menu and choose
      // Remind me…
      await tester.longPress(find.byKey(const ValueKey('message_body_10')));
      await tester.pumpAndSettle();
      expect(find.text('Remind me…'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('message_remind_10')));
      await tester.pumpAndSettle();

      // Sheet offers reminder presets; pick In 30 minutes.
      expect(find.text('Remind me'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('chat_schedule_preset_in_30_minutes')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('chat_schedule_preset_in_2_hours')),
        findsOneWidget,
      );
      await tester.tap(
        find.byKey(const ValueKey('chat_schedule_preset_in_30_minutes')),
      );
      await tester.pumpAndSettle();

      expect(reminders.hasReminder(1, 10), isTrue);

      // Re-opening message 10's menu now shows Cancel reminder.
      await tester.longPress(find.byKey(const ValueKey('message_body_10')));
      await tester.pumpAndSettle();
      expect(find.text('Cancel reminder'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('message_remind_10')));
      await tester.pumpAndSettle();

      expect(reminders.hasReminder(1, 10), isFalse);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'desktop pointer menu sets and cancels a reminder via message_menu_<id>',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      try {
        final (_, _, reminders, _) = await pumpChatWithReminders(tester, wide);

        await tester.tap(find.byKey(const ValueKey('message_menu_10')));
        await tester.pumpAndSettle();
        expect(find.text('Remind me…'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('message_remind_10')));
        await tester.pumpAndSettle();

        await tester.tap(
          find.byKey(const ValueKey('chat_schedule_preset_in_2_hours')),
        );
        await tester.pumpAndSettle();
        expect(reminders.hasReminder(1, 10), isTrue);

        await tester.tap(find.byKey(const ValueKey('message_menu_10')));
        await tester.pumpAndSettle();
        expect(find.text('Cancel reminder'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('message_remind_10')));
        await tester.pumpAndSettle();
        expect(reminders.hasReminder(1, 10), isFalse);
        expect(tester.takeException(), isNull);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    },
  );

  for (final (label, size) in [('narrow', narrow), ('wide', wide)]) {
    testWidgets(
      'due reminder surfaces banner, Open message deep-links to channel & message, and Dismiss clears ($label)',
      (tester) async {
        final (router, _, reminders, clock) = await pumpChatWithReminders(
          tester,
          size,
          location: '/chat/1',
        );

        final dueFirst = clock.now.add(const Duration(minutes: 30));
        final dueSecond = clock.now.add(const Duration(hours: 1));
        await reminders.setReminder(
          channelId: 2,
          messageId: 25,
          remindAt: dueFirst,
        );
        await reminders.setReminder(
          channelId: 1,
          messageId: 10,
          remindAt: dueSecond,
        );
        await tester.pump();
        expect(
          find.byKey(const ValueKey('chat_due_reminder_banner')),
          findsNothing,
        );

        // Advance clock so channel 2 message 25 comes due!
        clock.advanceTo(dueFirst);
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('chat_due_reminder_banner')),
          findsOneWidget,
        );
        expect(
          find.textContaining('You asked to come back to a message in #family'),
          findsOneWidget,
        );

        // Tap Open message -> jumps to /chat?channel=2&message=25 -> /chat/2?message=25
        // and renders message 25 ("Check the oven timer")!
        await tester.tap(find.byKey(const ValueKey('chat_due_reminder_open')));
        await tester.pumpAndSettle();

        expect(router.routerDelegate.currentConfiguration.uri.path, '/chat/2');
        expect(find.text('Check the oven timer'), findsOneWidget);
        expect(reminders.hasReminder(2, 25), isFalse);
        expect(
          find.byKey(const ValueKey('chat_due_reminder_banner')),
          findsNothing,
        );

        // Advance clock to second reminder and test Dismiss.
        clock.advanceTo(dueSecond);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('chat_due_reminder_banner')),
          findsOneWidget,
        );

        await tester.tap(
          find.byKey(const ValueKey('chat_due_reminder_dismiss')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('chat_due_reminder_banner')),
          findsNothing,
        );
        expect(reminders.reminders, isEmpty);
        // Flush QuarkMessageList's 2-second highlight timer cleanly before exit.
        await tester.pump(QuarkMessageList.highlightDuration);
        expect(tester.takeException(), isNull);
      },
    );
  }
}
