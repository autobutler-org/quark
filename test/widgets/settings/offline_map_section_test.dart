import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/offline_map_controller.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/services/map_pack_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/widgets/settings/offline_map_section.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../../support/tap_target_guidelines.dart' as tap;

const _europe = MapPack(
  id: 'europe',
  name: 'Europe',
  description: 'Streets and towns',
  version: '2',
  bytes: 3 * 1024 * 1024,
  maxZoom: 12,
);

/// The admin's "Offline map" card (#4278): it says whether a map is
/// installed, downloads the picked region, offers an update and a removal,
/// and words a catalog it cannot reach.
void main() {
  late StreamController<FileEvent> events;
  setUp(() => events = StreamController<FileEvent>.broadcast());
  tearDown(() => events.close());

  Future<OfflineMapController> pump(
    WidgetTester tester, {
    required Future<MapPackCatalog> Function() fetchCatalog,
    List<String>? installs,
    void Function()? onRemove,
    Size size = tap.narrowViewport,
  }) async {
    tap.setViewport(tester, size);
    final controller = OfflineMapController(
      fetchCatalog: fetchCatalog,
      install: (id) async {
        installs?.add(id);
        return 1;
      },
      remove: () async => onRemove?.call(),
      listJobs: ({required kinds}) async => const [],
      events: events.stream,
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.light(themeColor: QuarkThemeColor.classic),
        home: Scaffold(
          body: SingleChildScrollView(
            child: OfflineMapSection(controller: controller),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return controller;
  }

  const status = ValueKey('offline_map_status');
  const install = ValueKey('offline_map_install');
  const remove = ValueKey('offline_map_remove');

  for (final (name, size) in [
    ('narrow', tap.narrowViewport),
    ('wide', tap.wideViewport),
  ]) {
    testWidgets('downloads the picked region with none installed ($name)', (
      tester,
    ) async {
      final installs = <String>[];
      await pump(
        tester,
        fetchCatalog: () async => const MapPackCatalog(packs: [_europe]),
        installs: installs,
        size: size,
      );
      expect(
        tester.widget<Text>(find.byKey(status)).data,
        contains('No map is downloaded yet'),
      );
      expect(find.text('Europe (3.0 MB)'), findsOneWidget);
      expect(find.text('Streets and towns'), findsOneWidget);
      expect(find.byKey(remove), findsNothing);
      await tap.expectTapTargetGuidelines(tester);

      await tester.tap(find.byKey(install));
      await tester.pump();
      expect(installs, ['europe']);
      expect(
        find.byKey(const ValueKey('offline_map_progress')),
        findsOneWidget,
      );
      expect(find.textContaining('also shows in Jobs'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('offers an update for an older installed version', (
    tester,
  ) async {
    await pump(
      tester,
      fetchCatalog: () async => const MapPackCatalog(
        packs: [_europe],
        installed: InstalledMapPack(
          id: 'europe',
          name: 'Europe',
          version: '1',
          bytes: 3 * 1024 * 1024,
          tiles: 5,
        ),
      ),
    );
    expect(
      tester.widget<Text>(find.byKey(status)).data,
      'Installed: Europe (3.0 MB). A newer version is available.',
    );
    expect(find.text('Update map'), findsOneWidget);
  });

  testWidgets('an up-to-date map cannot be downloaded again', (tester) async {
    await pump(
      tester,
      fetchCatalog: () async => const MapPackCatalog(
        packs: [_europe],
        installed: InstalledMapPack(
          id: 'europe',
          name: 'Europe',
          version: '2',
          bytes: 3 * 1024 * 1024,
          tiles: 5,
        ),
      ),
    );
    expect(find.text('Up to date'), findsOneWidget);
    expect(tester.widget<FilledButton>(find.byKey(install)).onPressed, isNull);
  });

  testWidgets('removes the map after asking', (tester) async {
    var removed = 0;
    await pump(
      tester,
      fetchCatalog: () async => const MapPackCatalog(
        packs: [_europe],
        installed: InstalledMapPack(
          id: '',
          name: '',
          version: '',
          bytes: 0,
          tiles: 0,
        ),
      ),
      onRemove: () => removed++,
    );
    expect(
      tester.widget<Text>(find.byKey(status)).data,
      'A map added by hand is installed.',
    );
    await tester.tap(find.byKey(remove));
    await tester.pumpAndSettle();
    expect(find.text('Remove the offline map?'), findsOneWidget);
    await tester.tap(find.text('Remove'));
    await tester.pumpAndSettle();
    expect(removed, 1);
    expect(find.byKey(remove), findsNothing);
  });

  for (final (name, size) in [
    ('narrow', tap.narrowViewport),
    ('wide', tap.wideViewport),
  ]) {
    testWidgets(
      'words a catalog the Quark cannot reach and offers retry ($name)',
      (tester) async {
        var attempts = 0;
        await pump(
          tester,
          size: size,
          fetchCatalog: () async {
            attempts++;
            if (attempts == 1) {
              throw const MessageException(Errors.mapCatalogUnreachable);
            }
            return const MapPackCatalog(packs: [_europe]);
          },
        );
        expect(
          tester
              .widget<Text>(find.byKey(const ValueKey('offline_map_error')))
              .data,
          Errors.mapCatalogUnreachable,
        );
        expect(find.byKey(status), findsNothing);
        expect(find.byKey(const ValueKey('offline_map_retry')), findsOneWidget);
        await tap.expectTapTargetGuidelines(tester);

        await tester.tap(find.byKey(const ValueKey('offline_map_retry')));
        await tester.pumpAndSettle();
        expect(attempts, 2);
        expect(find.byKey(const ValueKey('offline_map_error')), findsNothing);
        expect(find.text('Europe (3.0 MB)'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'shows a friendly message when the catalog lists no regions ($name)',
      (tester) async {
        var attempts = 0;
        await pump(
          tester,
          size: size,
          fetchCatalog: () async {
            attempts++;
            return const MapPackCatalog(packs: []);
          },
        );
        expect(
          tester
              .widget<Text>(find.byKey(const ValueKey('offline_map_empty')))
              .data,
          Errors.mapCatalogEmpty,
        );
        expect(find.byKey(const ValueKey('offline_map_error')), findsNothing);
        expect(find.byKey(install), findsNothing);
        expect(find.byKey(const ValueKey('offline_map_retry')), findsOneWidget);
        await tap.expectTapTargetGuidelines(tester);

        await tester.tap(find.byKey(const ValueKey('offline_map_retry')));
        await tester.pumpAndSettle();
        expect(attempts, 2);
        expect(tester.takeException(), isNull);
      },
    );
  }
}
