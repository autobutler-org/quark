import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/file_browser_cache.dart';
import 'package:quark/controllers/file_browser_controller.dart';
import 'package:quark/controllers/file_browser_events_controller.dart';
import 'package:quark/models/file_node.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/services/storage_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/listing_snapshot_config.dart';
import 'package:quark/utils/listing_snapshot_store.dart';
import 'package:quark/widgets/file_browser/file_browser_view.dart';

import '../support/pump.dart';
import '../support/reconnecting_events.dart';

class _FakeStore implements ListingSnapshotStore {
  final snapshots = <String, ({String scope, String encoded})>{};
  int reads = 0;
  int clears = 0;
  Completer<void>? holdReads;

  @override
  Future<Object?> read(String name, {required String scope}) async {
    reads++;
    final kept = snapshots[name];
    await holdReads?.future;
    if (kept == null) return null;
    if (kept.scope != scope) {
      snapshots.remove(name);
      return null;
    }
    return jsonDecode(kept.encoded);
  }

  @override
  Future<void> write(String name, Object? data, {required String scope}) async {
    snapshots[name] = (scope: scope, encoded: jsonEncode(data));
  }

  @override
  Future<void> delete(String name) async => snapshots.remove(name);

  @override
  Future<void> clear() async {
    clears++;
    snapshots.clear();
  }
}

class _Changes extends ChangeNotifier {
  void fire() => notifyListeners();
}

FileNode _cacheNode(String name, {bool isDir = false}) => FileNode(
  name: name,
  size: 3,
  isDir: isDir,
  deviceName: 'Data',
  devicePath: '/quark/data',
  deviceSerial: '',
  dirPath: name,
  modifiedAt: DateTime.utc(2026, 1, 2),
);

StorageDevice _device(String path, {String serial = ''}) => StorageDevice(
  name: path,
  devicePath: path,
  mountPoint: '/mnt$path',
  fileSystem: 'ext4',
  totalBytes: 0,
  usedBytes: 0,
  availableBytes: 0,
  isInternal: serial.isEmpty,
  isEnabled: true,
  serial: serial,
);

FileNode _controllerNode(
  String path, {
  String serial = '',
  bool isDir = false,
}) {
  final name = path.split('/').last;
  return FileNode(
    name: isDir ? '$name/' : name,
    size: 0,
    isDir: isDir,
    deviceName: '',
    devicePath: '',
    deviceSerial: serial,
    dirPath: path,
  );
}

FileNode _openNode({
  required String name,
  required String dirPath,
  required bool isDir,
}) => FileNode(
  name: name,
  size: 0,
  isDir: isDir,
  deviceName: '',
  devicePath: '',
  deviceSerial: '',
  dirPath: dirPath,
);

/// A clock the test moves by hand, firing the timers it made as their time
/// comes.
class FakeClock {
  DateTime _now = DateTime(2026);
  final _timers = <FakeTimer>[];

  DateTime now() => _now;

  Timer timer(Duration duration, void Function() callback) {
    final timer = FakeTimer(_now.add(duration), callback);
    _timers.add(timer);
    return timer;
  }

  void elapse(Duration duration) {
    final end = _now.add(duration);
    while (true) {
      final due =
          _timers.where((t) => t.isActive && !t.due.isAfter(end)).toList()
            ..sort((a, b) => a.due.compareTo(b.due));
      if (due.isEmpty) break;
      final next = due.first;
      _now = next.due;
      next.fire();
    }
    _now = end;
    _timers.removeWhere((t) => !t.isActive);
  }
}

/// A one-shot timer that fires when [FakeClock] says so.
class FakeTimer implements Timer {
  FakeTimer(this.due, this._callback);

  final DateTime due;
  final void Function() _callback;
  bool _active = true;

  void fire() {
    _active = false;
    _callback();
  }

  @override
  void cancel() => _active = false;

  @override
  bool get isActive => _active;

  @override
  int get tick => 0;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // What a cold launch shows before the first listing answers (#1781).
  group('listing snapshot', () {
    late _FakeStore store;
    late _Changes changes;
    ({String host, String username})? account;

    FileBrowserCache newCache() => FileBrowserCache(
      store: store,
      account: () => account,
      accountChanges: changes,
    );

    List<String>? names(FileBrowserCache cache, String path) =>
        cache.get(path)?.map((node) => node.name).toList();

    setUp(() {
      store = _FakeStore();
      changes = _Changes();
      account = (host: 'https://quark.local', username: 'ada');
    });

    test('a landing listing is there after the next launch hydrates', () async {
      newCache()
        ..put('', [_cacheNode('users', isDir: true), _cacheNode('a.txt')])
        ..put('/users/ada', [_cacheNode('notes.qdoc')]);
      await pumpEventQueue();

      final relaunched = newCache();
      expect(relaunched.get(''), isNull);
      await relaunched.hydrate();

      expect(names(relaunched, ''), ['users', 'a.txt']);
      expect(names(relaunched, '/users/ada'), ['notes.qdoc']);
      expect(relaunched.get('')!.first.isDir, isTrue);
      expect(relaunched.get('')!.first.modifiedAt, DateTime.utc(2026, 1, 2));
    });

    test('a folder a cold launch never opens is not written', () async {
      newCache()
        ..put('/photos', [_cacheNode('a.jpg')])
        ..put('/users/grace', [_cacheNode('hers.txt')]);
      await pumpEventQueue();

      expect(store.snapshots, isEmpty);
    });

    test('no more than the cap is written for a folder', () async {
      newCache().put('', [
        for (var i = 0; i < ListingSnapshotConfig.maxItemsPerFolder + 5; i++)
          _cacheNode('f$i.txt'),
      ]);
      await pumpEventQueue();

      final relaunched = newCache();
      await relaunched.hydrate();
      expect(
        relaunched.get(''),
        hasLength(ListingSnapshotConfig.maxItemsPerFolder),
      );
      expect(relaunched.get('')!.first.name, 'f0.txt');
    });

    test('signing out forgets the snapshot and the listings', () async {
      final cache = newCache()..put('', [_cacheNode('a.txt')]);
      await pumpEventQueue();
      expect(store.snapshots, isNotEmpty);

      account = null;
      changes.fire();
      await pumpEventQueue();

      expect(store.snapshots, isEmpty);
      expect(cache.get(''), isNull);
    });

    test('another account on the same Quark sees nothing', () async {
      final cache = newCache()..put('', [_cacheNode('a.txt')]);
      await pumpEventQueue();

      account = (host: 'https://quark.local', username: 'grace');

      expect(cache.get(''), isNull);
      await cache.hydrate();
      expect(cache.get(''), isNull);
      expect(store.snapshots, isEmpty);
    });

    test('another Quark sees nothing', () async {
      newCache().put('', [_cacheNode('a.txt')]);
      await pumpEventQueue();

      account = (host: 'https://other.local', username: 'ada');
      final relaunched = newCache();
      await relaunched.hydrate();

      expect(relaunched.get(''), isNull);
      expect(store.snapshots, isEmpty);
    });

    test('clear forgets the snapshot too', () async {
      final cache = newCache()..put('', [_cacheNode('a.txt')]);
      await pumpEventQueue();

      cache.clear();
      await pumpEventQueue();

      expect(store.snapshots, isEmpty);
      expect(cache.get(''), isNull);
      await cache.hydrate();
      expect(cache.get(''), isNull);
    });

    test('a snapshot of the wrong shape is cleared and ignored', () async {
      store.snapshots['files'] = (
        scope: 'https://quark.local\u0000ada',
        encoded: '{"": "not a listing", "/users/ada": [1, 2]}',
      );

      final cache = newCache();
      await cache.hydrate();
      await pumpEventQueue();

      expect(cache.get(''), isNull);
      expect(cache.get('/users/ada'), isNull);
      expect(store.snapshots, isEmpty);
    });

    test('a listing fetched this session wins over the snapshot', () async {
      newCache()
        ..put('', [_cacheNode('stale.txt')])
        ..put('/users/ada', [_cacheNode('kept.txt')]);
      await pumpEventQueue();

      final relaunched = newCache();
      store.holdReads = Completer<void>();
      final hydrated = relaunched.hydrate();
      relaunched.put('', [_cacheNode('fresh.txt')]);
      store.holdReads!.complete();
      await hydrated;

      expect(names(relaunched, ''), ['fresh.txt']);
      expect(names(relaunched, '/users/ada'), ['kept.txt']);
    });

    test('a snapshot read across a clear is dropped', () async {
      newCache().put('', [_cacheNode('a.txt')]);
      await pumpEventQueue();

      final relaunched = newCache();
      store.holdReads = Completer<void>();
      final hydrated = relaunched.hydrate();
      relaunched.clear();
      store.holdReads!.complete();
      await hydrated;

      expect(relaunched.get(''), isNull);
    });

    test('hydrating twice reads the disk once', () async {
      final cache = newCache();
      await cache.hydrate();
      await cache.hydrate();

      expect(store.reads, 1);
    });

    test('hydrating with nobody signed in clears the store', () async {
      store.snapshots['files'] = (
        scope: 'https://quark.local\u0000ada',
        encoded: '{"": []}',
      );
      account = null;

      final cache = newCache();
      await cache.hydrate();

      expect(store.snapshots, isEmpty);
      expect(store.reads, 0);
      expect(cache.get(''), isNull);
    });

    test('with nobody signed in listings stay in memory only', () async {
      account = null;
      final cache = newCache()..put('', [_cacheNode('a.txt')]);
      await pumpEventQueue();

      expect(names(cache, ''), ['a.txt']);
      expect(store.snapshots, isEmpty);
    });

    test('the snapshot holds listing fields and nothing else', () async {
      newCache().put('', [_cacheNode('a.txt')]);
      await pumpEventQueue();

      final kept = store.snapshots['files']!;
      expect(kept.scope, 'https://quark.local\u0000ada');
      final data = jsonDecode(kept.encoded) as Map<String, dynamic>;
      expect(data.keys, ['']);
      expect(((data[''] as List).single as Map).keys.toSet(), {
        'name',
        'size',
        'compressedSize',
        'isDir',
        'deviceName',
        'devicePath',
        'deviceSerial',
        'dirPath',
        'fileType',
        'modifiedAt',
      });
    });
  });

  group('downloads', () {
    const node = FileNode(
      name: 'a.txt',
      size: 0,
      isDir: false,
      deviceName: '',
      devicePath: '',
      deviceSerial: '',
      dirPath: '/a.txt',
    );

    testWidgets('a canceled save reports nothing', (tester) async {
      late BuildContext context;
      await pumpApp(
        tester,
        Builder(
          builder: (c) {
            context = c;
            return const SizedBox();
          },
        ),
        brightness: Brightness.light,
      );
      Future<FileMenuActionOutcome?> run(String? saved) =>
          FileBrowserController(
            saveNode: ({required node}) async =>
                saved == null ? null : (savedAt: saved, locationKept: false),
          ).handleFileAction(
            node: node,
            action: FileMenuAction.download,
            context: context,
          );

      expect(await run(null), isNull);
      expect((await run('/saved/a.txt'))?.message, 'Downloaded a.txt');

      final kept =
          await FileBrowserController(
            saveNode: ({required node}) async =>
                (savedAt: '/saved/a.txt', locationKept: true),
          ).handleFileAction(
            node: node,
            action: FileMenuAction.download,
            context: context,
          );
      expect(kept?.message, Errors.locationNotRemoved(node.name));
    });

    testWidgets('a HEIC under Most compatible saves the JPEG copy (#4188)', (
      tester,
    ) async {
      late BuildContext context;
      await pumpApp(
        tester,
        Builder(
          builder: (c) {
            context = c;
            return const SizedBox();
          },
        ),
        brightness: Brightness.light,
      );
      const heic = FileNode(
        name: 'IMG_0001.HEIC',
        size: 0,
        isDir: false,
        deviceName: '',
        devicePath: '',
        deviceSerial: 'sd1',
        dirPath: '/Photos/IMG_0001.HEIC',
      );
      final asked = <String>[];
      Future<FileMenuActionOutcome?> run({
        required bool converts,
        bool converted = true,
        String? savedAt = '/saved',
      }) =>
          FileBrowserController(
            saveNode: ({required node}) async {
              asked.add('original');
              return (savedAt: '/saved/${node.name}', locationKept: false);
            },
            convertsDownload: (name) => converts,
            savePhotoAsJpeg:
                ({required path, required serial, required name, strip}) async {
                  asked.add('jpeg $path $serial $name');
                  return (
                    savedAt: savedAt,
                    fileName: converted ? 'IMG_0001.jpg' : name,
                    converted: converted,
                  );
                },
          ).handleFileAction(
            node: heic,
            action: FileMenuAction.download,
            context: context,
          );

      expect((await run(converts: true))?.message, 'Downloaded IMG_0001.jpg');
      expect(asked, ['jpeg ${heic.apiPath} sd1 IMG_0001.HEIC']);

      asked.clear();
      expect(
        (await run(converts: true, converted: false))?.message,
        contains("can't convert IMG_0001.HEIC"),
      );
      expect(await run(converts: true, savedAt: null), isNull);

      asked.clear();
      expect((await run(converts: false))?.message, 'Downloaded IMG_0001.HEIC');
      expect(asked, ['original']);
    });

    test('a canceled archive or bytes save reports nothing', () async {
      final canceled = FileBrowserController(
        saveArchiveFile: (archive, entry, {serial, fileName}) async => null,
        saveBytesToFile: (bytes, name) async => null,
      );
      expect(
        await canceled.saveArchiveEntry('/z.zip', 'a.txt', name: 'a.txt'),
        isNull,
      );
      expect(await canceled.saveBytes(Uint8List(0), 'a.txt'), isNull);

      final saved = FileBrowserController(
        saveArchiveFile: (archive, entry, {serial, fileName}) async => '/x',
        saveBytesToFile: (bytes, name) async => '/x',
      );
      expect(
        await saved.saveArchiveEntry('/z.zip', 'a.txt', name: 'a.txt'),
        'Downloaded a.txt',
      );
      expect(await saved.saveBytes(Uint8List(0), 'a.txt'), 'Downloaded a.txt');
    });
  });

  group('serialFilter (#3201)', () {
    final internal = _device('/dev/mmcblk0');
    final usb1 = _device('/dev/sda', serial: 'USB1');
    final usb2 = _device('/dev/sdb', serial: 'USB2');
    final devices = [internal, usb1, usb2];

    test('every device selected sends no filter', () {
      expect(
        FileBrowserController.serialFilter(devices, {
          internal.devicePath,
          usb1.devicePath,
          usb2.devicePath,
        }),
        isNull,
      );
    });

    test('built-in storage alone names the internal drive', () {
      expect(
        FileBrowserController.serialFilter(devices, {internal.devicePath}),
        [''],
      );
    });

    test('built-in storage plus one drive keeps the internal drive', () {
      expect(
        FileBrowserController.serialFilter(devices, {
          internal.devicePath,
          usb1.devicePath,
        }),
        ['', 'USB1'],
      );
    });

    test('one drive alone sends only its serial', () {
      expect(FileBrowserController.serialFilter(devices, {usb2.devicePath}), [
        'USB2',
      ]);
    });

    test('no devices known sends no filter', () {
      expect(FileBrowserController.serialFilter(const [], const {}), isNull);
    });
  });

  group('deleteNodes', () {
    test('batches by device and parent folder', () async {
      final batches = <String>[];
      final controller = FileBrowserController(
        deleteFiles: (paths, {rootDir, deviceSerial}) async {
          batches.add('$deviceSerial|$rootDir|${paths.join(',')}');
        },
      );

      await controller.deleteNodes(
        nodes: [
          _controllerNode('Docs/a.txt'),
          _controllerNode('Photos/b.jpg'),
          _controllerNode('Docs/c.txt'),
          _controllerNode('top.txt'),
          _controllerNode('Docs/old', isDir: true),
          _controllerNode('Docs/a.txt', serial: 'USB1'),
        ],
      );

      expect(batches, [
        'null|Docs|a.txt,c.txt,old',
        'null|Photos|b.jpg',
        'null||top.txt',
        'USB1|Docs|a.txt',
      ]);
    });

    test('sends nothing for an empty selection', () async {
      var called = false;
      final controller = FileBrowserController(
        deleteFiles: (_, {rootDir, deviceSerial}) async => called = true,
      );

      await controller.deleteNodes(nodes: const []);

      expect(called, isFalse);
    });
  });

  group('failureMessage', () {
    const controller = FileBrowserController();

    test("a refused move says the Quark's reason (#2178)", () {
      expect(
        controller.failureMessage(
          FileMenuAction.moveRename,
          const MessageException("a home folder can't be deleted or moved"),
        ),
        "A home folder can't be deleted or moved.",
      );
    });

    test('a move refused without a reason still says something', () {
      expect(
        controller.failureMessage(
          FileMenuAction.moveRename,
          const ApiException(403),
        ),
        "You don't have permission to move or rename the item.",
      );
    });

    test('every action has a sentence', () {
      for (final action in FileMenuAction.values) {
        expect(
          controller.failureMessage(action, Exception('boom')),
          startsWith("Couldn't "),
        );
      }
    });
  });

  // #2763: every listing event anywhere refreshed every open Files page, one
  // refresh per file of an upload.
  group('events controller', () {
    late StreamController<FileEvent> events;
    late FakeClock clock;
    late int refreshes;
    late String folder;
    late bool busy;
    late FileBrowserEventsController controller;

    setUp(() {
      events = StreamController<FileEvent>.broadcast();
      clock = FakeClock();
      refreshes = 0;
      folder = '/groups/family';
      busy = false;
      controller = FileBrowserEventsController(
        events: events.stream,
        currentFolder: () => folder,
        isBusy: () => busy,
        onRefresh: () => refreshes++,
        quiet: const Duration(seconds: 2),
        maxWait: const Duration(seconds: 10),
        now: clock.now,
        timer: clock.timer,
      );
    });

    tearDown(() {
      controller.dispose();
      events.close();
    });

    FileEvent upload(String path) => FileEvent(kind: 'upload', path: path);

    test('a burst in the open folder costs one refresh', () async {
      for (var i = 0; i < 500; i++) {
        events.add(upload('groups/family'));
      }
      await pumpEventQueue();
      expect(refreshes, 0, reason: 'waits for the burst to end');

      clock.elapse(const Duration(seconds: 2));
      expect(refreshes, 1);

      clock.elapse(const Duration(seconds: 30));
      expect(refreshes, 1);
    });

    test('events elsewhere refresh nothing', () async {
      events
        ..add(upload('groups/everyone'))
        ..add(const FileEvent(kind: 'job_progress', path: ''));
      await pumpEventQueue();
      clock.elapse(const Duration(seconds: 30));
      expect(refreshes, 0);
    });

    test('the folder is read when the event arrives', () async {
      folder = '/groups/everyone';
      events.add(upload('groups/everyone'));
      await pumpEventQueue();
      clock.elapse(const Duration(seconds: 2));
      expect(refreshes, 1);
    });

    test('a steady stream still refreshes once per max wait', () async {
      for (var s = 0; s < 25; s++) {
        events.add(upload('groups/family'));
        await pumpEventQueue();
        clock.elapse(const Duration(seconds: 1));
      }
      expect(refreshes, 2, reason: 'at 10 s and 20 s');

      clock.elapse(const Duration(seconds: 2));
      expect(refreshes, 3, reason: 'and once after the stream stops');
    });

    test('a resync refreshes at once, wherever the folder is', () async {
      events.add(const FileEvent(kind: 'resync', path: ''));
      await pumpEventQueue();
      expect(refreshes, 1);
    });

    test(
      'a resync refreshes at once and takes a pending one with it',
      () async {
        events.add(upload('groups/family'));
        await pumpEventQueue();
        events.add(const FileEvent(kind: 'resync', path: ''));
        await pumpEventQueue();
        expect(refreshes, 1);

        clock.elapse(const Duration(seconds: 30));
        expect(refreshes, 1);
      },
    );

    test('nothing refreshes while the page is busy uploading', () async {
      busy = true;
      events
        ..add(upload('groups/family'))
        ..add(const FileEvent(kind: 'resync', path: ''));
      await pumpEventQueue();
      clock.elapse(const Duration(seconds: 30));
      expect(refreshes, 0);
    });

    test('a disposed controller refreshes nothing', () async {
      events.add(upload('groups/family'));
      await pumpEventQueue();
      controller.dispose();
      clock.elapse(const Duration(seconds: 30));
      events.add(const FileEvent(kind: 'resync', path: ''));
      await pumpEventQueue();
      expect(refreshes, 0);
    });
  });

  group('nextPathForOpenDirectory', () {
    const controller = FileBrowserController();

    test('a directory opens at its own path, not a doubled name', () {
      expect(
        controller.nextPathForOpenDirectory(
          currentPath: '/UX Pass',
          node: _openNode(name: 'UX Pass', dirPath: 'UX Pass', isDir: true),
        ),
        '/UX Pass',
      );
    });

    test('a nested directory opens at the path the listing gave it', () {
      expect(
        controller.nextPathForOpenDirectory(
          currentPath: '/',
          node: _openNode(
            name: 'nested',
            dirPath: 'UX Pass/nested',
            isDir: true,
          ),
        ),
        '/UX Pass/nested',
      );
    });

    test('a file still joins its name onto the current path', () {
      expect(
        controller.nextPathForOpenDirectory(
          currentPath: '/Inbox',
          node: _openNode(
            name: 'notes.txt',
            dirPath: 'UX Pass/notes.txt',
            isDir: false,
          ),
        ),
        '/Inbox/notes.txt',
      );
    });
  });

  // #3094: the Files page listened to both `reconnects` and `resync`, so one
  // reconnect refreshed it twice.
  group('reconnect', () {
    testWidgets('a reconnect refreshes the Files page exactly once', (
      tester,
    ) async {
      final events = ReconnectingEvents();
      await events.start();
      var refreshes = 0;
      final controller = FileBrowserEventsController(
        currentFolder: () => '/',
        isBusy: () => false,
        onRefresh: () => refreshes++,
      );
      await tester.pump();
      expect(refreshes, 0, reason: 'the first connect is not a reconnect');

      await events.reconnect(tester);
      await tester.pump();

      expect(refreshes, 1);
      controller.dispose();
      await events.stop();
    });
  });
}
