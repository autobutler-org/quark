import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:quark/services/computer_conditions.dart';
import 'package:quark/services/computer_folder_access.dart';
import 'package:quark/utils/computer_backup_config.dart';

/// The Mac's network, battery and sleep (#5683), as
/// `ComputerBackupChannel.swift` reports them. A phone's hotspot and Low Data
/// Mode count as metered, and Low Power Mode as saving power.
class MacComputerConditions extends ComputerConditions {
  bool _isListening = false;

  /// A backup waits for the answer, so a Mac that gives none in this time
  /// counts as one that can't say.
  static const _patience = Duration(seconds: 5);

  @override
  Future<void> refresh() async {
    try {
      if (!_isListening) {
        macComputerChannel.setMethodCallHandler(_hear);
        _isListening = true;
      }
      _take(
        await macComputerChannel
            .invokeMethod<Object?>('conditions')
            .timeout(_patience),
      );
    } catch (e) {
      debugPrint('[computer_conditions_macos.dart] No answer: $e');
      report(isMetered: false, isSavingPower: false);
    }
  }

  Future<void> _hear(MethodCall call) async {
    if (call.method == 'conditions') _take(call.arguments);
    if (call.method == 'woke') woke();
  }

  void _take(Object? said) {
    if (said is! Map) return;
    // Null on power, and on a Mac without a battery.
    final battery = said['batteryPercent'];
    report(
      isMetered: said['isMetered'] == true,
      isSavingPower:
          said['isLowPowerMode'] == true ||
          battery is int && battery < ComputerBackupConfig.lowBatteryPercent,
    );
  }

  @override
  void dispose() {
    if (_isListening) macComputerChannel.setMethodCallHandler(null);
    super.dispose();
  }
}
