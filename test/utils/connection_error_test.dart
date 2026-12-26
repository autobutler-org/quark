import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/utils/connection_error.dart';

/// #1637: the disconnected state hinges entirely on this predicate. Calling a
/// server error "you're not connected" sends people to check their wifi over a
/// bug on the Quark; calling an unreachable Quark a server error is the raw
/// socket dump this replaced. Both directions are pinned here.
void main() {
  test('classifies unreachable and non-unreachable errors', () {
    final cases = <(String, Object, bool)>[
      (
        'refused connection (IOClient)',
        http.ClientException(
          'Connection refused',
          Uri.parse('https://quark.local$apiBasePath/health'),
        ),
        true,
      ),
      (
        'browser opaque network error',
        http.ClientException(
          'XMLHttpRequest error.',
          Uri.parse('https://quark.local$apiBasePath/health'),
        ),
        true,
      ),
      ('timeout', TimeoutException('no response'), true),
      ('server HTTP status', Exception('Failed to fetch health (500)'), false),
      ('expired session', const UnauthorizedException(), false),
      (
        'invalid response format',
        const FormatException('Invalid health format'),
        false,
      ),
      ('app bug', StateError('bad state'), false),
    ];

    for (final (label, error, expected) in cases) {
      expect(isQuarkUnreachableError(error), expected, reason: label);
    }
  });
}
