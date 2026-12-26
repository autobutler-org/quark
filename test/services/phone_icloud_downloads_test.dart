import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/services/phone_icloud_downloads.dart';
import 'package:quark/utils/phone_backup_config.dart';

/// #5570: the Dart half of downloading originals that are only in iCloud.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('test/phone_icloud');
  const downloads = PhoneICloudDownloads(channel);
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  void answer(Future<Object?> Function(MethodCall call) handler) =>
      messenger.setMockMethodCallHandler(channel, handler);

  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  Future<PhoneICloudFetch> fetch({Future<void>? canceled}) => downloads.fetch(
    'asset',
    pairedVideo: true,
    canceled: canceled ?? Completer<void>().future,
  );

  test('answers where the file is', () async {
    late Map<Object?, Object?> asked;
    answer((call) async {
      asked = call.arguments as Map<Object?, Object?>;
      return '/tmp/a.heic';
    });

    final fetched = await fetch();

    expect((fetched as PhoneICloudFetched).path, '/tmp/a.heic');
    expect(asked['id'], 'asset');
    expect(asked['pairedVideo'], isTrue);
    expect(asked['minFreeBytes'], PhoneBackupConfig.iCloudMinFreeBytes);
  });

  test('tells why there is no file', () async {
    Future<PhoneICloudFetch> refused(String code) {
      answer((_) async => throw PlatformException(code: code));
      return fetch();
    }

    expect(await refused('no_space'), isA<PhoneICloudNoSpace>());
    expect(await refused('canceled'), isA<PhoneICloudCanceled>());
    expect(await refused('failed'), isA<PhoneICloudFailed>());
    messenger.setMockMethodCallHandler(channel, null);
    expect(await fetch(), isA<PhoneICloudFailed>());
  });

  test('cancels the download it started', () async {
    final canceled = Completer<void>();
    final ended = Completer<String>();
    Object? started;
    Object? stopped;
    answer((call) {
      final request = (call.arguments as Map<Object?, Object?>)['request'];
      if (call.method == 'cancel') {
        stopped = request;
        ended.completeError(PlatformException(code: 'canceled'));
        return Future.value();
      }
      started = request;
      return ended.future;
    });

    final fetching = fetch(canceled: canceled.future);
    canceled.complete();

    expect(await fetching, isA<PhoneICloudCanceled>());
    expect(started, isNotNull);
    expect(stopped, started);
  });
}
