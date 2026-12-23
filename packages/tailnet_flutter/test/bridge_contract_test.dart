import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tailnet_flutter/services/embedded_tunnel.dart';
import 'package:tailnet_flutter/services/tunnel_token_client.dart';

Set<String> _matches(String path, String pattern) => RegExp(
  pattern,
  multiLine: true,
).allMatches(File(path).readAsStringSync()).map((m) => m[1]!).toSet();

/// The names the Go bridge, the C stub, and the Dart bindings share. Nothing
/// at compile time ties them together: a mismatch only shows up as a failed
/// symbol lookup or a 403 on a device (#3637).
void main() {
  test('Dart binds every symbol the Go bridge and the stub export', () {
    final exported = _matches('cmd/tsnetbridge/export.go', r'^//export (\w+)$');
    expect(exported, isNotEmpty);
    expect(exported, everyElement(startsWith('tailnet_')));
    expect(
      _matches(
        'lib/services/embedded_tunnel_io.dart',
        r"^\s*symbol: '(\w+)',$",
      ),
      exported,
    );
    expect(_matches('hook/stub.c', r'^(?:int|void|char) \*?(\w+)\('), exported);
  });

  test('Dart and Go name the same proxy headers', () {
    const proxy = 'cmd/tsnetbridge/proxy.go';
    expect(_matches(proxy, r'^const TokenHeader = "([^"]+)"$'), {
      tunnelTokenHeader,
    });
    expect(
      _matches(
        proxy,
        r'^const UnavailableHeader = "([^"]+)"$',
      ).map((name) => name.toLowerCase()),
      [tunnelUnavailableHeader],
    );
  });
}
