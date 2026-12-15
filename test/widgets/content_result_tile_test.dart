import 'package:flutter_test/flutter_test.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/content_search_service.dart';
import 'package:quark/widgets/content_result_tile.dart';

/// A content hit opens the editor its own extension calls for (#2259), a
/// presentation included (#1161), falling back to `/view` or null per grants
/// (#4119).
void main() {
  tearDown(AppSettings.instance.clearApps);

  ContentSearchResult hit(String path) =>
      ContentSearchResult(deviceSerial: 'usb1', relPath: path, snippet: '');

  test('each kind opens in its own editor when granted', () {
    expect(
      ContentResultTile.routeFor(hit('a/q1.qdoc')),
      '/docs/a/q1.qdoc?serial=usb1',
    );
    expect(
      ContentResultTile.routeFor(hit('a/b.qsheet')),
      '/sheets/a/b.qsheet?serial=usb1',
    );
    expect(
      ContentResultTile.routeFor(hit('a/deck.qslide')),
      '/slides/a/deck.qslide?serial=usb1',
    );
  });

  test('falls back to /view when only files is granted (#4119)', () {
    for (final (path, app) in [
      ('a/q1.qdoc', AppId.docs),
      ('a/b.qsheet', AppId.sheets),
      ('a/deck.qslide', AppId.slides),
    ]) {
      expect(
        ContentResultTile.routeFor(hit(path), grantedApps: {AppId.files}),
        '/view/$path?serial=usb1',
        reason: '$path without $app',
      );
    }
  });

  test('returns null when neither editor app nor files is granted (#4119)', () {
    expect(
      ContentResultTile.routeFor(hit('a/q1.qdoc'), grantedApps: {AppId.sheets}),
      isNull,
    );
    expect(
      ContentResultTile.routeFor(hit('a/b.qsheet'), grantedApps: {AppId.docs}),
      isNull,
    );
    expect(
      ContentResultTile.routeFor(
        hit('a/deck.qslide'),
        grantedApps: {AppId.docs},
      ),
      isNull,
    );
  });

  test(
    'uses AppSettings.effectiveApps when grantedApps is omitted (#4119)',
    () {
      AppSettings.instance.setApps([AppId.files]);
      expect(
        ContentResultTile.routeFor(hit('a/b.qsheet'), from: '/docs'),
        '/view/a/b.qsheet?serial=usb1&from=/docs',
      );

      AppSettings.instance.setApps([AppId.docs]);
      expect(ContentResultTile.routeFor(hit('a/b.qsheet')), isNull);
    },
  );
}
