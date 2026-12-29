import 'package:quark/utils/browser_sending_stub.dart'
    if (dart.library.js_interop) 'package:quark/utils/browser_sending_web.dart'
    as platform;

/// What a browser can do to hand a file to another app (#5873).
abstract interface class BrowserSending {
  /// Whether this browser has a share menu that takes a file. Phone browsers
  /// do, over HTTPS only; most computer ones do not.
  bool get canShareFiles;

  /// Whether the last tap still counts. A browser opens its share menu only
  /// within a few seconds of one, which a big file outlasts.
  bool get tapIsFresh;

  /// Saves the file the app holds at the blob address [url] as [name].
  Future<void> save(String url, String name);
}

/// The browser the app runs in, or null off the web. A test swaps it.
BrowserSending? browserSending = platform.browserSending;

/// Whether this app runs in a browser with no share menu that takes a file.
bool get browserOnlySaves => browserSending?.canShareFiles == false;
