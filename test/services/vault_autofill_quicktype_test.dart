import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/vault_item.dart';
import 'package:quark/services/vault_autofill_cache.dart';
import 'package:quark/services/vault_autofill_quicktype.dart';
import 'package:quark/services/vault_autofill_quicktype_io.dart';
import 'package:quark/utils/error_text.dart';

const _accountKey =
    'acct_0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';

class _StubQuickTypeStore implements VaultAutofillQuickTypeStore {
  _StubQuickTypeStore({required this.isSupported, this.failRemove = false});

  @override
  final bool isSupported;
  final bool failRemove;
  int removeCalls = 0;

  @override
  Future<bool> isProviderEnabled() async => true;

  @override
  Future<bool> replaceIdentities(
    List<VaultAutofillQuickTypeIdentity> identities,
  ) async => true;

  @override
  Future<void> removeAllIdentities() async {
    removeCalls++;
    if (failRemove) throw Exception('store failed');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('VaultAutofillQuickTypeIdentity', () {
    test('formats recordIdentifier as <accountKey>:<itemId>', () {
      expect(
        VaultAutofillQuickTypeIdentity.formatRecordIdentifier(
          accountKey: _accountKey,
          itemId: 42,
        ),
        '$_accountKey:42',
      );
      expect(
        VaultAutofillQuickTypeIdentity.formatRecordIdentifier(
          accountKey: 'not-an-account-key',
          itemId: 42,
        ),
        isNull,
      );
      expect(
        VaultAutofillQuickTypeIdentity.formatRecordIdentifier(
          accountKey: _accountKey,
          itemId: 0,
        ),
        isNull,
      );
      expect(
        VaultAutofillQuickTypeIdentity.formatRecordIdentifier(
          accountKey: _accountKey,
          itemId: -3,
        ),
        isNull,
      );
    });

    test('extracts only password-free metadata and excludes folders, '
        'incomplete entries, and matchMode.never', () {
      final items = [
        const VaultItem(
          id: 20,
          data: VaultItemData(
            kind: VaultItemKind.entry,
            name: 'Bank',
            url:
                'https://user:url-secret@Login.Example.COM:8443/sign-in?q=1#top',
            username: 'grace@example.com',
            password: 'super-secret-bank-password',
            notes: 'secret pin 1234',
            totpSecret: 'JBSWY3DPEHPK3PXP',
            customFields: [
              VaultCustomField(label: 'PIN', value: '9999', hidden: true),
            ],
          ),
        ),
        const VaultItem(id: 5, data: VaultItemData.folder('Finance')),
        const VaultItem(
          id: 10,
          data: VaultItemData(
            kind: VaultItemKind.entry,
            name: 'GitHub',
            url: 'github.com/login',
            username: 'grace',
            password: 'gh-password',
          ),
        ),
        const VaultItem(
          id: 11,
          data: VaultItemData(
            kind: VaultItemKind.entry,
            name: 'Never Suggest',
            url: 'https://private.example',
            username: 'grace',
            password: 'pw',
            matchMode: VaultMatchMode.never,
          ),
        ),
        const VaultItem(
          id: 12,
          data: VaultItemData(
            kind: VaultItemKind.entry,
            name: 'No Username',
            url: 'https://nouser.example',
            username: '   ',
            password: 'pw',
          ),
        ),
        const VaultItem(
          id: 13,
          data: VaultItemData(
            kind: VaultItemKind.entry,
            name: 'No URL',
            url: '',
            username: 'grace',
            password: 'pw',
          ),
        ),
        const VaultItem(
          id: 0,
          data: VaultItemData(
            kind: VaultItemKind.entry,
            name: 'Unsaved',
            url: 'https://unsaved.example',
            username: 'grace',
            password: 'pw',
          ),
        ),
      ];

      final identities = VaultAutofillQuickTypeIdentity.fromVaultEntries(
        accountKey: _accountKey,
        items: items,
      );

      expect(identities, const [
        VaultAutofillQuickTypeIdentity(
          domain: 'github.com',
          username: 'grace',
          recordIdentifier: '$_accountKey:10',
        ),
        VaultAutofillQuickTypeIdentity(
          domain: 'login.example.com',
          username: 'grace@example.com',
          recordIdentifier: '$_accountKey:20',
        ),
      ]);

      for (final identity in identities) {
        final wire = identity.toChannelMap();
        expect(wire.keys.toSet(), {'domain', 'username', 'recordIdentifier'});
        final encoded = wire.toString();
        expect(encoded, isNot(contains('super-secret-bank-password')));
        expect(encoded, isNot(contains('gh-password')));
        expect(encoded, isNot(contains('secret pin')));
        expect(encoded, isNot(contains('url-secret')));
        expect(encoded, isNot(contains('JBSWY3DPEHPK3PXP')));
        expect(encoded, isNot(contains('9999')));
        expect(encoded, isNot(contains('/sign-in')));
        expect(identity.toString(), isNot(contains(identity.domain)));
        expect(identity.toString(), isNot(contains(identity.username)));
      }
    });

    test('returns empty list for invalid accountKey', () {
      final identities = VaultAutofillQuickTypeIdentity.fromVaultEntries(
        accountKey: '../bad',
        items: const [
          VaultItem(
            id: 1,
            data: VaultItemData(
              kind: VaultItemKind.entry,
              name: 'Example',
              url: 'https://example.com',
              username: 'grace',
              password: 'pw',
            ),
          ),
        ],
      );
      expect(identities, isEmpty);
    });
  });

  group('MethodChannelVaultAutofillQuickTypeStore', () {
    const channel = MethodChannel('test/vault_autofill_quicktype');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

    tearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
    });

    test('never invokes the channel off iOS', () async {
      var calls = 0;
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls++;
        return true;
      });

      final store = MethodChannelVaultAutofillQuickTypeStore(
        channel: channel,
        isSupportedPlatform: () => false,
      );

      expect(store.isSupported, isFalse);
      expect(await store.isProviderEnabled(), isFalse);
      expect(
        await store.replaceIdentities(const [
          VaultAutofillQuickTypeIdentity(
            domain: 'example.com',
            username: 'grace',
            recordIdentifier: '$_accountKey:1',
          ),
        ]),
        isFalse,
      );
      await store.removeAllIdentities();
      expect(calls, 0);
    });

    test('forwards isProviderEnabled, replaceIdentities, and '
        'removeAllIdentities on iOS', () async {
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return switch (call.method) {
          'isProviderEnabled' => true,
          'replaceIdentities' => true,
          'removeAllIdentities' => null,
          _ => null,
        };
      });

      final store = MethodChannelVaultAutofillQuickTypeStore(
        channel: channel,
        isSupportedPlatform: () => true,
      );

      expect(store.isSupported, isTrue);
      expect(await store.isProviderEnabled(), isTrue);
      expect(
        await store.replaceIdentities(const [
          VaultAutofillQuickTypeIdentity(
            domain: 'example.com',
            username: 'grace',
            recordIdentifier: '$_accountKey:7',
          ),
        ]),
        isTrue,
      );
      await store.removeAllIdentities();

      expect(
        [for (final c in calls) c.method],
        ['isProviderEnabled', 'replaceIdentities', 'removeAllIdentities'],
      );
      expect(calls[1].arguments, {
        'identities': [
          {
            'domain': 'example.com',
            'username': 'grace',
            'recordIdentifier': '$_accountKey:7',
          },
        ],
      });
    });

    test(
      'handles MissingPluginException gracefully and surfaces PlatformException',
      () async {
        final store = MethodChannelVaultAutofillQuickTypeStore(
          channel: channel,
          isSupportedPlatform: () => true,
        );

        // No handler -> MissingPluginException.
        expect(await store.isProviderEnabled(), isFalse);
        expect(await store.replaceIdentities(const []), isFalse);
        await store.removeAllIdentities();

        messenger.setMockMethodCallHandler(channel, (call) async {
          throw PlatformException(code: 'store_failed');
        });

        expect(await store.isProviderEnabled(), isFalse);
        expect(
          () => store.replaceIdentities(const []),
          throwsA(isA<PlatformException>()),
        );
        expect(
          () => store.removeAllIdentities(),
          throwsA(isA<PlatformException>()),
        );
      },
    );
  });

  group('forgetVaultAutofillQuickType', () {
    test('does nothing when unsupported', () async {
      final store = _StubQuickTypeStore(isSupported: false);
      var clearedPref = false;

      await forgetVaultAutofillQuickType(
        store: store,
        clearOptIn: () async => clearedPref = true,
      );

      expect(store.removeCalls, 0);
      expect(clearedPref, isFalse);
    });

    test('clears identities and preference even if removal fails', () async {
      final store = _StubQuickTypeStore(isSupported: true, failRemove: true);
      var clearedPref = false;

      await forgetVaultAutofillQuickType(
        store: store,
        clearOptIn: () async => clearedPref = true,
      );

      expect(store.removeCalls, 1);
      expect(clearedPref, isTrue);
    });
  });

  group('Errors.vaultAutofillQuickType', () {
    test('uses plain language without exposing raw exceptions', () {
      final raw = PlatformException(code: 'store_failed', message: 'errno 42');
      final onError = Errors.vaultAutofillQuickType(raw, enabling: true);
      final offError = Errors.vaultAutofillQuickType(raw, enabling: false);

      expect(onError, Errors.vaultAutofillQuickTypeUpdateFailed);
      expect(offError, Errors.vaultAutofillQuickTypeClearFailed);
      expect(onError, isNot(contains('errno')));
      expect(offError, isNot(contains('store_failed')));
    });
  });

  group('iOS QuickType Swift channel and entitlement contracts', () {
    final swiftChannel = File(
      'ios/Runner/VaultAutofillQuickTypeChannel.swift',
    ).readAsStringSync();
    final appDelegate = File('ios/Runner/AppDelegate.swift').readAsStringSync();
    final runnerEntitlements = File(
      'ios/Runner/Runner.entitlements',
    ).readAsStringSync();
    final extensionHelper = File(
      'ios/CredentialProvider/CredentialIdentityStoreHelper.swift',
    ).readAsStringSync();

    test('Swift channel matches Dart channel name, methods, and privacy rules', () {
      expect(
        swiftChannel,
        contains(MethodChannelVaultAutofillQuickTypeStore.defaultChannel.name),
      );
      expect(swiftChannel, contains('ASCredentialIdentityStore'));
      expect(swiftChannel, contains('store.getState'));
      expect(swiftChannel, contains('guard state.isEnabled'));
      expect(swiftChannel, contains('replaceCredentialIdentities'));
      expect(swiftChannel, contains('removeAllCredentialIdentities'));
      expect(swiftChannel, contains('"domain"'));
      expect(swiftChannel, contains('"username"'));
      expect(swiftChannel, contains('"recordIdentifier"'));
      expect(swiftChannel, contains('allowedIdentityKeys'));
      expect(swiftChannel, contains('accountPart.hasPrefix("acct_")'));
      expect(swiftChannel, contains('accountPart.count == 69'));

      // Never logs user domains, usernames, or secrets, and never duplicates crypto.
      expect(swiftChannel, isNot(contains('print(')));
      expect(swiftChannel, isNot(contains('NSLog(')));
      expect(swiftChannel, isNot(contains('os_log(')));
      expect(swiftChannel, isNot(contains('CryptoKit')));
      expect(swiftChannel, isNot(contains('"password"')));

      // AppDelegate binds dynamically so build-ios stays green before Xcode wiring.
      expect(appDelegate, contains('QuarkVaultAutofillQuickTypeChannel'));
      expect(appDelegate, contains('attachWithMessenger:'));
      expect(
        swiftChannel,
        contains('@objc(QuarkVaultAutofillQuickTypeChannel)'),
      );
      expect(swiftChannel, contains('@objc(attachWithMessenger:)'));

      // Runner entitlements include AutoFill Credential Provider for ASCredentialIdentityStore.
      expect(
        runnerEntitlements,
        contains(
          'com.apple.developer.authentication-services.autofill-credential-provider',
        ),
      );

      // Extension recordIdentifier parser agrees with Dart's `<accountKey>:<itemId>`.
      expect(extensionHelper, contains(r'\(accountKey):\(itemId)'));
      expect(VaultAutofillCache.isValidAccountKey(_accountKey), isTrue);
    });
  });
}
