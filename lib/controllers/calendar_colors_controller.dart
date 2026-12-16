import 'package:flutter/foundation.dart';
import 'package:quark/models/calendar_person.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/calendar_service.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';

/// Drives Settings › General › Calendar color (#4838): each account's
/// calendar color, which the Quark keeps with the account's settings so
/// every device agrees.
///
/// [people] is the signed-in account alone, or, for an admin, everyone, the
/// signed-in account first. A pick shows at once and is saved; a failed save
/// puts the color back and keeps the error.
///
/// The service calls are parameters, defaulting to [CalendarService], so a
/// test passes fakes.
class CalendarColorsController extends ChangeNotifier with SafeNotifier {
  /// Creates the controller. Call [load] to fetch.
  CalendarColorsController({
    Future<List<CalendarPerson>> Function()? listPeople,
    Future<CalendarPerson> Function(String username, int colorIndex)? setColor,
    String? Function()? currentUsername,
    bool Function()? isAdmin,
  }) : _listPeople = listPeople ?? CalendarService.listPeople,
       _setColor = setColor ?? CalendarService.setPersonColor,
       _currentUsername =
           currentUsername ?? (() => AppSettings.instance.username),
       _isAdmin = isAdmin ?? (() => AppSettings.instance.isAdmin.value);

  final Future<List<CalendarPerson>> Function() _listPeople;
  final Future<CalendarPerson> Function(String, int) _setColor;
  final String? Function() _currentUsername;
  final bool Function() _isAdmin;

  List<CalendarPerson>? _all;

  /// Whether the first [load] has not answered yet.
  bool get isLoading => _all == null && error == null;

  /// What went wrong with the last load or save, or null.
  Object? error;

  /// The action [error] belongs to, a verb phrase for `Errors.message`.
  String errorAction = 'load the calendar colors';

  /// The signed-in account's username.
  String? get me => _currentUsername();

  /// The people whose color this account may change: itself, or everyone
  /// for an admin, itself first.
  List<CalendarPerson> get people {
    final all = _all ?? const [];
    final mine = all.where((p) => p.username == me);
    if (!_isAdmin()) return mine.toList();
    return [...mine, ...all.where((p) => p.username != me)];
  }

  /// Fetches every account's color.
  Future<void> load() async {
    try {
      _all = await _listPeople();
      error = null;
    } catch (e) {
      error = e;
      errorAction = 'load the calendar colors';
    }
    notifyListeners();
  }

  /// Gives [username] the calendar color [colorIndex].
  Future<void> setColor(String username, int colorIndex) async {
    final before = _all;
    if (before == null) return;
    _all = [
      for (final p in before)
        p.username == username ? p.withColor(colorIndex) : p,
    ];
    error = null;
    notifyListeners();
    try {
      final saved = await _setColor(username, colorIndex);
      _all = [
        for (final p in _all ?? before) p.username == username ? saved : p,
      ];
    } catch (e) {
      _all = before;
      error = e;
      errorAction = 'save the calendar color';
    }
    notifyListeners();
  }
}
