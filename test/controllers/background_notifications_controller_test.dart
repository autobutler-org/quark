import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:quark/controllers/background_notifications_controller.dart';
import 'package:quark/controllers/chat_mention_finder.dart';
import 'package:quark/controllers/connection_controller.dart';
import 'package:quark/controllers/instant_chat_service_controller.dart';
import 'package:quark/models/app_notification.dart';
import 'package:quark/models/chat_channel.dart';
import 'package:quark/models/chat_message.dart';
import 'package:quark/models/chat_nicknames.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/auth_service.dart';
import 'package:quark/services/background_notifications_channel.dart';
import 'package:quark/services/background_notifications_prefs.dart';
import 'package:quark/services/local_alerts.dart';
import 'package:quark/services/notifications_service.dart';
import 'package:quark_widgets/quark_widgets.dart' show ChatPermission;
import 'package:shared_preferences/shared_preferences.dart';

import '../support/secure_storage.dart';

class _FakeBridge implements BackgroundNotificationsBridge {
  @override
  bool get isAvailable => true;

  final List<bool> scheduled = [];
  Future<bool> Function()? onWake;
  VoidCallback? onStop;

  @override
  void listen({
    required Future<bool> Function() onWake,
    required VoidCallback onStop,
  }) {
    this.onWake = onWake;
    this.onStop = onStop;
  }

  @override
  Future<void> schedule({required bool enabled}) async {
    scheduled.add(enabled);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    ConnectionController.instance.resetForTest();
    InstantChatServiceController.instance.resetForTest();
  });

  test(
    'seeds baseline on first run without firing historical alerts, then alerts only new arrivals',
    () async {
      final session = ValueNotifier<String?>('tok');
      final host = ValueNotifier<String?>('https://home.local');
      final bridge = _FakeBridge();
      var stored = BackgroundNotificationsState.initial;
      final shownBell = <LocalAlert>[];
      final shownChat = <LocalAlert>[];
      var calendarSyncs = 0;
      var morningPlans = 0;

      var notifications = [
        const AppNotification(
          type: NotificationType.backupDue,
          link: '/admin/storage',
        ),
      ];
      var channels = [
        const ChatChannel(
          id: 1,
          name: 'general',
          unreadCount: 2,
          lastMessageId: 10,
        ),
      ];

      final controller = BackgroundNotificationsController(
        bridge: bridge,
        session: () => session,
        activeHost: () => host,
        userId: () => 1,
        areAllowed: () async => true,
        showNotification: (alert) async => shownBell.add(alert),
        showChat: (alert) async => shownChat.add(alert),
        listNotifications: () async => NotificationList(notifications),
        loadPreferences: () async => const NotificationPreferences(),
        listChatChannels: () async => channels,
        loadChatNicknames: () async => ChatNicknames.none,
        loadMySettings: () async => const {},
        syncCalendarAlerts: () async => calendarSyncs++,
        planMorningSummary: () async => morningPlans++,
        loadState: () async => stored,
        saveState: (s) async => stored = s,
        clearState: () async => stored = BackgroundNotificationsState.initial,
        clock: () => DateTime.utc(2026, 12, 25, 15, 0),
      );

      // First run seeds state without spamming existing alerts.
      expect(await controller.runOnce(), isTrue);
      expect(stored.initialized, isTrue);
      expect(shownBell, isEmpty);
      expect(shownChat, isEmpty);
      expect(calendarSyncs, 1);
      expect(morningPlans, 1);

      // Second run with no changes fires nothing.
      expect(await controller.runOnce(), isTrue);
      expect(shownBell, isEmpty);
      expect(shownChat, isEmpty);

      // New photo comment + new chat message + calendarReminder (skipped to avoid duplicate alarms).
      notifications = [
        ...notifications,
        const AppNotification(
          type: NotificationType.photoComments,
          link: '/photos?album=9',
          albumId: 9,
          albumName: 'Summer',
          commentCount: 3,
        ),
        const AppNotification(
          type: NotificationType.calendarReminder,
          link: '/calendar',
          eventId: 7,
          eventTitle: 'Dentist',
        ),
      ];
      channels = [
        const ChatChannel(
          id: 1,
          name: 'general',
          unreadCount: 3,
          lastMessageId: 11,
        ),
      ];

      expect(await controller.runOnce(), isTrue);
      expect(shownBell, hasLength(1));
      expect(shownBell.single.title, 'Summer');
      expect(shownBell.single.body, '3 new comments');
      expect(shownBell.single.link, 'quark://app/photos?album=9');

      expect(shownChat, hasLength(1));
      expect(shownChat.single.title, 'New messages in #general');
      expect(shownChat.single.body, isEmpty);
      expect(shownChat.single.link, 'quark://app/chat/1');

      // Third run with same server state deduplicates both alerts.
      expect(await controller.runOnce(), isTrue);
      expect(shownBell, hasLength(1));
      expect(shownChat, hasLength(1));
    },
  );

  test(
    'holds back feed and photo comment alerts during Quiet Hours and delivers once Quiet Hours end',
    () async {
      final session = ValueNotifier<String?>('tok');
      final host = ValueNotifier<String?>('https://home.local');
      var stored = const BackgroundNotificationsState(initialized: true);
      final shownBell = <LocalAlert>[];
      var now = DateTime.utc(
        2026,
        12,
        25,
        23,
        0,
      ); // 23:00 UTC -> inside 22:00-07:00

      final quietHours = const NotificationQuietHours(
        enabled: true,
        startMinute: 22 * 60,
        endMinute: 7 * 60,
        utcOffsetMinutes: 0,
      );

      final notifications = [
        const AppNotification(
          type: NotificationType.feedNewEntries,
          link: '/feeds',
          feedId: 4,
          feedName: 'Tech News',
          entryCount: 5,
        ),
        const AppNotification(
          type: NotificationType.backupCheckFailed,
          link: '/admin/storage',
          deviceSerial: 'DRIVE1',
        ),
      ];

      final controller = BackgroundNotificationsController(
        bridge: _FakeBridge(),
        session: () => session,
        activeHost: () => host,
        areAllowed: () async => true,
        showNotification: (alert) async => shownBell.add(alert),
        showChat: (_) async {},
        listNotifications: () async => NotificationList(notifications),
        loadPreferences: () async =>
            NotificationPreferences(quietHours: quietHours),
        listChatChannels: () async => const [],
        loadChatNicknames: () async => ChatNicknames.none,
        loadMySettings: () async => const {},
        syncCalendarAlerts: () async {},
        planMorningSummary: () async {},
        loadState: () async => stored,
        saveState: (s) async => stored = s,
        clearState: () async => stored = BackgroundNotificationsState.initial,
        clock: () => now,
      );

      // During quiet hours: urgent backup failure alerts, feed entry is held back.
      await controller.runOnce();
      expect(shownBell.map((a) => a.title), ['Backup check failed']);

      // After quiet hours end (08:00 UTC): deferred feed alert is now delivered.
      now = DateTime.utc(2026, 12, 26, 8, 0);
      await controller.runOnce();
      expect(shownBell.map((a) => a.title), [
        'Backup check failed',
        'Tech News',
      ]);
    },
  );

  test(
    'respects Chat DND, muted channels, DM nicknames, and skipChatFallback',
    () async {
      final session = ValueNotifier<String?>('tok');
      final host = ValueNotifier<String?>('https://home.local');
      var stored = const BackgroundNotificationsState(initialized: true);
      final shownChat = <LocalAlert>[];
      var skipChat = false;
      var mySettings = <String, dynamic>{
        'mutedChatChannels': [1],
      };

      const dmChannel = ChatChannel(
        id: 2,
        name: '',
        kind: ChatChannel.directKind,
        unreadCount: 1,
        lastMessageId: 22,
        members: [
          ChatMemberUser(id: 1, username: 'me'),
          ChatMemberUser(id: 2, username: 'alice'),
        ],
      );
      const mutedChannel = ChatChannel(
        id: 1,
        name: 'noisy',
        unreadCount: 4,
        lastMessageId: 15,
      );

      final controller = BackgroundNotificationsController(
        bridge: _FakeBridge(),
        session: () => session,
        activeHost: () => host,
        userId: () => 1,
        areAllowed: () async => true,
        showNotification: (_) async {},
        showChat: (alert) async => shownChat.add(alert),
        listNotifications: () async => const NotificationList([]),
        loadPreferences: () async => const NotificationPreferences(),
        listChatChannels: () async => const [mutedChannel, dmChannel],
        loadChatNicknames: () async => ChatNicknames(const [
          (userId: 2, username: 'alice', nickname: 'Ali'),
        ]),
        loadMySettings: () async => mySettings,
        syncCalendarAlerts: () async {},
        planMorningSummary: () async {},
        loadState: () async => stored,
        saveState: (s) async => stored = s,
        clearState: () async => stored = BackgroundNotificationsState.initial,
        skipChatFallback: () => skipChat,
        clock: () => DateTime.utc(2026, 12, 25, 15, 0),
      );

      // Muted channel suppressed, DM uses nickname.
      await controller.runOnce();
      expect(shownChat, hasLength(1));
      expect(shownChat.single.title, 'New message from Ali');

      // #5846: with names hidden, not even the nickname.
      stored = const BackgroundNotificationsState(initialized: true);
      mySettings = const {
        'mutedChatChannels': [1],
        'chatAlertsHideNames': true,
      };
      await controller.runOnce();
      expect(shownChat.last.title, 'You have chat updates');
      shownChat.removeLast();

      // When skipChatFallback is true (e.g. Android instant chat service active), no chat fallback runs.
      stored = const BackgroundNotificationsState(initialized: true);
      skipChat = true;
      await controller.runOnce();
      expect(shownChat, hasLength(1));

      // Chat DND suppresses all chat alerts.
      skipChat = false;
      mySettings = const {'chatDoNotDisturb': true};
      await controller.runOnce();
      expect(shownChat, hasLength(1));
    },
  );

  // #5629: the same rule as the open app, over the messages that arrived
  // since the last alert.
  test('a channel on mentions only alerts for a new mention it can '
      'open', () async {
    const read = {ChatPermission.readMessages};
    var stored = const BackgroundNotificationsState(initialized: true);
    final shown = <LocalAlert>[];
    var unlocked = false;
    var fetches = 0;
    final messages = <ChatMessage>[];

    void post(String text, {DateTime? editedAt}) => messages.add(
      ChatMessage(
        id: messages.length + 1,
        channelId: 1,
        authorId: 8,
        keyVersion: 1,
        ciphertext: utf8.encode(text),
        createdAt: DateTime.utc(2026, 12, 25),
        editedAt: editedAt,
      ),
    );

    final controller = BackgroundNotificationsController(
      bridge: _FakeBridge(),
      session: () => ValueNotifier<String?>('tok'),
      activeHost: () => ValueNotifier<String?>('https://home.local'),
      userId: () => 7,
      areAllowed: () async => true,
      showNotification: (_) async {},
      showChat: (alert) async => shown.add(alert),
      listNotifications: () async => const NotificationList([]),
      loadPreferences: () async => const NotificationPreferences(),
      listChatChannels: () async => [
        ChatChannel(
          id: 1,
          name: 'family',
          unreadCount: messages.length,
          lastMessageId: messages.length,
        ),
      ],
      loadMySettings: () async => const {
        'mentionsOnlyChatChannels': [1],
      },
      mentions: ChatMentionFinder(
        isUnlocked: () => unlocked,
        ensureKeys: (_) async {},
        openMessage: (m) => utf8.decode(m.ciphertext!),
        listMembers: (_) async => const [
          ChatMember(userId: 7, name: 'ada', permissions: read),
          ChatMember(userId: 8, name: 'sam', permissions: read),
        ],
        fetchMessages: (_, {limit}) async {
          fetches++;
          return messages;
        },
      ),
      syncCalendarAlerts: () async {},
      planMorningSummary: () async {},
      loadState: () async => stored,
      saveState: (s) async => stored = s,
      clearState: () async {},
      skipChatFallback: () => false,
      clock: () => DateTime.utc(2026, 12, 25, 15),
    );

    // Locked, as in a check that started the app: nothing is even fetched.
    post('@ada');
    expect(await controller.runOnce(), isTrue);
    expect(shown, isEmpty);
    expect(fetches, 0);

    // The mention from before is not news again.
    unlocked = true;
    post('hello');
    await controller.runOnce();
    expect(shown, isEmpty);

    // An edited message is read as it stands now.
    post('sorry, @ada', editedAt: DateTime.utc(2026, 12, 25, 1));
    await controller.runOnce();
    expect(shown.single.title, 'You were mentioned in #family');
    expect(shown.single.body, isEmpty);

    await controller.runOnce();
    expect(shown, hasLength(1));
  });

  test('schedules on sign-in and cancels/clears on sign-out', () async {
    final session = ValueNotifier<String?>('tok');
    final host = ValueNotifier<String?>('https://home.local');
    final bridge = _FakeBridge();
    var cleared = 0;

    final controller = BackgroundNotificationsController(
      bridge: bridge,
      session: () => session,
      activeHost: () => host,
      clearState: () async => cleared++,
    );

    await controller.start();
    expect(bridge.scheduled, [true]);

    session.value = null;
    await Future<void>.delayed(Duration.zero);
    expect(bridge.scheduled, [true, false]);
    expect(cleared, 1);

    controller.dispose();
  });

  test('a sign-in the phone will not let be read is not a sign-out', () async {
    final bridge = _FakeBridge();
    final controller = BackgroundNotificationsController(
      bridge: bridge,
      session: () => ValueNotifier<String?>(null),
      activeHost: () => ValueNotifier<String?>('https://home.local'),
      signInUnreadable: () => true,
    );

    expect(await controller.runOnce(), isFalse);
    await controller.start();

    expect(bridge.scheduled, isEmpty);
  });

  test('audit log notices alert once per change and name the count', () {
    const one = AppNotification(
      type: NotificationType.accountActivity,
      link: '/settings/account',
      activityCount: 1,
      activityAction: 'user.password_reset',
      activityActor: 'alex',
    );
    const three = AppNotification(
      type: NotificationType.householdActivity,
      link: '/admin/people',
      activityCount: 3,
      activityAction: 'user.created',
      activityActor: 'alex',
      activityTarget: 'sam',
    );

    expect(
      BackgroundNotificationsController.notificationKey(one),
      isNot(BackgroundNotificationsController.notificationKey(three)),
    );
    expect(
      BackgroundNotificationsController.notificationKey(three),
      startsWith('household_activity:3:'),
    );

    final at = DateTime.utc(2026, 12, 25);
    final single = BackgroundNotificationsController.alertForNotification(
      one,
      at: at,
    );
    expect(single.title, 'A change to your account');
    expect(single.body, isNotEmpty);
    final many = BackgroundNotificationsController.alertForNotification(
      three,
      at: at,
    );
    expect(many.title, 'A change to who uses this Quark');
    expect(many.body, '3 changes were made to other accounts.');
  });

  test(
    'suppresses duplicate chat alerts in headless wakes when instant chat service is enabled',
    () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      const channel = MethodChannel('org.autobutler.quark/chat_foreground');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            if (call.method == 'isEnabled') return true;
            return null;
          });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
        InstantChatServiceController.instance.resetForTest();
      });

      expect(InstantChatServiceController.instance.hasLoaded, isFalse);
      expect(InstantChatServiceController.instance.enabled, isFalse);

      final bridge = _FakeBridge();
      final shownBell = <LocalAlert>[];
      final shownChat = <LocalAlert>[];
      var chatChannelFetches = 0;
      var stored = const BackgroundNotificationsState(initialized: true);

      BackgroundNotificationsController(
        bridge: bridge,
        session: () => ValueNotifier<String?>('tok'),
        activeHost: () => ValueNotifier<String?>('https://home.local'),
        userId: () => 1,
        areAllowed: () async => true,
        showNotification: (alert) async => shownBell.add(alert),
        showChat: (alert) async => shownChat.add(alert),
        listNotifications: () async => const NotificationList([
          AppNotification(
            type: NotificationType.backupDue,
            link: '/admin/storage',
          ),
        ]),
        loadPreferences: () async => const NotificationPreferences(),
        listChatChannels: () async {
          chatChannelFetches++;
          return const [
            ChatChannel(
              id: 1,
              name: 'general',
              unreadCount: 2,
              lastMessageId: 10,
            ),
          ];
        },
        loadChatNicknames: () async => ChatNicknames.none,
        loadMySettings: () async => const {},
        syncCalendarAlerts: () async {},
        planMorningSummary: () async {},
        loadState: () async => stored,
        saveState: (s) async => stored = s,
        clearState: () async {},
        clock: () => DateTime.utc(2026, 12, 25, 15, 0),
      ).listenForWakes();

      expect(await bridge.onWake!(), isTrue);
      expect(InstantChatServiceController.instance.hasLoaded, isTrue);
      expect(InstantChatServiceController.instance.enabled, isTrue);
      expect(shownBell, hasLength(1));
      expect(shownChat, isEmpty);
      expect(chatChannelFetches, 0);
    },
  );

  test(
    'resolves remote activeBaseUrl when off-LAN during headless background wakes',
    () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      mockSecureStorage();
      SharedPreferences.setMockInitialValues({});
      final settings = AppSettings.instance;
      await settings.load();
      while (settings.hosts.isNotEmpty) {
        await settings.removeHost(settings.hosts.length - 1);
      }

      const lanUrl = 'https://192.168.1.50';
      const remoteUrl = 'https://100.64.0.7:443';
      await settings.addHost(
        HostEntry(
          name: 'Home',
          hostAddress: lanUrl,
          remoteAddress: remoteUrl,
          ownTailnet: true,
        ),
      );

      final previousFactory = hostProbeHttpClientFactory;
      hostProbeHttpClientFactory = (hostAddress) => MockClient((request) async {
        if (hostAddress == remoteUrl) {
          return http.Response(
            jsonEncode({'setupComplete': true, 'authenticated': true}),
            200,
          );
        }
        return http.Response('unreachable', 503);
      });
      addTearDown(() async {
        hostProbeHttpClientFactory = previousFactory;
        ConnectionController.instance.resetForTest();
        while (settings.hosts.isNotEmpty) {
          await settings.removeHost(settings.hosts.length - 1);
        }
      });

      final bridge = _FakeBridge();
      final seenBaseUrls = <String?>[];
      var stored = const BackgroundNotificationsState(initialized: true);

      BackgroundNotificationsController(
        bridge: bridge,
        session: () => ValueNotifier<String?>('tok'),
        activeHost: () => settings.activeHostNotifier,
        areAllowed: () async => true,
        showNotification: (_) async {},
        showChat: (_) async {},
        syncCalendarAlerts: () async => seenBaseUrls.add(activeBaseUrl),
        planMorningSummary: () async => seenBaseUrls.add(activeBaseUrl),
        listNotifications: () async {
          seenBaseUrls.add(activeBaseUrl);
          return const NotificationList([]);
        },
        loadPreferences: () async => const NotificationPreferences(),
        listChatChannels: () async {
          seenBaseUrls.add(activeBaseUrl);
          return const [];
        },
        loadChatNicknames: () async => ChatNicknames.none,
        loadMySettings: () async => const {},
        loadState: () async => stored,
        saveState: (s) async => stored = s,
        clearState: () async {},
        skipChatFallback: () => false,
        clock: () => DateTime.utc(2026, 12, 25, 15, 0),
      ).listenForWakes();

      expect(await bridge.onWake!(), isTrue);
      expect(seenBaseUrls, hasLength(4));
      expect(seenBaseUrls, everyElement(remoteUrl));
    },
  );

  test(
    'starts background Tailnet proxy off-LAN, skips it on-LAN, and bounds shutdown',
    () async {
      const lanUrl = 'https://192.168.1.50';
      const tailnetUrl = 'http://100.64.0.7:8080';
      const proxyUrl = 'http://127.0.0.1:41234';

      var answering = <String>{proxyUrl};
      var proxyStarts = 0;
      var proxyStops = 0;
      Completer<String?>? pendingProxy;

      final connection = ConnectionController(
        probe: (address) async => answering.contains(address),
        isTooOld: (_) async => false,
        activeHost: () => HostEntry(
          name: 'Home',
          hostAddress: lanUrl,
          remoteAddress: tailnetUrl,
        ),
        activeHostChanges: ChangeNotifier(),
        requirePause: (_) async => null,
        backgroundProxy: (_, {String host = ''}) {
          proxyStarts++;
          return pendingProxy?.future ?? Future.value(proxyUrl);
        },
        stopBackgroundTunnel: () async {
          proxyStops++;
        },
      );
      addTearDown(connection.dispose);

      final bridge = _FakeBridge();
      final usedUrls = <String>[];
      var stored = const BackgroundNotificationsState(initialized: true);

      BackgroundNotificationsController(
        bridge: bridge,
        session: () => ValueNotifier<String?>('tok'),
        activeHost: () => ValueNotifier<String?>(lanUrl),
        connectForWake: connection.connectForRun,
        disconnectAfterWake: connection.endRun,
        areAllowed: () async => true,
        showNotification: (_) async {},
        showChat: (_) async {},
        syncCalendarAlerts: () async {},
        planMorningSummary: () async {},
        listNotifications: () async {
          usedUrls.add(connection.baseUrl ?? lanUrl);
          return const NotificationList([]);
        },
        loadPreferences: () async => const NotificationPreferences(),
        listChatChannels: () async => const [],
        loadChatNicknames: () async => ChatNicknames.none,
        loadMySettings: () async => const {},
        loadState: () async => stored,
        saveState: (s) async => stored = s,
        clearState: () async {},
        skipChatFallback: () => true,
        stoppedRunGrace: const Duration(milliseconds: 20),
        disconnectTimeout: const Duration(milliseconds: 20),
        clock: () => DateTime.utc(2026, 12, 25, 15, 0),
      ).listenForWakes();

      // Off-LAN: uses the background proxy URL and tears the tunnel down when done.
      expect(await bridge.onWake!(), isTrue);
      expect(usedUrls, [proxyUrl]);
      expect(proxyStarts, 1);
      expect(proxyStops, 1);

      // On-LAN: reaches home directly without starting the background proxy.
      usedUrls.clear();
      answering = {lanUrl, proxyUrl};
      expect(await bridge.onWake!(), isTrue);
      expect(usedUrls, [lanUrl]);
      expect(proxyStarts, 1);
      expect(proxyStops, 1);

      // Early OS stop while connecting: aborts promptly and tears down the proxy.
      answering = {proxyUrl};
      pendingProxy = Completer<String?>();
      final wake = bridge.onWake!();
      await pumpEventQueue();
      expect(proxyStarts, 2);
      bridge.onStop!();
      expect(await wake, isFalse);
      expect(proxyStops, 2);
      pendingProxy.complete(proxyUrl);
      await pumpEventQueue();

      // Hung teardown: bounded by disconnectTimeout so the worker never stalls.
      final hungDisconnectBridge = _FakeBridge();
      BackgroundNotificationsController(
        bridge: hungDisconnectBridge,
        session: () => ValueNotifier<String?>('tok'),
        activeHost: () => ValueNotifier<String?>(lanUrl),
        connectForWake: () async {},
        disconnectAfterWake: () => Completer<void>().future,
        areAllowed: () async => true,
        showNotification: (_) async {},
        showChat: (_) async {},
        syncCalendarAlerts: () async {},
        planMorningSummary: () async {},
        listNotifications: () async => const NotificationList([]),
        loadPreferences: () async => const NotificationPreferences(),
        loadState: () async => stored,
        saveState: (s) async => stored = s,
        clearState: () async {},
        skipChatFallback: () => true,
        disconnectTimeout: const Duration(milliseconds: 20),
      ).listenForWakes();

      expect(
        await hungDisconnectBridge.onWake!().timeout(
          const Duration(seconds: 2),
        ),
        isTrue,
      );
    },
  );
}
