import 'package:flutter/foundation.dart';
import 'package:quark/models/chat_admin.dart';
import 'package:quark/services/chat_admin_service.dart';
import 'package:quark/services/storage_service.dart' show StorageDevice;
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Fetches the household chat admin overview.
typedef GetChatAdminOverviewFn = Future<ChatAdminOverview> Function();

/// Pages household chat metadata events newest first.
typedef ListChatAdminEventsFn =
    Future<ChatAdminEventsPage> Function({int? before, int limit});

/// Transfers or assigns ownership of a named channel to an active account.
typedef TransferChatOwnershipFn =
    Future<ChatAdminTransferOwnershipResult> Function(
      int channelId, {
      required int userId,
    });

/// Removes an account from all non-default named channels.
typedef RemoveUserFromChatChannelsFn =
    Future<ChatAdminRemoveUserResult> Function(
      int userId, {
      int? transferOwnershipToUserId,
    });

/// Coordinates state and remedies for `ChatHouseholdAdminSheet` (#3555, #5553):
/// loading channel storage and key health, paging the 90-day metadata activity
/// record, transferring ownership of named channels, and removing an account
/// across non-default named channels.
class ChatAdminController extends ChangeNotifier with SafeNotifier {
  /// Creates a controller with injectable service collaborators for testing.
  ChatAdminController({
    GetChatAdminOverviewFn getOverview = ChatAdminService.getOverview,
    ListChatAdminEventsFn listEvents = ChatAdminService.listEvents,
    TransferChatOwnershipFn transferOwnership =
        ChatAdminService.transferChannelOwnership,
    RemoveUserFromChatChannelsFn removeUserFromChannels =
        ChatAdminService.removeUserFromChannels,
    this.onChannelsChanged,
    DateTime Function()? now,
  }) : _getOverview = getOverview,
       _listEvents = listEvents,
       _transferOwnership = transferOwnership,
       _removeUserFromChannels = removeUserFromChannels,
       _now = now ?? DateTime.now;

  final GetChatAdminOverviewFn _getOverview;
  final ListChatAdminEventsFn _listEvents;
  final TransferChatOwnershipFn _transferOwnership;
  final RemoveUserFromChatChannelsFn _removeUserFromChannels;
  final DateTime Function() _now;

  /// Optional callback invoked after an ownership transfer or member removal
  /// changes channel memberships so `ChatController` refreshes its sidebar.
  final VoidCallback? onChannelsChanged;

  ChatAdminTab _selectedTab = ChatAdminTab.channels;
  ChatAdminOverview? _overview;
  List<ChatAdminEvent> _events = const [];
  int? _nextEventsBefore;
  int _retentionDays = 90;
  bool _isLoading = false;
  bool _isLoadingMoreEvents = false;
  bool _isSaving = false;
  Object? _loadError;
  Object? _actionError;

  /// Active section tab in `QuarkChatAdminPanel`.
  ChatAdminTab get selectedTab => _selectedTab;

  /// Latest loaded household overview, or null before the first load completes.
  ChatAdminOverview? get overview => _overview;

  /// Loaded metadata events, newest first.
  List<ChatAdminEvent> get events => _events;

  /// Whether the initial overview and events fetch is in flight.
  bool get isLoading => _isLoading;

  /// Whether an older events page is loading.
  bool get isLoadingMoreEvents => _isLoadingMoreEvents;

  /// Whether an ownership handover or multi-channel removal is in flight.
  bool get isSaving => _isSaving;

  /// Failure from the last [load] or [loadMoreEvents], for `Errors.message`.
  Object? get loadError => _loadError;

  /// Failure from the last [transferOwnership] or [removeUserFromChannels],
  /// for `Errors.message`.
  Object? get actionError => _actionError;

  /// Whether older activity events can be paged from the Quark.
  bool get hasMoreActivity =>
      _nextEventsBefore != null && _nextEventsBefore! > 0;

  /// Selects [tab] in the admin panel.
  void selectTab(ChatAdminTab tab) {
    if (_selectedTab == tab) return;
    _selectedTab = tab;
    notifyListeners();
  }

  /// Clears [actionError] before opening or retrying a dialog action.
  void clearActionError() {
    if (_actionError == null) return;
    _actionError = null;
    notifyListeners();
  }

  /// Summary totals mapped for `QuarkChatAdminPanel`.
  ChatAdminSummaryData get summaryData {
    final data = _overview;
    return ChatAdminSummaryData(
      channelCount: data?.channelCount ?? 0,
      totalMessages: data?.totalMessages ?? 0,
      formattedStorage: StorageDevice.formatBytes(data?.totalStorageBytes ?? 0),
      channelsNeedingAttention: data?.channelsNeedingAttention ?? 0,
      retentionDays: _retentionDays,
    );
  }

  /// Channel health items mapped for `QuarkChatAdminPanel`.
  List<ChatAdminChannelHealthItem> get channelItems => [
    for (final ch in _overview?.channels ?? const <ChatAdminChannelOverview>[])
      ChatAdminChannelHealthItem(
        id: '${ch.id}',
        name: ch.name,
        isDefault: ch.isDefault,
        isPrivate: ch.isPrivate,
        isAnonymous: ch.anonymous,
        memberCount: ch.memberCount,
        ownerCount: ch.ownerCount,
        messageCount: ch.messageCount,
        formattedStorage: StorageDevice.formatBytes(ch.totalBytes),
        latestKeyVersion: ch.latestKeyVersion,
        membersWithLatestKey: ch.membersWithLatestKey,
        membersMissingLatestKey: ch.membersMissingLatestKey,
        waitingForKeyHolder: ch.waitingForKeyHolder,
        needsOwner: ch.needsOwner,
      ),
  ];

  /// Activity event items mapped for `QuarkChatAdminPanel`.
  List<ChatAdminActivityItem> get activityItems {
    final currentNow = _now();
    return [
      for (final evt in _events)
        ChatAdminActivityItem(
          id: '${evt.id}',
          channelName: evt.channelName,
          summary: evt.describeSummary(),
          timestampLabel: formatTimestamp(evt.createdAt.toLocal(), currentNow),
          verified: evt.verified,
        ),
    ];
  }

  /// Active household member items mapped for `QuarkChatAdminPanel`.
  List<ChatAdminMemberItem> get memberItems => [
    for (final m in _overview?.members ?? const <ChatAdminMemberOverview>[])
      ChatAdminMemberItem(
        userId: '${m.userId}',
        username: m.username,
        directChannelCount: m.directChannelCount,
      ),
  ];

  /// Loads the overview and newest events page from the Quark.
  Future<void> load() async {
    if (_isLoading) return;
    _isLoading = true;
    _loadError = null;
    notifyListeners();
    try {
      final results = await Future.wait<Object>([
        _getOverview(),
        _listEvents(),
      ]);
      if (isDisposed) return;
      _overview = results[0] as ChatAdminOverview;
      final page = results[1] as ChatAdminEventsPage;
      _events = page.events;
      _nextEventsBefore = page.nextBefore;
      _retentionDays = page.retentionDays;
      _loadError = null;
    } catch (e) {
      if (isDisposed) return;
      _loadError = e;
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  /// Appends the next older page of activity events.
  Future<void> loadMoreEvents() async {
    if (_isLoading || _isLoadingMoreEvents || !hasMoreActivity) return;
    _isLoadingMoreEvents = true;
    notifyListeners();
    try {
      final page = await _listEvents(before: _nextEventsBefore);
      if (isDisposed) return;
      _events = [..._events, ...page.events];
      _nextEventsBefore = page.nextBefore;
      _retentionDays = page.retentionDays;
      _loadError = null;
    } catch (e) {
      if (isDisposed) return;
      _loadError = e;
    } finally {
      _isLoadingMoreEvents = false;
      notifyListeners();
    }
  }

  /// Grants full Owner permissions on [channelId] to [userId], reloads admin
  /// state, and notifies [onChannelsChanged].
  Future<bool> transferOwnership(int channelId, {required int userId}) async {
    if (_isSaving) return false;
    _isSaving = true;
    _actionError = null;
    notifyListeners();
    try {
      await _transferOwnership(channelId, userId: userId);
      if (isDisposed) return false;
      onChannelsChanged?.call();
      await _reloadQuietly();
      return true;
    } catch (e) {
      if (!isDisposed) _actionError = e;
      return false;
    } finally {
      _isSaving = false;
      notifyListeners();
    }
  }

  /// Removes [userId] from all non-default named channels (optionally handing
  /// sole-owner channels to [transferOwnershipToUserId]), reloads admin state,
  /// and notifies [onChannelsChanged].
  Future<bool> removeUserFromChannels(
    int userId, {
    int? transferOwnershipToUserId,
  }) async {
    if (_isSaving) return false;
    _isSaving = true;
    _actionError = null;
    notifyListeners();
    try {
      await _removeUserFromChannels(
        userId,
        transferOwnershipToUserId: transferOwnershipToUserId,
      );
      if (isDisposed) return false;
      onChannelsChanged?.call();
      await _reloadQuietly();
      return true;
    } catch (e) {
      if (!isDisposed) _actionError = e;
      return false;
    } finally {
      _isSaving = false;
      notifyListeners();
    }
  }

  Future<void> _reloadQuietly() async {
    try {
      final results = await Future.wait<Object>([
        _getOverview(),
        _listEvents(),
      ]);
      if (isDisposed) return;
      _overview = results[0] as ChatAdminOverview;
      final page = results[1] as ChatAdminEventsPage;
      _events = page.events;
      _nextEventsBefore = page.nextBefore;
      _retentionDays = page.retentionDays;
    } catch (_) {
      // Keep the already-completed remedy successful even if the follow-up
      // refresh fails transiently.
    }
  }

  /// Formats [at] relative to [now] without external date dependencies.
  static String formatTimestamp(DateTime at, DateTime now) {
    String two(int n) => n.toString().padLeft(2, '0');
    final sameDay =
        at.year == now.year && at.month == now.month && at.day == now.day;
    if (sameDay) {
      return '${two(at.hour)}:${two(at.minute)}';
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
    final month = months[(at.month - 1).clamp(0, 11)];
    if (at.year == now.year) {
      return '$month ${at.day}, ${two(at.hour)}:${two(at.minute)}';
    }
    return '$month ${at.day}, ${at.year}';
  }
}
