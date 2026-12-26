// cspell:ignore opds OPDS KOReader Kobo Symfonium Amperfy
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/device_app_setup_config.dart';
import 'package:quark/controllers/opds_setup_controller.dart';
import 'package:quark/models/opds_setup_models.dart';
import 'package:quark/utils/error_text.dart';

final _paperwhite = OpdsDevicePassword(
  id: 1,
  label: 'Kindle Paperwhite',
  scope: 'books:opds',
  prefix: 'K7M9',
  createdAt: DateTime.utc(2026, 9, 1),
  lastUsedAt: DateTime.utc(2026, 9, 2),
);

final _kobo = OpdsDevicePassword(
  id: 2,
  label: 'Kobo Clara',
  scope: 'books:opds',
  prefix: 'R3WT',
  createdAt: DateTime.utc(2026, 9, 3),
);

const _sampleInfo = OpdsSetupInfo(
  catalogPath: '/opds',
  scope: 'books:opds',
  username: 'alice',
  addresses: [
    OpdsCatalogAddress(
      kind: 'local',
      label: 'Home Wi-Fi',
      url: 'https://quark.local/opds',
    ),
  ],
  guides: [
    OpdsSetupGuide(client: 'KOReader', steps: 'KOReader steps'),
    OpdsSetupGuide(client: 'Moon+ Reader', steps: 'Moon+ steps'),
    OpdsSetupGuide(client: 'Kobo', steps: 'Kobo steps'),
  ],
  tlsNote: 'Home cert note.',
);

void main() {
  test('loads devices and setup info', () async {
    final controller = OpdsSetupController(
      list: () async => [_paperwhite, _kobo],
      getInfo: () async => _sampleInfo,
      create: ({required label, required password, required scope}) async =>
          throw UnimplementedError(),
      revoke: (_) async {},
    );

    await controller.load();
    expect(controller.devices, [_paperwhite, _kobo]);
    expect(controller.info, _sampleInfo);
    expect(controller.error, isNull);
    expect(controller.isLoading, isFalse);

    final items = controller.toDeviceItems();
    expect(items.map((i) => i.id), ['1', '2']);
    expect(items[1].lastUsedLabel, 'Never used');
  });

  test(
    'creates a reading app password, reloads list, and exposes reveal',
    () async {
      var devices = [_paperwhite];
      final createdResult = OpdsCreatedDevicePassword(
        device: _kobo,
        password: 'R3WT-4VN8-P2XQ-K7M9-6BHY',
      );
      final controller = OpdsSetupController(
        list: () async => devices,
        getInfo: () async => _sampleInfo,
        create: ({required label, required password, required scope}) async {
          expect(label, 'Kobo Clara');
          expect(password, 'my-quark-pw');
          devices = [_paperwhite, _kobo];
          return createdResult;
        },
        revoke: (_) async {},
      );

      await controller.load();
      final ok = await controller.createDevice(
        label: 'Kobo Clara',
        password: 'my-quark-pw',
      );
      expect(ok, isTrue);
      expect(controller.created, createdResult);
      expect(controller.devices, [_paperwhite, _kobo]);

      final reveal = controller.toRevealCredential(includePassword: true);
      expect(reveal.password, 'R3WT-4VN8-P2XQ-K7M9-6BHY');
      expect(reveal.username, 'alice');
      expect(reveal.addresses.single.url, 'https://quark.local/opds');
      expect(reveal.guides.map((g) => g.client), [
        'KOReader',
        'Moon+ Reader',
        'Kobo',
      ]);

      controller.clearDialogState();
      expect(controller.created, isNull);
    },
  );

  test('maps create and revoke errors via Errors helper', () async {
    final controller = OpdsSetupController(
      list: () async => [_paperwhite],
      getInfo: () async => throw const ApiException(500),
      create: ({required label, required password, required scope}) async =>
          throw const MessageException(Errors.wrongPasswordToConfirm),
      revoke: (_) async => throw const ApiException(500),
      currentUsername: () => 'alice',
      fallbackBaseUrl: () => 'https://quark.local/',
    );

    await controller.load();
    // Info failure does not break the device list; fallback guides apply.
    expect(controller.error, isNull);
    final fallback = controller.toRevealCredential(includePassword: false);
    expect(fallback.addresses.single.url, 'https://quark.local/opds');
    expect(fallback.guides.map((g) => g.client), contains('KOReader'));
    expect(fallback.guides.map((g) => g.client), contains('Moon+ Reader'));
    expect(fallback.guides.map((g) => g.client), contains('Kobo'));

    expect(
      await controller.createDevice(label: 'Pad', password: 'wrong'),
      isFalse,
    );
    expect(controller.dialogError, Errors.wrongPasswordToConfirm);

    expect(await controller.revokeDevice(1), isFalse);
    expect(
      controller.error,
      Errors.message(const ApiException(500), 'remove that reading app'),
    );
  });

  test('revokes a reading app password and reloads list', () async {
    var devices = [_paperwhite, _kobo];
    final revokedIds = <int>[];
    final controller = OpdsSetupController(
      list: () async => devices,
      getInfo: () async => _sampleInfo,
      create: ({required label, required password, required scope}) async =>
          throw UnimplementedError(),
      revoke: (id) async {
        revokedIds.add(id);
        devices = devices.where((d) => d.id != id).toList();
      },
    );

    await controller.load();
    expect(await controller.revokeDevice(2), isTrue);
    expect(revokedIds, [2]);
    expect(controller.devices, [_paperwhite]);
  });

  test('music apps fall back to the bare server address and music guides, '
      'and word their errors for music', () async {
    final controller = OpdsSetupController(
      config: DeviceAppSetupConfig.musicApps,
      list: () async => throw const ApiException(500),
      getInfo: () async => throw const ApiException(500),
      create: ({required label, required password, required scope}) async =>
          throw const ApiException(500),
      revoke: (_) async => throw const ApiException(500),
      currentUsername: () => 'alice',
      fallbackBaseUrl: () => 'https://quark.local/',
    );

    await controller.load();
    expect(
      controller.error,
      Errors.message(const ApiException(500), 'load your music apps'),
    );

    final fallback = controller.toRevealCredential(includePassword: false);
    // A Subsonic app adds /rest itself, so the address is the server's own.
    expect(fallback.addresses.single.url, 'https://quark.local');
    expect(fallback.username, 'alice');
    expect(fallback.guides.map((g) => g.client), [
      'Symfonium (Android)',
      'Amperfy (iPhone / iPad / Mac)',
    ]);
    expect(fallback.tlsNote, DeviceAppSetupConfig.musicApps.fallbackTlsNote);

    expect(
      await controller.createDevice(label: 'Phone', password: 'pw'),
      isFalse,
    );
    expect(
      controller.dialogError,
      Errors.message(const ApiException(500), 'create a music app password'),
    );

    expect(await controller.revokeDevice(1), isFalse);
    expect(
      controller.error,
      Errors.message(const ApiException(500), 'remove that music app'),
    );
  });

  group('network drive', () {
    final readOnly = OpdsDevicePassword(
      id: 5,
      label: 'Work laptop',
      scope: 'dav:read',
      prefix: 'R3WT',
      createdAt: DateTime.utc(2026, 12, 1),
    );
    final readWrite = OpdsDevicePassword(
      id: 6,
      label: 'Living room Mac',
      scope: 'dav:read-write',
      prefix: 'K7M9',
      createdAt: DateTime.utc(2026, 12, 2),
    );

    test('names what each password may do', () async {
      final controller = OpdsSetupController(
        config: DeviceAppSetupConfig.networkDrive,
        list: () async => [readWrite, readOnly],
        getInfo: () async => _sampleInfo,
        create: ({required label, required password, required scope}) async =>
            throw UnimplementedError(),
        revoke: (_) async {},
      );

      await controller.load();

      expect(controller.toDeviceItems().map((d) => d.accessLabel), [
        'Can view and change files',
        'View only',
      ]);
    });

    test('creates with the access picked, and resets it after', () async {
      final scopes = <String>[];
      final controller = OpdsSetupController(
        config: DeviceAppSetupConfig.networkDrive,
        list: () async => [readOnly],
        getInfo: () async => _sampleInfo,
        create: ({required label, required password, required scope}) async {
          scopes.add(scope);
          return OpdsCreatedDevicePassword(device: readOnly, password: 'pw');
        },
        revoke: (_) async {},
      );

      expect(controller.access, 'dav:read-write');
      controller.selectAccess('books:opds');
      expect(controller.access, 'dav:read-write');
      controller.selectAccess('dav:read');
      expect(controller.access, 'dav:read');

      expect(
        await controller.createDevice(label: 'Work laptop', password: 'pw'),
        isTrue,
      );
      expect(scopes, ['dav:read']);

      controller.clearDialogState();
      expect(controller.access, 'dav:read-write');
    });

    test('a reading app has one scope and no access label', () async {
      final scopes = <String>[];
      final controller = OpdsSetupController(
        list: () async => [_paperwhite],
        getInfo: () async => _sampleInfo,
        create: ({required label, required password, required scope}) async {
          scopes.add(scope);
          return OpdsCreatedDevicePassword(device: _paperwhite, password: 'pw');
        },
        revoke: (_) async {},
      );

      await controller.load();
      await controller.createDevice(label: 'Kindle', password: 'pw');

      expect(scopes, ['books:opds']);
      expect(controller.toDeviceItems().single.accessLabel, isNull);
    });
  });
}
