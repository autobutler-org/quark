import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/services/windows_conditions_io.dart';

/// Asking Windows about its network and battery (#5684).
void main() {
  test('a network that may cost money is metered', () {
    const isMetered = WindowsComputerConditions.isMeteredCost;
    // Not known, unrestricted, and unrestricted but busy.
    for (final cost in [0, 1, 0x20001]) {
      expect(isMetered(cost), isFalse, reason: '$cost');
    }
    // Fixed, variable, over the limit and roaming.
    for (final cost in [2, 4, 0x10001, 0x40001]) {
      expect(isMetered(cost), isTrue, reason: '$cost');
    }
  });

  test('a low battery saves power unless it is charging', () {
    const isSaving = WindowsComputerConditions.isSaving;
    expect(isSaving(plugged: 0, percent: 19, saver: 0), isTrue);
    expect(isSaving(plugged: 0, percent: 20, saver: 0), isFalse);
    expect(isSaving(plugged: 1, percent: 5, saver: 0), isFalse);
    expect(isSaving(plugged: 0, percent: 80, saver: 1), isTrue);
    // A desktop, which has no battery.
    expect(isSaving(plugged: 1, percent: 255, saver: 0), isFalse);
  });

  test('Windows answers', () async {
    // Windows Server, which CI runs on, has no INetworkCostManager.
    const readCost = WindowsComputerConditions.readNetworkCost;
    if (Platform.operatingSystemVersion.contains('Server')) {
      expect(readCost, throwsStateError);
    } else {
      expect(readCost(), greaterThanOrEqualTo(0));
    }
    expect(WindowsComputerConditions.readPower(), isFalse);
    final conditions = WindowsComputerConditions();
    addTearDown(conditions.dispose);
    await conditions.refresh();
    expect(conditions.isMetered, isFalse);
  }, testOn: 'windows');
}
