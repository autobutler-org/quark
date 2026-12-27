/// The identity of the Quark demo mode pretends to be on (#5668).
///
/// While `AppSettings.demoMode` is on, `AppSettings` reports this Quark and
/// account as the active ones and leaves the saved ones alone. Everything the
/// app keeps per Quark is then kept apart from the real ones, and
/// `DemoHttpClient` answers its requests.
library;

/// The demo Quark's address. `.invalid` is reserved (RFC 2606) and never
/// resolves, so a request that got past `DemoHttpClient` would reach nobody.
const String demoHostAddress = 'https://demo.quark.invalid';

/// The demo Quark's name.
const String demoHostName = 'Demo Quark';

/// The account demo mode is signed in as.
const String demoUsername = 'demo';

/// The demo session's token. Not a credential: no Quark ever sees it.
const String demoSessionToken = 'demo';

/// The apps the demo has samples for, as grantable app ids.
const List<String> demoApps = ['files', 'photos', 'music', 'calendar'];
