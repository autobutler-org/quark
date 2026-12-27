import 'package:tailnet_flutter/tailnet_flutter.dart';

/// This app's tailnet node.
///
/// The app keeps one, because the native node is one per process. Every
/// `HttpClient` the app creates reads its proxy credentials, and
/// `ConnectionController` starts, stops and watches it.
final EmbeddedTunnel appTunnel = EmbeddedTunnel();
