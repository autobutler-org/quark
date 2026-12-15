// cspell:ignore EFGH IJKL MNOP

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/connect_device_controller.dart';
import 'package:quark/models/quark_connect_info.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/utils/error_text.dart';

const _info = QuarkConnectInfo(
  homeAddress: 'https://quark.local',
  fingerprint: 'ABCD-EFGH-IJKL-MNOP',
  pairingLink: 'https://quark.local/connect?id=ABCD-EFGH-IJKL-MNOP',
);

/// A controller over a fake Quark whose answers come from [answer], called
/// once per read.
({ConnectDeviceController controller, StreamController<FileEvent> events})
_harness(Future<QuarkConnectInfo> Function() answer) {
  final events = StreamController<FileEvent>.broadcast(sync: true);
  final controller = ConnectDeviceController(
    getConnectInfo: answer,
    events: events.stream,
  );
  addTearDown(() {
    controller.dispose();
    return events.close();
  });
  return (controller: controller, events: events);
}

/// #3217: Connect a device reads the Quark's address and ID, and keeps out of
/// the way on a Quark too old to say.
void main() {
  test('reads the address and the ID', () async {
    final h = _harness(() async => _info);
    await h.controller.load();

    expect(h.controller.info, same(_info));
    expect(h.controller.isAvailable, isTrue);
    expect(h.controller.error, isNull);
    expect(h.controller.isLoading, isFalse);
  });

  test(
    'a Quark without the endpoint is not available, with no error',
    () async {
      final h = _harness(() async => throw const ApiException(404));
      await h.controller.load();

      expect(h.controller.isAvailable, isFalse);
      expect(h.controller.error, isNull);
    },
  );

  test('another failure is an error, and keeps what was read', () async {
    var fail = false;
    final h = _harness(
      () async => fail ? throw const ApiException(503) : _info,
    );
    await h.controller.load();
    fail = true;
    await h.controller.load();

    expect(h.controller.error, isA<ApiException>());
    expect(h.controller.info, same(_info));
    expect(h.controller.isAvailable, isTrue);
  });

  test('a rename or a resync reads it again', () async {
    var reads = 0;
    final h = _harness(() async {
      reads++;
      return _info;
    });
    await h.controller.load();
    for (final kind in ['hostname_changed', 'resync', 'file_created']) {
      h.events.add(FileEvent(kind: kind, path: ''));
    }
    await pumpEventQueue();

    expect(reads, 3);
  });
}
