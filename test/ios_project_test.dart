// cspell:ignore INFOPLIST
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// The iOS app's push wiring lives in Xcode files nothing in Dart reads. Left
/// out, the app builds and launches, and iPhones never get a chat alert
/// (#5846).
void main() {
  final project = File(
    'ios/Runner.xcodeproj/project.pbxproj',
  ).readAsStringSync();

  /// The build settings of each configuration of the target whose bundle
  /// identifier is [bundleId], by configuration name.
  Map<String, String> settings(String bundleId) => {
    for (final match in RegExp(
      r'isa = XCBuildConfiguration;.*?buildSettings = \{(.*?)\n\t\t\t\};\n\t\t\tname = (\w+);',
      dotAll: true,
    ).allMatches(project))
      if (match[1]!.contains('PRODUCT_BUNDLE_IDENTIFIER = $bundleId;'))
        match[2]!: match[1]!,
  };

  const app = 'org.autobutler.quark';
  const extension = '$app.NotificationServiceExtension';

  test('every configuration signs the app and the extension for push', () {
    for (final (bundleId, entitlements) in [
      (app, 'Runner/Runner.entitlements'),
      (
        extension,
        'NotificationServiceExtension/NotificationServiceExtension.entitlements',
      ),
    ]) {
      final configurations = settings(bundleId);
      expect(configurations.keys, {'Debug', 'Release', 'Profile'});
      for (final configuration in configurations.values) {
        expect(
          configuration,
          contains('CODE_SIGN_ENTITLEMENTS = $entitlements;'),
        );
      }
    }
  });

  test('the token is registered with the Apple server that issued it', () {
    expect(
      settings(app).map(
        (name, body) => MapEntry(
          name,
          RegExp(r'APS_ENVIRONMENT = (\w+);').firstMatch(body)?[1],
        ),
      ),
      {
        'Debug': 'development',
        'Profile': 'development',
        'Release': 'production',
      },
    );
    for (final (path, key) in [
      ('Runner.entitlements', 'aps-environment'),
      ('Info.plist', 'APSEnvironment'),
    ]) {
      expect(
        File('ios/Runner/$path').readAsStringSync(),
        matches(
          '<key>$key</key>\\s*<string>\\\$\\(APS_ENVIRONMENT\\)</string>',
        ),
      );
    }
  });

  test('the app and the extension can name their shared keychain group', () {
    for (final path in ['Runner', 'NotificationServiceExtension']) {
      expect(
        File('ios/$path/Info.plist').readAsStringSync(),
        matches(
          r'<key>AppIdentifierPrefix</key>\s*<string>\$\(AppIdentifierPrefix\)</string>',
        ),
      );
    }
  });

  test('the app embeds the extension before Flutter thins the bundle', () {
    final target = RegExp(
      r'/\* Runner \*/ = \{\n[^}]*?isa = PBXNativeTarget;.*?productType',
      dotAll: true,
    ).firstMatch(project)![0]!;
    final embed = target.indexOf('Embed Foundation Extensions');
    expect(embed, isNonNegative);
    // The other order is a dependency cycle in Xcode.
    expect(embed, lessThan(target.indexOf('Thin Binary')));
    expect(
      project,
      contains(
        'NotificationServiceExtension.appex in Embed Foundation Extensions',
      ),
    );
  });

  test(
    'Runner compiles VaultAutofillQuickTypeChannel and registers it directly',
    () {
      expect(
        project,
        contains('VaultAutofillQuickTypeChannel.swift in Sources'),
      );
      final runnerSources = RegExp(
        r'97C146EA1CF9000F007C117D /\* Sources \*/ = \{.*?files = \((.*?)\);',
        dotAll: true,
      ).firstMatch(project)?[1];
      expect(
        runnerSources,
        contains('VaultAutofillQuickTypeChannel.swift in Sources'),
      );

      final appDelegate = File(
        'ios/Runner/AppDelegate.swift',
      ).readAsStringSync();
      expect(
        appDelegate,
        contains('VaultAutofillQuickTypeChannel.attach(messenger: messenger)'),
      );
      expect(appDelegate, isNot(contains('NSClassFromString')));
    },
  );

  test(
    'CredentialProvider app extension target is wired with all sources and entitlements',
    () {
      const credentialProvider = '$app.CredentialProvider';
      final configurations = settings(credentialProvider);
      expect(configurations.keys, {'Debug', 'Release', 'Profile'});
      for (final configuration in configurations.values) {
        expect(
          configuration,
          contains(
            'CODE_SIGN_ENTITLEMENTS = '
            'CredentialProvider/CredentialProvider.entitlements;',
          ),
        );
        expect(
          configuration,
          contains('INFOPLIST_FILE = CredentialProvider/Info.plist;'),
        );
        expect(
          configuration,
          contains('APPLICATION_EXTENSION_API_ONLY = YES;'),
        );
        expect(configuration, contains('SKIP_INSTALL = YES;'));
      }

      for (final swiftFile in [
        'CredentialIdentityStoreHelper.swift',
        'CredentialListViewController.swift',
        'CredentialProviderConfig.swift',
        'CredentialProviderViewController.swift',
        'CredentialSearch.swift',
        'CredentialVaultSession.swift',
        'VaultAutofillReader.swift',
      ]) {
        expect(project, contains('$swiftFile in Sources'));
      }
      expect(
        File('ios/CredentialProvider/Info.plist').readAsStringSync(),
        matches(
          r'<key>AppIdentifierPrefix</key>\s*<string>\$\(AppIdentifierPrefix\)</string>',
        ),
      );
    },
  );
}
