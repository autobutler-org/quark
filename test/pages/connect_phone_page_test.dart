// cspell:ignore Fautobutler Fgithub Fquark

import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/pages/connect_phone_page.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/utils/android_install_urls.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/secure_storage.dart';

/// Covers [ConnectPhonePage] (#6052): Obtainium one-tap import and direct
/// Android APK download actions, external URL launching, and sanitized error
/// handling through `Errors.message`.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const urlLauncherChannel = MethodChannel('plugins.flutter.io/url_launcher');
  final launchedCalls = <Map<Object?, Object?>>[];
  Object? launchFailure;
  var launchResult = true;

  Future<void> clearHosts() async {
    final settings = AppSettings.instance;
    while (settings.hosts.isNotEmpty) {
      await settings.removeHost(settings.hosts.length - 1);
    }
  }

  setUp(() async {
    mockSecureStorage();
    SharedPreferences.setMockInitialValues({});
    await AppSettings.instance.load();
    await clearHosts();
    await AppSettings.instance.addHost(
      HostEntry(name: 'Home', hostAddress: 'https://quark.local'),
    );
    launchedCalls.clear();
    launchFailure = null;
    launchResult = true;

    resetSharedHttpClient();
    sharedHttpClientFactory = () => MockClient((request) async {
      if (request.method == 'POST' &&
          request.url.path == '$apiBasePath/auth/connect-code') {
        return http.Response(
          jsonEncode({
            'code': 'c0de1234',
            'expiresIn': 120,
            'hosts': ['quark.local'],
            'certificateSha256':
                '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef',
          }),
          200,
        );
      }
      return http.Response('{}', 404);
    });

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(urlLauncherChannel, (call) async {
          if (call.method == 'launch') {
            launchedCalls.add(
              Map<Object?, Object?>.from(call.arguments as Map),
            );
            if (launchFailure != null) {
              throw launchFailure!;
            }
            return launchResult;
          }
          if (call.method == 'canLaunch') {
            return true;
          }
          return null;
        });
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(urlLauncherChannel, null);
    resetSharedHttpClient();
    sharedHttpClientFactory = buildLocalTrustHttpClient;
    await clearHosts();
    SharedPreferences.setMockInitialValues({});
  });

  Future<void> pumpPage(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.dark(themeColor: QuarkThemeColor.classic),
        home: const ConnectPhonePage(),
      ),
    );
    await tester.pump();
  }

  test(
    'AndroidInstallUrls defines valid Obtainium and GitHub Release URLs',
    () {
      expect(
        AndroidInstallUrls.obtainium,
        'https://apps.obtainium.imranr.dev/redirect?r=obtainium://app/'
        '%7B%22id%22%3A%22org.autobutler.quark%22%2C%22url%22%3A'
        '%22https%3A%2F%2Fgithub.com%2Fautobutler-org%2Fquark%22%2C'
        '%22author%22%3A%22AutoButler%22%2C%22name%22%3A%22Quark%22%2C'
        '%22additionalSettings%22%3A%22%7B%5C%22apkFilterRegEx%5C%22%3A'
        '%5C%22quark-v.*-universal%5C%5C%5C%5C.apk%24%5C%22%7D%22%7D',
      );
      final redirectUri = Uri.parse(AndroidInstallUrls.obtainium);
      final appTarget = redirectUri.queryParameters['r']!;
      expect(appTarget, startsWith('obtainium://app/'));
      final payload =
          jsonDecode(appTarget.substring('obtainium://app/'.length))
              as Map<String, dynamic>;
      expect(payload['id'], 'org.autobutler.quark');
      expect(payload['url'], 'https://github.com/autobutler-org/quark');
      expect(payload['author'], 'AutoButler');
      expect(payload['name'], 'Quark');
      final additional =
          jsonDecode(payload['additionalSettings'] as String)
              as Map<String, dynamic>;
      final filter = additional['apkFilterRegEx'] as String;
      expect(filter, r'quark-v.*-universal\.apk$');
      expect(RegExp(filter).hasMatch('quark-v0.42.0-universal.apk'), isTrue);
      expect(
        RegExp(filter).hasMatch('quark-v0.42.0-universal.apk.sha256'),
        isFalse,
      );

      expect(
        AndroidInstallUrls.githubLatestRelease,
        'https://github.com/autobutler-org/quark/releases/latest',
      );
    },
  );

  testWidgets('launches Obtainium and GitHub Releases in external browser', (
    tester,
  ) async {
    await pumpPage(tester);

    expect(find.byKey(const ValueKey('connect_phone_qr')), findsOneWidget);
    final obtainiumButton = find.byKey(
      const ValueKey('connect_phone_obtainium'),
    );
    final apkButton = find.byKey(const ValueKey('connect_phone_android_apk'));
    expect(obtainiumButton, findsOneWidget);
    expect(apkButton, findsOneWidget);

    await tester.tap(obtainiumButton);
    await tester.pump();

    await tester.tap(apkButton);
    await tester.pump();

    expect(launchedCalls.map((call) => call['url']).toList(), [
      AndroidInstallUrls.obtainium,
      AndroidInstallUrls.githubLatestRelease,
    ]);
    for (final call in launchedCalls) {
      expect(call['useSafariVC'], isFalse);
      expect(call['useWebView'], isFalse);
    }

    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'shows sanitized error message when external launch returns false',
    (tester) async {
      launchResult = false;
      await pumpPage(tester);

      await tester.tap(find.byKey(const ValueKey('connect_phone_obtainium')));
      await tester.pump();
      expect(find.text("Couldn't open Obtainium."), findsOneWidget);
      expect(find.textContaining('launchUrl'), findsNothing);

      ScaffoldMessenger.of(
        tester.element(find.byKey(const ValueKey('connect_phone_page'))),
      ).hideCurrentSnackBar();
      await tester.pump(const Duration(milliseconds: 500));

      await tester.tap(find.byKey(const ValueKey('connect_phone_android_apk')));
      await tester.pump();
      expect(find.text("Couldn't open the download page."), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'routes thrown platform launch errors through Errors.message without raw exception text',
    (tester) async {
      launchFailure = PlatformException(
        code: 'ACTIVITY_NOT_FOUND',
        message: 'No Activity found to handle Intent',
      );
      await pumpPage(tester);

      await tester.tap(find.byKey(const ValueKey('connect_phone_obtainium')));
      await tester.pump();

      expect(find.text("Couldn't open Obtainium."), findsOneWidget);
      expect(find.textContaining('PlatformException'), findsNothing);
      expect(find.textContaining('ACTIVITY_NOT_FOUND'), findsNothing);
      expect(find.textContaining('Intent'), findsNothing);

      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
