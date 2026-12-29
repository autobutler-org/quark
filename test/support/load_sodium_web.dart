import 'package:web/web.dart';

/// Adds the `web/sodium.js` the app ships to the test page, as
/// `web/index.html` does. `flutter test` serves only `test/`, so
/// `test/support/sodium.js` is a link to it.
void loadSodiumScript() =>
    document.head!.append(HTMLScriptElement()..src = '/support/sodium.js');
