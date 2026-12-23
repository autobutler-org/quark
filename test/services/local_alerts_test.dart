import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/services/local_alerts.dart';

/// What crosses to the phone for a chat alert shown at once (#2427).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('org.autobutler.quark/local_alerts');
  final alert = LocalAlert(
    id: 12,
    at: DateTime(2026, 12, 22),
    title: 'New message',
    body: '#family',
    link: 'quark://app/chat/2',
  );
  final calls = <MethodCall>[];
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  setUp(() {
    calls.clear();
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return null;
    });
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
    debugDefaultTargetPlatformOverride = null;
  });

  test('showChat sends the alert and no time', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    await LocalAlerts.showChat(alert);

    expect(calls.single.method, 'showChat');
    expect(calls.single.arguments, {
      'id': 12,
      'title': 'New message',
      'body': '#family',
      'link': 'quark://app/chat/2',
    });
  });

  test('showChat does nothing on desktop', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    await LocalAlerts.showChat(alert);
    expect(calls, isEmpty);
  });
}
