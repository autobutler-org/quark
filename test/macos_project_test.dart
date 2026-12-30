import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// The macOS app's identity and sandbox live in Xcode files nothing in Dart
/// reads. A missing entitlement builds and launches, and then the feature
/// behind it fails on someone's Mac (#5669).
void main() {
  String read(String path) => File('macos/Runner/$path').readAsStringSync();

  /// The keys of [plist] set to `<true/>`.
  Set<String> enabled(String plist) => {
    for (final match in RegExp(
      r'<key>([^<]+)</key>\s*<true/>',
    ).allMatches(plist))
      match[1]!,
  };

  /// The string [key] is set to in [plist].
  String? string(String plist, String key) => RegExp(
    '<key>${RegExp.escape(key)}</key>\\s*<string>([^<]*)</string>',
  ).firstMatch(plist)?[1];

  const sandbox = {
    'com.apple.security.app-sandbox',
    // The microphone, for voice memos and voice messages (#5837).
    'com.apple.security.device.audio-input',
    // Keeps the folders chosen for backup open after a restart (#5683).
    'com.apple.security.files.bookmarks.app-scope',
    'com.apple.security.files.user-selected.read-write',
    'com.apple.security.network.client',
    'com.apple.security.network.server',
    'com.apple.security.print',
  };

  test('the release app is sandboxed with only the access it uses', () {
    expect(enabled(read('Release.entitlements')), sandbox);
  });

  test('debug builds add only the JIT the Dart VM needs', () {
    expect(enabled(read('DebugProfile.entitlements')), {
      ...sandbox,
      'com.apple.security.cs.allow-jit',
    });
  });

  test('the app shares the iOS app record and carries its store name', () {
    expect(
      read('Configs/AppInfo.xcconfig'),
      contains('PRODUCT_BUNDLE_IDENTIFIER = org.autobutler.quark\n'),
    );
    expect(
      string(read('Info.plist'), 'CFBundleDisplayName'),
      'Quark by AutoButler',
    );
  });

  test('the app names the category the Mac App Store requires', () {
    expect(
      string(read('Info.plist'), 'LSApplicationCategoryType'),
      'public.app-category.productivity',
    );
  });

  test('the app asks for the macOS version its Go library needs', () {
    // Go 1.27 dropped macOS 12, and the remote-access library is Go (#5676).
    final project = File(
      'macos/Runner.xcodeproj/project.pbxproj',
    ).readAsStringSync();
    expect(
      RegExp(
        r'MACOSX_DEPLOYMENT_TARGET = ([^;]+);',
      ).allMatches(project).map((match) => match[1]).toSet(),
      {'13.0'},
    );
    expect(
      File('macos/Podfile').readAsStringSync(),
      contains("platform :osx, '13.0'"),
    );
  });

  test('finding a Quark at home is declared and explained as on iOS', () {
    final mac = read('Info.plist');
    final ios = File('ios/Runner/Info.plist').readAsStringSync();
    const reason = 'NSLocalNetworkUsageDescription';
    expect(string(mac, reason), isNotEmpty);
    expect(string(mac, reason), string(ios, reason));
    expect(mac, contains('<string>_quark._tcp</string>'));
  });

  test('the microphone is explained as on iOS, voice messages included', () {
    final mac = read('Info.plist');
    final ios = File('ios/Runner/Info.plist').readAsStringSync();
    const reason = 'NSMicrophoneUsageDescription';
    expect(string(mac, reason), contains('voice messages'));
    expect(string(mac, reason), string(ios, reason));
  });

  test('the photo library is explained as on iOS', () {
    // The Mac app never opens the photo library, but photo_manager links it,
    // and App Store Connect refuses a build without the reason (ITMS-90683).
    final mac = read('Info.plist');
    final ios = File('ios/Runner/Info.plist').readAsStringSync();
    const reason = 'NSPhotoLibraryUsageDescription';
    expect(string(mac, reason), isNotEmpty);
    expect(string(mac, reason), string(ios, reason));
  });

  test('the camera is explained as on iOS', () {
    // The Mac app never opens the camera, but flutter_webrtc links it (#5939),
    // which App Store Connect refuses without the reason (ITMS-90683).
    final mac = read('Info.plist');
    final ios = File('ios/Runner/Info.plist').readAsStringSync();
    const reason = 'NSCameraUsageDescription';
    expect(string(mac, reason), isNotEmpty);
    expect(string(mac, reason), string(ios, reason));
  });

  group('chat alerts while Quark is closed (#5901)', () {
    final project = File(
      'macos/Runner.xcodeproj/project.pbxproj',
    ).readAsStringSync();

    test('the app embeds the iPhone app\'s notification extension', () {
      for (final file in ['NotificationService', 'WakeFetchClient']) {
        expect(
          project,
          contains('path = ../ios/NotificationServiceExtension/$file.swift;'),
        );
      }
      final target = RegExp(
        r'/\* Runner \*/ = \{\n[^}]*?isa = PBXNativeTarget;.*?productType',
        dotAll: true,
      ).firstMatch(project)![0]!;
      final embed = target.indexOf('Embed Foundation Extensions');
      expect(embed, isNonNegative);
      // The script seals Flutter's frameworks into the app, so it goes last.
      expect(embed, lessThan(target.indexOf('ShellScript')));
    });

    test('the extension is sandboxed, or macOS will not run it', () {
      expect(
        enabled(
          File(
            'macos/NotificationServiceExtension/NotificationServiceExtension.entitlements',
          ).readAsStringSync(),
        ),
        {'com.apple.security.app-sandbox', 'com.apple.security.network.client'},
      );
    });

    test('only the App Store package is signed for push', () {
      // Claimed without a provisioning profile, either of these keeps the app
      // from starting, so scripts/macos-package.bash adds them.
      for (final file in [
        'Runner/Release',
        'Runner/DebugProfile',
        'NotificationServiceExtension/NotificationServiceExtension',
      ]) {
        final entitlements = File(
          'macos/$file.entitlements',
        ).readAsStringSync();
        expect(
          entitlements,
          isNot(contains('<key>com.apple.developer.aps-environment')),
        );
        expect(entitlements, isNot(contains('<key>keychain-access-groups')));
      }
    });
  });
}
