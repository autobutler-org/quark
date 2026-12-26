import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/widgets/system/network_tab.dart';

import '../../support/secure_storage.dart';
import '../../support/tap_target_guidelines.dart' show setViewport;
import '../../support/unreachable_quark.dart';

/// Custom domain management on Settings › Network (#1558).
void main() {
  final settings = AppSettings.instance;

  setUpAll(mockSecureStorage);

  late HttpOverrides? priorOverrides;

  Future<void> reset() async {
    while (settings.hosts.isNotEmpty) {
      await settings.removeHost(settings.hosts.length - 1);
    }
    await settings.setSessionToken(null);
    settings.isAdmin.value = false;
  }

  setUp(() async {
    priorOverrides = HttpOverrides.current;
    HttpOverrides.global = UnreachableQuarkHttpOverrides();
    await reset();
  });

  tearDown(() async {
    HttpOverrides.global = priorOverrides;
    resetSharedHttpClient();
    sharedHttpClientFactory = buildLocalTrustHttpClient;
    await reset();
  });

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
  }

  testWidgets('admin saves, checks DNS, and clears custom domain', (
    tester,
  ) async {
    var domain = '';
    var verified = false;
    var dnsChecks = 0;

    Map<String, dynamic> customDomainBody() {
      if (domain.isEmpty) {
        return {
          'domain': '',
          'cnameTarget': 'quark-abcd1234.tailnet.ts.net',
          'configured': false,
          'verified': false,
          'status': 'unconfigured',
        };
      }
      return {
        'domain': domain,
        'cnameTarget': 'quark-abcd1234.tailnet.ts.net',
        'configured': true,
        'verified': verified,
        if (verified) 'resolvedTarget': 'quark-abcd1234.tailnet.ts.net',
        'status': verified ? 'verified' : 'not_propagated',
        if (!verified) 'error': 'DNS CNAME record not found yet',
        'record': {
          'type': 'CNAME',
          'name': domain,
          'target': 'quark-abcd1234.tailnet.ts.net',
        },
      };
    }

    sharedHttpClientFactory = () => MockClient((request) async {
      switch (request.url.path) {
        case '$apiBasePath/settings/remote-access':
          return http.Response(
            jsonEncode({
              'enabled': true,
              'connected': true,
              'dnsName': 'quark-abcd1234.tailnet.ts.net',
              if (domain.isNotEmpty) 'customDomain': domain,
            }),
            200,
          );
        case '$apiBasePath/settings/custom-domain':
          switch (request.method) {
            case 'GET':
              dnsChecks++;
              return http.Response(jsonEncode(customDomainBody()), 200);
            case 'PUT':
              final body = jsonDecode(request.body) as Map<String, dynamic>;
              domain = (body['domain'] as String).toLowerCase();
              return http.Response(jsonEncode(customDomainBody()), 200);
            case 'DELETE':
              domain = '';
              verified = false;
              return http.Response(jsonEncode(customDomainBody()), 200);
          }
      }
      return http.Response('', 404);
    });

    await settings.addHost(
      HostEntry(name: 'Quark', hostAddress: 'https://quark.local'),
    );
    await settings.setSessionToken('a-session');
    settings.isAdmin.value = true;

    setViewport(tester, const Size(1200, 2400));
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: NetworkTab())),
    );
    await settle(tester);

    expect(
      find.byKey(const ValueKey('custom_domain_badge_unconfigured')),
      findsOneWidget,
    );

    // Save a custom subdomain.
    await tester.enterText(
      find.byKey(const ValueKey('custom_domain_input')),
      'home.mydomain.com',
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('custom_domain_save')));
    await settle(tester);

    expect(
      find.byKey(const ValueKey('custom_domain_badge_notPropagated')),
      findsOneWidget,
    );
    expect(find.text('quark-abcd1234.tailnet.ts.net'), findsOneWidget);

    // DNS propagates and admin clicks Check DNS.
    verified = true;
    final checksBefore = dnsChecks;
    await tester.tap(find.byKey(const ValueKey('custom_domain_check_dns')));
    await settle(tester);

    expect(dnsChecks, checksBefore + 1);
    expect(
      find.byKey(const ValueKey('custom_domain_badge_verified')),
      findsOneWidget,
    );

    // Admin clears the custom domain.
    await tester.tap(find.byKey(const ValueKey('custom_domain_clear')));
    await settle(tester);

    expect(
      find.byKey(const ValueKey('custom_domain_badge_unconfigured')),
      findsOneWidget,
    );
  });

  testWidgets('non-admin does not see custom domain card', (tester) async {
    sharedHttpClientFactory = () => MockClient((request) async {
      if (request.url.path == '$apiBasePath/settings/remote-access') {
        return http.Response(
          jsonEncode({'enabled': true, 'connected': true}),
          200,
        );
      }
      return http.Response('', 404);
    });

    await settings.addHost(
      HostEntry(name: 'Quark', hostAddress: 'https://quark.local'),
    );
    await settings.setSessionToken('a-session');
    settings.isAdmin.value = false;

    setViewport(tester, const Size(1200, 2400));
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: NetworkTab())),
    );
    await settle(tester);

    expect(find.byKey(const ValueKey('custom_domain_input')), findsNothing);
  });
}
