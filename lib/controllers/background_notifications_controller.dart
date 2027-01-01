import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:quark/controllers/calendar_alerts_controller.dart';
import 'package:quark/controllers/chat_alerts_controller.dart';
import 'package:quark/controllers/chat_mention_finder.dart';
import 'package:quark/controllers/chat_nicknames_controller.dart';
import 'package:quark/controllers/connection_controller.dart';
import 'package:quark/controllers/instant_chat_service_controller.dart';
import 'package:quark/controllers/morning_summary_controller.dart';
import 'package:quark/models/app_notification.dart';
import 'package:quark/models/chat_alert_choices.dart';
import 'package:quark/models/chat_channel.dart';
import 'package:quark/models/chat_nicknames.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/background_notifications_channel.dart';
import 'package:quark/services/background_notifications_prefs.dart';
import 'package:quark/services/chat_channels_service.dart';
import 'package:quark/services/local_alerts.dart';
import 'package:quark/services/notifications_service.dart';
import 'package:quark/services/settings_service.dart';
import 'package:quark/utils/activity_text.dart';
import 'package:quark/utils/app_log.dart';
import 'package:quark/utils/connection_config.dart';

/// Coordinates lightweight periodic background sync on Android (WorkManager
/// every 15 minutes) and iOS (`BGAppRefreshTask`) (#5524).
///
/// On each wake, the controller:
/// 1. Resyncs on-device calendar reminders and morning summary alerts so
///    events added from other household devices alert on time.
/// 2. Polls `GET /api/v1/notifications` and raises phone alerts for newly
///    arrived bell notifications (skipping `calendar_reminder`, which exact
///    local alarms handle, and respecting Quiet Hours for feeds and photo
///    comments).
/// 3. Checks unread chat channels as a fallback when instant chat delivery is
///    not active, showing only channel or direct-message names (never message
///    ciphertext) and following [ChatAlertChoices.reasonToAlert], as the open
///    app does. A channel that alerts on mentions only (#5629) stays quiet
///    unless this app process has chat unlocked, since nothing else can open
///    its messages.
class BackgroundNotificationsController {
  /// Creates a controller talking to the real services unless overridden.
  BackgroundNotificationsController({
    BackgroundNotificationsBridge? bridge,
    ValueListenable<String?> Function() session = _appSession,
    ValueListenable<String?> Function() activeHost = _appActiveHost,
    int? Function() userId = _appUserId,
    Future<bool> Function() areAllowed = LocalAlerts.areAllowed,
    Future<void> Function(LocalAlert alert) showNotification =
        LocalAlerts.showNotification,
    Future<void> Function(LocalAlert alert) showChat = LocalAlerts.showChat,
    Future<NotificationList> Function() listNotifications =
        NotificationsService.list,
    Future<NotificationPreferences> Function() loadPreferences =
        NotificationsService.preferences,
    Future<List<ChatChannel>> Function() listChatChannels =
        ChatChannelsService.listChannels,
    Future<ChatNicknames> Function() loadChatNicknames = _appNicknames,
    ChatMentionFinder? mentions,
    Future<Map<String, dynamic>> Function() loadMySettings =
        SettingsService.getMySettings,
    Future<void> Function() syncCalendarAlerts = _defaultSyncCalendarAlerts,
    Future<void> Function() planMorningSummary = _defaultPlanMorningSummary,
    Future<BackgroundNotificationsState> Function() loadState =
        BackgroundNotificationsPrefs.load,
    Future<void> Function(BackgroundNotificationsState state) saveState =
        BackgroundNotificationsPrefs.save,
    Future<void> Function() clearState = BackgroundNotificationsPrefs.clear,
    FutureOr<bool> Function()? skipChatFallback,
    bool Function()? signInUnreadable,
    Future<void> Function()? connectForWake,
    Future<void> Function()? disconnectAfterWake,
    Duration stoppedRunGrace = ConnectionConfig.backgroundStopGrace,
    Duration disconnectTimeout = ConnectionConfig.backgroundDisconnectTimeout,
    DateTime Function() clock = DateTime.now,
  }) : _bridge = bridge ?? const BackgroundNotificationsChannel(),
       _session = session,
       _activeHost = activeHost,
       _userId = userId,
       _areAllowed = areAllowed,
       _showNotification = showNotification,
       _showChat = showChat,
       _listNotifications = listNotifications,
       _loadPreferences = loadPreferences,
       _listChatChannels = listChatChannels,
       _loadChatNicknames = loadChatNicknames,
       _mentions = mentions ?? ChatMentionFinder(),
       _loadMySettings = loadMySettings,
       _syncCalendarAlerts = syncCalendarAlerts,
       _planMorningSummary = planMorningSummary,
       _loadState = loadState,
       _saveState = saveState,
       _clearState = clearState,
       _skipChatFallback = skipChatFallback ?? _defaultSkipChatFallback,
       _signInUnreadable =
           signInUnreadable ?? (() => AppSettings.instance.sessionUnreadable),
       _connectForWake =
           connectForWake ?? ConnectionController.instance.connectForRun,
       _disconnectAfterWake =
           disconnectAfterWake ?? ConnectionController.instance.endRun,
       _stoppedRunGrace = stoppedRunGrace,
       _disconnectTimeout = disconnectTimeout,
       _clock = clock;

  /// The app's singleton controller.
  static final BackgroundNotificationsController instance =
      BackgroundNotificationsController();

  /// Notification ID band for periodic bell alerts: cleanly between
  /// MorningSummaryController (1,000,000,000) and ChatAlertsController
  /// (1,100,000,000).
  static const int bellIdBase = 1050000000;
  static const int _bellIdSpan = 40000000;

  final BackgroundNotificationsBridge _bridge;
  final ValueListenable<String?> Function() _session;
  final ValueListenable<String?> Function() _activeHost;
  final int? Function() _userId;
  final Future<bool> Function() _areAllowed;
  final Future<void> Function(LocalAlert alert) _showNotification;
  final Future<void> Function(LocalAlert alert) _showChat;
  final Future<NotificationList> Function() _listNotifications;
  final Future<NotificationPreferences> Function() _loadPreferences;
  final Future<List<ChatChannel>> Function() _listChatChannels;
  final Future<ChatNicknames> Function() _loadChatNicknames;
  final ChatMentionFinder _mentions;
  final Future<Map<String, dynamic>> Function() _loadMySettings;
  final Future<void> Function() _syncCalendarAlerts;
  final Future<void> Function() _planMorningSummary;
  final Future<BackgroundNotificationsState> Function() _loadState;
  final Future<void> Function(BackgroundNotificationsState state) _saveState;
  final Future<void> Function() _clearState;
  final FutureOr<bool> Function() _skipChatFallback;
  final bool Function() _signInUnreadable;
  final Future<void> Function() _connectForWake;
  final Future<void> Function() _disconnectAfterWake;
  final Duration _stoppedRunGrace;
  final Duration _disconnectTimeout;
  final DateTime Function() _clock;

  ValueListenable<String?>? _sessionToken;
  ValueListenable<String?>? _host;
  bool _started = false;
  bool _stopped = false;
  int _wakes = 0;
  Completer<void> _wakeStopped = Completer<void>();
  Future<void>? _connecting;
  Future<void>? _disconnecting;
  String? _lastSession;
  String? _lastHost;

  /// Whether periodic background notification sync runs on this platform.
  bool get isSupported => _bridge.isAvailable;

  /// Starts periodic scheduling on the main app engine and keeps the native
  /// schedule aligned with sign-in state. Safe to call more than once.
  Future<void> start() async {
    if (_started || !isSupported) return;
    _started = true;
    _sessionToken = _session()..addListener(_onSessionOrHostChanged);
    _host = _activeHost()..addListener(_onSessionOrHostChanged);
    _lastSession = _sessionToken?.value;
    _lastHost = _host?.value;
    _bridge.listen(onWake: runOnce, onStop: _stopWake);
    await _updateSchedule();
  }

  /// Registers for background wakes from the headless entrypoint
  /// (`notificationSyncBackgroundMain`) when the UI is not running.
  void listenForWakes() {
    if (!isSupported) return;
    _sessionToken ??= _session();
    _host ??= _activeHost();
    _bridge.listen(onWake: runOnce, onStop: _stopWake);
  }

  void _stopWake() {
    _stopped = true;
    if (_wakes == 0 || _wakeStopped.isCompleted) return;
    _wakeStopped.complete();
    _disconnecting ??= _disconnect();
  }

  void _onSessionOrHostChanged() {
    final nextSession = _sessionToken?.value;
    final nextHost = _host?.value;
    final changedAccount = nextSession != _lastSession || nextHost != _lastHost;
    _lastSession = nextSession;
    _lastHost = nextHost;
    if (changedAccount) {
      unawaited(_clearState());
    }
    unawaited(_updateSchedule());
  }

  Future<void> _updateSchedule() async {
    final signedIn = (_sessionToken ?? _session()).value != null;
    if (!signedIn && _signInUnreadable()) return;
    await _bridge.schedule(enabled: signedIn);
  }

  /// Runs one background notification sync pass. Returns true when the pass
  /// completed cleanly (or had nothing to do). Never throws.
  ///
  /// Resolves home or remote-access connectivity before syncing and tears down
  /// any background tunnel within a bounded timeout when the pass ends (#6030).
  ///
  /// When the phone would not let the saved sign-in be read, it returns false
  /// and stays scheduled, since that is not a sign-out (#5602).
  Future<bool> runOnce() async {
    final token = (_sessionToken ?? _session()).value;
    if (token == null || token.isEmpty) {
      if (_signInUnreadable()) {
        AppLog.instance.info(
          'Notification sync did not run: the phone would not let the saved '
          'sign-in be read',
        );
        return false;
      }
      await _bridge.schedule(enabled: false);
      return true;
    }

    if (_wakes++ == 0) {
      _stopped = false;
      _wakeStopped = Completer<void>();
      _disconnecting = null;
    }
    final stopped = _wakeStopped;
    try {
      await _connect(stopped.future);
      if (_stopped || stopped.isCompleted) return false;
      final pass = _runPass();
      return await Future.any([
        pass,
        stopped.future.then(
          (_) => pass.timeout(_stoppedRunGrace, onTimeout: () => false),
        ),
      ]);
    } finally {
      if (--_wakes == 0) {
        await (_disconnecting ??= _disconnect());
      }
    }
  }

  Future<void> _connect(Future<void> stopped) async {
    final connecting = _connecting ??= _connectForWake()
        .catchError((Object e) {
          debugPrint(
            '[background_notifications_controller.dart] Cannot connect: $e',
          );
        })
        .whenComplete(() => _connecting = null);
    await Future.any([connecting, stopped]);
  }

  Future<void> _disconnect() async {
    try {
      await _disconnectAfterWake().timeout(_disconnectTimeout);
    } catch (e) {
      debugPrint(
        '[background_notifications_controller.dart] Cannot disconnect: $e',
      );
    }
  }

  Future<bool> _runPass() async {
    final now = _clock();
    final allowed = await _safeAllowed();

    // 1. Refresh on-device calendar reminder and morning summary schedules so
    // events added from other household devices alert on time.
    if (!_stopped) {
      await _safeRun(_syncCalendarAlerts, 'calendar alerts');
    }
    if (!_stopped) {
      await _safeRun(_planMorningSummary, 'morning summary');
    }

    final state = await _safeLoadState();
    var nextSeen = Set<String>.from(state.seenNotificationKeys);
    var nextChat = Map<int, int>.from(state.alertedChatMessages);
    var reachedServer = false;

    // 2. Refresh bell notifications and alert newly arrived entries.
    if (!_stopped) {
      try {
        final (list, prefs) = await (
          _listNotifications(),
          _loadPreferences(),
        ).wait;
        reachedServer = true;
        final quiet = isInQuietHours(prefs.quietHours, now);
        final currentKeys = <String>{};
        final retainedSeen = <String>{};

        for (final n in list.notifications) {
          // Exact on-device calendar alarms handle calendarReminder directly.
          if (n.type == NotificationType.calendarReminder) continue;
          final key = notificationKey(n);
          currentKeys.add(key);

          if (!state.initialized) {
            retainedSeen.add(key);
            continue;
          }
          if (state.seenNotificationKeys.contains(key)) {
            retainedSeen.add(key);
            continue;
          }
          if (quiet && _isQuietHoursSubject(n.type)) {
            // Defer alerting until Quiet Hours end.
            continue;
          }
          if (allowed && !_stopped) {
            await _showNotification(alertForNotification(n, at: now));
          }
          retainedSeen.add(key);
        }
        nextSeen = retainedSeen.intersection(currentKeys);
      } catch (e) {
        debugPrint(
          '[background_notifications_controller.dart] Bell sync failed: $e',
        );
      }
    }

    // 3. Fallback unread chat alerts when instant chat delivery is not active.
    if (!_stopped && !await _safeSkipChatFallback()) {
      try {
        final (settings, channels) = await (
          _loadMySettings(),
          _listChatChannels(),
        ).wait;
        reachedServer = true;
        final choices = ChatAlertChoices.fromSettings(settings);

        final updatedChat = <int, int>{};
        ChatNicknames? cachedNicknames;

        for (final ch in channels) {
          final unread = ch.unreadCount + ch.branchUnreadCount;
          if (unread <= 0 || ch.lastMessageId <= 0) continue;

          if (!state.initialized) {
            updatedChat[ch.id] = ch.lastMessageId;
            continue;
          }

          final prevAlerted = state.alertedChatMessages[ch.id] ?? 0;
          final floor = prevAlerted > ch.lastReadMessageId
              ? prevAlerted
              : ch.lastReadMessageId;
          if (ch.lastMessageId <= floor) {
            if (prevAlerted > 0) updatedChat[ch.id] = prevAlerted;
            continue;
          }

          final reason = allowed && !_stopped
              ? await choices.reasonToAlert(
                  ch,
                  mentionsMe: () => _mentions.after(ch, floor, _userId()),
                )
              : null;
          if (reason != null && !_stopped) {
            if (ch.isDirect && cachedNicknames == null) {
              try {
                cachedNicknames = await _loadChatNicknames();
              } catch (_) {
                cachedNicknames = ChatNicknames.none;
              }
            }
            await _showChat(
              ChatAlertsController.alertFor(
                ch,
                me: _userId(),
                at: now,
                reason: reason,
                nicknames: cachedNicknames ?? ChatNicknames.none,
                hideNames: choices.hideNames,
              ),
            );
          }
          updatedChat[ch.id] = ch.lastMessageId;
        }
        nextChat = updatedChat;
      } catch (e) {
        debugPrint(
          '[background_notifications_controller.dart] Chat fallback sync failed: $e',
        );
      }
    }

    if (reachedServer) {
      await _safeSaveState(
        BackgroundNotificationsState(
          initialized: true,
          seenNotificationKeys: nextSeen,
          alertedChatMessages: nextChat,
        ),
      );
    }
    return reachedServer;
  }

  /// Reports whether [now] falls inside [hours], matching the backend's
  /// `QuietHours.IsQuiet` calculation.
  static bool isInQuietHours(NotificationQuietHours hours, DateTime now) {
    if (!hours.enabled || hours.startMinute == hours.endMinute) return false;
    final shifted = now.toUtc().add(Duration(minutes: hours.utcOffsetMinutes));
    final minute = shifted.hour * 60 + shifted.minute;
    if (hours.startMinute < hours.endMinute) {
      return minute >= hours.startMinute && minute < hours.endMinute;
    }
    return minute >= hours.startMinute || minute < hours.endMinute;
  }

  /// Builds a stable deduplication key for a bell notification [n].
  static String notificationKey(AppNotification n) => switch (n.type) {
    NotificationType.backupDue => 'backup_due',
    NotificationType.backupStale =>
      'backup_stale:${n.lastBackupAt?.toUtc().toIso8601String() ?? ''}',
    NotificationType.backupCheckFailed =>
      'backup_check_failed:${n.deviceSerial}:${n.checkedAt?.toUtc().toIso8601String() ?? ''}',
    NotificationType.backupKeyUnconfirmed => 'backup_key_unconfirmed',
    NotificationType.offsiteBackupFailed =>
      'offsite_backup_failed:${n.failure}:${n.checkedAt?.toUtc().toIso8601String() ?? ''}',
    NotificationType.offsiteBackupStale =>
      'offsite_backup_stale:${n.lastBackupAt?.toUtc().toIso8601String() ?? ''}',
    NotificationType.cameraCard =>
      'camera_card:${n.deviceSerial}:${n.photos}:${n.videos}',
    NotificationType.oneAdmin => 'one_admin',
    NotificationType.feedNewEntries =>
      'feed_new_entries:${n.feedId ?? 0}:${n.entryCount}:${n.feedCount}:${n.digest}',
    NotificationType.photoComments =>
      'photo_comments:${n.albumId ?? 0}:${n.commentCount}',
    NotificationType.calendarReminder =>
      'calendar_reminder:${n.eventId ?? 0}:${n.startsAt?.toUtc().toIso8601String() ?? ''}',
    NotificationType.accountActivity || NotificationType.householdActivity =>
      '${n.type.wire}:${n.activityCount}:${n.activityAction}:${n.activityActor}:${n.activityTarget}',
  };

  /// Builds a concise phone alert for bell notification [n].
  static LocalAlert alertForNotification(
    AppNotification n, {
    required DateTime at,
  }) {
    final (title, body) = switch (n.type) {
      NotificationType.backupDue => (
        'Backup needed',
        'No complete snapshot backup on a backup drive yet.',
      ),
      NotificationType.backupStale => (
        'Backup overdue',
        'Plug in your backup drive to run a fresh snapshot.',
      ),
      NotificationType.backupCheckFailed => (
        'Backup check failed',
        'A backup drive reported damaged data.',
      ),
      NotificationType.backupKeyUnconfirmed => (
        'Write down your Backup Key',
        'Open Storage to write down the 16-word Backup Key.',
      ),
      NotificationType.offsiteBackupFailed => (
        'Off-site backup failed',
        'Check off-site backup settings in Storage.',
      ),
      NotificationType.offsiteBackupStale => (
        'Off-site backup overdue',
        'Your off-site copy is out of date.',
      ),
      NotificationType.cameraCard => (
        'Camera card ready',
        'New photos or videos are ready to import.',
      ),
      NotificationType.oneAdmin => (
        'Add a backup admin',
        'Only one admin account is active on this Quark.',
      ),
      NotificationType.feedNewEntries => (
        n.feedName.isNotEmpty ? n.feedName : 'Feeds',
        n.entryCount == 1 ? '1 new article' : '${n.entryCount} new articles',
      ),
      NotificationType.photoComments => (
        n.albumName.isNotEmpty ? n.albumName : 'Shared album',
        n.commentCount == 1
            ? '1 new comment'
            : '${n.commentCount} new comments',
      ),
      NotificationType.calendarReminder => (
        n.eventTitle.isNotEmpty ? n.eventTitle : 'Calendar',
        'Upcoming reminder',
      ),
      NotificationType.accountActivity => (
        'A change to your account',
        n.activityCount > 1
            ? '${n.activityCount} changes were made to your account.'
            : ActivityText.sentence(
                action: n.activityAction,
                actor: n.activityActor,
                target: '',
                self: null,
                own: true,
              ),
      ),
      NotificationType.householdActivity => (
        'A change to who uses this Quark',
        n.activityCount > 1
            ? '${n.activityCount} changes were made to other accounts.'
            : ActivityText.sentence(
                action: n.activityAction,
                actor: n.activityActor,
                target: n.activityTarget,
                self: null,
              ),
      ),
    };
    final route = n.link.startsWith('/') ? n.link : '/${n.link}';
    return LocalAlert(
      id: _stableAlertId(notificationKey(n)),
      at: at,
      title: title,
      body: body,
      link: 'quark://app$route',
    );
  }

  static bool _isQuietHoursSubject(NotificationType type) =>
      type == NotificationType.feedNewEntries ||
      type == NotificationType.photoComments;

  static int _stableAlertId(String key) {
    // Deterministic FNV-1a 32-bit hash mapped cleanly into the bell ID band.
    var hash = 0x811c9dc5;
    for (final unit in key.codeUnits) {
      hash ^= unit;
      hash = (hash * 0x01000193) & 0x7fffffff;
    }
    return bellIdBase + (hash % _bellIdSpan);
  }

  Future<bool> _safeAllowed() async {
    try {
      return await _areAllowed();
    } catch (_) {
      return false;
    }
  }

  Future<bool> _safeSkipChatFallback() async {
    try {
      return await _skipChatFallback();
    } catch (_) {
      return false;
    }
  }

  Future<void> _safeRun(Future<void> Function() task, String label) async {
    try {
      await task();
    } catch (e) {
      debugPrint(
        '[background_notifications_controller.dart] $label sync failed: $e',
      );
    }
  }

  Future<BackgroundNotificationsState> _safeLoadState() async {
    try {
      return await _loadState();
    } catch (_) {
      return BackgroundNotificationsState.initial;
    }
  }

  Future<void> _safeSaveState(BackgroundNotificationsState state) async {
    try {
      await _saveState(state);
    } catch (e) {
      debugPrint(
        '[background_notifications_controller.dart] Failed to save state: $e',
      );
    }
  }

  /// Releases listeners.
  void dispose() {
    _sessionToken?.removeListener(_onSessionOrHostChanged);
    _host?.removeListener(_onSessionOrHostChanged);
  }

  static ValueListenable<String?> _appSession() =>
      AppSettings.instance.sessionTokenNotifier;

  static ValueListenable<String?> _appActiveHost() =>
      AppSettings.instance.activeHostNotifier;

  static int? _appUserId() => AppSettings.instance.userId.value;

  static Future<ChatNicknames> _appNicknames() =>
      ChatNicknamesController.instance.load();

  static Future<void> _defaultSyncCalendarAlerts() async {
    await CalendarAlertsController.instance.start();
    await CalendarAlertsController.instance.sync();
  }

  static Future<void> _defaultPlanMorningSummary() async {
    MorningSummaryController.instance.start();
    await MorningSummaryController.instance.plan();
  }

  static Future<bool> _defaultSkipChatFallback() async {
    final instantChat = InstantChatServiceController.instance;
    if (!instantChat.hasLoaded) {
      await instantChat.load();
    }
    return instantChat.enabled;
  }
}
