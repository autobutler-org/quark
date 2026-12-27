// cspell:ignore hadess UPower

import 'dart:io';

import 'package:dbus/dbus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/services/computer_conditions_io.dart';

import '../support/broker_client.dart';

/// Asking the computer about its network and battery (#5575), over a bus of
/// the test's own with stand-ins for the services a Linux desktop runs.
void main() {
  late DBusServer server;
  late DBusAddress address;
  late DBusComputerConditions conditions;
  final clients = <DBusClient>[];

  setUp(() async {
    server = DBusServer();
    address = await server.listenAddress(
      DBusAddress.unix(dir: Directory.systemTemp),
    );
    conditions = DBusComputerConditions(connect: () => BrokerClient(address));
  });
  tearDown(() async {
    conditions.dispose();
    for (final client in clients) {
      await client.close();
    }
    clients.clear();
    await server.close();
  });

  Future<_Service> serve(
    String name,
    Map<String, DBusValue> properties, {
    String? path,
    String? interface,
  }) async {
    final client = DBusClient(address);
    clients.add(client);
    final service = _Service(
      DBusObjectPath(path ?? '/${name.replaceAll('.', '/')}'),
      interface ?? name,
      properties,
    );
    await client.requestName(name);
    await client.registerObject(service);
    return service;
  }

  Future<void> settles(bool Function() done) async {
    for (var i = 0; i < 500 && !done(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(done(), isTrue);
  }

  test('a computer without these services may back up', () async {
    await conditions.refresh();
    expect(conditions.isMetered, isFalse);
    expect(conditions.isSavingPower, isFalse);
  }, testOn: 'linux');

  test('nor does one without a bus at all stop it', () async {
    final none = DBusComputerConditions(
      connect: () => DBusClient(DBusAddress('unix:path=/nowhere/at/all')),
    );
    await none.refresh();
    await none.refresh();
    expect(none.isMetered, isFalse);
  }, testOn: 'linux');

  for (final (value, metered) in [
    (0, false),
    (1, true),
    (2, false),
    (3, true),
    (4, false),
  ]) {
    test('NetworkManager answering $value is '
        '${metered ? '' : 'not '}metered', () async {
      await serve('org.freedesktop.NetworkManager', {
        'Metered': DBusUint32(value),
      });
      await conditions.refresh();
      expect(conditions.isMetered, metered);
    }, testOn: 'linux');
  }

  test('hears when the network becomes metered', () async {
    final network = await serve('org.freedesktop.NetworkManager', {
      'Metered': const DBusUint32(4),
    });
    await conditions.refresh();
    var told = 0;
    conditions.addListener(() => told++);
    await network.set('Metered', const DBusUint32(1));
    await settles(() => conditions.isMetered);
    expect(told, 1);
  }, testOn: 'linux');

  for (final (what, onBattery, percent, saving) in [
    ('on a low battery', true, 19.0, true),
    ('on a battery that is not low', true, 20.0, false),
    ('charging a low battery', false, 5.0, false),
  ]) {
    test(what, () async {
      final power = await serve('org.freedesktop.UPower', {
        'OnBattery': DBusBoolean(onBattery),
      });
      await power.client!.registerObject(
        _Service(
          DBusObjectPath('/org/freedesktop/UPower/devices/DisplayDevice'),
          'org.freedesktop.UPower.Device',
          {
            'IsPresent': const DBusBoolean(true),
            'Percentage': DBusDouble(percent),
          },
        ),
      );
      await conditions.refresh();
      expect(conditions.isSavingPower, saving);
    }, testOn: 'linux');
  }

  for (final name in [
    'org.freedesktop.UPower.PowerProfiles',
    'net.hadess.PowerProfiles',
  ]) {
    test('power saving mode, as told by $name', () async {
      final profiles = await serve(name, {
        'ActiveProfile': const DBusString('power-saver'),
      });
      await conditions.refresh();
      expect(conditions.isSavingPower, isTrue);
      await profiles.set('ActiveProfile', const DBusString('balanced'));
      await settles(() => !conditions.isSavingPower);
    }, testOn: 'linux');
  }

  test('hears the computer wake, not fall asleep', () async {
    final login = await serve('org.freedesktop.login1', {});
    await conditions.refresh();
    var woke = 0;
    conditions.wakes.addListener(() => woke++);
    for (final sleeping in [true, false]) {
      await login.emitSignal(
        'org.freedesktop.login1.Manager',
        'PrepareForSleep',
        [DBusBoolean(sleeping)],
      );
    }
    await settles(() => woke > 0);
    expect(woke, 1);
  }, testOn: 'linux');
}

/// One object with properties.
class _Service extends DBusObject {
  _Service(super.path, this.interface, this.properties);

  final String interface;
  final Map<String, DBusValue> properties;

  Future<void> set(String name, DBusValue value) {
    properties[name] = value;
    return emitPropertiesChanged(interface, changedProperties: {name: value});
  }

  @override
  Future<DBusMethodResponse> getProperty(String interface, String name) async {
    final value = interface == this.interface ? properties[name] : null;
    return value == null
        ? DBusMethodErrorResponse.unknownProperty()
        : DBusGetPropertyResponse(value);
  }
}
