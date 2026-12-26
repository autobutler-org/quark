import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/ssh_access_controller.dart';
import 'package:quark/models/ssh_access_status.dart';
import 'package:quark/utils/error_text.dart';

const _key = SshKey(
  type: 'ssh-ed25519',
  fingerprint: 'SHA256:abc',
  comment: 'me@laptop',
);

void main() {
  test('loads the status, and says why when SSH is unavailable', () async {
    final controller = SshAccessController(
      getStatus: () async => const SshAccessStatus(
        available: false,
        reason: 'not_service',
        enabled: false,
        keys: [],
      ),
    );
    await controller.load();
    expect(controller.unavailableReason, Errors.sshUnavailable('not_service'));
    expect(controller.unavailableReason, contains('systemd service'));
    expect(controller.unavailableReason, isNot(contains('sudo quark install')));
    expect(controller.error, isNull);
  });

  test('explains why SSH is unavailable in multi-instance mode', () async {
    final controller = SshAccessController(
      getStatus: () async => const SshAccessStatus(
        available: false,
        reason: 'multi_instance',
        enabled: false,
        keys: [],
      ),
    );
    await controller.load();
    expect(
      controller.unavailableReason,
      Errors.sshUnavailable('multi_instance'),
    );
    expect(controller.unavailableReason, contains('multi-instance mode'));
    expect(controller.error, isNull);
  });

  test('is not offered on a shared host', () async {
    final controller = SshAccessController(
      getStatus: () async => const SshAccessStatus(
        available: false,
        reason: 'shared_host',
        enabled: false,
        keys: [],
      ),
    );
    expect(controller.isOffered, isTrue);
    await controller.load();
    expect(controller.isOffered, isFalse);
  });

  test('a change reloads the status', () async {
    final calls = <String>[];
    var enabled = false;
    final controller = SshAccessController(
      getStatus: () async {
        calls.add('status');
        return SshAccessStatus(
          available: true,
          enabled: enabled,
          keys: const [_key],
        );
      },
      setEnabled: (on) async {
        calls.add('enabled $on');
        enabled = on;
      },
      addKey: (key) async => calls.add('add $key'),
      removeKey: (fingerprint) async => calls.add('remove $fingerprint'),
    );

    expect(await controller.setEnabled(true), isTrue);
    expect(controller.status?.enabled, isTrue);
    expect(await controller.addKey('ssh-ed25519 AAAA'), isTrue);
    expect(await controller.removeKey('SHA256:abc'), isTrue);
    expect(calls, [
      'enabled true',
      'status',
      'add ssh-ed25519 AAAA',
      'status',
      'remove SHA256:abc',
      'status',
    ]);
    expect(controller.isWorking, isFalse);
  });

  test('a failure becomes copy from Errors, never the exception', () async {
    final controller = SshAccessController(
      addKey: (_) async =>
          throw const MessageException('that key is already allowed'),
      setEnabled: (_) async => throw const ApiException(500, 'dbus error'),
    );
    expect(await controller.addKey('ssh-ed25519 AAAA'), isFalse);
    expect(controller.error, 'That key is already allowed.');
    expect(await controller.setEnabled(true), isFalse);
    expect(
      controller.error,
      Errors.message(const ApiException(500), 'turn on SSH access'),
    );
    expect(controller.error, isNot(contains('dbus error')));
  });
}
