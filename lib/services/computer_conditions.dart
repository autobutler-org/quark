import 'package:flutter/foundation.dart';
import 'package:quark/services/computer_conditions_stub.dart'
    if (dart.library.io) 'package:quark/services/computer_conditions_io.dart'
    as platform;

/// What the computer says about its network and its battery, for folder
/// backup to wait on (#5575). Notifies when an answer changes.
///
/// A computer that can't say counts as on an ordinary network and as plugged
/// in, since most of those are desktops on a cable.
///
/// This one never says anything; a test sets [report] and [woke] itself.
class ComputerConditions extends ChangeNotifier {
  /// Creates conditions that nothing has been reported about.
  ComputerConditions();

  /// The app's one connection to the computer. Says nothing on the web.
  static final ComputerConditions instance = platform.computerConditions();

  bool _isMetered = false;
  bool _isSavingPower = false;
  final _Wakes _wakes = _Wakes();

  /// Whether the network may cost money, such as a phone's hotspot.
  bool get isMetered => _isMetered;

  /// Whether the battery is below `ComputerBackupConfig.lowBatteryPercent`
  /// and not charging, or the computer is in its power-saving mode.
  bool get isSavingPower => _isSavingPower;

  /// Notifies each time the computer wakes from sleep.
  Listenable get wakes => _wakes;

  /// Asks the computer again. Never throws. The first call starts listening
  /// for changes.
  Future<void> refresh() async {}

  /// Takes in what the computer says.
  @protected
  void report({bool? isMetered, bool? isSavingPower}) {
    final metered = isMetered ?? _isMetered;
    final saving = isSavingPower ?? _isSavingPower;
    if (metered == _isMetered && saving == _isSavingPower) return;
    _isMetered = metered;
    _isSavingPower = saving;
    notifyListeners();
  }

  /// Says the computer woke from sleep.
  @protected
  void woke() => _wakes.happened();

  @override
  void dispose() {
    _wakes.dispose();
    super.dispose();
  }
}

class _Wakes extends ChangeNotifier {
  void happened() => notifyListeners();
}
