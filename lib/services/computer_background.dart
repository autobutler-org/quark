import 'package:quark/services/computer_background_stub.dart'
    if (dart.library.io) 'package:quark/services/computer_background_io.dart';

/// What the person chose on the notice that Quark is running.
enum BackgroundNoticeChoice {
  /// Show the window.
  open,

  /// Exit.
  quit,
}

/// What a computer has to offer for Quark to keep running with its window
/// closed (#5578): starting at login, hiding the window, and a notice that
/// says it is running. Offers nothing on a platform that has none of it.
class ComputerBackground {
  /// Creates one that offers nothing.
  const ComputerBackground();

  /// The one of the platform the app runs on.
  static final ComputerBackground instance = computerBackground();

  /// The argument the start-at-login entry starts Quark with, for no window.
  static const String argument = '--background';

  /// Whether this can be offered at all.
  bool get isSupported => false;

  /// Makes Quark start when the person logs in, or no longer. Says where Quark
  /// is now, so calling it again puts right an entry for a file that was moved.
  Future<void> setStartsAtLogin(bool starts) async {}

  /// Calls [onMakeRoom] when a newer Quark was opened and wants this one, which
  /// has no window, to exit.
  void listen(void Function() onMakeRoom) {}

  /// Hides the window, and the app goes on. False, with nothing hidden, when
  /// the person asked to quit rather than to close the window, as with Quit in
  /// a Mac's menu.
  Future<bool> hideWindow() async => false;

  /// Shows the window again.
  Future<void> showWindow() async {}

  /// Says that Quark is running, in place of what it said before. A [quiet]
  /// one goes to the list of notices without showing up on the screen.
  Future<void> showNotice({
    required String title,
    required String body,
    required String openLabel,
    required String quitLabel,
    required void Function(BackgroundNoticeChoice choice) onChoice,
    bool quiet = false,
  }) async {}

  /// Takes the notice away.
  Future<void> hideNotice() async {}
}
