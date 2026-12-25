import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/display_speaker_controller.dart';
import 'package:quark/models/bluetooth_status.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Covers [DisplaySpeakerController] (#5466): loading, the scan and its
/// polling, pairing then the chime question, keeping or forgetting the
/// speaker, test sound, error copy, and telling same-named speakers apart.
void main() {
  const kitchen = BluetoothDevice(
    address: 'AA:BB:CC:DD:EE:01',
    name: 'Kitchen Speaker',
    paired: true,
    connected: true,
    battery: 80,
  );
  const jbl = BluetoothDevice(address: '11:22:33:44:55:66', name: 'JBL Flip 6');

  BluetoothStatus status({
    bool available = true,
    bool scanning = false,
    List<BluetoothDevice> devices = const [],
  }) => BluetoothStatus(
    available: available,
    scanning: scanning,
    devices: devices,
  );

  test('load reads the status and splits paired from found speakers', () async {
    final controller = DisplaySpeakerController(
      getStatus: () async => status(devices: [kitchen, jbl]),
    );
    await controller.load();
    expect(controller.isAvailable, isTrue);
    expect(
      controller.pairedSpeaker,
      const BluetoothSpeakerItem(
        id: 'AA:BB:CC:DD:EE:01',
        name: 'Kitchen Speaker',
        connected: true,
        battery: 80,
      ),
    );
    expect(controller.foundSpeakers.map((s) => s.name), ['JBL Flip 6']);
  });

  test('a load failure reads as plain copy, never a BlueZ string', () async {
    final controller = DisplaySpeakerController(
      getStatus: () async => throw ApiException(409, 'org.bluez.Error.Failed'),
    );
    await controller.load();
    expect(
      controller.loadError,
      Errors.bluetooth(ApiException(409, ''), 'load the display speaker'),
    );
    expect(controller.loadError, isNot(contains('bluez')));
  });

  test(
    'speakers sharing a name get the last four characters of the address',
    () async {
      final controller = DisplaySpeakerController(
        getStatus: () async => status(
          devices: const [
            BluetoothDevice(address: 'AA:BB:CC:DD:EE:01', name: 'Speaker'),
            BluetoothDevice(address: 'AA:BB:CC:DD:EE:02', name: 'Speaker'),
            jbl,
          ],
        ),
      );
      await controller.load();
      expect(controller.foundSpeakers.map((s) => s.name), [
        'Speaker (EE01)',
        'Speaker (EE02)',
        'JBL Flip 6',
      ]);
    },
  );

  test(
    'findSpeakers scans, polls the status, and stops when the scan ends',
    () async {
      var scans = 0;
      var reads = 0;
      final controller = DisplaySpeakerController(
        scan: () async => scans++,
        pollInterval: const Duration(milliseconds: 5),
        getStatus: () async {
          reads++;
          return status(scanning: reads < 3, devices: [jbl]);
        },
      );
      addTearDown(controller.dispose);
      await controller.findSpeakers();
      expect(scans, 1);
      expect(controller.isScanning, isTrue);
      expect(controller.hasScanned, isTrue);
      while (controller.isScanning) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      expect(controller.foundSpeakers.map((s) => s.name), ['JBL Flip 6']);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(reads, 3);
    },
    timeout: const Timeout(Duration(seconds: 5)),
  );

  test('a failed scan stops scanning and says why', () async {
    final controller = DisplaySpeakerController(
      scan: () async => throw ApiException(429, 'too many'),
      getStatus: () async => status(),
    );
    await controller.findSpeakers();
    expect(controller.isScanning, isFalse);
    expect(
      controller.scanError,
      Errors.bluetooth(ApiException(429, ''), 'find speakers'),
    );
  });

  test('pairing plays the chime, then asks about it', () async {
    final calls = <String>[];
    final controller = DisplaySpeakerController(
      getStatus: () async => status(devices: [jbl]),
      pair: (address) async => calls.add('pair $address'),
      chime: () async => calls.add('chime'),
    );
    await controller.load();
    final pairing = controller.pair(controller.foundSpeakers.single);
    expect(controller.pairingId, jbl.address);
    await pairing;
    expect(calls, ['pair ${jbl.address}', 'chime']);
    expect(controller.pairingId, isNull);
    expect(controller.chimeSpeaker?.name, 'JBL Flip 6');
  });

  test('a failed pairing asks nothing and says why', () async {
    final controller = DisplaySpeakerController(
      getStatus: () async => status(devices: [jbl]),
      pair: (_) async => throw ApiException(404, 'gone'),
      chime: () async => fail('no chime after a failed pairing'),
    );
    await controller.load();
    await controller.pair(controller.foundSpeakers.single);
    expect(controller.chimeSpeaker, isNull);
    expect(
      controller.scanError,
      Errors.bluetooth(ApiException(404, ''), 'pair the speaker'),
    );
  });

  test('Yes, keep closes the question and reloads', () async {
    var reads = 0;
    final controller = DisplaySpeakerController(
      getStatus: () async {
        reads++;
        return status(devices: [jbl]);
      },
      pair: (_) async {},
      chime: () async {},
    );
    await controller.load();
    await controller.pair(controller.foundSpeakers.single);
    final before = reads;
    await controller.keep();
    expect(controller.chimeSpeaker, isNull);
    expect(reads, greaterThan(before));
  });

  test('No, forget it forgets that speaker', () async {
    final forgotten = <String>[];
    final controller = DisplaySpeakerController(
      getStatus: () async => status(devices: [jbl]),
      pair: (_) async {},
      chime: () async {},
      forget: (address) async => forgotten.add(address),
    );
    await controller.load();
    await controller.pair(controller.foundSpeakers.single);
    await controller.notMine();
    expect(forgotten, [jbl.address]);
    expect(controller.chimeSpeaker, isNull);
  });

  test('a failed forget keeps the question open and says why', () async {
    final controller = DisplaySpeakerController(
      getStatus: () async => status(devices: [jbl]),
      pair: (_) async {},
      chime: () async {},
      forget: (_) async => throw ApiException(500, 'dbus'),
    );
    await controller.load();
    await controller.pair(controller.foundSpeakers.single);
    await controller.notMine();
    expect(controller.chimeSpeaker, isNotNull);
    expect(
      controller.chimeError,
      Errors.bluetooth(ApiException(500, ''), 'forget the speaker'),
    );
  });

  test('test sound and forget act on the paired speaker', () async {
    final calls = <String>[];
    final controller = DisplaySpeakerController(
      getStatus: () async => status(devices: [kitchen]),
      chime: () async => calls.add('chime'),
      forget: (address) async => calls.add('forget $address'),
    );
    await controller.load();
    await controller.testSound();
    await controller.forgetPaired();
    expect(calls, ['chime', 'forget ${kitchen.address}']);
    expect(controller.isBusy, isFalse);
  });

  test('a failed test sound says why on the card', () async {
    final controller = DisplaySpeakerController(
      getStatus: () async => status(devices: [kitchen]),
      chime: () async => throw ApiException(409, 'off'),
    );
    await controller.load();
    await controller.testSound();
    expect(
      controller.speakerError,
      Errors.bluetooth(ApiException(409, ''), 'play the test sound'),
    );
  });

  test('parses the Quark status JSON', () {
    final parsed = BluetoothStatus.fromJson({
      'available': true,
      'scanning': true,
      'scanEndsAt': '2026-12-25T12:00:00Z',
      'pairing': null,
      'devices': [
        {
          'address': 'AA:BB:CC:DD:EE:01',
          'name': 'Kitchen Speaker',
          'paired': true,
          'connected': false,
          'trusted': true,
          'battery': 55,
        },
      ],
    });
    expect(parsed.available, isTrue);
    expect(parsed.scanning, isTrue);
    expect(parsed.devices.single.battery, 55);
    expect(parsed.devices.single.paired, isTrue);
    expect(
      BluetoothStatus.fromJson({
        'available': false,
        'reason': 'no_adapter',
      }).devices,
      isEmpty,
    );
  });
}
