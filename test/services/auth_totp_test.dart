import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/auth_service.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/services/chat_crypto.dart';
import 'package:quark/utils/error_text.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/auth_salt.dart';
import '../support/secure_storage.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final stored = <String, String>{};

  setUpAll(() async {
    await ChatCrypto.load();
    mockSecureStorage(stored);
    chatKeysOnSignIn =
        ({
          required password,
          phraseWrapKey,
          required sessionToken,
          authSalt,
        }) async => null;
  });

  setUp(() async {
    stored.clear();
    SharedPreferences.setMockInitialValues({
      'hosts': jsonEncode([
        {'name': 'Home', 'hostAddress': 'http://home.local'},
      ]),
      'activeHostIndex': 0,
    });
    await AppSettings.instance.load();
    await AppSettings.instance.setSessionToken('session-token');
    await AppSettings.instance.setUsername('alice');
  });

  tearDown(() {
    authHttpClientFactory = () => sharedHttpClient;
  });

  test('getTotpStatus parses enabled and disabled responses', () async {
    authHttpClientFactory = () => MockClient((request) async {
      expect(request.url.path, '$apiBasePath/auth/totp');
      expect(request.headers['Authorization'], 'Bearer session-token');
      return http.Response(
        jsonEncode({'enabled': true, 'enabledAt': '2026-12-17T10:00:00Z'}),
        200,
      );
    });

    final status = await AuthService.getTotpStatus();
    expect(status.enabled, isTrue);
    expect(status.enabledAt, DateTime.utc(2026, 12, 17, 10));
  });

  test('setupTotp sends auth key and parses one-time setup payload', () async {
    Map<String, dynamic>? sentBody;
    authHttpClientFactory = () => AuthSaltClient(
      MockClient((request) async {
        expect(request.url.path, '$apiBasePath/auth/totp/setup');
        sentBody = jsonDecode(request.body) as Map<String, dynamic>;
        return http.Response(
          jsonEncode({
            'secret': 'JBSWY3DPEHPK3PXP',
            'otpauthUri':
                'otpauth://totp/Quark:alice?secret=JBSWY3DPEHPK3PXP&issuer=Quark&algorithm=SHA1&digits=6&period=30',
            'issuer': 'Quark',
            'accountName': 'alice',
          }),
          200,
        );
      }),
    );

    final setup = await AuthService.setupTotp(password: 'hunter2hunter2');
    expect(setup.secret, 'JBSWY3DPEHPK3PXP');
    expect(setup.issuer, 'Quark');
    expect(setup.accountName, 'alice');
    expect(sentBody?['password'], isNot('hunter2hunter2'));
    expect((sentBody?['password'] as String).length, 44);
  });

  test(
    'setupTotp maps 403 incorrect password and 409 already enabled',
    () async {
      authHttpClientFactory = () => AuthSaltClient(
        MockClient(
          (_) async =>
              http.Response(jsonEncode({'error': 'incorrect password'}), 403),
        ),
      );
      await expectLater(
        AuthService.setupTotp(password: 'wrong-password'),
        throwsA(
          isA<MessageException>().having(
            (e) => e.message,
            'message',
            Errors.wrongCurrentPassword,
          ),
        ),
      );

      authHttpClientFactory = () => AuthSaltClient(
        MockClient(
          (_) async => http.Response(
            jsonEncode({
              'error': 'two-factor authentication is already enabled',
            }),
            409,
          ),
        ),
      );
      await expectLater(
        AuthService.setupTotp(password: 'hunter2hunter2'),
        throwsA(
          isA<MessageException>().having(
            (e) => e.message,
            'message',
            Errors.totpAlreadyEnabled,
          ),
        ),
      );
    },
  );

  test('verifyTotp sends code and maps 400 to invalidTotpCode', () async {
    authHttpClientFactory = () => MockClient((request) async {
      expect(request.url.path, '$apiBasePath/auth/totp/verify');
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      if (body['code'] == '000000') {
        return http.Response(
          jsonEncode({'error': 'invalid authenticator code'}),
          400,
        );
      }
      return http.Response(
        jsonEncode({'enabled': true, 'enabledAt': '2026-12-17T10:05:00Z'}),
        200,
      );
    });

    await expectLater(
      AuthService.verifyTotp(code: '000000'),
      throwsA(
        isA<MessageException>().having(
          (e) => e.message,
          'message',
          Errors.invalidTotpCode,
        ),
      ),
    );

    final status = await AuthService.verifyTotp(code: '123456');
    expect(status.enabled, isTrue);
  });

  test('disableTotp sends auth key + code and maps 403 errors', () async {
    authHttpClientFactory = () => AuthSaltClient(
      MockClient((request) async {
        expect(request.url.path, '$apiBasePath/auth/totp/disable');
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        if (body['code'] == '999999') {
          return http.Response(
            jsonEncode({'error': 'invalid authenticator code'}),
            403,
          );
        }
        return http.Response(jsonEncode({'enabled': false}), 200);
      }),
    );

    await expectLater(
      AuthService.disableTotp(password: 'hunter2hunter2', code: '999999'),
      throwsA(
        isA<MessageException>().having(
          (e) => e.message,
          'message',
          Errors.invalidTotpCode,
        ),
      ),
    );

    final status = await AuthService.disableTotp(
      password: 'hunter2hunter2',
      code: '123456',
    );
    expect(status.enabled, isFalse);
  });

  test(
    'login throws TotpRequiredException and completes with totpCode',
    () async {
      await AppSettings.instance.setSessionToken(null);
      String? receivedTotpCode;

      authHttpClientFactory = () => AuthSaltClient(
        MockClient((request) async {
          expect(request.url.path, '$apiBasePath/auth/login');
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          receivedTotpCode = body['totpCode'] as String?;
          if (receivedTotpCode == null) {
            return http.Response(
              jsonEncode({
                'error': 'authenticator code required',
                'code': 'totp_required',
                'totpRequired': true,
              }),
              401,
            );
          }
          if (receivedTotpCode == '000000') {
            return http.Response(
              jsonEncode({
                'error': 'invalid authenticator code',
                'code': 'invalid_totp_code',
              }),
              401,
            );
          }
          return http.Response(
            jsonEncode({
              'token': 'totp-session-token',
              'legacyRecovery': false,
            }),
            200,
          );
        }),
      );

      await expectLater(
        AuthService.login(username: 'alice', password: 'hunter2hunter2'),
        throwsA(isA<TotpRequiredException>()),
      );
      expect(AppSettings.instance.sessionToken, isNull);

      await expectLater(
        AuthService.login(
          username: 'alice',
          password: 'hunter2hunter2',
          totpCode: '000000',
        ),
        throwsA(
          isA<MessageException>().having(
            (e) => e.message,
            'message',
            Errors.invalidTotpCode,
          ),
        ),
      );
      expect(AppSettings.instance.sessionToken, isNull);

      final result = await AuthService.login(
        username: 'alice',
        password: 'hunter2hunter2',
        totpCode: '123456',
      );
      expect(receivedTotpCode, '123456');
      expect(result.sessionToken, 'totp-session-token');
      expect(AppSettings.instance.sessionToken, 'totp-session-token');
    },
  );
}
