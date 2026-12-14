import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/storage_service.dart';
import 'package:quark/widgets/storage_devices/device_card.dart';
import 'package:quark/widgets/storage_devices/storage_devices_body.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/secure_storage.dart';

/// #4186: a camera card offers Import photos, and a USB stick does not.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(mockSecureStorage);

  setUp(() async {
    // The list draws only with a Quark to talk to.
    SharedPreferences.setMockInitialValues({
      'hosts': jsonEncode([
        {'name': 'Home', 'hostAddress': 'http://quark.local'},
      ]),
      'activeHostIndex': 0,
    });
    await AppSettings.instance.load();
  });

  StorageDevice drive({required bool cameraCard}) => StorageDevice(
    name: 'EOS_DIGITAL',
    devicePath: '/dev/sdb1',
    mountPoint: '/mnt/card',
    fileSystem: 'exfat',
    totalBytes: 0,
    usedBytes: 0,
    availableBytes: 0,
    isInternal: false,
    isEnabled: true,
    serial: 'CARD01',
    cameraCard: cameraCard,
  );

  const importKey = ValueKey('device_card_import_photos_CARD01');

  testWidgets('a camera card offers Import photos', (tester) async {
    var imported = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DeviceCard(
            device: drive(cameraCard: true),
            isMounting: false,
            onImportPhotos: () => imported++,
          ),
        ),
      ),
    );

    await tester.tap(find.byKey(importKey));

    expect(imported, 1);
  });

  testWidgets('a running backup disables Import photos', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DeviceCard(
            device: drive(cameraCard: true),
            isMounting: false,
            isBackupRunning: true,
            onImportPhotos: () {},
          ),
        ),
      ),
    );

    expect(
      tester.widget<ButtonStyleButton>(find.byKey(importKey)).onPressed,
      isNull,
    );
  });

  test('the device status says whether a drive is a camera card', () {
    final device = StorageDevice.fromJson({
      'name': 'EOS_DIGITAL',
      'usbInfo': {'serial': 'CARD01'},
      'cameraCard': true,
    });
    expect(device.cameraCard, isTrue);
    expect(StorageDevice.fromJson({'name': 'Stick'}).cameraCard, isFalse);
  });

  testWidgets('the list offers the import only on a camera card', (
    tester,
  ) async {
    final imported = <String>[];
    Future<void> pumpBody(StorageDevice device) => tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StorageDevicesBody(
            devices: [device],
            error: null,
            mounting: const {},
            onRefresh: () async {},
            onRetry: () {},
            onManageHosts: () {},
            onImportPhotos: (d) => imported.add(d.serial),
          ),
        ),
      ),
    );

    await pumpBody(drive(cameraCard: false));
    expect(find.byKey(importKey), findsNothing);

    await pumpBody(drive(cameraCard: true));
    await tester.tap(find.byKey(importKey));
    expect(imported, ['CARD01']);
  });
}
