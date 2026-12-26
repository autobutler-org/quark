import 'package:flutter_test/flutter_test.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/utils/thumbnail_cache_key.dart';

/// #1777: the disk cache was keyed by the thumbnail's URL, which carries the
/// session token, so signing in again threw every cached thumbnail away.
void main() {
  Uri url({
    String base = 'https://quark.local',
    String path = 'photos/beach.jpg',
    String? serial,
    String? size,
    String? version,
    String? token = 'token-a',
  }) => Uri.parse('$base$apiBasePath/thumbnails/$path').replace(
    queryParameters: {
      'serial': ?serial,
      'size': ?size,
      'v': ?version,
      'token': ?token,
    },
  );

  String key(Uri url, {String host = 'quark.local', String account = 'ada'}) =>
      thumbnailCacheKey(url, host: host, account: account);

  test('a rotated token keeps the key', () {
    expect(key(url(token: 'token-b')), key(url()));
    expect(key(url(token: null)), key(url()));
  });

  test('the token is nowhere in the key', () {
    expect(key(url(token: 'secret-token')), isNot(contains('secret-token')));
  });

  test('the address the Quark is reached on does not change the key', () {
    // The same Quark answers at home and over remote access (#1880).
    expect(key(url(base: 'https://abc.relay.example')), key(url()));
  });

  test('path, serial and size each change the key', () {
    final keys = {
      key(url()),
      key(url(path: 'photos/dunes.jpg')),
      key(url(serial: 'usb-1')),
      key(url(size: 'sm')),
      key(url(serial: 'usb-1', size: 'sm')),
    };
    expect(keys, hasLength(5));
  });

  test('a new version is a new entry (#4217)', () {
    // A versioned thumbnail is stored as immutable, so a rotated photo's new
    // version must not find the old bytes under the same key.
    final keys = {
      key(url()),
      key(url(version: '1700000000.0')),
      key(url(version: '1700000000.1')),
    };
    expect(keys, hasLength(3));
    expect(
      key(url(version: '1700000000.1', token: 'token-b')),
      key(url(version: '1700000000.1')),
    );
  });

  test('another Quark or another account gets its own key', () {
    final keys = {
      key(url()),
      key(url(), host: 'other.local'),
      key(url(), account: 'grace'),
    };
    expect(keys, hasLength(3));
  });

  test('a host, account or path cannot be shifted into its neighbor', () {
    expect(
      thumbnailCacheKey(url(), host: 'a', account: 'b|c'),
      isNot(thumbnailCacheKey(url(), host: 'a|b', account: 'c')),
    );
  });
}
