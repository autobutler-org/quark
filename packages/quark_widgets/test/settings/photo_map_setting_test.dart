// cspell:ignore openstreetmap
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

const _toggle = ValueKey('settings_photo_map');
const _url = ValueKey('settings_photo_map_custom_url');
const _save = ValueKey('settings_photo_map_custom_url_save');
const _defaultEnabled = ValueKey('settings_photo_map_default_enabled');
const _osmAllowed = ValueKey('settings_photo_map_osm_allowed');

ValueKey<String> _tile(PhotoMapTileSource source) =>
    ValueKey('settings_photo_map_tiles_${source.name}');

/// The Settings section for the photo map (#3557, #4277).
void main() {
  testBothViewports('shows the switch and every tile source', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      const SingleChildScrollView(
        child: PhotoMapSetting(
          enabled: true,
          tiles: PhotoMapTileSource.custom,
          customTileUrl: 'https://tiles.example/{z}/{x}/{y}.png',
        ),
      ),
      size: size,
    );

    expect(find.text('Show photos on a map'), findsOneWidget);
    for (final source in PhotoMapTileSource.values) {
      expect(find.byKey(_tile(source)), findsOneWidget);
    }
    expect(find.byKey(_url), findsOneWidget);
    expect(find.text('For everyone on this Quark'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('reports the switch and the tile picked', (tester) async {
    final enabled = <bool>[];
    final tiles = <PhotoMapTileSource>[];
    await pumpAt(
      tester,
      SingleChildScrollView(
        child: PhotoMapSetting(
          enabled: true,
          tiles: PhotoMapTileSource.quark,
          onEnabledChanged: enabled.add,
          onTilesChanged: tiles.add,
        ),
      ),
    );

    await tester.tap(find.byKey(_tile(PhotoMapTileSource.openStreetMap)));
    await tester.tap(find.byKey(_toggle));
    await tester.pump();

    expect(tiles, [PhotoMapTileSource.openStreetMap]);
    expect(enabled, [false]);
  });

  testWidgets('off hides the tile sources', (tester) async {
    await pumpAt(
      tester,
      const PhotoMapSetting(enabled: false, tiles: PhotoMapTileSource.quark),
    );

    expect(find.byKey(_tile(PhotoMapTileSource.quark)), findsNothing);
  });

  testWidgets('OpenStreetMap cannot be picked while the admin forbids it', (
    tester,
  ) async {
    final tiles = <PhotoMapTileSource>[];
    await pumpAt(
      tester,
      SingleChildScrollView(
        child: PhotoMapSetting(
          enabled: true,
          tiles: PhotoMapTileSource.quark,
          openStreetMapAllowed: false,
          onTilesChanged: tiles.add,
        ),
      ),
    );

    await tester.tap(find.byKey(_tile(PhotoMapTileSource.openStreetMap)));
    await tester.pump();

    expect(tiles, isEmpty);
    expect(
      find.text('Turned off for this Quark by its admin.'),
      findsOneWidget,
    );
  });

  testWidgets('saves only a template a map can draw from', (tester) async {
    final saved = <String>[];
    await pumpAt(
      tester,
      SingleChildScrollView(
        child: PhotoMapSetting(
          enabled: true,
          tiles: PhotoMapTileSource.custom,
          onCustomTileUrlSaved: saved.add,
        ),
      ),
    );
    FilledButton save() => tester.widget<FilledButton>(find.byKey(_save));

    expect(save().onPressed, isNull);

    await tester.enterText(find.byKey(_url), 'https://tiles.example/{z}');
    await tester.pump();
    expect(save().onPressed, isNull);
    expect(find.text('Needs http or https, and {z}, {x} and {y}'), findsOne);

    await tester.enterText(
      find.byKey(_url),
      ' https://tiles.example/{z}/{x}/{y}.png ',
    );
    await tester.pump();
    await tester.tap(find.byKey(_save));
    await tester.pump();

    expect(saved, ['https://tiles.example/{z}/{x}/{y}.png']);
  });

  testBothViewports('an admin gets the defaults and lays out', (
    tester,
    size,
  ) async {
    final defaults = <String>[];
    await pumpAt(
      tester,
      SingleChildScrollView(
        child: PhotoMapSetting(
          enabled: false,
          tiles: PhotoMapTileSource.quark,
          defaultEnabled: true,
          onDefaultEnabledChanged: (on) => defaults.add('enabled $on'),
          onOpenStreetMapAllowedChanged: (on) => defaults.add('osm $on'),
        ),
      ),
      size: size,
    );

    expect(find.text('For everyone on this Quark'), findsOneWidget);
    await tester.tap(find.byKey(_defaultEnabled));
    await tester.tap(find.byKey(_osmAllowed));
    await tester.pump();

    expect(defaults, ['enabled false', 'osm false']);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'shows Manage offline map button for admins using maps from this Quark',
    (tester) async {
      var tapped = 0;
      await pumpAt(
        tester,
        SingleChildScrollView(
          child: PhotoMapSetting(
            enabled: true,
            tiles: PhotoMapTileSource.quark,
            onManageOfflineMap: () => tapped++,
          ),
        ),
      );

      final button = find.byKey(
        const ValueKey('settings_photo_map_manage_offline'),
      );
      expect(button, findsOneWidget);
      await tester.tap(button);
      await tester.pump();
      expect(tapped, 1);
    },
  );

  testWidgets('shows a loader, then an error above the controls', (
    tester,
  ) async {
    await pumpAt(
      tester,
      const PhotoMapSetting(
        enabled: true,
        tiles: PhotoMapTileSource.quark,
        isLoading: true,
      ),
    );
    expect(find.byType(QuarkLoader), findsOneWidget);
    expect(find.byKey(_toggle), findsNothing);

    await pumpAt(
      tester,
      const PhotoMapSetting(
        enabled: true,
        tiles: PhotoMapTileSource.quark,
        error: "Couldn't save the photo map.",
      ),
    );
    expect(
      find.byKey(const ValueKey('settings_photo_map_error')),
      findsOneWidget,
    );
    expect(find.byKey(_toggle), findsOneWidget);
  });

  test('a tile template needs a scheme, a host and every placeholder', () {
    expect(
      PhotoMapTileSource.isValidTemplate('https://t.example/{z}/{x}/{y}.png'),
      isTrue,
    );
    expect(
      PhotoMapTileSource.isValidTemplate('http://10.0.0.2:8080/{z}/{x}/{y}'),
      isTrue,
    );
    expect(PhotoMapTileSource.isValidTemplate('ftp://t/{z}/{x}/{y}'), isFalse);
    expect(PhotoMapTileSource.isValidTemplate('https://t/{z}/{x}'), isFalse);
    expect(PhotoMapTileSource.isValidTemplate('/{z}/{x}/{y}'), isFalse);
    expect(
      PhotoMapTileSource.isValidTemplate('https://t/{z} {x}/{y}'),
      isFalse,
    );
    expect(PhotoMapTileSource.parse('openStreetMap'), isNotNull);
    expect(PhotoMapTileSource.parse('openstreetmap'), isNull);
  });
}
