/// Makes libsodium ready for a test that also runs in a browser. The Dart VM
/// links it through the `sodium` package's build hook, so there is nothing to
/// do there.
library;

export 'load_sodium_io.dart'
    if (dart.library.js_interop) 'load_sodium_web.dart';
