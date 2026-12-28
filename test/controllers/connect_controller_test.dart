import 'package:flutter_test/flutter_test.dart';
import 'package:quark/services/auth_service.dart';
import 'package:quark/controllers/connect_controller.dart';
import 'package:quark/models/connect_link.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

const _fp = '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';

Uri _uri({String? code = 'c0de'}) => ConnectLink(
  hosts: const ['quark.local', '192.168.1.20'],
  certificateSha256: _fp,
  code: code,
).toUri();

/// Records what the controller did, in order.
class _Fakes {
  final calls = <String>[];
  Set<String> reachable = {'https://192.168.1.20'};
  Object? redeemError;

  ConnectController controller(Uri uri, {bool isWeb = false}) =>
      ConnectController(
        uri: uri,
        isWeb: isWeb,
        isReachable: (address) async {
          calls.add('probe $address');
          return reachable.contains(address);
        },
        useQuark: (link, address) async => calls.add(
          'use ${link.displayName} $address ${link.certificateSha256}',
        ),
        redeem: (code) async {
          calls.add('redeem $code');
          if (redeemError != null) throw redeemError!;
        },
      );
}

String? _message(ConnectController c) =>
    (c.error as MessageException?)?.message;

void main() {
  setUp(() => hostAgeProbe = (_) async => false);
  tearDown(() => hostAgeProbe = AuthService.isTooOld);

  test(
    'saves the first host that answers, pinned, then redeems the code',
    () async {
      final fakes = _Fakes();
      final controller = fakes.controller(_uri());
      addTearDown(controller.dispose);

      expect(controller.quarkName, 'quark');
      await controller.connect();

      expect(fakes.calls, [
        'probe https://quark.local',
        'probe https://192.168.1.20',
        'use quark https://192.168.1.20 $_fp',
        'redeem c0de',
      ]);
      expect(controller.done, isTrue);
      expect(controller.error, isNull);
    },
  );

  test('runs once', () async {
    final fakes = _Fakes();
    final controller = fakes.controller(_uri());
    addTearDown(controller.dispose);

    await Future.wait([controller.connect(), controller.connect()]);
    expect(fakes.calls.where((c) => c.startsWith('redeem')), hasLength(1));
  });

  test(
    'a code that no longer works leaves the Quark saved for sign-in',
    () async {
      final fakes = _Fakes()
        ..redeemError = const MessageException(Errors.connectCodeExpired);
      final controller = fakes.controller(_uri());
      addTearDown(controller.dispose);

      await controller.connect();
      expect(controller.done, isFalse);
      expect(controller.step, ConnectQuarkStep.signIn);
      expect(_message(controller), Errors.connectCodeExpired);
      expect(fakes.calls.last, 'redeem c0de');
    },
  );

  test('a link without a code saves the Quark and asks to sign in', () async {
    final fakes = _Fakes();
    final controller = fakes.controller(_uri(code: null));
    addTearDown(controller.dispose);

    await controller.connect();
    expect(controller.step, ConnectQuarkStep.signIn);
    expect(controller.error, isNull);
    expect(fakes.calls.any((c) => c.startsWith('redeem')), isFalse);
  });

  test('saves nothing when no host answers', () async {
    final fakes = _Fakes()..reachable = {};
    final controller = fakes.controller(_uri());
    addTearDown(controller.dispose);

    await controller.connect();
    expect(controller.step, ConnectQuarkStep.failed);
    expect(_message(controller), Errors.connectUnreachable);
    expect(fakes.calls.every((c) => c.startsWith('probe')), isTrue);
  });

  test('says when the Quark is too old for the app', () async {
    hostAgeProbe = (address) async => address == 'https://192.168.1.20';
    final fakes = _Fakes()..reachable = {};
    final controller = fakes.controller(_uri());
    addTearDown(controller.dispose);

    await controller.connect();
    expect(controller.step, ConnectQuarkStep.failed);
    expect(_message(controller), Errors.quarkTooOldForApp);
  });

  test('refuses a link it cannot read, and a browser', () async {
    final fakes = _Fakes();
    final bad = fakes.controller(Uri.parse('/connect?v=9&h=quark.local'));
    final web = fakes.controller(_uri(), isWeb: true);
    addTearDown(bad.dispose);
    addTearDown(web.dispose);

    await bad.connect();
    await web.connect();
    expect(bad.step, ConnectQuarkStep.failed);
    expect(_message(bad), Errors.connectLinkInvalid);
    expect(web.step, ConnectQuarkStep.failed);
    expect(_message(web), Errors.connectNeedsApp);
    expect(fakes.calls, isEmpty);
  });
}
