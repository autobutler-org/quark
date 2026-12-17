import 'dart:io';
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/utils/app_log_config.dart';
import 'package:quark/utils/app_log_share.dart';
import 'package:quark/utils/app_log_share_io.dart';
import 'package:share_plus/share_plus.dart';

void main() {
  late Directory tempDir;
  late List<ShareParams> shared;
  late ShareResult nextResult;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('app_log_share_test_');
    shared = [];
    nextResult = const ShareResult('', ShareResultStatus.success);
    final originalDir = appLogShareDirectory;
    final originalShare = appLogShareThroughSystem;
    appLogShareDirectory = () async =>
        Directory('${tempDir.path}/${AppLogConfig.shareDirectoryName}');
    appLogShareThroughSystem = (params) async {
      shared.add(params);
      return nextResult;
    };
    addTearDown(() async {
      appLogShareDirectory = originalDir;
      appLogShareThroughSystem = originalShare;
      await tempDir.delete(recursive: true);
    });
  });

  test('writes quark-app-logs.txt and opens the system share menu', () async {
    const body = '2026-12-17T00:00:00.000Z INFO App started\n';
    const origin = Rect.fromLTWH(12, 24, 120, 40);

    await shareAppLogs(body, origin: origin);

    expect(shared, hasLength(1));
    final params = shared.single;
    expect(params.subject, AppLogConfig.shareSubject);
    expect(params.sharePositionOrigin, origin);
    final file = params.files!.single;
    expect(file.name, AppLogConfig.exportFileName);
    expect(file.mimeType, 'text/plain');
    expect(file.path, endsWith('/${AppLogConfig.exportFileName}'));
    expect(await File(file.path).readAsString(), body);
  });

  test('omits sharePositionOrigin when bounds are empty', () async {
    await shareAppLogs('INFO ok\n', origin: Rect.zero);

    expect(shared.single.sharePositionOrigin, isNull);
  });

  test('dismissing the share menu completes without error', () async {
    nextResult = const ShareResult('', ShareResultStatus.dismissed);

    await expectLater(shareAppLogs('INFO ok\n', origin: Rect.zero), completes);
  });

  test('unavailable share menu throws so the caller reports it', () async {
    nextResult = const ShareResult('', ShareResultStatus.unavailable);

    await expectLater(
      shareAppLogs('INFO ok\n', origin: Rect.zero),
      throwsStateError,
    );
  });

  test('canShareAppLogs is false on Linux and true on mobile/desktop', () {
    for (final platform in const [
      TargetPlatform.android,
      TargetPlatform.iOS,
      TargetPlatform.macOS,
      TargetPlatform.windows,
    ]) {
      debugDefaultTargetPlatformOverride = platform;
      expect(canShareAppLogs, isTrue, reason: platform.name);
    }
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    expect(canShareAppLogs, isFalse);
    debugDefaultTargetPlatformOverride = null;
  });
}
