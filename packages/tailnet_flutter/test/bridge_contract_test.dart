import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tailnet_flutter/services/embedded_tunnel.dart';
import 'package:tailnet_flutter/services/tunnel_exception.dart';
import 'package:tailnet_flutter/services/tunnel_token_client.dart';

Set<String> _matches(String path, String pattern) => RegExp(
  pattern,
  multiLine: true,
).allMatches(File(path).readAsStringSync()).map((m) => m[1]!).toSet();

/// The names the Go bridge and the Dart bindings share. Nothing
/// at compile time ties them together: a mismatch only shows up as a failed
/// symbol lookup or a 403 on a device (#3637).
void main() {
  test('Dart binds every symbol the Go bridge exports', () {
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
  });

  test('every start takes the same arguments in Dart and Go', () {
    // C has no arity check at link time: a missing argument reads garbage.
    List<String> names(String path, String pattern) => [
      for (final match in RegExp(
        pattern,
      ).allMatches(File(path).readAsStringSync()))
        RegExp(r'\w+(?=\s*(?:,|$))')
            .allMatches(match[1]!.replaceAll(' *C.char', ''))
            .map((m) => m[0]!.replaceAll('_', '').toLowerCase())
            .join(' '),
    ];
    final expected = 'stateDir controlUrl authKey hostname upstream certSha256'
        .toLowerCase();
    expect(
      names(
        'lib/services/embedded_tunnel_io.dart',
        r'external int _start(?:Background)?\(([^)]*)\)',
      ),
      [expected, expected],
    );
    expect(
      names(
        'cmd/tsnetbridge/export.go',
        r'func tailnet_start(?:_background)?\(([^)]*)\)',
      ),
      [expected, expected],
    );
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

  test('Dart has a code for every start failure the bridge reports', () {
    final codes = _matches(
      'cmd/tsnetbridge/bridge.go',
      r'^\tcode\w+\s+= "(\w+)"$',
    );
    expect(codes, isNotEmpty);
    expect(TunnelErrorCode.values.map((c) => c.wireName), containsAll(codes));
  });

  test('the bridge and the backend use the same voice port', () {
    expect(
      _matches('cmd/tsnetbridge/voice.go', r'^const voicePort = (\d+)$'),
      _matches(
        '../../pkg/util/serverutil/serverutil.go',
        r'^const DefaultVoicePort = (\d+)$',
      ),
    );
  });

  test('NOTICE covers every Go module the library can link', () {
    final notice = File('NOTICE').readAsStringSync();
    final modules = _matches('go.mod', r'^(?:require |\t)(\S+) v\S+');
    expect(modules, contains('tailscale.com'));
    // `make generate/notice` writes it again after a new dependency.
    expect([
      for (final module in modules)
        if (!notice.contains('- $module\n')) module,
    ], isEmpty);
  });
}
