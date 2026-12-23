import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/offline_map_controller.dart';
import 'package:quark/models/job.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/services/map_pack_service.dart';

const _europe = MapPack(
  id: 'europe',
  name: 'Europe',
  description: 'Streets',
  version: '2',
  bytes: 1000,
  maxZoom: 12,
);
const _asia = MapPack(
  id: 'asia',
  name: 'Asia',
  description: '',
  version: '1',
  bytes: 2000,
  maxZoom: 10,
);

InstalledMapPack _installed(String id, String version) => InstalledMapPack(
  id: id,
  name: id,
  version: version,
  bytes: 1000,
  tiles: 10,
);

FileEvent _jobEvent(int id, String status, {double progress = 0}) => FileEvent(
  kind: 'job_progress',
  path: '',
  data: {
    'id': id,
    'kind': JobKinds.mapPackInstall,
    'name': 'Download the Europe map',
    'status': status,
    'progress': progress,
  },
);

/// The admin's offline map setting (#4278): the catalog and installed map
/// load together, a download is followed through its job's events, and an
/// update is offered only when the catalog's version differs.
void main() {
  late StreamController<FileEvent> events;
  late MapPackCatalog catalog;
  late List<Job> jobs;
  late int fetches;
  late List<String> installs;
  late int removals;

  OfflineMapController make() => OfflineMapController(
    fetchCatalog: () async {
      fetches++;
      return catalog;
    },
    install: (id) async {
      installs.add(id);
      return 7;
    },
    remove: () async => removals++,
    listJobs: ({required kinds}) async {
      expect(kinds, [JobKinds.mapPackInstall]);
      return jobs;
    },
    events: events.stream,
  );

  setUp(() {
    events = StreamController<FileEvent>.broadcast();
    catalog = const MapPackCatalog(packs: [_europe, _asia]);
    jobs = const [];
    fetches = 0;
    installs = [];
    removals = 0;
  });
  tearDown(() => events.close());

  test('picks the installed region, else the first', () async {
    final first = make();
    await first.start();
    expect(first.selected?.id, 'europe');
    expect(first.installed, isNull);
    first.dispose();

    catalog = MapPackCatalog(
      packs: const [_europe, _asia],
      installed: _installed('asia', '1'),
    );
    final second = make();
    await second.start();
    expect(second.selected?.id, 'asia');
    expect(second.selectedIsCurrent, isTrue);
    expect(second.updateAvailable, isFalse);
    second.dispose();
  });

  test('offers an update when the catalog version differs', () async {
    catalog = MapPackCatalog(
      packs: const [_europe],
      installed: _installed('europe', '1'),
    );
    final c = make();
    await c.start();
    expect(c.updateAvailable, isTrue);
    expect(c.selectedIsCurrent, isFalse);
    c.dispose();
  });

  test('downloads the picked region and follows its job', () async {
    final c = make();
    await c.start();
    c.select('asia');
    await c.install();
    expect(installs, ['asia']);
    expect(c.installProgress, 0);
    expect(c.justQueued, isTrue);

    // A second press while it runs sends nothing.
    await c.install();
    expect(installs, ['asia']);

    events.add(_jobEvent(7, 'running', progress: 0.5));
    await Future<void>.delayed(Duration.zero);
    expect(c.installProgress, 0.5);

    catalog = MapPackCatalog(
      packs: const [_europe, _asia],
      installed: _installed('asia', '1'),
    );
    events.add(_jobEvent(7, 'completed', progress: 1));
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);
    expect(c.installProgress, isNull);
    expect(c.installed?.id, 'asia');
    c.dispose();
  });

  test('a failed download says so and keeps the map', () async {
    final c = make();
    await c.start();
    await c.install();
    events.add(_jobEvent(7, 'failed'));
    await Future<void>.delayed(Duration.zero);
    expect(c.installProgress, isNull);
    expect(c.error, isNotNull);
    expect(c.errorAction, 'download the map');
    c.dispose();
  });

  test('picks up a download already running', () async {
    jobs = [
      Job(
        id: 3,
        kind: JobKinds.mapPackInstall,
        name: 'x',
        status: JobStatus.running,
        createdAt: DateTime(2026),
        progress: 0.25,
      ),
    ];
    final c = make();
    await c.start();
    expect(c.installProgress, 0.25);
    c.dispose();
  });

  test('removes the map and loads again on map_pack_changed', () async {
    catalog = MapPackCatalog(
      packs: const [_europe],
      installed: _installed('europe', '2'),
    );
    final c = make();
    await c.start();
    await c.remove();
    expect(removals, 1);
    expect(c.installed, isNull);

    final before = fetches;
    events.add(const FileEvent(kind: 'map_pack_changed', path: ''));
    await Future<void>.delayed(Duration.zero);
    expect(fetches, before + 1);
    c.dispose();
  });

  test('a failed load keeps the error and its action', () async {
    final c = OfflineMapController(
      fetchCatalog: () async => throw Exception('offline'),
      listJobs: ({required kinds}) async => const [],
      events: events.stream,
    );
    await c.start();
    expect(c.error, isNotNull);
    expect(c.errorAction, 'load the map catalog');
    expect(c.hasLoaded, isFalse);
    expect(c.hasNoRegions, isFalse);
    expect(c.isLoading, isFalse);
    c.dispose();
  });

  test('an empty catalog sets hasNoRegions after loading', () async {
    catalog = const MapPackCatalog(packs: []);
    final c = make();
    await c.start();
    expect(c.hasLoaded, isTrue);
    expect(c.hasNoRegions, isTrue);
    expect(c.selected, isNull);
    expect(c.error, isNull);
    c.dispose();
  });
}
