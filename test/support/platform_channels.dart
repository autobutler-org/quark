import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// In-memory clipboard state installed by [mockClipboard].
class FakeClipboard {
  /// Creates a clipboard starting with [text].
  FakeClipboard([this.text]);

  /// The text currently on the clipboard, or null when empty.
  String? text;

  /// Every non-null string written via `Clipboard.setData`, in order.
  final List<String> copied = [];
}

/// Stands in for `SystemChannels.platform` clipboard calls until the test ends.
FakeClipboard mockClipboard([String? initial]) {
  final clipboard = FakeClipboard(initial);
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
    switch (call.method) {
      case 'Clipboard.setData':
        final value = (call.arguments as Map?)?['text'] as String?;
        clipboard.text = value;
        if (value != null) clipboard.copied.add(value);
        return null;
      case 'Clipboard.getData':
        final text = clipboard.text;
        return text == null ? null : {'text': text};
    }
    return null;
  });
  addTearDown(
    () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
  );
  return clipboard;
}

/// Stands in for the `photo_manager` channel until the enclosing test or group
/// ends, throwing [MissingPluginException] by default so Android-hosted widget
/// tests settle without prompting for device library access.
void mockPhotoManager({Future<Object?> Function(MethodCall call)? onCall}) {
  const channel = MethodChannel('com.fluttercandies/photo_manager');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(
    channel,
    onCall ?? (_) async => throw MissingPluginException(),
  );
  addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
}

/// Stands in for the `org.autobutler.quark/time_zone` channel (#3732), and
/// optionally overrides [debugDefaultTargetPlatformOverride], until teardown.
void mockTimeZone({String? zone, Object? error, TargetPlatform? platform}) {
  const channel = MethodChannel('org.autobutler.quark/time_zone');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  if (platform != null) {
    final previous = debugDefaultTargetPlatformOverride;
    debugDefaultTargetPlatformOverride = platform;
    addTearDown(() => debugDefaultTargetPlatformOverride = previous);
  }
  messenger.setMockMethodCallHandler(channel, (call) async {
    if (error != null) throw error;
    return call.method == 'localTimeZone' ? zone : null;
  });
  addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
}
