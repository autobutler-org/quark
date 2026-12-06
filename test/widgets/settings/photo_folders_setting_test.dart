import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/photo_folders_controller.dart';
import 'package:quark/models/photo_folders.dart';
import 'package:quark/services/storage_service.dart';
import 'package:quark/widgets/settings/photo_folders_setting.dart';

import '../../support/tap_target_guidelines.dart' show setViewport;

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

/// #4172: Settings chooses which folders feed Photos, and the choice is
/// saved to the account.
void main() {
  const narrowViewport = Size(360, 640);
  const wideViewport = Size(1280, 800);

  late PhotoFolders stored;

  Future<void> pump(
    WidgetTester tester,
    Size size, {
    PhotoFolderPicker? pickFolder,
  }) async {
    setViewport(tester, size);
    final controller = PhotoFoldersController(
      load: () async => stored,
      save: (folders) async => stored = folders,
      listDevices: () async => [
        _device('Internal'),
        _device('Stick', serial: 'USB-1'),
      ],
      listFiles: (path, serial) async => const [],
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: PhotoFoldersSetting(
              controller: controller,
              pickFolder: pickFolder,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  setUp(() => stored = const PhotoFolders());

  for (final size in [narrowViewport, wideViewport]) {
    final label = size == narrowViewport ? 'narrow' : 'wide';

    testWidgets('lists each folder with its drive ($label)', (tester) async {
      stored = const PhotoFolders(
        folders: [
          PhotoFolderRule(
            serial: '',
            path: 'Downloads/a folder with a very long name indeed/icons',
          ),
          PhotoFolderRule(serial: 'USB-1', path: ''),
        ],
      );
      await pump(tester, size);

      expect(tester.takeException(), isNull);
      expect(find.text('Everything except these folders'), findsOneWidget);
      expect(find.text('Stick'), findsWidgets);
      expect(find.text('The whole drive'), findsOneWidget);
    });

    testWidgets('with no folders says every folder shows ($label)', (
      tester,
    ) async {
      await pump(tester, size);

      expect(tester.takeException(), isNull);
      expect(find.textContaining('Every folder shows'), findsOneWidget);
    });
  }

  testWidgets('add folder saves the picked folder on the chosen drive', (
    tester,
  ) async {
    String? askedSerial;
    await pump(
      tester,
      wideViewport,
      pickFolder: (serial, driveName) async {
        askedSerial = serial;
        return '/Camera';
      },
    );

    await tester.tap(
      find.byKey(const ValueKey('settings_photo_folders_drive')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Stick').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('settings_photo_folders_add')));
    await tester.pumpAndSettle();

    expect(askedSerial, 'USB-1');
    expect(stored.folders, const [
      PhotoFolderRule(serial: 'USB-1', path: 'Camera'),
    ]);
    expect(
      find.byKey(const ValueKey('settings_photo_folder_0')),
      findsOneWidget,
    );
  });

  testWidgets('remove and the mode save to the account', (tester) async {
    stored = const PhotoFolders(
      folders: [PhotoFolderRule(serial: '', path: 'Camera')],
    );
    await pump(tester, wideViewport);

    await tester.tap(find.byKey(const ValueKey('settings_photo_folders_mode')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Only these folders').last);
    await tester.pumpAndSettle();
    expect(stored.mode, PhotoFolderMode.include);

    await tester.tap(
      find.byKey(const ValueKey('settings_photo_folder_remove_0')),
    );
    await tester.pumpAndSettle();
    expect(stored.folders, isEmpty);
    expect(find.textContaining('Add the folders Photos'), findsOneWidget);
  });
}
