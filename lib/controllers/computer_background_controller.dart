import 'dart:async';
import 'dart:ui' show AppExitResponse, AppExitType;

import 'package:flutter/widgets.dart' show AppLifecycleListener;
import 'package:flutter/services.dart' show ServicesBinding;
import 'package:quark/controllers/computer_backup_controller.dart';
import 'package:quark/services/computer_background.dart';
import 'package:quark/utils/app_log.dart';
import 'package:quark/utils/computer_backup_config.dart';

/// Keeps Quark running with its window closed while folder backup and **Keep
/// backing up when Quark is closed** are both on (#5578).
///
/// Closing the window then hides it, and Quark starts by itself at login. A
/// notice says it is running, with a button to open it and one to quit. With
/// either setting off, or signed out, closing the window quits, nothing starts
/// at login, and an app that has no window quits too, since nobody could see
/// it.
class ComputerBackgroundController {
  /// Creates a controller that follows [backup]'s settings.
  ComputerBackgroundController({
    required ComputerBackupController backup,
    ComputerBackground? computer,
    void Function()? quit,
  }) : _backup = backup,
       _computer = computer ?? ComputerBackground.instance,
       _quit = quit ?? _exit;

  /// The app's one controller.
  static final ComputerBackgroundController instance =
      ComputerBackgroundController(backup: ComputerBackupController.instance);

  final ComputerBackupController _backup;
  final ComputerBackground _computer;
  final void Function() _quit;

  AppLifecycleListener? _lifecycle;
  void Function(bool isVisible) _onVisible = (_) {};
  bool _isHidden = false;

  /// Whether the entry that starts Quark at login was last written or taken
  /// away. Null before either.
  bool? _startsAtLogin;
  Future<void> _entry = Future<void>.value();

  static void _exit() =>
      unawaited(ServicesBinding.instance.exitApplication(AppExitType.required));

  /// Whether this computer can keep Quark running with its window closed.
  bool get isSupported => _backup.isSupported && _computer.isSupported;

  /// Whether the window is closed and Quark goes on.
  bool get isHidden => _isHidden;

  /// Whether closing the window leaves Quark running.
  bool get keepsRunning =>
      isSupported &&
      _backup.isLoaded &&
      _backup.settings.enabled &&
      _backup.settings.keepRunning;

  /// Follows the settings from now on. [isHidden] says the app was started
  /// without a window. [onVisible] is told each time the window comes or goes,
  /// so that the app can do without its pages meanwhile.
  void start({
    bool isHidden = false,
    void Function(bool isVisible)? onVisible,
  }) {
    if (!isSupported || _lifecycle != null) return;
    _onVisible = onVisible ?? _onVisible;
    _isHidden = isHidden;
    _lifecycle = AppLifecycleListener(
      onExitRequested: requestExit,
      onShow: _shown,
      onResume: _shown,
    );
    _computer.listen(() => unawaited(quit()));
    _backup.addListener(_follow);
    if (isHidden) {
      unawaited(_load());
      _notify(quiet: true);
    } else {
      _follow();
    }
  }

  /// Makes sure that an app started without a window either has something to
  /// do or quits.
  Future<void> _load() async {
    try {
      await _backup.load();
    } catch (e) {
      AppLog.instance.error('Folder backup could not start', e);
    }
    if (_isHidden && !keepsRunning) _quit();
    _follow();
  }

  /// Stops following. The entry stays.
  void stop() {
    _lifecycle?.dispose();
    _lifecycle = null;
    _backup.removeListener(_follow);
  }

  void _follow() {
    final keeps = keepsRunning;
    // Until the settings are read nothing is known, except that signing out
    // turned it off.
    if (!_backup.isLoaded && _startsAtLogin != true) return;
    if (_startsAtLogin != keeps) {
      _startsAtLogin = keeps;
      _entry = _entry.then((_) async {
        try {
          await _computer.setStartsAtLogin(keeps);
        } catch (e) {
          AppLog.instance.error('Quark could not be set to start at login', e);
        }
      });
      if (_isHidden && !keeps) unawaited(_entry.then((_) => _quit()));
    }
  }

  /// Answers the window's close button: hides it while Quark keeps running,
  /// and lets the app exit otherwise.
  Future<AppExitResponse> requestExit() async {
    if (!keepsRunning) return AppExitResponse.exit;
    try {
      if (!await _computer.hideWindow()) return AppExitResponse.exit;
    } catch (e) {
      AppLog.instance.error('The window could not be hidden', e);
      return AppExitResponse.exit;
    }
    _isHidden = true;
    _onVisible(false);
    _notify();
    return AppExitResponse.cancel;
  }

  void _notify({bool quiet = false}) => unawaited(
    _computer.showNotice(
      title: ComputerBackupText.runningTitle,
      body: ComputerBackupText.runningBody,
      openLabel: ComputerBackupText.open,
      quitLabel: ComputerBackupText.quit,
      quiet: quiet,
      onChoice: (choice) => switch (choice) {
        BackgroundNoticeChoice.open => unawaited(_computer.showWindow()),
        BackgroundNoticeChoice.quit => unawaited(quit()),
      },
    ),
  );

  void _shown() {
    if (!_isHidden) return;
    _isHidden = false;
    _onVisible(true);
    unawaited(_computer.hideNotice());
  }

  /// Exits, whatever the settings say. Quark starts again at the next login,
  /// or when the person opens it.
  Future<void> quit() async {
    await _computer.hideNotice();
    _quit();
  }
}
