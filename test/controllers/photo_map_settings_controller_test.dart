import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/photo_map_settings_controller.dart';
import 'package:quark/models/photo_map.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart' show PhotoMapTileSource;

/// A Quark holding one account's photo map choices and the admin defaults,
/// resolving them as `GET /settings/photo-map` does.
class _FakeQuark {
  _FakeQuark({Map<String, dynamic>? mine, PhotoMapDefaults? defaults})
    : mine = mine ?? {},
      defaults = defaults ?? const PhotoMapDefaults();

  Map<String, dynamic> mine;
  PhotoMapDefaults defaults;
  Object? failSave;
  final applied = <PhotoMap>[];

  PhotoMap resolve() {
    final choice = PhotoMapChoice.fromSettings(mine);
    final url = choice.customTileUrl ?? '';
    var tiles = PhotoMapTileSource.quark;
    if (choice.tiles == PhotoMapTileSource.openStreetMap &&
        defaults.openStreetMapAllowed) {
      tiles = PhotoMapTileSource.openStreetMap;
    }
    if (choice.tiles == PhotoMapTileSource.custom && url.isNotEmpty) {
      tiles = PhotoMapTileSource.custom;
    }
    return PhotoMap(
      enabled: choice.enabled ?? defaults.enabled,
      tiles: tiles,
      customTileUrl: url,
      defaults: defaults,
    );
  }

  PhotoMapSettingsController controller() => PhotoMapSettingsController(
    fetchPhotoMap: () async => resolve(),
    fetchMySettings: () async => {...mine},
    saveChoice: ({enabled, tiles, customTileUrl}) async {
      if (failSave case final error?) throw error;
      mine = {
        ...mine,
        PhotoMapChoice.enabledKey: ?enabled,
        PhotoMapChoice.tilesKey: ?tiles?.name,
        PhotoMapChoice.customTileUrlKey: ?customTileUrl,
      };
      return PhotoMapChoice.fromSettings(mine);
    },
    saveDefaults: (wanted) async {
      if (failSave case final error?) throw error;
      return defaults = wanted;
    },
    apply: (map) async => applied.add(map),
  );
}

/// #4277: Settings › General › Photo map reads and writes the account's own
/// choices, shows the Quark's defaults, and hands the photo map the account
/// gets to the app.
void main() {
  test('an account that never chose follows the admin default', () async {
    final quark = _FakeQuark(
      defaults: const PhotoMapDefaults(
        enabled: false,
        openStreetMapAllowed: true,
      ),
    );
    final c = quark.controller();
    expect(c.isLoading, isTrue);

    await c.load();

    expect(c.isLoading, isFalse);
    expect(c.enabled, isFalse);
    expect(c.tiles, PhotoMapTileSource.quark);
    expect(quark.applied.single.enabled, isFalse);
  });

  test("the account's own choice wins and reaches the app", () async {
    final quark = _FakeQuark(
      defaults: const PhotoMapDefaults(
        enabled: false,
        openStreetMapAllowed: true,
      ),
    );
    final c = quark.controller();
    await c.load();

    await c.setEnabled(true);

    expect(c.enabled, isTrue);
    expect(quark.mine[PhotoMapChoice.enabledKey], isTrue);
    expect(quark.applied.last.enabled, isTrue);
  });

  test('a household server is picked before its address is given', () async {
    final quark = _FakeQuark();
    final c = quark.controller();
    await c.load();

    await c.setTiles(PhotoMapTileSource.custom);
    // The section shows the field, but the map stays on the Quark's own
    // tiles until there is an address to draw from.
    expect(c.tiles, PhotoMapTileSource.custom);
    expect(quark.applied.last.tiles, PhotoMapTileSource.quark);

    await c.setCustomTileUrl('https://tiles.example/{z}/{x}/{y}.png');
    expect(c.customTileUrl, 'https://tiles.example/{z}/{x}/{y}.png');
    expect(quark.applied.last.tiles, PhotoMapTileSource.custom);
  });

  test('OpenStreetMap an admin forbade shows as the Quark own', () async {
    final quark = _FakeQuark(
      mine: {PhotoMapChoice.tilesKey: 'openStreetMap'},
      defaults: const PhotoMapDefaults(openStreetMapAllowed: false),
    );
    final c = quark.controller();
    await c.load();

    expect(c.tiles, PhotoMapTileSource.quark);
    expect(quark.applied.single.tiles, PhotoMapTileSource.quark);
  });

  test('an admin changes the defaults and the app follows', () async {
    final quark = _FakeQuark(mine: {PhotoMapChoice.tilesKey: 'openStreetMap'});
    final c = quark.controller();
    await c.load();
    expect(quark.applied.last.tiles, PhotoMapTileSource.openStreetMap);

    await c.setOpenStreetMapAllowed(false);
    expect(c.defaults.openStreetMapAllowed, isFalse);
    expect(quark.applied.last.tiles, PhotoMapTileSource.quark);

    await c.setDefaultEnabled(false);
    expect(quark.defaults.enabled, isFalse);
    // The defaults keep what was not changed.
    expect(quark.defaults.openStreetMapAllowed, isFalse);
    expect(quark.applied.last.enabled, isFalse);
  });

  test('a failed save returns to what the Quark holds', () async {
    final quark = _FakeQuark(mine: {PhotoMapChoice.enabledKey: true});
    final c = quark.controller();
    await c.load();
    quark.failSave = ApiException(500, 'save');

    await c.setEnabled(false);

    expect(c.enabled, isTrue);
    expect(c.error, isA<ApiException>());
    expect(c.errorAction, 'save the photo map');
  });

  test('a failed load says so', () async {
    final c = PhotoMapSettingsController(
      fetchPhotoMap: () async => throw ApiException(500, 'load'),
      fetchMySettings: () async => {},
      apply: (_) async {},
    );

    await c.load();

    expect(c.isLoading, isFalse);
    expect(c.error, isA<ApiException>());
    expect(c.errorAction, 'load the photo map settings');
  });
}
