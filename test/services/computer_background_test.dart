import 'dart:io';

import 'package:dbus/dbus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/services/computer_background.dart';
import 'package:quark/services/computer_background_io.dart';

import '../support/broker_client.dart';

/// Starting Quark at login and saying that it runs (#5578), in a home folder
/// and on a bus of the test's own.
void main() {
  late Directory home;

  setUp(() => home = Directory.systemTemp.createTempSync('quark_background'));
  tearDown(() => home.deleteSync(recursive: true));

  LinuxComputerBackground computer({
    Map<String, String> environment = const {},
    String executable = '/opt/quark/quark',
  }) => LinuxComputerBackground(
    environment: {'HOME': home.path, ...environment},
    executable: executable,
  );

  File entry([String config = '.config']) =>
      File('${home.path}/$config/autostart/org.autobutler.quark.desktop');

  List<String> lines() => entry().readAsLinesSync();

  group('the start-at-login entry', () {
    test('starts Quark without a window, and goes away again', () async {
      final linux = computer();
      await linux.setStartsAtLogin(true);
      expect(lines().first, '[Desktop Entry]');
      expect(lines(), contains('Exec="/opt/quark/quark" --background'));
      expect(lines(), contains('TryExec=/opt/quark/quark'));
      expect(lines(), contains('NotShowIn=Quark;'));
      expect(entry().parent.listSync(), hasLength(1));

      await linux.setStartsAtLogin(false);
      expect(entry().existsSync(), isFalse);
      await linux.setStartsAtLogin(false);
    });

    test('goes to the configuration folder the desktop uses', () async {
      await computer(
        environment: {'XDG_CONFIG_HOME': '${home.path}/settings'},
      ).setStartsAtLogin(true);
      expect(entry('settings').existsSync(), isTrue);
      expect(entry().existsSync(), isFalse);
    });

    test('names the AppImage, also after it was moved', () async {
      LinuxComputerBackground image(String path, String mounted) => computer(
        environment: {'APPIMAGE': path, 'APPDIR': mounted},
        executable: '$mounted/quark',
      );
      await image(
        '/home/ada/Downloads/quark-v1.AppImage',
        '/tmp/.mount_a',
      ).setStartsAtLogin(true);
      expect(
        lines(),
        contains('Exec="/home/ada/Downloads/quark-v1.AppImage" --background'),
      );
      await image(
        '/home/ada/Apps/quark-v2.AppImage',
        '/tmp/.mount_b',
      ).setStartsAtLogin(true);
      expect(
        lines(),
        contains('Exec="/home/ada/Apps/quark-v2.AppImage" --background'),
      );
    });

    test('is not fooled by the AppImage that started Quark', () async {
      await computer(
        environment: {
          'APPIMAGE': '/home/ada/Terminal.AppImage',
          'APPDIR': '/tmp/.mount_t',
        },
      ).setStartsAtLogin(true);
      expect(lines(), contains('Exec="/opt/quark/quark" --background'));
    });

    test('quotes what a path may hold', () {
      final text = startAtLoginEntry(r'/home/ada/My "$50" 100% a\b.AppImage');
      expect(
        text,
        contains(
          r'Exec="/home/ada/My \\"\\$50\\" 100%% a\\\\b.AppImage" --background',
        ),
      );
      expect(text, contains(r'TryExec=/home/ada/My "$50" 100% a\\b.AppImage'));
    });

    test('is one the desktop accepts', () async {
      await computer(executable: '/bin/true').setStartsAtLogin(true);
      final check = await Process.run('desktop-file-validate', [entry().path]);
      // "Quark" is what the session calls itself, though it is not registered.
      expect(
        '${check.stdout}'.split('\n').where((line) => line.isNotEmpty),
        everyElement(contains('"NotShowIn"')),
      );
    }, skip: !_has('desktop-file-validate'));
  });

  test('is not offered in the quark-de session', () {
    expect(computer().isSupported, isTrue);
    expect(
      computer(
        environment: {'XDG_CURRENT_DESKTOP': 'ubuntu:GNOME'},
      ).isSupported,
      isTrue,
    );
    expect(
      computer(environment: {'XDG_CURRENT_DESKTOP': 'Quark:sway'}).isSupported,
      isFalse,
    );
  });

  test('says it runs, tells what was chosen and takes it back', () async {
    final server = DBusServer();
    final address = await server.listenAddress(
      DBusAddress.unix(dir: Directory.systemTemp),
    );
    final desktop = DBusClient(address);
    final shown = _Notifications();
    await desktop.requestName('org.freedesktop.Notifications');
    await desktop.registerObject(shown);
    final app = BrokerClient(address);
    addTearDown(() async {
      await app.close();
      await desktop.close();
      await server.close();
    });
    final linux = LinuxComputerBackground(
      environment: {'HOME': home.path},
      connect: () => app,
    );
    final chosen = <BackgroundNoticeChoice>[];
    Future<void> show({bool quiet = false}) => linux.showNotice(
      title: 'Quark is still backing up',
      body: 'The window is closed.',
      openLabel: 'Open Quark',
      quitLabel: 'Quit Quark',
      quiet: quiet,
      onChoice: chosen.add,
    );

    await show(quiet: true);
    await show();
    expect(shown.calls.map((call) => call[1]), [
      const DBusUint32(0),
      const DBusUint32(7),
    ]);
    expect(
      shown.calls.map((call) => call[6].asStringVariantDict()['urgency']),
      [const DBusByte(0), const DBusByte(1)],
    );
    expect(
      shown.calls.last[5].asStringArray(),
      containsAllInOrder(['open', 'Open Quark', 'quit', 'Quit Quark']),
    );

    for (final (id, action) in [(8, 'quit'), (7, 'default'), (7, 'quit')]) {
      await shown.emitSignal('org.freedesktop.Notifications', 'ActionInvoked', [
        DBusUint32(id),
        DBusString(action),
      ]);
    }
    for (var i = 0; i < 200 && chosen.length < 2; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(chosen, [BackgroundNoticeChoice.open, BackgroundNoticeChoice.quit]);

    await linux.hideNotice();
    expect(shown.closed, [const DBusUint32(7)]);
  }, testOn: 'linux');

  test('a desktop without notifications is no error', () async {
    final linux = LinuxComputerBackground(
      environment: {'HOME': home.path},
      connect: () => DBusClient(DBusAddress('unix:path=/nowhere/at/all')),
    );
    await linux.showNotice(
      title: '',
      body: '',
      openLabel: '',
      quitLabel: '',
      onChoice: (_) {},
    );
    await linux.hideNotice();
  }, testOn: 'linux');
}

bool _has(String program) => Process.runSync('which', [program]).exitCode == 0;

class _Notifications extends DBusObject {
  _Notifications() : super(DBusObjectPath('/org/freedesktop/Notifications'));

  final List<List<DBusValue>> calls = [];
  final List<DBusValue> closed = [];

  @override
  Future<DBusMethodResponse> handleMethodCall(DBusMethodCall call) async {
    if (call.name == 'Notify') {
      calls.add(call.values);
      return DBusMethodSuccessResponse([const DBusUint32(7)]);
    }
    closed.addAll(call.values);
    return DBusMethodSuccessResponse();
  }
}
