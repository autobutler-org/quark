import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/custom_domain_controller.dart';
import 'package:quark/services/remote_access_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

void main() {
  CustomDomainStatus status({
    String domain = '',
    String? cnameTarget = 'quark-abcd1234.tailnet.ts.net',
    bool configured = false,
    bool verified = false,
    String? resolvedTarget,
    CustomDomainVerificationStatus state =
        CustomDomainVerificationStatus.unconfigured,
    String? error,
  }) => CustomDomainStatus(
    domain: domain,
    cnameTarget: cnameTarget,
    configured: configured,
    verified: verified,
    resolvedTarget: resolvedTarget,
    status: state,
    error: error,
  );

  test('loads, saves, re-checks DNS, and clears custom domain', () async {
    var current = status();
    final controller = CustomDomainController(
      getCustomDomain: () async => current,
      setCustomDomain: (domain) async {
        current = status(
          domain: domain,
          configured: true,
          state: CustomDomainVerificationStatus.notPropagated,
          error: 'DNS CNAME record not found yet',
        );
        return current;
      },
      clearCustomDomain: () async {
        current = status();
        return current;
      },
    );
    addTearDown(controller.dispose);

    await controller.load();
    expect(controller.isSupported, isTrue);
    expect(
      controller.verificationStatus,
      CustomDomainVerificationStatus.unconfigured,
    );
    expect(controller.status?.cnameTarget, 'quark-abcd1234.tailnet.ts.net');

    final saveErr = await controller.save('home.mydomain.com');
    expect(saveErr, isNull);
    expect(controller.status?.domain, 'home.mydomain.com');
    expect(
      controller.verificationStatus,
      CustomDomainVerificationStatus.notPropagated,
    );

    // DNS propagates and Check DNS observes it live.
    current = status(
      domain: 'home.mydomain.com',
      configured: true,
      verified: true,
      resolvedTarget: 'quark-abcd1234.tailnet.ts.net',
      state: CustomDomainVerificationStatus.verified,
    );
    await controller.checkDns();
    expect(
      controller.verificationStatus,
      CustomDomainVerificationStatus.verified,
    );
    expect(controller.status?.verified, isTrue);

    final clearErr = await controller.clearDomain();
    expect(clearErr, isNull);
    expect(controller.status?.configured, isFalse);
    expect(
      controller.verificationStatus,
      CustomDomainVerificationStatus.unconfigured,
    );
  });

  test('marks unsupported when server answers 404', () async {
    final controller = CustomDomainController(
      getCustomDomain: () async =>
          throw const ApiException(404, 'Not found on older Quark'),
    );
    addTearDown(controller.dispose);

    await controller.load();
    expect(controller.isSupported, isFalse);
    expect(controller.error, isNull);
  });

  test('formats validation and network errors through Errors', () async {
    final controller = CustomDomainController(
      setCustomDomain: (_) async =>
          throw const ApiException(400, 'invalid domain'),
    );
    addTearDown(controller.dispose);

    final err = await controller.save('mydomain.com');
    expect(err, Errors.customDomainInvalid);
    expect(controller.error, Errors.customDomainInvalid);
  });
}
