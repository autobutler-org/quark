import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/offsite_backup.dart';

/// #5387: the off-site copy's status as the Quark sends it, and the request
/// that sets it up.
void main() {
  test('reads a Quark with no off-site copy', () {
    final status = OffsiteBackupStatus.fromJson({
      'configured': false,
      'hasRecoveryKey': false,
      'state': 'not-set-up',
      'lastCopyAt': null,
    });

    expect(status.configured, isFalse);
    expect(status.state, OffsiteCopyState.notSetUp);
    expect(status.lastCopyAt, isNull);
    expect(status.failure, isNull);
  });

  test('reads a failed copy with its times in local time', () {
    final status = OffsiteBackupStatus.fromJson({
      'configured': true,
      'provider': 'backblaze-b2',
      'endpoint': 'https://s3.us-west-004.backblazeb2.com',
      'bucket': 'family',
      'schedule': 'overnight',
      'speed': 'faster',
      'hasRecoveryKey': true,
      'needsAccessKeys': true,
      'state': 'failed',
      'lastCopyAt': '2026-12-01T03:12:00Z',
      'failure': 'sign-in',
      'failedAt': '2026-12-03T02:00:00Z',
      'nextCopyAt': '2026-12-04T09:00:00Z',
      'jobId': '12',
    });

    expect(status.configured, isTrue);
    expect(status.bucket, 'family');
    expect(status.hasRecoveryKey, isTrue);
    expect(status.needsAccessKeys, isTrue);
    expect(status.state, OffsiteCopyState.failed);
    expect(status.failure, OffsiteFailure.signIn);
    expect(status.lastCopyAt, DateTime.utc(2026, 12, 1, 3, 12).toLocal());
    expect(status.lastCopyAt?.isUtc, isFalse);
    expect(status.failedAt, DateTime.utc(2026, 12, 3, 2).toLocal());
    expect(status.nextCopyAt, DateTime.utc(2026, 12, 4, 9).toLocal());
    expect(status.jobId, '12');
  });

  test('a state or failure from a newer Quark claims nothing', () {
    final status = OffsiteBackupStatus.fromJson({
      'configured': true,
      'state': 'verifying',
      'failure': 'quota-soon',
    });

    expect(status.state, OffsiteCopyState.waiting);
    expect(status.failure, OffsiteFailure.other);
  });

  test('every state and failure reads back from its wire name', () {
    for (final state in OffsiteCopyState.values) {
      expect(OffsiteCopyState.parse(state.wire), state);
    }
    for (final failure in OffsiteFailure.values) {
      expect(OffsiteFailure.tryParse(failure.wire), failure);
    }
    expect(OffsiteFailure.tryParse(''), isNull);
    expect(OffsiteFailure.tryParse(null), isNull);
  });

  test('the request leaves out empty keys and an empty recovery key', () {
    const settings = OffsiteBackupSettings(
      provider: 's3',
      endpoint: 's3.example.com',
      bucket: 'family',
      schedule: 'daily',
      speed: 'gentle',
    );

    expect(settings.toJson(password: 'auth', timeZone: 'Europe/Paris'), {
      'provider': 's3',
      'endpoint': 's3.example.com',
      'bucket': 'family',
      'schedule': 'daily',
      'speed': 'gentle',
      'timeZone': 'Europe/Paris',
      'password': 'auth',
    });
  });

  test('the request carries the keys and the recovery key when given', () {
    const settings = OffsiteBackupSettings(
      provider: 'backblaze-b2',
      endpoint: 's3.example.com',
      bucket: 'family',
      schedule: 'overnight',
      speed: 'faster',
      accessKeyId: 'id',
      secretAccessKey: 'secret',
      recoveryKey: 'able about',
    );
    final json = settings.toJson(password: 'auth', timeZone: 'UTC');

    expect(json['accessKeyId'], 'id');
    expect(json['secretAccessKey'], 'secret');
    expect(json['recoveryKey'], 'able about');
  });
}
