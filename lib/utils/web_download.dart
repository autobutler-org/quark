/// Downloads through the browser: on the web the real thing, and elsewhere a stand-in that throws.
///
/// Import this, never one of the two files behind it. The condition is
/// `dart.library.js_interop` because `dart.library.html` is false in the
/// WebAssembly build that Chrome runs (#5906).
library;

export 'web_download_stub.dart'
    if (dart.library.js_interop) 'web_download_web.dart';
