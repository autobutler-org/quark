// cspell:ignore hadess

import 'dart:async';
import 'dart:io';

import 'package:dbus/dbus.dart';
import 'package:flutter/foundation.dart';
import 'package:quark/services/computer_conditions.dart';
import 'package:quark/services/computer_conditions_macos.dart';
import 'package:quark/services/windows_conditions_io.dart';
import 'package:quark/utils/computer_backup_config.dart';

/// The desktop app's conditions. Other platforms are told nothing (#5580).
ComputerConditions computerConditions() => Platform.isLinux
    ? DBusComputerConditions()
    : Platform.isMacOS
    ? MacComputerConditions()
    : Platform.isWindows
    ? WindowsComputerConditions()
    : ComputerConditions();

/// Asks the services a Linux desktop runs, over the system's D-Bus (#5575):
/// NetworkManager for the network, UPower for the battery, the power
/// profiles service for power saving, and logind for waking up. A service that
/// is not there is a computer that can't say.
class DBusComputerConditions extends ComputerConditions {
  /// Creates conditions read over [connect]'s bus, the system's unless a
  /// test passes its own.
  DBusComputerConditions({DBusClient Function() connect = DBusClient.system})
    : _connect = connect;

  final DBusClient Function() _connect;
  Future<DBusClient>? _client;
  final List<StreamSubscription<DBusSignal>> _signals = [];

  static const _network = 'org.freedesktop.NetworkManager';
  static const _power = 'org.freedesktop.UPower';
  static const _login = 'org.freedesktop.login1';

  /// The power profiles service took a new name in 2024; older systems have
  /// only the second.
  static const _profiles = [
    'org.freedesktop.UPower.PowerProfiles',
    'net.hadess.PowerProfiles',
  ];

  static DBusObjectPath _pathOf(String name) =>
      DBusObjectPath('/${name.replaceAll('.', '/')}');

  static final _battery = DBusObjectPath(
    '/org/freedesktop/UPower/devices/DisplayDevice',
  );

  /// A backup waits for the answers, so a bus that gives none in this time is
  /// taken for one that isn't there.
  static const _patience = Duration(seconds: 5);

  @override
  Future<void> refresh() async {
    final asked = _client ??= _open();
    try {
      final (metered, saving) = await () async {
        final client = await asked;
        return (await _readMetered(client), await _readSavingPower(client));
      }().timeout(_patience);
      report(isMetered: metered, isSavingPower: saving);
    } catch (e) {
      // No system bus at all, as in a container, or one that restarted.
      debugPrint('[computer_conditions_io.dart] No answer: $e');
      if (identical(_client, asked)) _close();
      report(isMetered: false, isSavingPower: false);
    }
  }

  /// Connects, and listens only once that worked: a client whose connection
  /// failed leaves every later question waiting for good. Asks for the bus's
  /// id, since dbus-broker answers no ping.
  Future<DBusClient> _open() async {
    final client = _connect();
    await client.getId();
    return _listen(client);
  }

  void _close() {
    for (final signal in _signals) {
      unawaited(signal.cancel().catchError((Object _) {}));
    }
    _signals.clear();
    unawaited(_client?.then((client) => client.close()).catchError((_) {}));
    _client = null;
  }

  DBusClient _listen(DBusClient client) {
    void on(
      String sender,
      DBusObjectPath path,
      void Function(DBusSignal signal) onSignal, {
      String interface = 'org.freedesktop.DBus.Properties',
      String name = 'PropertiesChanged',
    }) => _signals.add(
      DBusSignalStream(
        client,
        sender: sender,
        path: path,
        interface: interface,
        name: name,
      ).listen(
        onSignal,
        onError: (Object e) =>
            debugPrint('[computer_conditions_io.dart] Not listening: $e'),
      ),
    );

    Future<void> network(_) async =>
        report(isMetered: await _readMetered(client));
    Future<void> power(_) async =>
        report(isSavingPower: await _readSavingPower(client));
    on(_network, _pathOf(_network), network);
    on(_power, _pathOf(_power), power);
    on(_power, _battery, power);
    for (final profiles in _profiles) {
      on(profiles, _pathOf(profiles), power);
    }
    on(
      _login,
      _pathOf(_login),
      (signal) {
        // True on the way to sleep, false after it.
        if (signal.values case [DBusBoolean(value: false)]) woke();
      },
      interface: 'org.freedesktop.login1.Manager',
      name: 'PrepareForSleep',
    );
    return client;
  }

  /// The property [property] of [service], or null when there is no such
  /// service or it has no such property.
  static Future<Object?> _read(
    DBusClient client,
    String service,
    String property, {
    DBusObjectPath? path,
    String? interface,
  }) async {
    try {
      final value = await DBusRemoteObject(
        client,
        name: service,
        path: path ?? _pathOf(service),
      ).getProperty(interface ?? service, property);
      return value.toNative();
    } on DBusMethodResponseException {
      return null;
    }
  }

  static Future<bool> _readMetered(DBusClient client) async =>
      // NMMetered: 1 is yes and 3 is "guess yes".
      const {1, 3}.contains(await _read(client, _network, 'Metered'));

  static Future<bool> _readSavingPower(DBusClient client) async {
    for (final profiles in _profiles) {
      final profile = await _read(client, profiles, 'ActiveProfile');
      if (profile == 'power-saver') return true;
      if (profile != null) break;
    }
    if (await _read(client, _power, 'OnBattery') != true) return false;
    const device = '$_power.Device';
    final present = await _read(
      client,
      _power,
      'IsPresent',
      path: _battery,
      interface: device,
    );
    final charge = await _read(
      client,
      _power,
      'Percentage',
      path: _battery,
      interface: device,
    );
    return present == true &&
        charge is num &&
        charge < ComputerBackupConfig.lowBatteryPercent;
  }

  @override
  void dispose() {
    _close();
    super.dispose();
  }
}
