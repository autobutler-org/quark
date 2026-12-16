import 'package:flutter/foundation.dart';
import 'package:quark/controllers/calendar_controller.dart';
import 'package:quark/models/calendar_link.dart';
import 'package:quark/utils/phone_backup_config.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';

/// The Sync dialog's calendar link (#4872): loads its state, makes a new one,
/// and turns it off, through the calls [CalendarController] carries.
///
/// The link itself is only known right after [make]: the Quark keeps a
/// fingerprint of it, so [link]'s url is null after a reload. An account
/// whose old link stopped working ([CalendarLink.changed]) gets its new link
/// as soon as [load] runs, since opening Sync is how that person asks for it,
/// and [changed] stays set so the dialog can say the link changed.
class CalendarLinkController extends ChangeNotifier with SafeNotifier {
  /// Creates the controller over the calls that load, make and turn off the
  /// link; [clock] words [lastRead].
  CalendarLinkController({
    required LoadCalendarLinkFn load,
    required LoadCalendarLinkFn make,
    required TurnOffCalendarLinkFn turnOff,
    DateTime Function()? clock,
  }) : _load = load,
       _make = make,
       _turnOff = turnOff,
       _clock = clock ?? DateTime.now;

  /// Creates the controller over the calls [calendar] was given.
  factory CalendarLinkController.of(CalendarController calendar) =>
      CalendarLinkController(
        load: calendar.loadCalendarLink,
        make: calendar.makeCalendarLink,
        turnOff: calendar.turnOffCalendarLink,
        clock: calendar.clock,
      );

  final LoadCalendarLinkFn _load;
  final LoadCalendarLinkFn _make;
  final TurnOffCalendarLinkFn _turnOff;
  final DateTime Function() _clock;

  /// The link's state, or null until it loads.
  CalendarLink? link;

  /// Whether the first load is under way.
  bool isLoading = true;

  /// Why the link's state could not load.
  Object? error;

  /// Whether a make or turn-off is under way.
  bool busy = false;

  /// Whether the old link stopped working and the one shown replaced it.
  bool changed = false;

  /// When a calendar app last read the link, worded for Sync: "Last read 2
  /// hours ago", or "Never used". Null while there is no link.
  String? get lastRead {
    final link = this.link;
    if (link == null || !link.enabled) return null;
    final at = link.lastUsedAt;
    if (at == null) return 'Never used';
    return 'Last read ${PhoneBackupText.ago(at, now: _clock())}';
  }

  /// Reads the link's state, and makes the new link for an account whose
  /// old one stopped working.
  Future<void> load() async {
    try {
      final loaded = await _load();
      changed = loaded.changed;
      link = loaded.changed ? await _make() : loaded;
    } catch (e) {
      error = e;
    }
    isLoading = false;
    notifyListeners();
  }

  /// Makes a new link, which stops the old one at once. Throws what the
  /// request threw, for the caller to say.
  Future<void> make() => _busy(() async {
    link = await _make();
    changed = false;
  });

  /// Turns the link off. Throws what the request threw.
  Future<void> turnOff() => _busy(() async {
    await _turnOff();
    link = const CalendarLink();
    changed = false;
  });

  Future<void> _busy(Future<void> Function() step) async {
    busy = true;
    notifyListeners();
    try {
      await step();
    } finally {
      busy = false;
      notifyListeners();
    }
  }
}
