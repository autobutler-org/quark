import 'package:flutter/foundation.dart';

/// How the off-site copy is doing, named as the Quark names it.
enum OffsiteCopyState {
  /// No bucket has been set up.
  notSetUp('not-set-up'),

  /// Set up, and no copy has finished yet.
  waiting('waiting'),

  /// A copy is running now.
  copying('copying'),

  /// The night's window closed mid-copy; it goes on the next night.
  paused('paused'),

  /// The newest copy is recent.
  current('current'),

  /// The newest copy is old.
  behind('behind'),

  /// The last copy failed and the Quark will try again by itself.
  retrying('retrying'),

  /// Copies keep failing, or failed in a way only a person can fix.
  failed('failed');

  const OffsiteCopyState(this.wire);

  /// The state as the API spells it.
  final String wire;

  /// The state the API spells [wire]. One this app does not know, from a
  /// newer Quark, reads as [waiting], which claims nothing.
  static OffsiteCopyState parse(Object? wire) {
    for (final state in values) {
      if (state.wire == wire) return state;
    }
    return waiting;
  }
}

/// Why an off-site copy failed, named as the Quark names it.
enum OffsiteFailure {
  /// The provider did not accept the keys.
  signIn('sign-in'),

  /// The bucket is gone or the keys may not use it.
  bucket('bucket'),

  /// The bucket or the provider's plan is full.
  full('full'),

  /// The provider could not be reached.
  unreachable('unreachable'),

  /// This Quark's own key no longer opens the copy.
  key('key'),

  /// Anything else.
  other('other');

  const OffsiteFailure(this.wire);

  /// The reason as the API spells it.
  final String wire;

  /// The reason the API spells [wire], [other] for one this app does not
  /// know, or null when there is none.
  static OffsiteFailure? tryParse(Object? wire) {
    if (wire is! String || wire.isEmpty) return null;
    for (final failure in values) {
      if (failure.wire == wire) return failure;
    }
    return other;
  }
}

/// The off-site copy as `GET /api/v0/storage/offsite` reports it: where it
/// goes, when, and how the last copy went. It never carries a key.
@immutable
class OffsiteBackupStatus {
  /// Creates a status.
  const OffsiteBackupStatus({
    required this.configured,
    required this.state,
    this.provider = '',
    this.endpoint = '',
    this.bucket = '',
    this.schedule = '',
    this.speed = '',
    this.hasRecoveryKey = false,
    this.needsAccessKeys = false,
    this.lastCopyAt,
    this.failure,
    this.failedAt,
    this.nextCopyAt,
    this.jobId = '',
  });

  /// Reads the Quark's answer.
  factory OffsiteBackupStatus.fromJson(Map<String, dynamic> json) {
    DateTime? time(String key) {
      final raw = json[key];
      return raw is String ? DateTime.tryParse(raw)?.toLocal() : null;
    }

    return OffsiteBackupStatus(
      configured: json['configured'] == true,
      state: OffsiteCopyState.parse(json['state']),
      provider: json['provider'] as String? ?? '',
      endpoint: json['endpoint'] as String? ?? '',
      bucket: json['bucket'] as String? ?? '',
      schedule: json['schedule'] as String? ?? '',
      speed: json['speed'] as String? ?? '',
      hasRecoveryKey: json['hasRecoveryKey'] == true,
      needsAccessKeys: json['needsAccessKeys'] == true,
      lastCopyAt: time('lastCopyAt'),
      failure: OffsiteFailure.tryParse(json['failure']),
      failedAt: time('failedAt'),
      nextCopyAt: time('nextCopyAt'),
      jobId: json['jobId'] as String? ?? '',
    );
  }

  /// Whether a bucket has been set up.
  final bool configured;

  /// How the copy is doing.
  final OffsiteCopyState state;

  /// `backblaze-b2`, `cloudflare-r2` or `s3`.
  final String provider;

  /// The provider's storage address.
  final String endpoint;

  /// The bucket's name.
  final String bucket;

  /// `overnight`, `daily` or `weekly`.
  final String schedule;

  /// `gentle`, `faster` or `unlimited`.
  final String speed;

  /// Whether the household's Backup Recovery Key opens the copy.
  final bool hasRecoveryKey;

  /// Whether the Quark can no longer read its stored bucket keys, so they
  /// have to be entered again.
  final bool needsAccessKeys;

  /// When the newest whole copy finished, in local time. Null before any.
  final DateTime? lastCopyAt;

  /// Why the last copy failed, while [state] is retrying or failed.
  final OffsiteFailure? failure;

  /// When that copy failed, in local time.
  final DateTime? failedAt;

  /// When the schedule next starts a copy, in local time.
  final DateTime? nextCopyAt;

  /// The pending or running copy's job, or empty.
  final String jobId;
}

/// What an admin entered to set up or change the off-site copy, as
/// `PUT /api/v0/storage/offsite` takes it.
@immutable
class OffsiteBackupSettings {
  /// Creates the settings. Both keys empty keeps the stored pair; an empty
  /// [recoveryKey] keeps the one the bucket already has.
  const OffsiteBackupSettings({
    required this.provider,
    required this.endpoint,
    required this.bucket,
    required this.schedule,
    required this.speed,
    this.accessKeyId = '',
    this.secretAccessKey = '',
    this.recoveryKey = '',
  });

  /// `backblaze-b2`, `cloudflare-r2` or `s3`.
  final String provider;

  /// The provider's storage address, as typed.
  final String endpoint;

  /// The bucket's name.
  final String bucket;

  /// `overnight`, `daily` or `weekly`.
  final String schedule;

  /// `gentle`, `faster` or `unlimited`.
  final String speed;

  /// The key ID that signs in to the bucket.
  final String accessKeyId;

  /// The key that goes with [accessKeyId].
  final String secretAccessKey;

  /// The household's Backup Recovery Key, its words one space apart.
  final String recoveryKey;

  /// The request body, with [password] the auth key of the admin's login
  /// password and [timeZone] the IANA zone the overnight window is in. Empty
  /// optional fields are left out.
  Map<String, dynamic> toJson({
    required String password,
    required String timeZone,
  }) => {
    'provider': provider,
    'endpoint': endpoint,
    'bucket': bucket,
    'schedule': schedule,
    'speed': speed,
    'timeZone': timeZone,
    if (accessKeyId.isNotEmpty) 'accessKeyId': accessKeyId,
    if (secretAccessKey.isNotEmpty) 'secretAccessKey': secretAccessKey,
    if (recoveryKey.isNotEmpty) 'recoveryKey': recoveryKey,
    'password': password,
  };
}
