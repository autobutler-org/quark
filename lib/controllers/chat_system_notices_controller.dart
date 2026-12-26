import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:quark/models/chat_system_notice.dart';
import 'package:quark/services/chat_messages_service.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Lists one page of local system notices for a channel (#3566, #5551).
typedef ListChannelNoticesFn =
    Future<({List<ChatSystemNotice> notices, int? nextBefore, bool encrypted})>
    Function(int channelId, {int? before, int? limit});

/// Reads household system notice settings (#3566, #5551).
typedef FetchChatNoticeSettingsFn = Future<ChatSystemNoticeSettings> Function();

/// Updates household system notice settings (#3566, #5551).
typedef UpdateChatNoticeSettingsFn =
    Future<ChatSystemNoticeSettings> Function({
      required bool enabled,
      required int channelId,
      required ChatNoticeCategoriesData categories,
    });

/// Coordinates the open channel's local system notices and household notice
/// settings (#3566, #5551).
///
/// - [setChannel] scopes the controller to the active named, non-DM,
///   non-anonymous channel and loads its notices when [loadNow] is true.
/// - [loadSettings] and [saveSettings] read and update household notice
///   settings (`enabled`, `channelId`, and per-category toggles).
/// - Subscribes to `chat_system_notice` SSE events so newly posted local Quark
///   notices appear live in the open channel without a reload.
/// - Exposes [bannerItem] for the subtle latest-notice banner above the
///   timeline, which [dismissBanner] hides until a newer notice arrives.
class ChatSystemNoticesController extends ChangeNotifier with SafeNotifier {
  /// Builds a system notices controller with injectable collaborators.
  ChatSystemNoticesController({
    ListChannelNoticesFn? listNotices,
    FetchChatNoticeSettingsFn? fetchSettings,
    UpdateChatNoticeSettingsFn? updateSettings,
    Stream<FileEvent>? events,
    DateTime Function()? now,
  }) : _listNotices = listNotices ?? ChatMessagesService.listChannelNotices,
       _fetchSettings =
           fetchSettings ?? ChatMessagesService.fetchNoticeSettings,
       _updateSettings =
           updateSettings ?? ChatMessagesService.updateNoticeSettings,
       _now = now ?? DateTime.now {
    _events = (events ?? EventsService.instance.events).listen(_onEvent);
  }

  final ListChannelNoticesFn _listNotices;
  final FetchChatNoticeSettingsFn _fetchSettings;
  final UpdateChatNoticeSettingsFn _updateSettings;
  final DateTime Function() _now;
  late final StreamSubscription<FileEvent> _events;

  int? _channelId;
  int _generation = 0;
  List<ChatSystemNotice> _notices = const [];
  int? _nextBefore;
  bool _read = false;

  ChatSystemNoticeSettings? _settings;
  bool _settingsLoaded = false;

  /// Per-channel newest notice id dismissed from the banner above messages.
  final Map<int, int> _dismissedNoticeIdByChannel = {};

  /// The active channel id, or null when no eligible channel is open.
  int? get channelId => _channelId;

  /// Loaded system notices for the active channel, newest first.
  List<ChatSystemNotice> get notices => _notices;

  /// Number of loaded system notices in the active channel.
  int get count => _notices.length;

  /// Whether older system notices exist beyond the loaded page.
  bool get hasMore => _nextBefore != null && _nextBefore! > 0;

  /// Whether the initial notice list is loading.
  bool isLoading = false;

  /// Whether an older notice page is loading.
  bool isLoadingMore = false;

  /// Why the last [load] or [loadOlder] failed, for `Errors.message`.
  Object? error;

  /// Loaded household system notice settings, or null before [loadSettings].
  ChatSystemNoticeSettings? get settings => _settings;

  /// Whether household notice settings are loading.
  bool isLoadingSettings = false;

  /// Whether household notice settings are currently being saved.
  bool isSavingSettings = false;

  /// Why the last [loadSettings] or [saveSettings] failed, for `Errors.message`.
  Object? settingsError;

  /// Decoupled view items for `QuarkChatSystemNoticeList`.
  List<ChatSystemNoticeItem> get items => [
    for (final n in _notices) _toItem(n),
  ];

  /// The newest active notice in the active channel for the banner above
  /// the message list, or null when none is present or it was dismissed.
  ChatSystemNoticeItem? get bannerItem {
    final target = _channelId;
    final newest = _notices.firstOrNull;
    if (target == null || newest == null) return null;
    final dismissedUpTo = _dismissedNoticeIdByChannel[target] ?? 0;
    if (newest.id <= dismissedUpTo) return null;
    return _toItem(newest);
  }

  /// Dismisses the active channel's current latest-notice banner until a newer
  /// system notice arrives.
  void dismissBanner() {
    final target = _channelId;
    final newest = _notices.firstOrNull;
    if (target == null || newest == null) return;
    _dismissedNoticeIdByChannel[target] = newest.id;
    notifyListeners();
  }

  /// Switches the active channel to [channelId] and loads its notices when
  /// [loadNow] is true.
  void setChannel(int? channelId, {bool loadNow = true}) {
    if (_channelId == channelId) {
      if (channelId != null && loadNow && !_read && !isLoading) {
        unawaited(load());
      }
      return;
    }
    _generation++;
    _channelId = channelId;
    _notices = const [];
    _nextBefore = null;
    _read = false;
    isLoading = false;
    isLoadingMore = false;
    error = null;
    notifyListeners();
    if (channelId != null && loadNow) {
      unawaited(load());
      if (!_settingsLoaded && !isLoadingSettings) {
        unawaited(loadSettings());
      }
    }
  }

  /// Loads the newest page of system notices for the active channel.
  Future<void> load() async {
    final target = _channelId;
    if (target == null) return;
    final gen = ++_generation;
    isLoading = true;
    notifyListeners();
    try {
      final result = await _listNotices(target);
      if (isDisposed || gen != _generation || _channelId != target) return;
      _notices = List.unmodifiable(result.notices);
      _nextBefore = result.nextBefore;
      _read = true;
      error = null;
    } catch (e) {
      if (isDisposed || gen != _generation || _channelId != target) return;
      error = e;
    } finally {
      if (!isDisposed && gen == _generation && _channelId == target) {
        isLoading = false;
        notifyListeners();
      }
    }
  }

  /// Appends the next older page of system notices when [hasMore] is true.
  Future<void> loadOlder() async {
    final target = _channelId;
    final before = _nextBefore;
    if (target == null ||
        before == null ||
        before <= 0 ||
        isLoading ||
        isLoadingMore) {
      return;
    }
    final gen = _generation;
    isLoadingMore = true;
    notifyListeners();
    try {
      final result = await _listNotices(target, before: before);
      if (isDisposed || gen != _generation || _channelId != target) return;
      final existingIds = {for (final n in _notices) n.id};
      _notices = List.unmodifiable([
        ..._notices,
        for (final n in result.notices)
          if (!existingIds.contains(n.id)) n,
      ]);
      _nextBefore = result.nextBefore;
      error = null;
    } catch (e) {
      if (isDisposed || gen != _generation || _channelId != target) return;
      error = e;
    } finally {
      if (!isDisposed && gen == _generation && _channelId == target) {
        isLoadingMore = false;
        notifyListeners();
      }
    }
  }

  /// Fetches household system notice settings.
  Future<ChatSystemNoticeSettings?> loadSettings() async {
    if (isLoadingSettings) return _settings;
    isLoadingSettings = true;
    settingsError = null;
    notifyListeners();
    try {
      final fetched = await _fetchSettings();
      if (isDisposed) return null;
      _settings = fetched;
      _settingsLoaded = true;
      return fetched;
    } catch (e) {
      if (!isDisposed) settingsError = e;
      return null;
    } finally {
      if (!isDisposed) {
        isLoadingSettings = false;
        notifyListeners();
      }
    }
  }

  /// Saves household system notice settings (admin only). Returns the updated
  /// settings on success, or null when the save fails (recording [settingsError]).
  Future<ChatSystemNoticeSettings?> saveSettings({
    required bool enabled,
    required int channelId,
    required ChatNoticeCategoriesData categories,
  }) async {
    if (isSavingSettings) return null;
    isSavingSettings = true;
    settingsError = null;
    notifyListeners();
    try {
      final updated = await _updateSettings(
        enabled: enabled,
        channelId: channelId,
        categories: categories,
      );
      if (isDisposed) return null;
      _settings = updated;
      _settingsLoaded = true;
      return updated;
    } catch (e) {
      if (!isDisposed) settingsError = e;
      return null;
    } finally {
      if (!isDisposed) {
        isSavingSettings = false;
        notifyListeners();
      }
    }
  }

  /// Clears any previous [settingsError].
  void clearSettingsError() {
    if (settingsError == null) return;
    settingsError = null;
    notifyListeners();
  }

  void _onEvent(FileEvent event) {
    if (event.kind != 'chat_system_notice' || _channelId == null) return;
    final data = event.data;
    if (data is! Map) return;
    final eventChannel = (data['channelId'] as num?)?.toInt();
    if (eventChannel != _channelId) return;

    final rawNotice = data['notice'];
    if (rawNotice is Map) {
      try {
        final parsed = ChatSystemNotice.fromJson(
          Map<String, dynamic>.from(rawNotice),
        );
        if (!_notices.any((n) => n.id == parsed.id)) {
          _notices = List.unmodifiable([parsed, ..._notices]);
          _read = true;
          error = null;
          notifyListeners();
          return;
        }
      } on Object {
        // Fall back to a full reload below if the inline notice couldn't parse.
      }
    }
    if (!isLoading) {
      unawaited(load());
    }
  }

  ChatSystemNoticeItem _toItem(ChatSystemNotice notice) => ChatSystemNoticeItem(
    id: '${notice.id}',
    category: notice.category,
    summary: notice.summary,
    formattedTime: _formatTime(notice.createdAt),
    encrypted: notice.encrypted,
  );

  String _formatTime(DateTime utcTime) {
    final local = utcTime.toLocal();
    final ref = _now().toLocal();
    final hh = local.hour.toString().padLeft(2, '0');
    final mm = local.minute.toString().padLeft(2, '0');
    final clock = '$hh:$mm';
    if (local.year == ref.year &&
        local.month == ref.month &&
        local.day == ref.day) {
      return clock;
    }
    const months = [
      'Jan',
      'Feb',
      'Mar',
      'Apr',
      'May',
      'Jun',
      'Jul',
      'Aug',
      'Sep',
      'Oct',
      'Nov',
      'Dec',
    ];
    final month = months[(local.month - 1).clamp(0, 11)];
    if (local.year == ref.year) {
      return '$month ${local.day} · $clock';
    }
    return '$month ${local.day}, ${local.year} · $clock';
  }

  @override
  void dispose() {
    _events.cancel();
    super.dispose();
  }
}
