import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:quark/controllers/local_alerts_permission_controller.dart';
import 'package:quark/models/chat_message_reminder.dart';
import 'package:quark/router.dart' show AppRoutes;
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/chat_reminders_store.dart';
import 'package:quark/services/local_alerts.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';

/// Schedules [callback] after [delay] and returns a cancel function.
typedef ChatReminderTimerFn =
    void Function() Function(Duration delay, void Function() callback);

/// App-scoped controller for private on-device chat message reminders (#5500).
///
/// Enforces:
/// - **Strict scope isolation:** reminders are loaded and persisted per
///   `(normalizedHost, accountId)` via [ChatRemindersStore] and wiped cleanly
///   (canceling any scheduled [LocalAlerts]) on sign-out or host removal.
/// - **Zero plaintext off-device or at rest:** stores only `(id, channelId,
///   messageId, rootId, remindAt, createdAt)`. On iOS and Android, schedules a
///   [LocalAlert] with generic privacy-preserving copy ([alertTitle],
///   [alertBody]) and deep-link `quark://app/chat?channel=<id>&message=<id>`.
/// - **Non-overlapping `LocalAlerts` IDs:** maps each reminder into
///   `2_100_000_000 .. 2_139_999_999`, strictly disjoint from
///   `CalendarAlertsController` (`0 .. 999_999_999`),
///   `MorningSummaryController` (`1_000_000_000 .. 1_099_999_999`), and
///   `ChatAlertsController` (`1_100_000_000 .. 2_099_999_999`), while fitting
///   within signed 32-bit integers on Android.
/// - **Cross-platform in-app timer:** while Quark is open (including Web,
///   Linux, macOS, and Windows where [LocalAlerts] is unsupported, or mobile
///   when Chat is already open), fires a timer right at `remindAt` so
///   [dueReminders] updates immediately and surfaces `ChatDueReminderBanner`.
/// - **Constructor guardrail:** never touches platform channels or
///   `WidgetsBinding` inside the constructor; listeners attach only in [start].
class ChatRemindersController extends ChangeNotifier
    with SafeNotifier, WidgetsBindingObserver {
  /// Creates a reminders controller with injectable collaborators.
  ChatRemindersController({
    ChatRemindersStore store = ChatRemindersStore.instance,
    String? Function()? activeHost,
    int? Function()? accountId,
    String? Function()? sessionToken,
    Listenable? scopeChanges,
    bool Function()? isAlertsSupported,
    Future<bool> Function() areAlertsAllowed = LocalAlerts.areAllowed,
    LocalAlertsPermissionController? permission,
    Future<void> Function(LocalAlert alert) scheduleAlert =
        LocalAlerts.schedule,
    Future<void> Function(int id) cancelAlert = LocalAlerts.cancel,
    DateTime Function()? now,
    ChatReminderTimerFn? scheduleTimer,
    bool observeLifecycle = true,
  }) : _store = store,
       _activeHost = activeHost ?? (() => AppSettings.instance.activeHost),
       _accountId = accountId ?? (() => AppSettings.instance.userId.value),
       _sessionToken =
           sessionToken ?? (() => AppSettings.instance.sessionToken),
       _providedScopeChanges = scopeChanges,
       _isAlertsSupported =
           isAlertsSupported ?? (() => LocalAlerts.isSupported),
       _areAlertsAllowed = areAlertsAllowed,
       _permission = permission ?? LocalAlertsPermissionController.instance,
       _scheduleAlert = scheduleAlert,
       _cancelAlert = cancelAlert,
       _now = now ?? (() => DateTime.now().toUtc()),
       _scheduleTimer = scheduleTimer ?? _defaultScheduleTimer,
       _observeLifecycle = observeLifecycle;

  /// Shared app-wide instance started from `main.dart`.
  static final ChatRemindersController instance = ChatRemindersController();

  /// Dedicated `LocalAlerts` integer ID base above Calendar, Morning Summary,
  /// and Chat message alerts (`>= 2_100_000_000`).
  static const int alertIdBase = 2100000000;

  /// Number of `LocalAlerts` integer IDs reserved for chat message reminders
  /// (`2_100_000_000 .. 2_139_999_999` <= `2^31 - 1`).
  static const int alertIdSpan = 40000000;

  /// Generic lock-screen notification title carrying zero message content.
  static const String alertTitle = 'Chat reminder';

  /// Generic lock-screen notification body carrying zero message content,
  /// sender name, or channel name.
  static const String alertBody =
      'Open Quark to view the message you asked to come back to';

  final ChatRemindersStore _store;
  final String? Function() _activeHost;
  final int? Function() _accountId;
  final String? Function() _sessionToken;
  final Listenable? _providedScopeChanges;
  final bool Function() _isAlertsSupported;
  final Future<bool> Function() _areAlertsAllowed;
  final LocalAlertsPermissionController _permission;
  final Future<void> Function(LocalAlert alert) _scheduleAlert;
  final Future<void> Function(int id) _cancelAlert;
  final DateTime Function() _now;
  final ChatReminderTimerFn _scheduleTimer;
  final bool _observeLifecycle;

  Listenable? _scopeChanges;
  bool _started = false;
  (String, int)? _openScope;
  Future<void>? _loading;
  List<ChatMessageReminder> _reminders = const [];
  void Function()? _cancelNextTimer;
  DateTime? _nextTimerAt;

  /// All reminders (upcoming and due) for the active `(host, accountId)` scope,
  /// ordered by `remindAt` ascending.
  List<ChatMessageReminder> get reminders => List.unmodifiable(_reminders);

  /// Reminders in the active scope whose `remindAt` has arrived (`<= now`),
  /// ordered oldest-due first.
  List<ChatMessageReminder> get dueReminders {
    final currentNow = _now().toUtc();
    return [
      for (final reminder in _reminders)
        if (reminder.isDueAt(currentNow)) reminder,
    ];
  }

  /// Reminders in the active scope whose `remindAt` is still in the future.
  List<ChatMessageReminder> get upcomingReminders {
    final currentNow = _now().toUtc();
    return [
      for (final reminder in _reminders)
        if (!reminder.isDueAt(currentNow)) reminder,
    ];
  }

  /// Whether an active reminder exists for ([channelId], [messageId]).
  bool hasReminder(int channelId, int messageId) =>
      reminderFor(channelId, messageId) != null;

  /// Returns the active reminder for ([channelId], [messageId]), or null.
  ChatMessageReminder? reminderFor(int channelId, int messageId) {
    for (final r in _reminders) {
      if (r.channelId == channelId && r.messageId == messageId) return r;
    }
    return null;
  }

  /// Deterministic positive 32-bit `LocalAlerts` ID in
  /// `[alertIdBase, alertIdBase + alertIdSpan)` for a message reminder.
  static int alertIdFor({
    required String host,
    required int accountId,
    required int channelId,
    required int messageId,
  }) {
    final key =
        '${ChatRemindersStore.normalizeHost(host)}|$accountId|$channelId|$messageId';
    // 32-bit FNV-1a hash folded into [0, alertIdSpan).
    var hash = 0x811c9dc5;
    for (final unit in key.codeUnits) {
      hash ^= unit;
      hash = (hash * 0x01000193) & 0x7fffffff;
    }
    return alertIdBase + (hash % alertIdSpan);
  }

  /// Builds the generic privacy-preserving [LocalAlert] for [reminder].
  static LocalAlert buildLocalAlert({
    required String host,
    required int accountId,
    required ChatMessageReminder reminder,
  }) => LocalAlert(
    id: alertIdFor(
      host: host,
      accountId: accountId,
      channelId: reminder.channelId,
      messageId: reminder.messageId,
    ),
    at: reminder.remindAt.toLocal(),
    title: alertTitle,
    body: alertBody,
    link:
        'quark://app'
        '${AppRoutes.chatMessageReminder(reminder.channelId, reminder.messageId, rootId: reminder.rootId)}',
  );

  (String, int)? get _desiredScope {
    final token = _sessionToken();
    if (token == null || token.isEmpty) return null;
    final host = ChatRemindersStore.normalizeHost(_activeHost() ?? '');
    final uid = _accountId();
    if (host.isEmpty || uid == null || uid <= 0) return null;
    return (host, uid);
  }

  /// Starts observing account/host scope changes and foreground app resumes.
  /// Safe to call more than once.
  Future<void> start() async {
    if (_started) return;
    _started = true;
    final listenable =
        _providedScopeChanges ??
        Listenable.merge([
          AppSettings.instance.sessionTokenNotifier,
          AppSettings.instance.userId,
        ]);
    _scopeChanges = listenable..addListener(_onScopeChanged);
    if (_observeLifecycle) {
      WidgetsBinding.instance.addObserver(this);
    }
    await reload();
  }

  /// Reloads reminders for the current `(normalizedHost, accountId)` scope.
  Future<void> reload() async {
    final scope = _desiredScope;
    if (scope == null) {
      _clearMemory();
      notifyListeners();
      return;
    }
    _openScope = scope;
    final run = _loadForScope(scope);
    _loading = run;
    await run;
  }

  Future<void> _loadForScope((String, int) scope) async {
    List<ChatMessageReminder> loaded = const [];
    try {
      loaded = await _store.read(scope.$1, scope.$2);
    } on Object catch (e) {
      debugPrint('[chat_reminders_controller.dart] load failed: $e');
    }
    if (isDisposed || _desiredScope != scope) return;
    _openScope = scope;
    _reminders = loaded;
    _armNextTimer();
    notifyListeners();
  }

  /// Schedules or replaces a reminder for ([channelId], [messageId]) at
  /// [remindAt]. Throws [ArgumentError] if [remindAt] is not in the future.
  Future<ChatMessageReminder> setReminder({
    required int channelId,
    required int messageId,
    required DateTime remindAt,
    int? rootId,
  }) async {
    if (_loading != null) await _loading;
    final scope = _desiredScope;
    if (scope == null) {
      throw StateError('cannot set a chat reminder while signed out');
    }
    if (_openScope != scope) {
      await reload();
    }
    final currentNow = _now().toUtc();
    final targetUtc = remindAt.toUtc();
    if (!targetUtc.isAfter(currentNow)) {
      throw ArgumentError.value(
        remindAt,
        'remindAt',
        'reminder time must be in the future',
      );
    }

    final reminder = ChatMessageReminder(
      id: ChatMessageReminder.idFor(channelId, messageId),
      channelId: channelId,
      messageId: messageId,
      rootId: rootId,
      remindAt: targetUtc,
      createdAt: currentNow,
    );

    final next = [
      for (final existing in _reminders)
        if (existing.id != reminder.id) existing,
      reminder,
    ]..sort((a, b) => a.remindAt.compareTo(b.remindAt));

    _reminders = List.unmodifiable(next);
    await _store.write(scope.$1, scope.$2, _reminders);
    _armNextTimer();
    notifyListeners();

    if (_isAlertsSupported()) {
      try {
        var allowed = await _areAlertsAllowed();
        if (!allowed) {
          allowed = await _permission.requestPermission();
        }
        if (allowed && !isDisposed && _desiredScope == scope) {
          await _scheduleAlert(
            buildLocalAlert(
              host: scope.$1,
              accountId: scope.$2,
              reminder: reminder,
            ),
          );
        }
      } on Object catch (e) {
        debugPrint('[chat_reminders_controller.dart] local alert skipped: $e');
      }
    }

    return reminder;
  }

  /// Cancels any active reminder on ([channelId], [messageId]).
  Future<bool> cancelForMessage(int channelId, int messageId) =>
      dismiss(ChatMessageReminder.idFor(channelId, messageId));

  /// Dismisses or cancels reminder [reminderId], removing it from storage and
  /// canceling its scheduled [LocalAlert].
  Future<bool> dismiss(String reminderId) async {
    if (_loading != null) await _loading;
    final scope = _openScope ?? _desiredScope;
    if (scope == null) return false;
    final removed = _reminders.where((r) => r.id == reminderId).firstOrNull;
    if (removed == null) return false;

    _reminders = List.unmodifiable([
      for (final r in _reminders)
        if (r.id != reminderId) r,
    ]);
    await _store.write(scope.$1, scope.$2, _reminders);
    _armNextTimer();
    notifyListeners();

    if (_isAlertsSupported()) {
      try {
        await _cancelAlert(
          alertIdFor(
            host: scope.$1,
            accountId: scope.$2,
            channelId: removed.channelId,
            messageId: removed.messageId,
          ),
        );
      } on Object catch (e) {
        debugPrint('[chat_reminders_controller.dart] cancel alert failed: $e');
      }
    }
    return true;
  }

  /// Wipes every reminder and cancels scheduled [LocalAlerts] across all
  /// accounts stored for [host] (called when a Quark is forgotten or its
  /// address changes).
  Future<void> forgetHost(String host) async {
    final normalized = ChatRemindersStore.normalizeHost(host);
    if (normalized.isEmpty) return;
    try {
      final stored = await _store.readAllForHost(normalized);
      if (_isAlertsSupported()) {
        for (final entry in stored) {
          try {
            await _cancelAlert(
              alertIdFor(
                host: normalized,
                accountId: entry.accountId,
                channelId: entry.reminder.channelId,
                messageId: entry.reminder.messageId,
              ),
            );
          } on Object {
            // Best-effort cleanup on host removal.
          }
        }
      }
      await _store.forgetHost(normalized);
    } on Object catch (e) {
      debugPrint('[chat_reminders_controller.dart] host wipe failed: $e');
    }
    if (_openScope?.$1 == normalized) {
      _clearMemory();
      notifyListeners();
    }
  }

  void _onScopeChanged() {
    final nextScope = _desiredScope;
    final previousScope = _openScope;
    if (nextScope == previousScope) return;

    // Sign-out: sessionToken became null while a scope was open -> cancel its
    // local alerts and wipe its stored reminders cleanly.
    final signedOut = _sessionToken() == null || _sessionToken()!.isEmpty;
    if (signedOut && previousScope != null) {
      final toCancel = _reminders;
      _clearMemory();
      notifyListeners();
      unawaited(_wipeSignedOutScope(previousScope, toCancel));
      return;
    }

    unawaited(reload());
  }

  Future<void> _wipeSignedOutScope(
    (String, int) scope,
    List<ChatMessageReminder> inMemory,
  ) async {
    try {
      final persisted = inMemory.isNotEmpty
          ? inMemory
          : await _store.read(scope.$1, scope.$2);
      if (_isAlertsSupported()) {
        for (final r in persisted) {
          try {
            await _cancelAlert(
              alertIdFor(
                host: scope.$1,
                accountId: scope.$2,
                channelId: r.channelId,
                messageId: r.messageId,
              ),
            );
          } on Object {
            // Best-effort cleanup on sign-out.
          }
        }
      }
      await _store.forget(scope.$1, scope.$2);
    } on Object catch (e) {
      debugPrint('[chat_reminders_controller.dart] sign-out wipe failed: $e');
    }
  }

  void _armNextTimer() {
    _cancelNextTimer?.call();
    _cancelNextTimer = null;
    _nextTimerAt = null;
    if (isDisposed || _reminders.isEmpty) return;

    final currentNow = _now().toUtc();
    DateTime? earliest;
    for (final r in _reminders) {
      if (currentNow.isBefore(r.remindAt)) {
        if (earliest == null || r.remindAt.isBefore(earliest)) {
          earliest = r.remindAt;
        }
      }
    }
    if (earliest == null) return;
    _nextTimerAt = earliest;
    final delay = earliest.difference(currentNow);
    _cancelNextTimer = _scheduleTimer(
      delay.isNegative ? Duration.zero : delay,
      () {
        _cancelNextTimer = null;
        _nextTimerAt = null;
        if (isDisposed) return;
        _armNextTimer();
        notifyListeners();
      },
    );
  }

  void _clearMemory() {
    _cancelNextTimer?.call();
    _cancelNextTimer = null;
    _nextTimerAt = null;
    _openScope = null;
    _reminders = const [];
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && !isDisposed) {
      // Surface any reminders that came due while the app was in the
      // background and refresh the next timer deadline.
      final beforeNext = _nextTimerAt;
      _armNextTimer();
      if (dueReminders.isNotEmpty || _nextTimerAt != beforeNext) {
        notifyListeners();
      }
    }
  }

  @override
  void dispose() {
    if (_started) {
      _scopeChanges?.removeListener(_onScopeChanged);
      if (_observeLifecycle) {
        WidgetsBinding.instance.removeObserver(this);
      }
      _started = false;
    }
    _clearMemory();
    super.dispose();
  }

  static void Function() _defaultScheduleTimer(
    Duration delay,
    void Function() callback,
  ) {
    final timer = Timer(delay, callback);
    return timer.cancel;
  }
}
