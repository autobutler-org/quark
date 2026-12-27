import 'dart:async';
import 'dart:io';

import 'package:dbus/dbus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:quark/services/computer_background.dart';
import 'package:quark/services/computer_background_macos.dart';

/// The Linux or macOS app's. Other platforms offer nothing (#5580).
ComputerBackground computerBackground() => Platform.isLinux
    ? LinuxComputerBackground()
    : Platform.isMacOS
    ? MacComputerBackground()
    : const ComputerBackground();

/// Keeps Quark running on a Linux desktop (#5578): an entry in the desktop's
/// autostart folder, the runner's window (`linux/runner/my_application.cc`),
/// and a desktop notification. A notification works on every desktop, while
/// GNOME shows no tray icons.
class LinuxComputerBackground extends ComputerBackground {
  /// Creates one that reads [environment] and [executable], those of this
  /// process unless a test passes its own, and shows notices over [connect]'s
  /// bus.
  LinuxComputerBackground({
    Map<String, String>? environment,
    String? executable,
    DBusClient Function() connect = DBusClient.session,
  }) : _environment = environment ?? Platform.environment,
       _executable = executable ?? Platform.resolvedExecutable,
       _connect = connect;

  final Map<String, String> _environment;
  final String _executable;
  final DBusClient Function() _connect;

  static const _window = MethodChannel('org.autobutler.quark/window');
  static const _entryName = 'org.autobutler.quark.desktop';

  /// Not in the quark-de session: Quark always runs there, and is started
  /// again whenever it exits.
  @override
  bool get isSupported =>
      !(_environment['XDG_CURRENT_DESKTOP'] ?? '')
          .split(':')
          .contains('Quark') &&
      _autostart != null;

  /// The folder whose entries the desktop starts at login, null without a
  /// home folder.
  String? get _autostart {
    final config = _environment['XDG_CONFIG_HOME'] ?? '';
    if (config.startsWith('/')) return '$config/autostart';
    final home = _environment['HOME'] ?? '';
    return home.isEmpty ? null : '$home/.config/autostart';
  }

  /// The file that starts Quark. An AppImage runs from a folder that is new
  /// each time, so there it is the AppImage itself. What another AppImage
  /// starts sees that one's variables, which say nothing about Quark.
  String get _program {
    final image = _environment['APPIMAGE'] ?? '';
    final mounted = _environment['APPDIR'] ?? '';
    return image.isNotEmpty &&
            mounted.isNotEmpty &&
            _executable.startsWith('$mounted/')
        ? image
        : _executable;
  }

  @override
  Future<void> setStartsAtLogin(bool starts) async {
    final entry = File('$_autostart/$_entryName');
    if (!starts) {
      if (await entry.exists()) await entry.delete();
      return;
    }
    final text = startAtLoginEntry(_program);
    if (await entry.exists() && await entry.readAsString() == text) return;
    await entry.parent.create(recursive: true);
    // Never half an entry, should the computer go off meanwhile.
    final whole = File('${entry.path}.new');
    await whole.writeAsString(text, flush: true);
    await whole.rename(entry.path);
  }

  @override
  void listen(void Function() onMakeRoom) =>
      _window.setMethodCallHandler((call) async {
        if (call.method == 'makeRoom') onMakeRoom();
      });

  @override
  Future<bool> hideWindow() async {
    await _window.invokeMethod<void>('hide');
    return true;
  }

  @override
  Future<void> showWindow() => _window.invokeMethod<void>('show');

  DBusClient? _client;
  StreamSubscription<DBusSignal>? _choices;
  int _notice = 0;

  static const _notifications = 'org.freedesktop.Notifications';

  @override
  Future<void> showNotice({
    required String title,
    required String body,
    required String openLabel,
    required String quitLabel,
    required void Function(BackgroundNoticeChoice choice) onChoice,
    bool quiet = false,
  }) async {
    final client = _client ??= _connect();
    try {
      // A client that never connected leaves later calls waiting for good.
      // dbus-broker answers no ping.
      await client.getId().timeout(_patience);
      final service = DBusRemoteObject(
        client,
        name: _notifications,
        path: DBusObjectPath('/org/freedesktop/Notifications'),
      );
      await _choices?.cancel();
      _choices =
          DBusRemoteObjectSignalStream(
            object: service,
            interface: _notifications,
            name: 'ActionInvoked',
          ).listen((signal) {
            if (signal.values case [
              DBusUint32(:final value),
              DBusString(value: final action),
            ] when value == _notice) {
              onChoice(
                action == 'quit'
                    ? BackgroundNoticeChoice.quit
                    : BackgroundNoticeChoice.open,
              );
            }
          });
      final answer = await service
          .callMethod(_notifications, 'Notify', [
            const DBusString('Quark'),
            DBusUint32(_notice),
            const DBusString('quark'),
            DBusString(title),
            DBusString(body),
            // "default" is a click on the notice itself.
            DBusArray.string([
              'default',
              openLabel,
              'open',
              openLabel,
              'quit',
              quitLabel,
            ]),
            DBusDict.stringVariant({
              'urgency': DBusByte(quiet ? 0 : 1),
              'desktop-entry': const DBusString('org.autobutler.quark'),
            }),
            // As long as the desktop likes.
            const DBusInt32(-1),
          ], replySignature: DBusSignature('u'))
          .timeout(_patience);
      _notice = answer.returnValues.single.asUint32();
    } catch (e) {
      // No notifications on this desktop. Settings says it too.
      debugPrint('[computer_background_io.dart] No notice: $e');
      _client = null;
      unawaited(client.close().catchError((Object _) {}));
    }
  }

  static const _patience = Duration(seconds: 5);

  @override
  Future<void> hideNotice() async {
    final client = _client;
    if (client == null || _notice == 0) return;
    final id = _notice;
    _notice = 0;
    try {
      await client
          .callMethod(
            destination: _notifications,
            path: DBusObjectPath('/org/freedesktop/Notifications'),
            interface: _notifications,
            name: 'CloseNotification',
            values: [DBusUint32(id)],
          )
          .timeout(_patience);
    } catch (e) {
      // It is gone already.
      debugPrint('[computer_background_io.dart] Not closed: $e');
    }
  }
}

/// The autostart entry that starts [program] without a window. `NotShowIn`
/// keeps it out of the quark-de session, and `TryExec` makes a desktop leave
/// it alone when the file is gone.
@visibleForTesting
String startAtLoginEntry(String program) {
  String escaped(String text) => text
      .replaceAll(r'\', r'\\')
      .replaceAll('\n', r'\n')
      .replaceAll('\t', r'\t')
      .replaceAll('\r', r'\r');
  // Quoted for the command line first, where a lone % starts a field code,
  // and then for the file.
  final quoted = program
      .replaceAllMapped(RegExp(r'[\\"`$]'), (match) => '\\${match[0]}')
      .replaceAll('%', '%%');
  return '''
[Desktop Entry]
Type=Application
Name=Quark
Comment=Backs up the folders you chose while Quark is closed
Exec=${escaped('"$quoted"')} ${ComputerBackground.argument}
TryExec=${escaped(program)}
Icon=quark
Terminal=false
NoDisplay=true
NotShowIn=Quark;
X-GNOME-Autostart-enabled=true
''';
}
