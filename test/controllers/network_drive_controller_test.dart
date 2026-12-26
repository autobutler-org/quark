import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/network_drive_controller.dart';
import 'package:quark/models/network_drive_models.dart';
import 'package:quark/utils/error_text.dart';

const _off = NetworkDriveInfo(
  enabled: false,
  username: 'alice',
  filesPath: '/dav/files/',
  addresses: [
    NetworkDriveAddress(
      kind: 'local',
      label: 'Home Wi-Fi',
      origin: 'https://quark.local',
    ),
  ],
  driveSerials: ['ABC123'],
);

void main() {
  test('loads the state and where the drive is reached', () async {
    final controller = NetworkDriveController(
      getInfo: () async => _off,
      setEnabled: (_) async => throw UnimplementedError(),
    );

    expect(controller.enabled, isFalse);
    final loading = controller.load();
    expect(controller.isLoading, isTrue);
    await loading;

    expect(controller.isLoading, isFalse);
    expect(controller.info, _off);
    expect(controller.enabled, isFalse);
    expect(controller.error, isNull);
  });

  test('a failed load is a sentence and a retry clears it', () async {
    var fail = true;
    final controller = NetworkDriveController(
      getInfo: () async => fail ? throw const ApiException(500, 'info') : _off,
      setEnabled: (_) async => true,
    );

    await controller.load();
    expect(controller.info, isNull);
    expect(
      controller.error,
      Errors.message(
        const ApiException(500, 'info'),
        'load the network drive settings',
      ),
    );

    fail = false;
    await controller.load();
    expect(controller.info, _off);
    expect(controller.error, isNull);
  });

  test(
    'turning it on keeps the addresses and takes the Quark\'s value',
    () async {
      final asked = <bool>[];
      final controller = NetworkDriveController(
        getInfo: () async => _off,
        setEnabled: (enabled) async {
          asked.add(enabled);
          return enabled;
        },
      );
      await controller.load();

      expect(await controller.setEnabled(true), isTrue);

      expect(asked, [true]);
      expect(controller.enabled, isTrue);
      expect(controller.info!.addresses, _off.addresses);
      expect(controller.info!.driveSerials, ['ABC123']);
      expect(controller.isWorking, isFalse);
    },
  );

  test('a refused change leaves the state and says so', () async {
    final controller = NetworkDriveController(
      getInfo: () async => _off,
      setEnabled: (_) async => throw const ApiException(403, 'network drive'),
    );
    await controller.load();

    expect(await controller.setEnabled(true), isFalse);

    expect(controller.enabled, isFalse);
    expect(
      controller.error,
      Errors.message(
        const ApiException(403, 'network drive'),
        'turn the network drive on',
      ),
    );
  });

  test('nothing is sent before the state has loaded', () async {
    var calls = 0;
    final controller = NetworkDriveController(
      getInfo: () async => _off,
      setEnabled: (_) async {
        calls++;
        return true;
      },
    );

    expect(await controller.setEnabled(true), isFalse);
    expect(calls, 0);
  });
}
