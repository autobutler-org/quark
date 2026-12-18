import 'package:flutter/foundation.dart';
import 'package:quark/controllers/calendar_controller.dart';
import 'package:quark/models/calendar_event.dart';
import 'package:quark/models/deleted_calendar_event.dart';
import 'package:quark/services/calendar_service.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';

/// State for the Calendar's Recently deleted view (#4828): loads soft-deleted
/// events kept for the 30-day recovery window and restores any one of them.
class DeletedCalendarEventsController extends ChangeNotifier with SafeNotifier {
  /// Creates a controller backed by [listDeleted] and [restoreEvent].
  DeletedCalendarEventsController({
    this.listDeleted = CalendarService.listDeletedEvents,
    this.restoreEvent = CalendarService.restoreEvent,
    this.onRestored,
  });

  /// Creates a controller sharing [calendar]'s injected service functions and
  /// notifying [calendar] when an event is restored.
  factory DeletedCalendarEventsController.of(CalendarController calendar) =>
      DeletedCalendarEventsController(
        listDeleted: calendar.listDeletedEvents,
        restoreEvent: calendar.restoreEvent,
        onRestored: calendar.onEventRestored,
      );

  /// Loads soft-deleted events, newest deleted first.
  final ListDeletedCalendarEventsFn listDeleted;

  /// Restores a soft-deleted event by id.
  final RestoreCalendarEventFn restoreEvent;

  /// Called after an event is restored so the calendar reloads.
  final Future<void> Function(int id)? onRestored;

  List<DeletedCalendarEvent> _items = const [];
  bool _isLoading = false;
  Object? _error;
  final Set<int> _restoringIds = {};
  int _generation = 0;

  /// Soft-deleted events, newest deleted first.
  List<DeletedCalendarEvent> get items => _items;

  /// Whether a load is currently in flight.
  bool get isLoading => _isLoading;

  /// Why the last load failed, or null.
  Object? get error => _error;

  /// Event ids currently being restored.
  Set<int> get restoringIds => Set.unmodifiable(_restoringIds);

  /// Loads soft-deleted events from the Quark.
  Future<void> load() async {
    final generation = ++_generation;
    _isLoading = true;
    _error = null;
    notifyListeners();
    try {
      final loaded = await listDeleted();
      if (generation != _generation) return;
      _items = loaded;
      _error = null;
    } catch (e) {
      if (generation != _generation) return;
      _error = e;
    } finally {
      if (generation == _generation) {
        _isLoading = false;
        notifyListeners();
      }
    }
  }

  /// Restores deleted event [id], removes it from [items], and triggers
  /// [onRestored]. Rethrows any service error so the caller can show it.
  Future<CalendarEvent> restore(int id) async {
    _restoringIds.add(id);
    notifyListeners();
    try {
      final restored = await restoreEvent(id);
      _items = [
        for (final item in _items)
          if (item.event.id != id) item,
      ];
      _restoringIds.remove(id);
      notifyListeners();
      await onRestored?.call(id);
      return restored;
    } catch (_) {
      _restoringIds.remove(id);
      notifyListeners();
      rethrow;
    }
  }
}
