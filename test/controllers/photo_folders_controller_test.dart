/// Tests [PhotoFoldersController]: the Settings section choosing which
/// folders feed Photos (#4172).
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/photo_folders_controller.dart';
import 'package:quark/models/photo_folders.dart';
import 'package:quark/services/storage_service.dart';
import 'package:quark/utils/error_text.dart';

StorageDevice _device(String name, {String serial = ''}) => StorageDevice(
  name: name,
  devicePath: '/dev/$name',
  mountPoint: '/mnt/$name',
  fileSystem: 'ext4',
  totalBytes: 0,
  usedBytes: 0,
  availableBytes: 0,
  isInternal: serial.isEmpty,
  isEnabled: true,
  serial: serial,
);

void main() {
  late PhotoFolders stored;
  late List<PhotoFolders> saves;
  var failSave = false;

  PhotoFoldersController controller() => PhotoFoldersController(
    load: () async => stored,
    save: (folders) async {
      saves.add(folders);
      if (failSave) throw const ApiException(500, 'save');
      return stored = folders;
    },
    listDevices: () async => [
      _device('Internal'),
      _device('Stick', serial: 'USB-1'),
    ],
    listFiles: (path, serial) async => const [],
  );

  setUp(() {
    stored = const PhotoFolders();
    saves = [];
    failSave = false;
  });

  test('loads the account setting and the drives', () async {
    stored = const PhotoFolders(
      mode: PhotoFolderMode.include,
      folders: [PhotoFolderRule(serial: 'USB-1', path: 'Camera')],
    );
    final c = controller();
    await c.load();

    expect(c.isLoading, isFalse);
    expect(c.folders.mode, PhotoFolderMode.include);
    expect(c.folders.folders.single.path, 'Camera');
    expect(c.driveName('USB-1'), 'Stick');
    expect(c.driveName('GONE-2'), 'GONE-2');
  });

  test('adds a folder once, without its leading slash', () async {
    final c = controller();
    await c.load();
    await c.addFolder('', '/Downloads/icons');
    await c.addFolder('', '/Downloads/icons/');

    expect(saves, hasLength(1));
    expect(c.folders.folders, const [
      PhotoFolderRule(serial: '', path: 'Downloads/icons'),
    ]);
  });

  test('switches the mode and removes a folder', () async {
    stored = const PhotoFolders(
      folders: [
        PhotoFolderRule(serial: '', path: 'a'),
        PhotoFolderRule(serial: 'USB-1', path: 'a'),
      ],
    );
    final c = controller();
    await c.load();
    await c.setMode(PhotoFolderMode.include);
    await c.removeFolder(const PhotoFolderRule(serial: '', path: 'a'));

    expect(stored.mode, PhotoFolderMode.include);
    expect(stored.folders, const [PhotoFolderRule(serial: 'USB-1', path: 'a')]);
  });

  test('a failed save puts back what was there', () async {
    final c = controller();
    await c.load();
    failSave = true;
    await c.addFolder('', '/Camera');

    expect(c.folders.folders, isEmpty);
    expect(c.error, isNotNull);
    expect(c.isSaving, isFalse);
  });

  test('photo folders round-trip through the settings JSON', () {
    final folders = PhotoFolders.fromJson({
      'mode': 'include',
      'folders': [
        {'serial': 'USB-1', 'path': 'Camera'},
      ],
    });
    expect(PhotoFolders.fromJson(folders.toJson()).folders, folders.folders);
    expect(folders.toJson()['mode'], 'include');
    expect(PhotoFolders.fromJson(null).mode, PhotoFolderMode.exclude);
  });
}
