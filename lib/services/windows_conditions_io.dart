import 'dart:async';
import 'dart:ffi';
import 'dart:isolate';

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';
import 'package:quark/services/computer_conditions.dart';
import 'package:quark/utils/computer_backup_config.dart';

/// The Windows app's conditions (#5684): the network's cost and the battery,
/// asked for when a backup starts and once a minute from then on, so that one
/// that is going stops when the computer moves to a phone's hotspot.
class WindowsComputerConditions extends ComputerConditions {
  Timer? _timer;
  DateTime _lastAsked = DateTime.now();

  static const _askEvery = Duration(minutes: 1);

  @override
  Future<void> refresh() async {
    _timer ??= Timer.periodic(_askEvery, (_) => unawaited(_askAgain()));
    _lastAsked = DateTime.now();
    try {
      // The network's answer comes from another process.
      report(isMetered: isMeteredCost(await Isolate.run(readNetworkCost)));
    } catch (e) {
      debugPrint('[windows_conditions_io.dart] No answer: $e');
      report(isMetered: false);
    }
    report(isSavingPower: readPower());
  }

  Future<void> _askAgain() async {
    // No timer runs while the computer sleeps.
    final slept = DateTime.now().difference(_lastAsked) > _askEvery * 3;
    await refresh();
    if (slept) woke();
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  /// Whether [cost], a set of `NLM_CONNECTION_COST` flags, is a network that
  /// may cost money: fixed, variable, over its limit or roaming.
  @visibleForTesting
  static bool isMeteredCost(int cost) =>
      cost & (0x2 | 0x4 | 0x10000 | 0x40000) != 0;

  /// Whether a computer with these answers from `SYSTEM_POWER_STATUS` should
  /// save power: in battery saver, or low and not plugged in. An unknown
  /// charge is 255.
  @visibleForTesting
  static bool isSaving({
    required int plugged,
    required int percent,
    required int saver,
  }) =>
      saver == 1 ||
      (plugged == 0 && percent < ComputerBackupConfig.lowBatteryPercent);

  /// Asks Windows about the battery.
  @visibleForTesting
  static bool readPower() => using((arena) {
    final read = DynamicLibrary.open('kernel32.dll')
        .lookupFunction<
          Int32 Function(Pointer<Uint8>),
          int Function(Pointer<Uint8>)
        >('GetSystemPowerStatus');
    // SYSTEM_POWER_STATUS: four bytes and two 32-bit numbers.
    final status = arena<Uint8>(12);
    return read(status) != 0 &&
        isSaving(plugged: status[0], percent: status[2], saver: status[3]);
  });

  /// Asks Windows what the network costs, and throws when it can't say. Goes
  /// through `INetworkCostManager`, which only COM offers.
  @visibleForTesting
  static int readNetworkCost() => using((arena) {
    final ole32 = DynamicLibrary.open('ole32.dll');
    final initialize = ole32
        .lookupFunction<
          Int32 Function(Pointer<Void>, Uint32),
          int Function(Pointer<Void>, int)
        >('CoInitializeEx');
    final uninitialize = ole32.lookupFunction<Void Function(), void Function()>(
      'CoUninitialize',
    );
    final create = ole32
        .lookupFunction<
          Int32 Function(
            Pointer<Uint8>,
            Pointer<Void>,
            Uint32,
            Pointer<Uint8>,
            Pointer<Pointer<Pointer<Pointer<Void>>>>,
          ),
          int Function(
            Pointer<Uint8>,
            Pointer<Void>,
            int,
            Pointer<Uint8>,
            Pointer<Pointer<Pointer<Pointer<Void>>>>,
          )
        >('CoCreateInstance');

    // The two ids differ in their first part only.
    Pointer<Uint8> id(int first) {
      final bytes = arena<Uint8>(16);
      bytes.asTypedList(16).setAll(0, [
        // DCB0xxxx-570F-4A9B-8D69-199FDBA5723B
        first & 0xff, first >> 8, 0xb0, 0xdc, 0x0f, 0x57, 0x9b, 0x4a, //
        0x8d, 0x69, 0x19, 0x9f, 0xdb, 0xa5, 0x72, 0x3b,
      ]);
      return bytes;
    }

    void check(String call, int result) {
      if (result >= 0) return;
      final code = result.toUnsigned(32).toRadixString(16);
      throw StateError('$call failed with 0x$code');
    }

    final initialized = initialize(nullptr, 0) >= 0;
    try {
      final out = arena<Pointer<Pointer<Pointer<Void>>>>();
      const anyServer = 0x17;
      // NetworkListManager, as an INetworkCostManager.
      check(
        'CoCreateInstance',
        create(id(0x0c01), nullptr, anyServer, id(0x0008), out),
      );
      final manager = out.value;
      final methods = manager.value;
      try {
        final cost = arena<Uint32>();
        final getCost = methods[3]
            .cast<
              NativeFunction<
                Int32 Function(Pointer<Void>, Pointer<Uint32>, Pointer<Void>)
              >
            >()
            .asFunction<
              int Function(Pointer<Void>, Pointer<Uint32>, Pointer<Void>)
            >();
        check('GetCost', getCost(manager.cast(), cost, nullptr));
        return cost.value;
      } finally {
        methods[2]
            .cast<NativeFunction<Uint32 Function(Pointer<Void>)>>()
            .asFunction<int Function(Pointer<Void>)>()(manager.cast());
      }
    } finally {
      if (initialized) uninitialize();
    }
  });
}
