import 'package:flutter/foundation.dart';
import 'package:quark/models/activity_event.dart';
import 'package:quark/services/activity_service.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';

/// Fetches one page of the audit log, older than [before] when given.
typedef ListActivityFn = Future<ActivityPage> Function({int? before});

/// Tells the Quark the log has been looked at up to an event.
typedef MarkActivitySeenFn = Future<void> Function(int eventId);

/// State behind one view of the audit log (#5448): Account activity in
/// Settings › Account, or the Activity log in Settings › People. It holds
/// the events loaded so far, newest first, and fetches older pages on
/// request.
///
/// Once a load shows events newer than any it told the Quark about, it marks
/// them seen, which clears the bell's notice, and calls `onSeen` so the bell
/// can refetch.
///
/// The service calls arrive as function parameters, so a test passes fakes
/// without a mocking library. A failure comes back raw; the widget turns it
/// into a sentence with `Errors`.
class ActivityController extends ChangeNotifier with SafeNotifier {
  /// Creates a controller over [list] and [markSeen].
  ActivityController({
    required ListActivityFn list,
    required MarkActivitySeenFn markSeen,
    VoidCallback? onSeen,
  }) : _list = list,
       _markSeen = markSeen,
       _onSeen = onSeen;

  /// What was done to the signed-in account.
  ActivityController.account({VoidCallback? onSeen})
    : this(
        list: ActivityService.listAccount,
        markSeen: ActivityService.markAccountSeen,
        onSeen: onSeen,
      );

  /// Every account's events, for an admin.
  ActivityController.household({VoidCallback? onSeen})
    : this(
        list: ActivityService.listHousehold,
        markSeen: ActivityService.markHouseholdSeen,
        onSeen: onSeen,
      );

  final ListActivityFn _list;
  final MarkActivitySeenFn _markSeen;
  final VoidCallback? _onSeen;

  List<ActivityEvent> _events = const [];
  int? _nextBefore;
  bool _hasLoaded = false;
  bool _isLoadingMore = false;
  Object? _error;
  Object? _moreError;
  int _seenId = 0;

  /// Bumped by every [load], so a slow response cannot overwrite a newer one
  /// and an older page of a list since replaced is dropped.
  int _generation = 0;

  /// The events loaded so far, newest first.
  List<ActivityEvent> get events => _events;

  /// Whether any load has succeeded, so a refresh keeps the rows showing.
  bool get hasLoaded => _hasLoaded;

  /// Whether the Quark has events older than [events].
  bool get hasMore => _nextBefore != null;

  /// Whether [loadMore] is fetching.
  bool get isLoadingMore => _isLoadingMore;

  /// Why the last [load] failed, or null. Raw; the widget composes the copy.
  Object? get error => _error;

  /// Why the last [loadMore] failed, or null. Raw, as [error] is.
  Object? get moreError => _moreError;

  /// Fetches the newest events, replacing what is shown. A newer load
  /// supersedes this one.
  Future<void> load() async {
    final generation = ++_generation;
    _isLoadingMore = false;
    notifyListeners();
    try {
      final page = await _list();
      if (!_isCurrent(generation)) return;
      _events = page.events;
      _nextBefore = page.nextBefore;
      _error = null;
      _moreError = null;
      _hasLoaded = true;
    } catch (error) {
      if (!_isCurrent(generation)) return;
      _error = error;
    }
    notifyListeners();
    await _markNewestSeen();
  }

  /// Fetches the next, older page and adds it under [events]. Does nothing
  /// when there is none or one is already on its way.
  Future<void> loadMore() async {
    final before = _nextBefore;
    if (before == null || _isLoadingMore) return;
    final generation = _generation;
    _isLoadingMore = true;
    _moreError = null;
    notifyListeners();
    try {
      final page = await _list(before: before);
      if (!_isCurrent(generation)) return;
      _events = [..._events, ...page.events];
      _nextBefore = page.nextBefore;
    } catch (error) {
      if (!_isCurrent(generation)) return;
      _moreError = error;
    }
    _isLoadingMore = false;
    notifyListeners();
  }

  /// Marks the newest event shown as seen, once. Failing to is not worth
  /// telling anyone: the notice stays, and the next load tries again.
  Future<void> _markNewestSeen() async {
    final newest = _events.firstOrNull?.id ?? 0;
    if (_error != null || newest <= _seenId) return;
    try {
      await _markSeen(newest);
    } catch (error) {
      debugPrint('[activity_controller.dart] Failed to mark seen: $error');
      return;
    }
    if (newest > _seenId) _seenId = newest;
    if (!isDisposed) _onSeen?.call();
  }

  bool _isCurrent(int generation) => !isDisposed && generation == _generation;
}
