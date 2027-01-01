import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:quark/models/app_notification.dart';
import 'package:quark/models/job.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/services/feeds_service.dart';
import 'package:quark/services/notifications_service.dart';
import 'package:quark/utils/error_text.dart';

/// The signed-in account's notifications and which types it turned off, for
/// the whole app session (#2493, #3717).
///
/// One instance, [instance], feeds the top bar's bell, the list it opens and
/// the switches in Settings. The list is fetched again when the session
/// changes, when a `backup_completed`, `backup_checked`, `account_changed`,
/// `devices_changed`, `feed_synced`, `feed_state_changed`,
/// `calendar_changed`, `photo_comments_changed`, `albums_changed`, or `resync`
/// event arrives, when the app comes back to
/// the foreground, after a switch or quiet hours setting is saved, and at the
/// list's `refreshAt`, when a calendar reminder falls due or stops being due
/// (#4843). While a calendar reminder is listed it notifies every minute, so
/// "starts in 15 min" counts down.
///
/// Service calls arrive as function parameters defaulting to the real static
/// methods, so a test passes fakes without a mocking library.
class NotificationsController extends ChangeNotifier {
  /// Creates a controller talking to the real services unless overridden.
  NotificationsController({
    Future<NotificationList> Function() listNotifications =
        NotificationsService.list,
    Future<Set<String>> Function()? readDisabled,
    Future<Set<String>> Function(NotificationType type, bool enabled)?
    saveEnabled,
    Future<Set<String>> Function(
      Iterable<NotificationType> types,
      bool enabled,
    )?
    saveGroupEnabled,
    Future<NotificationQuietHours> Function()? readQuietHours,
    Future<NotificationQuietHours> Function(NotificationQuietHours hours)
        saveQuietHours =
        NotificationsService.setQuietHours,
    Future<NotificationPreferences> Function() readPreferences =
        NotificationsService.preferences,
    Future<void> Function({int? feedId}) dismissFeedNotifications =
        FeedsService.dismissNotifications,
    Stream<FileEvent> Function() events = _appEvents,
    ValueListenable<String?> Function() session = _appSession,
    DateTime Function() clock = DateTime.now,
    int Function() utcOffsetMinutes = _defaultUtcOffsetMinutes,
  }) : _listNotifications = listNotifications,
       _readDisabled = readDisabled,
       _saveEnabled = saveEnabled ?? NotificationsService.setEnabled,
       _saveGroupEnabled =
           saveGroupEnabled ??
           (saveEnabled != null
               ? (types, enabled) async {
                   var result = const <String>{};
                   for (final type in types) {
                     result = await saveEnabled(type, enabled);
                   }
                   return result;
                 }
               : NotificationsService.setGroupEnabled),
       _readQuietHours = readQuietHours,
       _saveQuietHours = saveQuietHours,
       _readPreferences = readPreferences,
       _dismissFeedNotifications = dismissFeedNotifications,
       _events = events,
       _session = session,
       _clock = clock,
       _utcOffsetMinutes = utcOffsetMinutes;

  /// The app's one controller.
  static final NotificationsController instance = NotificationsController();

  final Future<NotificationList> Function() _listNotifications;
  final Future<Set<String>> Function()? _readDisabled;
  final Future<Set<String>> Function(NotificationType type, bool enabled)
  _saveEnabled;
  final Future<Set<String>> Function(
    Iterable<NotificationType> types,
    bool enabled,
  )
  _saveGroupEnabled;
  final Future<NotificationQuietHours> Function()? _readQuietHours;
  final Future<NotificationQuietHours> Function(NotificationQuietHours hours)
  _saveQuietHours;
  final Future<NotificationPreferences> Function() _readPreferences;
  final Future<void> Function({int? feedId}) _dismissFeedNotifications;
  final Stream<FileEvent> Function() _events;
  final ValueListenable<String?> Function() _session;
  final DateTime Function() _clock;
  final int Function() _utcOffsetMinutes;

  /// The least wait before fetching again at a `refreshAt`, so a clock
  /// running ahead of the Quark's cannot fetch in a loop.
  static const Duration minRefreshDelay = Duration(seconds: 15);

  /// How often a listed calendar reminder's copy is brought up to date.
  static const Duration reminderTick = Duration(minutes: 1);

  Timer? _refreshTimer;
  Timer? _reminderTicker;

  StreamSubscription<FileEvent>? _subscription;
  ValueListenable<String?>? _sessionToken;
  AppLifecycleListener? _lifecycle;

  /// Bumped by every [load] and by a session change, so a slower, older
  /// answer is dropped.
  int _generation = 0;

  /// Bumped by a session change only, so a preferences answer for the
  /// previous account is dropped.
  int _account = 0;

  List<AppNotification> _notifications = const [];
  bool _hasLoaded = false;
  String? _error;

  Set<String> _disabled = const {};
  NotificationQuietHours _quietHours = const NotificationQuietHours();
  bool _preferencesLoaded = false;
  bool _isSaving = false;
  String? _preferencesError;

  /// The account's current notifications.
  List<AppNotification> get notifications => _notifications;

  /// The time to write the notifications' copy against.
  DateTime get now => _clock();

  /// Whether [notifications] has been fetched for this session, so an empty
  /// list means there are none rather than that nobody has asked yet.
  bool get hasLoaded => _hasLoaded;

  /// Copy for the last failed fetch of [notifications], or null.
  String? get error => _error;

  /// Whether a user is signed in. False before [start].
  bool get isSignedIn => _sessionToken?.value != null;

  /// Whether [isEnabled] reflects what the Quark holds, which it does once
  /// [loadPreferences] has answered for this account.
  bool get preferencesLoaded => _preferencesLoaded;

  /// Whether [setEnabled] is saving. One save runs at a time, since each one
  /// reads the settings and writes them back whole.
  bool get isSaving => _isSaving;

  /// Copy for the last failed [loadPreferences] or [setEnabled], or null.
  String? get preferencesError => _preferencesError;

  /// Whether the account receives notifications of [type].
  bool isEnabled(NotificationType type) => !_disabled.contains(type.wire);

  /// Whether at least one notification type in [types] is enabled.
  bool isGroupEnabled(Iterable<NotificationType> types) => types.any(isEnabled);

  /// Current quiet hours setting for suppressing feed and photo comment
  /// notifications.
  NotificationQuietHours get quietHours => _quietHours;

  /// Subscribes to the events stream, the session and the app's lifecycle,
  /// loading whenever a user is signed in so the bell's count is right before
  /// it is opened. Safe to call more than once.
  void start() {
    if (_subscription != null) return;
    _subscription = _events().listen(_onEvent);
    _lifecycle = AppLifecycleListener(onResume: _onResume);
    final session = _sessionToken = _session()..addListener(_onSessionChanged);
    if (session.value != null) {
      unawaited(load());
      unawaited(loadPreferences());
    }
  }

  /// Signing in (or in as someone else) loads that account's notifications;
  /// signing out forgets them and the switches, so nothing of another
  /// session's shows.
  void _onSessionChanged() {
    _account++;
    _disabled = const {};
    _quietHours = const NotificationQuietHours();
    _preferencesLoaded = false;
    _isSaving = false;
    _preferencesError = null;
    _notifications = const [];
    _hasLoaded = false;
    _error = null;
    _schedule(null);
    if (isSignedIn) {
      unawaited(load());
      unawaited(loadPreferences());
      return;
    }
    _generation++;
    notifyListeners();
  }

  void _onEvent(FileEvent event) {
    // A completed backup clears the backup reminders. An account change can
    // make this user an admin or stop them being one, and only admins get
    // them. A drive plugged in or removed brings or clears a camera card's
    // notification, and so does a camera import finishing. A resync means
    // the socket dropped events.
    final data = event.data;
    final cameraImportDone =
        event.kind == 'job_completed' &&
        data is Map &&
        data['kind'] == JobKinds.cameraImport;
    if (cameraImportDone ||
        const {
          'backup_completed',
          'backup_checked',
          'backup_key_confirmed',
          'account_changed',
          'devices_changed',
          'feed_synced',
          'feed_state_changed',
          'calendar_changed',
          'photo_comments_changed',
          'albums_changed',
          'resync',
        }.contains(event.kind)) {
      _refetch();
    }
  }

  void _onResume() {
    _refetch();
    unawaited(_syncQuietHoursOffsetIfNeeded());
  }

  void _refetch() {
    if (isSignedIn) unawaited(load());
  }

  /// Fetches [notifications]. Never throws: a failure lands in [error] and
  /// keeps the list already shown.
  Future<void> load() async {
    final generation = ++_generation;
    notifyListeners();
    try {
      final list = await _listNotifications();
      if (generation != _generation) return;
      _notifications = list.notifications;
      _hasLoaded = true;
      _error = null;
      _schedule(list.refreshAt);
    } catch (e) {
      if (generation != _generation) return;
      debugPrint('[notifications_controller.dart] Failed to list: $e');
      _error = Errors.message(e, 'load your notifications');
    }
    notifyListeners();
  }

  /// Fetches again at [refreshAt], and ticks while a calendar reminder is
  /// listed. Null [refreshAt] and no reminder stop both.
  void _schedule(DateTime? refreshAt) {
    _refreshTimer?.cancel();
    _refreshTimer = null;
    if (refreshAt != null) {
      final wait = refreshAt.difference(now);
      _refreshTimer = Timer(
        wait < minRefreshDelay ? minRefreshDelay : wait,
        _refetch,
      );
    }
    final hasReminder = _notifications.any(
      (n) => n.type == NotificationType.calendarReminder,
    );
    if (!hasReminder) {
      _reminderTicker?.cancel();
      _reminderTicker = null;
    } else {
      _reminderTicker ??= Timer.periodic(
        reminderTick,
        (_) => notifyListeners(),
      );
    }
  }

  /// Fetches which types the account turned off and its quiet hours. Never
  /// throws: a failure lands in [preferencesError].
  Future<void> loadPreferences() async {
    final account = _account;
    _preferencesError = null;
    notifyListeners();
    try {
      late final Set<String> disabled;
      late final NotificationQuietHours quietHours;
      if (_readDisabled == null && _readQuietHours == null) {
        final prefs = await _readPreferences();
        disabled = prefs.disabled;
        quietHours = prefs.quietHours;
      } else {
        disabled = _readDisabled != null ? await _readDisabled() : const {};
        quietHours = _readQuietHours != null
            ? await _readQuietHours()
            : const NotificationQuietHours();
      }
      if (account != _account) return;
      _disabled = disabled;
      _quietHours = quietHours;
      _preferencesLoaded = true;
    } catch (e) {
      if (account != _account) return;
      debugPrint('[notifications_controller.dart] Failed to read prefs: $e');
      _preferencesError = Errors.message(e, 'load your notification settings');
    }
    notifyListeners();
    unawaited(_syncQuietHoursOffsetIfNeeded());
  }

  /// Keeps the server's saved quiet-hours UTC offset aligned with this
  /// device's current local offset across daylight-saving changes and travel
  /// (#5469). Runs quietly in the background without surfacing save errors.
  Future<void> _syncQuietHoursOffsetIfNeeded() async {
    if (!_preferencesLoaded || !_quietHours.enabled || _isSaving) return;
    final currentOffset = _utcOffsetMinutes().clamp(-720, 840);
    if (_quietHours.utcOffsetMinutes == currentOffset) return;
    final account = _account;
    final updated = _quietHours.copyWith(utcOffsetMinutes: currentOffset);
    try {
      final persisted = await _saveQuietHours(updated);
      if (account != _account || !_quietHours.enabled) return;
      _quietHours = persisted;
      notifyListeners();
      if (isSignedIn) unawaited(load());
    } catch (e) {
      debugPrint(
        '[notifications_controller.dart] Failed to refresh quiet-hours offset: $e',
      );
    }
  }

  /// Updates [quietHours] optimistically and rolls back on failure.
  Future<void> setQuietHours(NotificationQuietHours next) async {
    if (_isSaving || _quietHours == next) return;
    final account = _account;
    final before = _quietHours;
    _quietHours = next;
    _isSaving = true;
    _preferencesError = null;
    notifyListeners();
    var saved = false;
    try {
      final persisted = await _saveQuietHours(next);
      if (account != _account) return;
      _quietHours = persisted;
      saved = true;
    } catch (e) {
      if (account != _account) return;
      debugPrint(
        '[notifications_controller.dart] Failed to save quiet hours: $e',
      );
      _quietHours = before;
      _preferencesError = Errors.message(e, 'save quiet hours');
    }
    _isSaving = false;
    notifyListeners();
    if (saved) await load();
  }

  /// Dismisses active feed notification batches on the server and optimistically
  /// clears matching feed notifications from [notifications].
  Future<void> dismissFeedNotifications({int? feedId}) async {
    final hadMatching = _notifications.any(
      (n) =>
          n.type == NotificationType.feedNewEntries &&
          (feedId == null || n.feedId == feedId),
    );
    if (hadMatching) {
      _notifications = [
        for (final n in _notifications)
          if (n.type != NotificationType.feedNewEntries ||
              (feedId != null && n.feedId != feedId))
            n,
      ];
      notifyListeners();
    }
    try {
      await _dismissFeedNotifications(feedId: feedId);
    } catch (e) {
      debugPrint(
        '[notifications_controller.dart] Failed to dismiss feed notifications: $e',
      );
    }
    if (isSignedIn) await load();
  }

  /// Turns [type] on or off for the account: flips it at once, saves it, and
  /// puts it back with [preferencesError] set if the Quark refuses. A saved
  /// change fetches [notifications] again, since the Quark leaves out a type
  /// that is off. Does nothing while another save [isSaving].
  Future<void> setEnabled(NotificationType type, bool enabled) async {
    if (_isSaving || isEnabled(type) == enabled) return;
    final account = _account;
    final before = _disabled;
    _disabled = enabled
        ? before.difference({type.wire})
        : {...before, type.wire};
    _isSaving = true;
    _preferencesError = null;
    notifyListeners();
    var saved = false;
    try {
      final disabled = await _saveEnabled(type, enabled);
      if (account != _account) return;
      _disabled = disabled;
      saved = true;
    } catch (e) {
      if (account != _account) return;
      debugPrint('[notifications_controller.dart] Failed to save prefs: $e');
      _disabled = before;
      _preferencesError = Errors.message(e, 'save the setting');
    }
    _isSaving = false;
    notifyListeners();
    if (saved) await load();
  }

  /// Turns every type in [types] on or off together in one optimistic update
  /// and atomic save (#5469).
  Future<void> setGroupEnabled(
    Iterable<NotificationType> types,
    bool enabled,
  ) async {
    final typeList = types.toList(growable: false);
    if (typeList.isEmpty || _isSaving) return;
    final wires = {for (final type in typeList) type.wire};
    final nextDisabled = enabled
        ? _disabled.difference(wires)
        : {..._disabled, ...wires};
    if (setEquals(_disabled, nextDisabled)) return;
    final account = _account;
    final before = _disabled;
    _disabled = nextDisabled;
    _isSaving = true;
    _preferencesError = null;
    notifyListeners();
    var saved = false;
    try {
      final disabled = await _saveGroupEnabled(typeList, enabled);
      if (account != _account) return;
      _disabled = disabled;
      saved = true;
    } catch (e) {
      if (account != _account) return;
      debugPrint('[notifications_controller.dart] Failed to save prefs: $e');
      _disabled = before;
      _preferencesError = Errors.message(e, 'save the setting');
    }
    _isSaving = false;
    notifyListeners();
    if (saved) await load();
  }

  @override
  void dispose() {
    _refreshTimer?.cancel();
    _reminderTicker?.cancel();
    unawaited(_subscription?.cancel());
    _sessionToken?.removeListener(_onSessionChanged);
    _lifecycle?.dispose();
    super.dispose();
  }

  static ValueListenable<String?> _appSession() =>
      AppSettings.instance.sessionTokenNotifier;

  static int _defaultUtcOffsetMinutes() =>
      DateTime.now().timeZoneOffset.inMinutes.clamp(-720, 840);

  static Stream<FileEvent> _appEvents() {
    EventsService.instance.start();
    return EventsService.instance.events;
  }
}
