import 'package:flutter_test/flutter_test.dart';
import 'package:quark/services/app_settings.dart';

void main() {
  const signal = '/api/v1/chat/rooms/signal/';
  final page = Uri.parse('https://quark.local/chat/7?from=files');

  // #5975: LiveKit's client turned the bare path into https://api/v1/...
  for (final base in ['', '/']) {
    test('a page the Quark serves, with base "$base", gives its own '
        'address', () {
      expect(
        '${absoluteApiUri(signal, base: Uri.parse(base), page: page)}',
        'https://quark.local$signal',
      );
    });
  }

  test('a base with a host is used as it is', () {
    expect(
      '${absoluteApiUri('/s/token', base: Uri.parse('http://10.0.0.2:8080'), page: page)}',
      'http://10.0.0.2:8080/s/token',
    );
  });
}
